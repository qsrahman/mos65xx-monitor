import Machine
import SwiftUI

struct MonitorView: View {
    @Bindable var model: Model
    @Environment(\.newDocument) private var newDocument
    @Environment(\.openDocument) private var openDocument

    private var snapshot: Snapshot { model.snapshot }

    private var status: String {
        if snapshot.isRunning {
            "Running"
        } else if let address = snapshot.stoppedAt {
            String(format: "Stopped at breakpoint $%04X", address)
        } else {
            "Paused"
        }
    }

    var body: some View {
        HSplitView {
            MachinePane(model: model)
                .frame(minWidth: 520, idealWidth: 580)
            DebugPane(model: model)
                .frame(minWidth: 480, idealWidth: 600)
        }
        .frame(minWidth: 1020, minHeight: 700)
        .safeAreaInset(edge: .bottom) {
            if let message = model.error ?? snapshot.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.bar)
            }
        }
        .navigationSubtitle(status)
        .toolbar { toolbar }
        .fileImporter(isPresented: $model.isImporting, allowedContentTypes: [.data]) { result in
            switch result {
            case let .success(url): model.load(url)
            case let .failure(error): model.error = error.localizedDescription
            }
        }
        .task {
            await model.start()
            // A file named on the command line: source opens in the editor, anything else loads.
            if let path = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) {
                let url = URL(fileURLWithPath: path)
                if url.pathExtension == "s" {
                    do {
                        try await openDocument(at: url)
                    } catch {
                        model.error = error.localizedDescription
                    }
                } else {
                    model.load(url)
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Load Binary", systemImage: "square.and.arrow.down") { model.isImporting = true }
                .help("Load a raw binary (⌘L)")
            Button("New Source", systemImage: "square.and.pencil") { newDocument(SourceFile()) }
                .keyboardShortcut("n")
                .help("Write a program (⌘N)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Reset", systemImage: "arrow.counterclockwise") {
                model.apply { await $0.reset() }
            }
            .disabled(snapshot.isRunning)
            .help("Reset (⇧⌘R)")
            Button("Step Cycle", systemImage: "forward.frame") {
                model.apply { await $0.stepCycle() }
            }
            .disabled(snapshot.isRunning)
            .help("Step one clock cycle (⌘J)")
            Button("Step Instruction", systemImage: "arrow.turn.down.right") {
                model.apply { await $0.stepInstruction() }
            }
            .disabled(snapshot.isRunning)
            .help("Step one instruction (⌘K)")
            Button(
                snapshot.isRunning ? "Pause" : "Run",
                systemImage: snapshot.isRunning ? "pause.fill" : "play.fill"
            ) {
                model.toggleRun()
            }
            .help(snapshot.isRunning ? "Pause (⌘R)" : "Run (⌘R)")
        }
    }
}

/// Where a binary or an assembled program goes.
struct LoadAddressField: View {
    @Bindable var model: Model

    var body: some View {
        LabeledContent("Load at $") {
            TextField("Load address", text: $model.loadAddress)
                .labelsHidden()
                .frame(width: 60)
        }
        .fixedSize()
    }
}

/// Registers, input lines, program text and memory.
private struct MachinePane: View {
    @Bindable var model: Model
    @State private var keys = ""

