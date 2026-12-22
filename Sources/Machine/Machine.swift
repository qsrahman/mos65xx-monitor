import CM6502

/// One bus access, as the core reports it.
public struct BusCycle: Sendable, Equatable {
    public let address: UInt16
    public let data: UInt8
    public let isWrite: Bool
    public let isOpcodeFetch: Bool
    /// RDY held this read, so the next cycle repeats it.
    public var isHeld = false
}

/// One line of the disassembly.
public struct Instruction: Sendable, Equatable, Identifiable {
    public var id: UInt16 { address }
    public let address: UInt16
    public let bytes: [UInt8]
    public let text: String
    /// The name of this address, if the source gave it one.
    public let label: String?
}

/// One traced cycle: the bus access and the CPU after it.
public struct TraceEntry: Sendable, Equatable, Identifiable {
    public var id: UInt64 { cycle }
    public let cycle: UInt64
    public let bus: BusCycle
    public let access: String
    public let registers: Registers
    public let opcode: UInt8
    public let step: UInt8
    /// The core's own one-line format for this cycle, for copying.
    public let text: String
    /// The instruction this cycle belongs to, as it reads in memory now. Nil for the cycles of a
    /// reset or an interrupt entry, which belong to no instruction.
    public let instruction: String?
}

/// What a watchpoint reacts to.
public enum WatchKind: String, Sendable, CaseIterable, Identifiable {
    case read = "Read"
    case write = "Write"
    case access = "Read or write"

    public var id: String { rawValue }

    /// A short form for lists.
    public var letters: String {
        switch self {
        case .read: "R"
        case .write: "W"
        case .access: "RW"
        }
    }

    /// Whether an access is one this kind reacts to. Reads of the program's own bytes (opcode and
    /// operand fetches) and dummy reads are not the program reading data, so they do not count; a
    /// breakpoint is how to stop at code.
    func matches(isWrite: Bool, access: m6502_access_kind_t) -> Bool {
        if isWrite {
            return self != .read
        }
        return self != .write
            && (access == M6502_ACCESS_DATA || access == M6502_ACCESS_STACK
                || access == M6502_ACCESS_VECTOR)
    }
}

/// The access that stopped a run at a watchpoint.
public struct WatchHit: Sendable, Equatable {
    public let address: UInt16
    public let isWrite: Bool
    public let value: UInt8
    /// The instruction that made the access; nil for a reset or an interrupt entry.
    public let instruction: UInt16?
}

/// Why `run` stopped.
public enum Stop: Sendable, Equatable {
    /// After the opcode fetch at a breakpoint or a run target.
    case address(UInt16)
    /// At the end of an instruction that touched a watched address.
    case watch(WatchHit)
}

/// Where a run stops besides at breakpoints: after the opcode fetch at `address`.
public struct RunTarget: Sendable, Equatable {
    public var address: UInt16
    /// The stack pointer must be at least this. A step over sets it to the value before the call,
    /// so that a recursive call reaching `address` deeper in the stack does not stop it early.
    public var minimumSP: UInt8

    public init(address: UInt16, minimumSP: UInt8 = 0) {
        self.address = address
        self.minimumSP = minimumSP
    }
}

/// The input lines, as the host drives them. IRQ and NMI are asserted when true.
public struct Lines: Sendable, Equatable {
    public var irq = false
    public var nmi = false
    public var ready = true

    public init(irq: Bool = false, nmi: Bool = false, ready: Bool = true) {
        self.irq = irq
        self.nmi = nmi
        self.ready = ready
    }
}

public struct Registers: Sendable, Equatable {
    public var a: UInt8 = 0, x: UInt8 = 0, y: UInt8 = 0, sp: UInt8 = 0, p: UInt8 = 0
    public var pc: UInt16 = 0
}

public enum MachineError: Error, Equatable, CustomStringConvertible {
    case doesNotFit(size: Int, address: UInt16)
    case jammed
    case midInstruction

    public var description: String {
        switch self {
        case let .doesNotFit(size, address):
            String(format: "%d bytes do not fit between $%04X and $FFFF", size, address)
        case .jammed:
            "The CPU is jammed by a JAM opcode. Reset to continue."
        case .midInstruction:
            "Registers can be edited between instructions. Finish this instruction first."
        }
    }
}

/// A 6502 with 64 KB of RAM, a text output address and a key input address.
public final class Machine {
    /// A write here appends a byte to `output`.
    public static let outputAddress: UInt16 = 0xF001
    /// A read here takes the next typed byte, or 0 if there is none. Any bus read takes it, dummy
    /// reads included, as on real hardware.
    public static let inputAddress: UInt16 = 0xF004
    private static let outputLimit = 16 * 1024
    /// How many of the latest cycles the trace keeps.
    public static let traceLimit = 200

