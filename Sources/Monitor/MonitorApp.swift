import AppKit
import Machine
import SwiftUI

@main
struct MonitorApp: App {
    @State private var model = Model()

    init() {
        // Without this, `swift run` starts a process with no window focus or Dock icon.
        NSApplication.shared.setActivationPolicy(.regular)
        // TextEditor has no modifier for these, and each changes characters the assembler reads.
        UserDefaults.standard.register(defaults: [
            "NSAutomaticQuoteSubstitutionEnabled": false,
            "NSAutomaticDashSubstitutionEnabled": false,
            "NSAutomaticTextReplacementEnabled": false,
            // Otherwise AppKit tries to open a file named on the command line as a document.
            "NSTreatUnknownArgumentsAsOpen": "NO",
        ])
    }

    var body: some Scene {
        Window("M6502 Monitor", id: "main") {
            MonitorView(model: model)
        }
        .defaultSize(width: 1200, height: 800)
        .commands { MachineCommands(model: model) }

        DocumentGroup(newDocument: SourceFile()) { file in
            SourceView(
                model: model, document: file.$document,
                folder: file.fileURL?.deletingLastPathComponent())
        }
        .defaultSize(width: 720, height: 640)
    }
}

/// The Machine menu, which also gives the toolbar actions their shortcuts.
struct MachineCommands: Commands {
    @Bindable var model: Model
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Machine") {
            Button("Load Binary…") {
                openWindow(id: "main")
                model.isImporting = true
            }
            .keyboardShortcut("l")
            Divider()
            Button("Reset") { model.apply { await $0.reset() } }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.snapshot.isRunning)
            Button("Step Cycle") { model.apply { await $0.stepCycle() } }
                .keyboardShortcut("j")
                .disabled(model.snapshot.isRunning)
            Button("Step Instruction") { model.apply { await $0.stepInstruction() } }
                .keyboardShortcut("k")
                .disabled(model.snapshot.isRunning)
            Button("Step Over") { model.stepOver() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(model.snapshot.isRunning)
            Button(model.snapshot.isRunning ? "Pause" : "Run") { model.toggleRun() }
                .keyboardShortcut("r")
        }
    }
}

@MainActor @Observable
final class Model {
    var snapshot = Snapshot()
    var loadAddress = "8000"
    var page: UInt8 = 0x80
    var isImporting = false
    var error: String?
    private let emulator = Emulator()
    private var runTask: Task<Void, Never>?

    func start() async {
        snapshot = await emulator.snapshot()
    }

    /// An address typed as a label or in hexadecimal, or nil with an error shown.
    func resolve(_ text: String) -> UInt16? {
        let address = snapshot.address(for: text)
        error = address == nil ? "An address is a label or hexadecimal, 0000 to FFFF." : nil
        return address
    }

    /// Sets registers from the ones shown, changed by `change`.
    func edit(registers change: (inout Registers) -> Void) {
        var registers = snapshot.registers
        change(&registers)
        apply { [registers] in await $0.setRegisters(registers) }
    }

    /// The load address as typed, or nil with an error shown.
    func address() -> UInt16? {
        let address = UInt16(loadAddress, radix: 16)
        if address == nil {
            error = "The load address must be hexadecimal, 0000 to FFFF."
        }
        return address
    }

    func load(_ bytes: [UInt8], at address: UInt16, symbols: [Symbol] = []) {
        error = nil
        page = UInt8(address >> 8)
        Task {
            await stop()
            snapshot = await emulator.load(bytes, at: address, symbols: symbols)
        }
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
        error = nil
        Task { snapshot = await action(emulator) }
    }

    func toggleRun() {
        error = nil
        if snapshot.isRunning {
            runTask?.cancel()
        } else {
            start()
        }
    }

    /// Runs past a subroutine call, or takes one step if the instruction is not a call.
    func stepOver() {
        error = nil
        Task {
            if let target = await emulator.stepOverTarget() {
                start(until: target)
            } else {
                snapshot = await emulator.stepInstruction()
            }
        }
    }

    func run(to address: UInt16) {
        error = nil
        start(until: RunTarget(address: address))
    }

    private func start(until target: RunTarget? = nil) {
        runTask = Task {
            await emulator.run(until: target) { [weak self] next in
                await MainActor.run { self?.snapshot = next }
            }
        }
    }

    /// Ends a run and waits for it, so that nothing it reports arrives later.
    private func stop() async {
        runTask?.cancel()
        await runTask?.value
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
}
