/// Everything the UI shows, copied out of the machine.
public struct Snapshot: Sendable, Equatable {
    public var registers = Registers()
    public var cycles: UInt64 = 0
    public var lastCycle: BusCycle?
    public var page: UInt8 = 0
    public var memory = [UInt8](repeating: 0, count: 256)
    public var output: [UInt8] = []
    public var isRunning = false
    public var listing: [Instruction] = []
    public var instructionAddress: UInt16 = 0
    public var breakpoints: Set<UInt16> = []
    public var symbols: [Symbol] = []
    /// The breakpoint that ended the last run.
    public var stoppedAt: UInt16?
    public var trace: [TraceEntry] = []
    public var lines = Lines()
    public var message: String?

    public init() {}

    /// The label of an address, or the address in hexadecimal.
    public func name(of address: UInt16) -> String {
        symbols.first { $0.address == address }?.name ?? String(format: "$%04X", address)
    }

    /// Where a breakpoint typed as a label or a hexadecimal address goes. A label wins, so
    /// "$add" is how to mean the address when both fit.
    public func breakpointAddress(for text: String) -> UInt16? {
        let hex = text.hasPrefix("$") ? String(text.dropFirst()) : text
        return symbols.first { $0.name == text }?.address ?? UInt16(hex, radix: 16)
    }
}

/// The one owner of the machine. Being an actor keeps emulation off the main thread.
public actor Emulator {
    /// Cycles between screen updates; with the pause below, a few million cycles a second.
    private static let batch = 100_000

    private let machine = Machine()
    private var viewedPage: UInt8 = 0
    private var message: String?
    private var isRunning = false
    private var stoppedAt: UInt16?

    public init() {}

    public func snapshot() -> Snapshot {
        var s = Snapshot()
        s.registers = machine.registers
        s.cycles = machine.cycles
        s.lastCycle = machine.lastCycle
        s.page = viewedPage
        s.memory = machine.page(viewedPage)
        s.output = machine.output
        s.isRunning = isRunning
        s.message = message
        s.instructionAddress = machine.instructionAddress
        s.listing = machine.disassembly(from: s.instructionAddress, count: 16)
        s.breakpoints = machine.breakpoints
        s.symbols = machine.symbols
        s.stoppedAt = stoppedAt
        // Left out of a run: a table replacing 200 rows at screen rate stalls the UI.
        s.trace = isRunning ? [] : machine.trace
        s.lines = machine.lines
        return s
    }

    private func perform(_ action: (Machine) throws -> Void) -> Snapshot {
        do {
            message = nil
            stoppedAt = nil
            try action(machine)
        } catch {
            message = "\(error)"
            isRunning = false
        }
        return snapshot()
    }

    public func load(_ bytes: [UInt8], at address: UInt16, symbols: [Symbol] = []) -> Snapshot {
        viewedPage = UInt8(address >> 8)
        return perform { try $0.load(bytes, at: address, symbols: symbols) }
    }

    public func reset() -> Snapshot { perform { try $0.reset() } }
    public func stepCycle() -> Snapshot { perform { try $0.tick() } }
    public func stepInstruction() -> Snapshot { perform { try $0.stepInstruction() } }
    public func type(_ bytes: [UInt8]) -> Snapshot { perform { $0.type(bytes) } }

    public func set(_ lines: Lines) -> Snapshot {
        machine.set(lines)
        return snapshot()
    }

    public func toggleBreakpoint(_ address: UInt16) -> Snapshot {
        if machine.breakpoints.remove(address) == nil {
            machine.breakpoints.insert(address)
        }
        return snapshot()
    }

    public func view(page: UInt8) -> Snapshot {
        viewedPage = page
        return snapshot()
    }

    /// Runs until the calling task is cancelled, a breakpoint or a failure, reporting after each
    /// batch and once more when it stops.
    public func run(update: @Sendable (Snapshot) async -> Void) async {
        isRunning = true
        message = nil
        stoppedAt = nil
        while isRunning && !Task.isCancelled {
            await update(runBatch())
            // Cancellation ends the sleep early, and then the loop.
            try? await Task.sleep(for: .milliseconds(16))
        }
        isRunning = false
        await update(snapshot())
    }

    private func runBatch() -> Snapshot {
        var hit: UInt16?
        let result = perform { hit = try $0.run(cycles: Self.batch) }
        guard let hit else {
            return result
        }
        stoppedAt = hit
        isRunning = false
        return snapshot()
    }
}