    public private(set) var output: [UInt8] = []
    public private(set) var lastCycle: BusCycle?
    public private(set) var cycles: UInt64 = 0
    public private(set) var lines = Lines()
    /// Kept across loads and resets.
    public var breakpoints: Set<UInt16> = []
    /// Addresses whose reads or writes stop a run, kept like the breakpoints.
    public var watchpoints: [UInt16: WatchKind] = [:]
    /// The first watched access of the instruction in progress, until a run reports it.
    private var pendingWatch: WatchHit?
    /// The names for the loaded program's addresses; empty for a raw binary.
    public private(set) var symbols: [Symbol] = []
    /// A ring of the latest cycles; `traceNext` is the oldest once it is full.
    private var records: [m6502_trace_t] = []
    /// The instruction address of each record, in step with `records`.
    private var owners: [UInt16?] = []
    /// The instruction the latest cycle belongs to; nil outside one.
    private var owner: UInt16?
    private var traceNext = 0
    /// The opcode address of the instruction in progress, or nil between instructions.
    private var fetched: UInt16?
    private var input: [UInt8] = []
    private var memory = [UInt8](repeating: 0, count: 0x10000)
    private let cpu = UnsafeMutablePointer<m6502_t>.allocate(capacity: 1)

    public init() {
        initializeCPU()
    }

    deinit {
        cpu.deallocate()
    }

    private func initializeCPU() {
        // The CPU is owned by this object and never outlives it, so the context is unretained.
        var bus = m6502_bus_t()
        bus.context = Unmanaged.passUnretained(self).toOpaque()
        bus.read = { context, address, _ in
            Unmanaged<Machine>.fromOpaque(context!).takeUnretainedValue().read(address)
        }
        bus.write = { context, address, value, _ in
            Unmanaged<Machine>.fromOpaque(context!).takeUnretainedValue().write(address, value)
        }
        // For the disassembler: RAM only, so that looking never takes a key.
        bus.peek = { context, address in
            Unmanaged<Machine>.fromOpaque(context!).takeUnretainedValue().memory[Int(address)]
        }
        let error = m6502_init(cpu, &bus, nil)
        precondition(error == M6502_OK)
    }

    private func read(_ address: UInt16) -> UInt8 {
        if address == Self.inputAddress {
            return input.isEmpty ? 0 : input.removeFirst()
        }
        return memory[Int(address)]
    }

    private func write(_ address: UInt16, _ value: UInt8) {
        if address == Self.outputAddress {
            output.append(value)
            if output.count > Self.outputLimit {
                output.removeFirst(output.count - Self.outputLimit)
            }
        }
        memory[Int(address)] = value
    }

    /// Clears the machine, loads `bytes` at `address`, points the reset vector there and resets.
    public func load(_ bytes: [UInt8], at address: UInt16, symbols: [Symbol] = []) throws {
        let start = Int(address)
        guard start + bytes.count <= memory.count else {
            throw MachineError.doesNotFit(size: bytes.count, address: address)
        }
        memory = [UInt8](repeating: 0, count: 0x10000)
        memory.replaceSubrange(start..<start + bytes.count, with: bytes)
        memory[0xFFFC] = UInt8(truncatingIfNeeded: address)
        memory[0xFFFD] = UInt8(truncatingIfNeeded: address >> 8)
        initializeCPU()
        // A freshly initialized CPU has its lines released and RDY high.
        lines = Lines()
        // A raw binary has no names to follow, so its breakpoints stay where they are.
        if !symbols.isEmpty {
            breakpoints = Set(breakpoints.compactMap { moved($0, to: symbols) })
            watchpoints = Dictionary(
                watchpoints.compactMap { address, kind in moved(address, to: symbols).map { ($0, kind) } },
                uniquingKeysWith: { first, _ in first })
        }
        pendingWatch = nil
        self.symbols = symbols
        records = []
        owners = []
        owner = nil
        traceNext = 0
        lastCycle = nil
        try reset()
    }

    /// Where a breakpoint belongs once `new` replaces the symbols: with its label if it had one,
    /// nowhere if that label is gone, and otherwise where it was.
    private func moved(_ address: UInt16, to new: [Symbol]) -> UInt16? {
        let names = symbols.filter { $0.address == address }.map(\.name)
        for name in names {
            // Local labels can repeat, so take the one nearest the old place.
            let places = new.filter { $0.name == name }.map(\.address)
            if let place = places.min(by: { abs(Int($0) - Int(address)) < abs(Int($1) - Int(address)) }) {
                return place
            }
        }
        return names.isEmpty ? address : nil
    }

