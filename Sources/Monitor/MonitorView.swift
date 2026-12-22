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
        } else if let hit = snapshot.stoppedByWatch {
            String(
                format: "Stopped: %@ of %@ ($%02X) by %@", hit.isWrite ? "write" : "read",
                snapshot.name(of: hit.address), hit.value,
                hit.instruction.map { "the instruction at " + snapshot.name(of: $0) }
                    ?? "an interrupt or reset")
        } else if let address = snapshot.stoppedAt {
            snapshot.breakpoints.contains(address)
                ? "Stopped at breakpoint \(snapshot.name(of: address))"
                : "Stopped at \(snapshot.name(of: address))"
        } else {
            "Paused"
        }
    }

    private var statusImage: String {
        if snapshot.isRunning {
            "play.fill"
        } else if snapshot.stoppedAt != nil || snapshot.stoppedByWatch != nil {
            "circle.fill"
        } else {
            "pause.fill"
        }
    }

    var body: some View {
        HSplitView {
            MachinePane(model: model)
                .frame(minWidth: 520, idealWidth: 580)
            DebugPane(model: model)
                .frame(minWidth: 520, idealWidth: 660)
        }
        .frame(minWidth: 1060, minHeight: 700)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar {
                Label(status, systemImage: statusImage)
                if let message = model.error ?? snapshot.message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
        }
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
            Button("Step Over", systemImage: "arrow.uturn.forward") { model.stepOver() }
                .disabled(snapshot.isRunning)
                .help("Run a subroutine call to its return, or step (⇧⌘K)")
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

/// The strip along the bottom of a window that says what is going on.
struct StatusBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 16) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
        }
        .background(.bar)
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
    @State private var goText = ""
    @State private var pokeAddress = ""
    @State private var pokeBytes = ""

    private var snapshot: Snapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GroupBox("Processor") { processor }
            GroupBox("Input lines") {
                HStack(spacing: 16) {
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
            }
            VSplitView {
                GroupBox("Terminal: writes to $F001, reads from $F004") { terminal }
                    .frame(minHeight: 120)
                GroupBox("Memory") { memory }
                    .frame(minHeight: 240)
            }
        }
        .padding(6)
    }

    private var processor: some View {
        let r = snapshot.registers
        let editable = snapshot.canEditRegisters
        return VStack(alignment: .leading, spacing: 4) {
            Grid(horizontalSpacing: 24, verticalSpacing: 2) {
                GridRow {
                    ForEach(["PC", "A", "X", "Y", "SP", "Flags", "Cycle"], id: \.self) {
                        Text($0).font(.caption).foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    HexField(value: r.pc, digits: 4, isEditable: editable) { value in
                        model.edit { $0.pc = value }
                    }
                    HexField(value: UInt16(r.a), digits: 2, isEditable: editable) { value in
                        model.edit { $0.a = UInt8(value) }
                    }
                    HexField(value: UInt16(r.x), digits: 2, isEditable: editable) { value in
                        model.edit { $0.x = UInt8(value) }
                    }
                    HexField(value: UInt16(r.y), digits: 2, isEditable: editable) { value in
                        model.edit { $0.y = UInt8(value) }
                    }
                    HexField(value: UInt16(r.sp), digits: 2, isEditable: editable) { value in
                        model.edit { $0.sp = UInt8(value) }
                    }
                    // Set flags stand out; clear ones are dimmed. U and B are not the host's to set.
                    HStack(spacing: 2) {
                        ForEach(Array("NV-BDIZC".enumerated()), id: \.offset) { bit, letter in
                            let mask = UInt8(0x80 >> bit)
                            let label = Text(String(letter))
                                .fontWeight(.bold)
                                .opacity(r.p & mask != 0 ? 1 : 0.2)
                            if editable && bit != 2 && bit != 3 {
                                Button { model.edit { $0.p ^= mask } } label: { label }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Flag " + String(letter))
                                    .help("Click to toggle")
                            } else {
                                label
                            }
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
            Text(
                editable
                    ? "Click a value or flag to edit it. Return sets it."
                    : "Registers can be edited between instructions, when the machine is paused."
            )
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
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
            HStack {
                Stepper(
                    String(format: "Page $%02X", model.page),
                    onIncrement: { show(page: model.page &+ 1) },
                    onDecrement: { show(page: model.page &- 1) })
                Spacer()
                Button("PC") { show(page: UInt8(snapshot.registers.pc >> 8)) }
                    .help("Show the page of the program counter")
                Button("SP") { show(page: 0x01) }
                    .help("Show the stack page")
                TextField("Go to label or $", text: $goText)
                    .frame(width: 130)
                    .onSubmit(go)
            }
            HStack {
                TextField("Write at label or $", text: $pokeAddress)
                    .frame(width: 150)
                    .onSubmit(poke)
                TextField("Bytes in hex, such as A9 01", text: $pokeBytes)
                    .onSubmit(poke)
                Button("Write", action: poke)
                    .help("Write the bytes into RAM. A write here is not output, and it moves nothing else.")
            }
            Table(rows) {
                TableColumn("Address") { row in
                    Text(String(format: "%02X%02X", snapshot.page, row.id * 16))
                }
                .width(52)
                TableColumn("Bytes") { row in
                    HStack(spacing: 4) {
                        ForEach(Array(row.bytes.enumerated()), id: \.offset) { column, byte in
                            let address = UInt16(snapshot.page) << 8 | UInt16(row.id * 16 + column)
                            HexField(
                                value: UInt16(byte), digits: 2, isEditable: true, prefix: "",
                                characterWidth: 8
                            ) { value in
                                poke(UInt8(value), at: address)
                            }
                        }
                    }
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
    }

    private func show(page: UInt8) {
        model.page = page
        model.apply { await $0.view(page: page) }
    }

    /// Writes one byte typed into the memory table.
    private func poke(_ byte: UInt8, at address: UInt16) {
        let page = UInt8(address >> 8)
        model.apply { emulator in
            _ = await emulator.poke([byte], at: address)
            return await emulator.view(page: page)
        }
    }

    private func poke() {
        guard let address = model.resolve(pokeAddress) else {
            return
        }
        guard let bytes = Machine.bytes(fromHex: pokeBytes) else {
            model.error = "Bytes are pairs of hexadecimal digits, such as A9 01."
            return
        }
        pokeBytes = ""
        model.page = UInt8(address >> 8)
        let page = model.page
        model.apply { emulator in
            _ = await emulator.poke(bytes, at: address)
            return await emulator.view(page: page)
        }
    }

    private func go() {
        if let address = model.resolve(goText) {
            goText = ""
            show(page: UInt8(address >> 8))
        }
    }
}

/// Disassembly with breakpoints, and the cycle trace.
private struct DebugPane: View {
    @Bindable var model: Model
    @State private var breakText = ""
    @State private var showText = ""
    @State private var watchText = ""
    @State private var watchKind = WatchKind.write
    @State private var selection: UInt16?
    @State private var traceSelection = Set<UInt64>()

    private var snapshot: Snapshot { model.snapshot }

    var body: some View {
        VSplitView {
            VStack(alignment: .leading) {
                viewing
                disassembly
                breakpoints
                watchpoints
            }
            .padding(6)
            .frame(minHeight: 320)
            GroupBox("Cycle trace (last \(Machine.traceLimit), newest first)") { trace }
                .padding(6)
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
            TableColumn("Label") { line in
                Text(line.label ?? "")
                    .foregroundStyle(.tint)
            }
            .width(min: 60, ideal: 100)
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
            if let address = addresses.first {
                Button("Run to Here") { model.run(to: address) }
                    .disabled(snapshot.isRunning)
            }
        } primaryAction: { addresses in
            addresses.forEach(toggle)
        }
    }

    private var viewing: some View {
        HStack {
            TextField("Show at label or $", text: $showText)
                .frame(width: 160)
                .onSubmit(showCode)
            Button("Show", action: showCode)
            Button("Follow PC", systemImage: "scope") {
                model.apply { await $0.followProgramCounter() }
            }
            .disabled(snapshot.isFollowing)
            .help("List code from the current instruction again")
        }
    }

    private var breakpoints: some View {
        HStack {
            TextField("Break at label or $", text: $breakText)
                .frame(width: 160)
                .onSubmit(add)
            Button("Add", action: add)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(snapshot.breakpoints.sorted(), id: \.self) { address in
                        Button(snapshot.name(of: address), systemImage: "xmark.circle") {
                            toggle(address)
                        }
                        .labelStyle(.titleAndIcon)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var watchpoints: some View {
        HStack {
            TextField("Watch label or $", text: $watchText)
                .frame(width: 160)
                .onSubmit(addWatch)
            Picker("Stop on", selection: $watchKind) {
                ForEach(WatchKind.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .help("What stops a run: the program's reads of the address, its writes, or either")
            Button("Add", action: addWatch)
                .help("Stop a run after the instruction that reads or writes the address")
            ScrollView(.horizontal) {
                HStack {
                    ForEach(snapshot.watchpoints.keys.sorted(), id: \.self) { address in
                        let kind = snapshot.watchpoints[address]
                        Menu("\(kind?.letters ?? "") \(snapshot.name(of: address))") {
                            ForEach(WatchKind.allCases) { option in
                                Button(option.rawValue, systemImage: option == kind ? "checkmark" : "") {
                                    model.apply { await $0.watch(address, option) }
                                }
                            }
                            Divider()
                            Button("Remove", systemImage: "xmark.circle") {
                                model.apply { await $0.watch(address, nil) }
                            }
                        }
                        .menuStyle(.button)
                        .fixedSize()
                        .controlSize(.small)
                        .help("Change what this watch stops on, or remove it")
                    }
                }
            }
        }
    }

    private var trace: some View {
        // Newest first, so the latest cycle stays in view.
        Table(Array(snapshot.trace.reversed()), selection: $traceSelection) {
            Group {
                TableColumn("Cycle") { (entry: TraceEntry) in
                    Text(String(entry.cycle))
                }
                .width(min: 44, ideal: 62)
                TableColumn("Bus") { (entry: TraceEntry) in
                    Text(
                        String(
                            format: "%@ $%04X $%02X", entry.bus.isWrite ? "W" : "R",
                            entry.bus.address, entry.bus.data))
                }
                .width(min: 80, ideal: 84)
                TableColumn("Access") { (entry: TraceEntry) in
                    Text(entry.bus.isHeld ? "\(entry.access), held" : entry.access)
                }
                .width(min: 48, ideal: 54)
                TableColumn("Instruction") { (entry: TraceEntry) in
                    Text(entry.instruction ?? (entry.access == "JAM" ? "jammed" : "reset or interrupt"))
                        .foregroundStyle(entry.bus.isOpcodeFetch ? .primary : .secondary)
                }
                .width(min: 90, ideal: 130)
                TableColumn("PC") { (entry: TraceEntry) in
                    Text(String(format: "%04X", entry.registers.pc))
                }
                .width(32)
            }
            Group {
                TableColumn("A") { (entry: TraceEntry) in
                    Text(String(format: "%02X", entry.registers.a))
                }
                .width(18)
                TableColumn("X") { (entry: TraceEntry) in
                    Text(String(format: "%02X", entry.registers.x))
                }
                .width(18)
                TableColumn("Y") { (entry: TraceEntry) in
                    Text(String(format: "%02X", entry.registers.y))
                }
                .width(18)
                TableColumn("SP") { (entry: TraceEntry) in
                    Text(String(format: "%02X", entry.registers.sp))
                }
                .width(18)
                TableColumn("P") { (entry: TraceEntry) in
                    Text(String(format: "%02X", entry.registers.p))
                }
                .width(18)
                TableColumn("Op") { (entry: TraceEntry) in
                    Text(String(format: "%02X", entry.opcode))
                }
                .width(18)
                TableColumn("Step") { (entry: TraceEntry) in
                    Text(String(entry.step))
                }
                .width(32)
            }
        }
        .font(.caption.monospaced())
        // ⌘A and ⌘C copy the selected cycles, oldest first, in the core's own format.
        .copyable(snapshot.trace.filter { traceSelection.contains($0.id) }.map(\.text))
        .overlay {
            if snapshot.isRunning {
                Text("Pause to see the trace").foregroundStyle(.secondary)
            }
        }
    }

    private func toggle(_ address: UInt16) {
        model.apply { await $0.toggleBreakpoint(address) }
    }

    private func add() {
        guard let address = model.resolve(breakText) else {
            return
        }
        breakText = ""
        if !snapshot.breakpoints.contains(address) {
            toggle(address)
        }
    }

    private func addWatch() {
        guard let address = model.resolve(watchText) else {
            return
        }
        watchText = ""
        let kind = watchKind
        model.apply { await $0.watch(address, kind) }
    }

    private func showCode() {
        if let address = model.resolve(showText) {
            showText = ""
            model.apply { await $0.showCode(at: address) }
        }
    }
}

/// A hexadecimal number edited in place. Return takes it, and leaving the field drops a change that
/// was not taken.
private struct HexField: View {
    let value: UInt16
    let digits: Int
    let isEditable: Bool
    var prefix = "$"
    var characterWidth: CGFloat = 11
    let commit: (UInt16) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var formatted: String { String(format: "%0\(digits)X", value) }

    var body: some View {
        if isEditable {
            HStack(spacing: 0) {
                Text(prefix)
                TextField("", text: $text)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .frame(width: CGFloat(digits) * characterWidth)
                    .onSubmit {
                        let typed = text.hasPrefix("$") ? String(text.dropFirst()) : text
                        // An invalid entry goes back to the value it replaces.
                        if let number = UInt16(typed, radix: 16), Int(number) < 1 << (4 * digits) {
                            commit(number)
                        }
                        text = formatted
                    }
                    .onChange(of: isFocused) { text = formatted }
            }
            .onChange(of: value, initial: true) { text = formatted }
        } else {
            Text(prefix + formatted)
        }
    }
}
