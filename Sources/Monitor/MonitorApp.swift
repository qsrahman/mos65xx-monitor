import AppKit
import Machine
import SwiftUI
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    var document: SourceDocument?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        document?.mayDiscard() ?? true ? .terminateNow : .terminateCancel
    }
}

@main
struct MonitorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = Model()
    @State private var document = SourceDocument()

    init() {
        // Without this, `swift run` starts a process with no window focus or Dock icon.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("M6502 Monitor", id: "main") {
            ContentView(model: model, document: document)
                .task {
                    delegate.document = document
                    NSApplication.shared.activate()
                }
        }
        .windowResizability(.contentSize)
        Window("Source", id: "source") {
            SourceView(model: model, document: document)
        }
        .defaultSize(width: 720, height: 640)
    }
}

@MainActor @Observable
final class Model {
    var snapshot = Snapshot()
    var loadAddress = "8000"
    var pageText = "80"
    var keys = ""
    var breakText = ""
    var error: String?
    private let emulator = Emulator()

    func start() async {
        snapshot = await emulator.snapshot()
    }

    /// The load address as typed, or nil with an error shown.
    func address() -> UInt16? {
        let address = UInt16(loadAddress, radix: 16)
        if address == nil {
            error = "The load address must be hexadecimal, 0000 to FFFF."
        }
        return address
    }

    func load(_ bytes: [UInt8], at address: UInt16) {
        error = nil
        pageText = hex(UInt8(address >> 8))
        apply { await $0.load(bytes, at: address) }
    }

    func load(_ url: URL) {
        guard let address = address() else {
            return
        }
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            load([UInt8](try Data(contentsOf: url)), at: address)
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

    func addBreakpoint() {
        guard let address = UInt16(breakText, radix: 16) else {
            error = "A breakpoint address must be hexadecimal, 0000 to FFFF."
            return
        }
        error = nil
        breakText = ""
        if !snapshot.breakpoints.contains(address) {
            apply { await $0.toggleBreakpoint(address) }
        }
    }

    /// Changes one input line, keeping the others as they are.
    func line(_ path: WritableKeyPath<Lines, Bool>) -> Binding<Bool> {
        Binding {
            self.snapshot.lines[keyPath: path]
        } set: { value in
            var lines = self.snapshot.lines
            lines[keyPath: path] = value
            self.apply { [lines] in await $0.set(lines) }
        }
    }

    func send() {
        let bytes = [UInt8]((keys + "\n").utf8)
        keys = ""
        apply { await $0.type(bytes) }
    }
}

struct ContentView: View {
    @Bindable var model: Model
    let document: SourceDocument
    @Environment(\.openWindow) private var openWindow
    @State private var choosingFile = false

    private var snapshot: Snapshot { model.snapshot }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                controls
                lines
                if let message = model.error ?? snapshot.message {
                    Text(message).foregroundStyle(.red)
                } else if let address = snapshot.stoppedAt {
                    Text("Stopped at breakpoint $\(hex(address))").foregroundStyle(.orange)
                }
                registers
                output
                memory
            }
            .frame(width: 610)
            VStack(alignment: .leading, spacing: 12) {
                disassembly
                breakpoints
                trace
            }
            .frame(width: 560)
        }
        .font(.system(.body, design: .monospaced))
        .padding()
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
            if case let .success(url) = result {
                model.load(url)
            }
        }
        .task {
            await model.start()
            // A file named on the command line: source opens in the editor, anything else loads.
            if let path = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
                let url = URL(fileURLWithPath: path)
                if url.pathExtension == "s" {
                    document.open(url)
                    openWindow(id: "source")
                } else {
                    model.load(url)
                }
            }
        }
    }

    private var controls: some View {
        HStack {
            Button("Source…") { openWindow(id: "source") }
                .keyboardShortcut("e")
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

    private var lines: some View {
        HStack(spacing: 16) {
            Toggle("IRQ asserted", isOn: model.line(\.irq))
            Toggle("NMI asserted", isOn: model.line(\.nmi))
            Toggle("RDY (ready)", isOn: model.line(\.ready))
        }
    }

    private var disassembly: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Disassembly (click a line to set or clear a breakpoint)")
            ForEach(snapshot.listing, id: \.address) { line in
                let isCurrent = line.address == snapshot.instructionAddress
                let marker = snapshot.breakpoints.contains(line.address) ? "●" : " "
                let bytes = line.bytes.map { hex($0) }.joined(separator: " ")
                    .padding(toLength: 8, withPad: " ", startingAt: 0)
                Button {
                    model.apply { await $0.toggleBreakpoint(line.address) }
                } label: {
                    Text("\(marker) \(isCurrent ? "▶" : " ") \(hex(line.address))  \(bytes)  \(line.text)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(isCurrent ? Color.accentColor.opacity(0.25) : .clear)
            }
        }
    }

    private var breakpoints: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Break at $")
                TextField("8000", text: $model.breakText)
                    .frame(width: 60)
                    .onSubmit { model.addBreakpoint() }
                Button("Add") { model.addBreakpoint() }
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(snapshot.breakpoints.sorted(), id: \.self) { address in
                        Button("$\(hex(address)) ✕") {
                            model.apply { await $0.toggleBreakpoint(address) }
                        }
                    }
                }
            }
        }
    }

    private var trace: some View {
        VStack(alignment: .leading) {
            Text("Cycle trace (last \(Machine.traceLimit))")
            ScrollView {
                Text(snapshot.trace.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 300)
            .border(.separator)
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

    /// Program output, wrapped here at a fixed column: SwiftUI would add hyphens the program never
    /// printed.
    private var outputText: String {
        String(decoding: snapshot.output, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                stride(from: 0, to: max(line.count, 1), by: 72)
                    .map { String(line.dropFirst($0).prefix(72)) }
                    .joined(separator: "\n")
            }
            .joined(separator: "\n")
    }

    private var output: some View {
        VStack(alignment: .leading) {
            Text("Output (writes to $\(hex(Machine.outputAddress)))")
            ScrollView {
                Text(outputText)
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