    /// Runs the whole reset sequence, so that the next cycle is the first opcode fetch.
    public func reset() throws {
        output = []
        input = []
        let error = m6502_reset(cpu)
        precondition(error == M6502_OK)
        fetched = nil
        owner = nil
        try stepInstruction()
    }

    /// Whether the CPU is between instructions, where its registers can be set. Setting the
    /// registers it has already is how to ask the core.
    public var canEditRegisters: Bool {
        var current = m6502_registers_t()
        precondition(m6502_get_registers(cpu, &current) == M6502_OK)
        return m6502_set_registers(cpu, &current) == M6502_OK
    }

    /// Sets the registers between instructions. The core leaves out the bits of P that are no
    /// register bits, U and B.
    public func set(_ new: Registers) throws {
        var registers = m6502_registers_t(a: new.a, x: new.x, y: new.y, sp: new.sp, pc: new.pc, p: new.p)
        let error = m6502_set_registers(cpu, &registers)
        guard error != M6502_ERROR_NOT_BETWEEN_INSTRUCTIONS else {
            throw MachineError.midInstruction
        }
        precondition(error == M6502_OK)
    }

    /// Writes bytes into RAM from `address`. A write to the output address is not output, and an
    /// input address is not read: this is the host changing memory, not the CPU.
    public func poke(_ bytes: [UInt8], at address: UInt16) throws {
        let start = Int(address)
        guard start + bytes.count <= memory.count else {
            throw MachineError.doesNotFit(size: bytes.count, address: address)
        }
        memory.replaceSubrange(start..<start + bytes.count, with: bytes)
    }

    /// One clock cycle.
    @discardableResult
    public func tick() throws -> m6502_tick_result_t {
        var info = m6502_cycle_info_t()
        var result = M6502_TICK_PROGRESS
        let error = m6502_tick(cpu, &info, &result)
        precondition(error == M6502_OK)
        cycles = info.cycle
        lastCycle = BusCycle(address: info.addr, data: info.data, isWrite: info.rw == M6502_BUS_WRITE,
                             isOpcodeFetch: info.sync, isHeld: info.held)
        if result != M6502_TICK_PROGRESS {
            fetched = nil
        } else if info.sync {
            fetched = info.addr
        }
        record(&info)
        // A held read repeats on the bus, but it is one access of the program.
        if pendingWatch == nil, !info.held, let kind = watchpoints[info.addr],
            kind.matches(isWrite: info.rw == M6502_BUS_WRITE, access: info.access)
        {
            pendingWatch = WatchHit(
                address: info.addr, isWrite: info.rw == M6502_BUS_WRITE, value: info.data,
                instruction: owner)
        }
        if result != M6502_TICK_PROGRESS {
            owner = nil
        }
        if result == M6502_TICK_JAMMED {
            throw MachineError.jammed
        }
        return result
    }

    /// Up to the end of the instruction, reset or interrupt entry in progress. A cycle that RDY
    /// holds also ends the step, since no number of them would finish it.
    public func stepInstruction() throws {
        while try tick() == M6502_TICK_PROGRESS, lastCycle?.isHeld == false {}
    }

    /// Runs the given cycles. It stops after the opcode fetch at a breakpoint or at `target`, or
    /// at the end of the first instruction that touches a watched address, so that the machine is
    /// left between instructions.
    @discardableResult
    public func run(cycles count: Int, until target: RunTarget? = nil) throws -> Stop? {
        pendingWatch = nil
        for _ in 0..<count {
            let result = try tick()
            if let hit = pendingWatch, result != M6502_TICK_PROGRESS {
                pendingWatch = nil
                return .watch(hit)
            }
            if let cycle = lastCycle, cycle.isOpcodeFetch, !cycle.isHeld,
                breakpoints.contains(cycle.address)
                    || (cycle.address == target?.address && registers.sp >= target?.minimumSP ?? 0)
            {
                return .address(cycle.address)
            }
        }
        return nil
    }

    /// What a step over runs to: the instruction after a `JSR`, once the subroutine has returned.
    /// Nil for any other instruction, which a step over executes as an ordinary step.
    public var stepOverTarget: RunTarget? {
        let address = instructionAddress
        let jsr: UInt8 = 0x20
        guard memory[Int(address)] == jsr else {
            return nil
        }
        return RunTarget(address: address &+ 3, minimumSP: registers.sp)
    }

    public func set(_ new: Lines) {
        var errors = [m6502_set_irq_line(cpu, new.irq), m6502_set_nmi_line(cpu, new.nmi)]
        errors.append(m6502_set_rdy_line(cpu, new.ready))
        precondition(errors.allSatisfy { $0 == M6502_OK })
        lines = new
    }