    private var snapshot: Snapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("Processor") { processor }
            GroupBox("Input lines") {
                HStack(spacing: 24) {
                    Toggle("IRQ", isOn: model.line(\.irq))
                        .help("On asserts IRQ")
                    Toggle("NMI", isOn: model.line(\.nmi))
                        .help("Switching on asserts NMI, which acts on that edge")
                    Toggle("RDY", isOn: model.line(\.ready))
                        .help("On is ready; off holds the CPU on its next read")
                    Spacer()
                    LoadAddressField(model: model)
                }
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(1)
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(4)
            }
            GroupBox("Terminal: writes to $F001, reads from $F004") { terminal }
            GroupBox("Memory") { memory }
        }
        .padding(12)
    }

    private var processor: some View {
        let r = snapshot.registers
        return VStack(alignment: .leading, spacing: 8) {
            Grid(horizontalSpacing: 24, verticalSpacing: 2) {
                GridRow {
                    ForEach(["PC", "A", "X", "Y", "SP", "Flags", "Cycle"], id: \.self) {
                        Text($0).font(.caption).foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text(String(format: "$%04X", r.pc))
                    Text(String(format: "$%02X", r.a))
                    Text(String(format: "$%02X", r.x))
                    Text(String(format: "$%02X", r.y))
                    Text(String(format: "$%02X", r.sp))
                    // Set flags stand out; clear ones are dimmed.
                    HStack(spacing: 2) {
                        ForEach(Array("NV-BDIZC".enumerated()), id: \.offset) { bit, letter in
                            Text(String(letter))
                                .fontWeight(.bold)
                                .opacity(r.p & (0x80 >> bit) != 0 ? 1 : 0.2)
                        }
                    }
                    Text(snapshot.cycles, format: .number)
                }
                .font(.title3.monospaced())
            }
            if let bus = snapshot.lastCycle {
                Text(
                    String(
                        format: "Last bus access: %@ $%04X = $%02X%@", bus.isWrite ? "write" : "read",
                        bus.address, bus.data, bus.isOpcodeFetch ? "  (opcode fetch)" : "")
                )
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .padding(4)
    }

    private var terminal: some View {
        VStack {
            // Scrolls both ways rather than wrapping, which would add hyphens to program output.
            ScrollView([.horizontal, .vertical]) {
                Text(
                    String(decoding: snapshot.output, as: UTF8.self)
                        .replacingOccurrences(of: "\r\n", with: "\n")
                        .replacingOccurrences(of: "\r", with: "\n")
                )
                .font(.body.monospaced())
                .textSelection(.enabled)
                .fixedSize()
                .padding(6)
            }
            .defaultScrollAnchor(.bottomLeading)
            .frame(maxWidth: .infinity, minHeight: 90)
            .background(.background)
            HStack {
                TextField("Input", text: $keys).onSubmit(send)
                Button("Send", action: send)
            }
        }
        .padding(4)
    }

    private func send() {
        let bytes = [UInt8]((keys + "\n").utf8)
        keys = ""
        model.apply { await $0.type(bytes) }
    }

    private struct MemoryRow: Identifiable {
        let id: Int
        let bytes: ArraySlice<UInt8>
    }

    private var memory: some View {
        let rows = (0..<16).map { row in
            MemoryRow(id: row, bytes: snapshot.memory[row * 16..<row * 16 + 16])
        }
        return VStack(alignment: .leading) {
            Stepper(
                String(format: "Page $%02X", model.page),
                onIncrement: { show(page: model.page &+ 1) },
                onDecrement: { show(page: model.page &- 1) })
            Table(rows) {
                TableColumn("Address") { row in
                    Text(String(format: "%02X%02X", snapshot.page, row.id * 16))
                }
                .width(52)
                TableColumn("Bytes") { row in
                    Text(row.bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
                }
                .width(min: 340)
                TableColumn("ASCII") { row in
                    Text(
                        String(
                            row.bytes.map { (0x20..<0x7F).contains($0) ? Character(UnicodeScalar($0)) : "." }
                        ))
                }
                .width(min: 120)
            }
            .font(.caption.monospaced())
            .frame(minHeight: 180)
        }
        .padding(4)
    }

    private func show(page: UInt8) {
        model.page = page
        model.apply { await $0.view(page: page) }
    }
}

/// Disassembly with breakpoints, and the cycle trace.
private struct DebugPane: View {
    @Bindable var model: Model
    @State private var breakText = ""
    @State private var selection: UInt16?

    private var snapshot: Snapshot { model.snapshot }

    var body: some View {
        VSplitView {
            VStack(alignment: .leading) {
                disassembly
                breakpoints
            }
            .padding(12)
            .frame(minHeight: 320)
            GroupBox("Cycle trace (last \(Machine.traceLimit))") { trace }
                .padding(12)
                .frame(minHeight: 180)
        }
    }

    private var disassembly: some View {
        Table(snapshot.listing, selection: $selection) {
            TableColumn("") { line in
                let isSet = snapshot.breakpoints.contains(line.address)
                Button(
                    isSet ? "Clear breakpoint" : "Set breakpoint",
                    systemImage: isSet ? "circle.fill" : "circle"
                ) {
                    toggle(line.address)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(isSet ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
            }
            .width(20)
            TableColumn("") { line in
                if line.address == snapshot.instructionAddress {
                    Image(systemName: "arrowtriangle.right.fill")
                        .foregroundStyle(.tint)
                        .accessibilityLabel("Current instruction")
                }
            }
            .width(16)
            TableColumn("Address") { line in
                Text(String(format: "%04X", line.address))
            }
            .width(68)
            TableColumn("Bytes") { line in
                Text(line.bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
            }
            .width(80)
            TableColumn("Instruction") { line in
                Text(line.text)
                    .fontWeight(line.address == snapshot.instructionAddress ? .bold : .regular)
            }
        }
        .font(.body.monospaced())
        .contextMenu(forSelectionType: UInt16.self) { addresses in
            Button("Toggle Breakpoint") { addresses.forEach(toggle) }
        } primaryAction: { addresses in
            addresses.forEach(toggle)
        }
    }

    private var breakpoints: some View {
        HStack {
            TextField("Break at $", text: $breakText)
                .frame(width: 140)
                .onSubmit(add)
            Button("Add", action: add)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(snapshot.breakpoints.sorted(), id: \.self) { address in
                        Button(String(format: "$%04X", address), systemImage: "xmark.circle") {
                            toggle(address)
                        }
                        .labelStyle(.titleAndIcon)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var trace: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                // Each line starts with its cycle number, so the lines are distinct.
                ForEach(snapshot.trace, id: \.self) { Text($0).fixedSize() }
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .padding(4)
        }
        .defaultScrollAnchor(.bottomLeading)
        .frame(maxWidth: .infinity)
        .background(.background)
    }

    private func toggle(_ address: UInt16) {
        model.apply { await $0.toggleBreakpoint(address) }
    }

    private func add() {
        guard let address = UInt16(breakText, radix: 16) else {
            model.error = "A breakpoint address must be hexadecimal, 0000 to FFFF."
            return
        }
        model.error = nil
        breakText = ""
        if !snapshot.breakpoints.contains(address) {
            toggle(address)
        }
    }
}
