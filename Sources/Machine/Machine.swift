import CM6502

/// One bus access, as the core reports it.
public struct BusCycle: Sendable, Equatable {
    public let address: UInt16
    public let data: UInt8
    public let isWrite: Bool
    public let isOpcodeFetch: Bool
}

public struct Registers: Sendable, Equatable {
    public var a: UInt8 = 0, x: UInt8 = 0, y: UInt8 = 0, sp: UInt8 = 0, p: UInt8 = 0
    public var pc: UInt16 = 0
}

public enum MachineError: Error, Equatable, CustomStringConvertible {
    case doesNotFit(size: Int, address: UInt16)
    case unimplemented(opcode: UInt8)

    public var description: String {
        switch self {
        case let .doesNotFit(size, address):
            "\(size) bytes do not fit between $\(hex(address)) and $FFFF"
        case let .unimplemented(opcode):
            "Opcode $\(hex(opcode)) is undocumented and not implemented yet. Reset to continue."
        }
    }
}

public func hex<T: FixedWidthInteger>(_ value: T) -> String {
    let digits = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, T.bitWidth / 4 - digits.count)) + digits
}

/// A 6502 with 64 KB of RAM, a text output address and a key input address.
public final class Machine {
    /// A write here appends a byte to `output`.
    public static let outputAddress: UInt16 = 0xF001
    /// A read here takes the next typed byte, or 0 if there is none. Any bus read takes it, dummy
    /// reads included, as on real hardware.
    public static let inputAddress: UInt16 = 0xF004
    private static let outputLimit = 16 * 1024

    public private(set) var output: [UInt8] = []
    public private(set) var lastCycle: BusCycle?
    public private(set) var cycles: UInt64 = 0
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
    public func load(_ bytes: [UInt8], at address: UInt16) throws {
        let start = Int(address)
        guard start + bytes.count <= memory.count else {
            throw MachineError.doesNotFit(size: bytes.count, address: address)
        }
        memory = [UInt8](repeating: 0, count: 0x10000)
        memory.replaceSubrange(start..<start + bytes.count, with: bytes)
        memory[0xFFFC] = UInt8(truncatingIfNeeded: address)
        memory[0xFFFD] = UInt8(truncatingIfNeeded: address >> 8)
        initializeCPU()
        try reset()
    }

    /// Runs the whole reset sequence, so that the next cycle is the first opcode fetch.
    public func reset() throws {
        output = []
        input = []
        let error = m6502_reset(cpu)
        precondition(error == M6502_OK)
        try stepInstruction()
    }

    /// One clock cycle.
    @discardableResult
    public func tick() throws -> m6502_tick_result_t {
        var info = m6502_cycle_info_t()
        var result = M6502_TICK_PROGRESS
        guard m6502_tick(cpu, &info, &result) == M6502_OK else {
            // The only tick that can fail here is the one after fetching an undocumented opcode.
            throw MachineError.unimplemented(opcode: lastCycle?.data ?? 0)
        }
        cycles = info.cycle
        lastCycle = BusCycle(address: info.addr, data: info.data, isWrite: info.rw == M6502_BUS_WRITE,
                             isOpcodeFetch: info.sync)
        return result
    }

    /// Up to the end of the instruction, reset or interrupt entry in progress.
    public func stepInstruction() throws {
        while try tick() == M6502_TICK_PROGRESS {}
    }

    public func run(cycles count: Int) throws {
        for _ in 0..<count {
            try tick()
        }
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