    private func record(_ info: inout m6502_cycle_info_t) {
        var entry = m6502_trace_t()
        let error = m6502_get_trace(cpu, &info, &entry)
        precondition(error == M6502_OK)
        if info.sync {
            // An interrupt leaves PC on the opcode it discarded; a fetch moves past it.
            owner = entry.regs.pc == info.addr ? nil : info.addr
        }
        if records.count < Self.traceLimit {
            records.append(entry)
            owners.append(owner)
        } else {
            records[traceNext] = entry
            owners[traceNext] = owner
            traceNext = (traceNext + 1) % Self.traceLimit
        }
    }

    /// The latest cycles, oldest first.
    public var trace: [TraceEntry] {
        // In the order of m6502_access_kind_t.
        let access = ["Opcode", "Operand", "Data", "Dummy", "Stack", "Vector", "JAM"]
        var text: [UInt16: String] = [:]
        let ordered = Array(zip(records, owners))
        return (ordered[traceNext...] + ordered[..<traceNext]).map { entry, owner in
            let instruction = owner.map { address in
                if let known = text[address] {
                    return known
                }
                let line = disassembly(from: address, count: 1)[0].text
                text[address] = line
                return line
            }
            let cycle = entry.cycle
            let r = entry.regs
            var line = [CChar](repeating: 0, count: Int(M6502_TRACE_SIZE))
            let error = withUnsafePointer(to: entry) { m6502_format_trace($0, &line, line.count) }
            precondition(error == M6502_OK)
            return TraceEntry(
                cycle: cycle.cycle,
                bus: BusCycle(
                    address: cycle.addr, data: cycle.data, isWrite: cycle.rw == M6502_BUS_WRITE,
                    isOpcodeFetch: cycle.sync, isHeld: cycle.held),
                access: access[Int(cycle.access.rawValue)],
                registers: Registers(a: r.a, x: r.x, y: r.y, sp: r.sp, p: r.p, pc: r.pc),
                opcode: entry.opcode, step: entry.step,
                text: line.withUnsafeBufferPointer { String(cString: $0.baseAddress!) },
                instruction: instruction)
        }
    }

    /// Where the instruction in progress starts, or the next one does.
    public var instructionAddress: UInt16 {
        fetched ?? registers.pc
    }

    /// `count` instructions in address order from `start`.
    public func disassembly(from start: UInt16, count: Int) -> [Instruction] {
        var address = start
        let names = Dictionary(symbols.map { ($0.address, $0.name) }, uniquingKeysWith: { first, _ in first })
        return (0..<count).map { _ in
            var text = [CChar](repeating: 0, count: Int(M6502_DISASSEMBLY_SIZE))
            var length: UInt8 = 0
            let error = m6502_disassemble(cpu, address, &text, text.count, &length)
            precondition(error == M6502_OK)
            let bytes = (0..<UInt16(length)).map { memory[Int(address &+ $0)] }
            defer { address &+= UInt16(length) }
            let line = text.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            // Operands take their names; an immediate value is a number, not an address.
            let named = line.replacing(/(#?)\$([0-9A-F]{4}|[0-9A-F]{2})/) { match in
                if match.1.isEmpty, let name = UInt16(match.2, radix: 16).flatMap({ names[$0] }) {
                    name
                } else {
                    String(match.0)
                }
            }
            return Instruction(address: address, bytes: bytes, text: named, label: names[address])
        }
    }

    /// Bytes written as hexadecimal pairs, with or without spaces, commas and `$`: "A9 01", "$A9,$01"
    /// or "A901". Nil if any other character is there, or a number has an odd digit count.
    public static func bytes(fromHex text: String) -> [UInt8]? {
        let digits = text.filter { !$0.isWhitespace && $0 != "," && $0 != "$" }
        guard !digits.isEmpty, digits.count.isMultiple(of: 2), digits.allSatisfy(\.isHexDigit) else {
            return nil
        }
        var bytes: [UInt8] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            bytes.append(UInt8(digits[index..<next], radix: 16)!)
            index = next
        }
        return bytes
    }

    /// Queues bytes for the program to read from `inputAddress`.
    public func type(_ bytes: [UInt8]) {
        input.append(contentsOf: bytes)
    }

    public var registers: Registers {
        var r = m6502_registers_t()
        let error = m6502_get_registers(cpu, &r)
        precondition(error == M6502_OK)
        return Registers(a: r.a, x: r.x, y: r.y, sp: r.sp, p: r.p, pc: r.pc)
    }

    /// 256 bytes of RAM, read directly so that looking has no side effects.
    public func page(_ number: UInt8) -> [UInt8] {
        let start = Int(number) << 8
        return Array(memory[start..<start + 256])
    }
}
