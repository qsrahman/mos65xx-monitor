import AppKit
import Machine
import SwiftUI
import UniformTypeIdentifiers

@main
struct MonitorApp: App {
    @State private var model = Model()

    init() {
        // Without this, `swift run` starts a process with no window focus or Dock icon.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("M6502 Monitor", id: "main") {
            ContentView(model: model)
                .task {
                    NSApplication.shared.activate()
                    await model.start()
                }
        }
        .windowResizability(.contentSize)
    }
}

@MainActor @Observable
final class Model {
    var snapshot = Snapshot()
    var loadAddress = "8000"
    var pageText = "80"
    var keys = ""
    var error: String?
    private let emulator = Emulator()

    /// Shows the initial state and loads the file named on the command line, if any.
    func start() async {
        snapshot = await emulator.snapshot()
        if let path = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            load(URL(fileURLWithPath: path))
        }
    }

    func load(_ url: URL) {
        guard let address = UInt16(loadAddress, radix: 16) else {
            error = "The load address must be hexadecimal, 0000 to FFFF."
            return
        }
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let bytes = [UInt8](try Data(contentsOf: url))
            error = nil
            pageText = hex(UInt8(address >> 8))
            apply { await $0.load(bytes, at: address) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func apply(_ action: @escaping @Sendable (Emulator) async -> Snapshot) {
        Task { snapshot = await action(emulator) }
    }

    func run() {
        Task {
            await emulator.run { [weak self] next in
                await MainActor.run { self?.snapshot = next }
            }
        }
    }

    func showPage() {
        guard let page = UInt8(pageText, radix: 16) else {
            error = "The page must be hexadecimal, 00 to FF."
            return
        }
        error = nil
        apply { await $0.view(page: page) }
    }

    func send() {
        let bytes = [UInt8]((keys + "\n").utf8)
        keys = ""
        apply { await $0.type(bytes) }
    }
}

struct ContentView: View {
    @Bindable var model: Model
    @State private var choosingFile = false

    private var snapshot: Snapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controls
            if let message = model.error ?? snapshot.message {
                Text(message).foregroundStyle(.red)
            }
            registers
            output
            memory
        }
        .font(.system(.body, design: .monospaced))
        .padding()
        .frame(width: 640)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
            if case let .success(url) = result {
                model.load(url)
            }
        }
    }

    private var controls: some View {
        HStack {
            Button("Load…") { choosingFile = true }
            Text("at $")
            TextField("8000", text: $model.loadAddress).frame(width: 60)
            Spacer()
            Group {
                Button("Reset") { model.apply { await $0.reset() } }
                Button("Step Cycle") { model.apply { await $0.stepCycle() } }
                    .keyboardShortcut("j")
                Button("Step") { model.apply { await $0.stepInstruction() } }
                    .keyboardShortcut("k")
            }
            .disabled(snapshot.isRunning)
            Button(snapshot.isRunning ? "Pause" : "Run") {
                if snapshot.isRunning {
                    model.apply { await $0.pause() }
                } else {
                    model.run()
                }
            }
            .keyboardShortcut("r")
        }
    }

    private var registers: some View {
        let r = snapshot.registers
        // Set flags are shown by letter, clear ones by a dot.
        let flags = zip("NV-BDIZC", 0..<8).map { letter, bit in
            r.p & (0x80 >> bit) != 0 ? String(letter) : "."
        }.joined()
        let bus = snapshot.lastCycle.map {
            "\($0.isWrite ? "write" : "read ") $\(hex($0.address)) = $\(hex($0.data))"
                + ($0.isOpcodeFetch ? "  (opcode fetch)" : "")
        } ?? "none"
        return VStack(alignment: .leading, spacing: 4) {
            Text("PC $\(hex(r.pc))  A $\(hex(r.a))  X $\(hex(r.x))  Y $\(hex(r.y))  SP $\(hex(r.sp))  P \(flags)")
            Text("Cycle \(snapshot.cycles)   Last bus access: \(bus)")
        }
        .textSelection(.enabled)
    }

    private var output: some View {
        let text = String(decoding: snapshot.output, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return VStack(alignment: .leading) {
            Text("Output (writes to $\(hex(Machine.outputAddress)))")
            ScrollView {
                Text(text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 120)
            .border(.separator)
            HStack {
                TextField("Input, read from $\(hex(Machine.inputAddress))", text: $model.keys)
                    .onSubmit { model.send() }
                Button("Send") { model.send() }
            }
        }
    }

    private var memory: some View {
        let rows = (0..<16).map { row in
            let bytes = snapshot.memory[row * 16..<row * 16 + 16].map { hex($0) }.joined(separator: " ")
            return "\(hex(snapshot.page))\(hex(UInt8(row * 16))):  \(bytes)"
        }.joined(separator: "\n")
        return VStack(alignment: .leading) {
            HStack {
                Text("Memory page $")
                TextField("80", text: $model.pageText)
                    .frame(width: 40)
                    .onSubmit { model.showPage() }
                Button("Show") { model.showPage() }
            }
            // Without this the window squeezes the dump down to the rows that happen to fit.
            Text(rows).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
