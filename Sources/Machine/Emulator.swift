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
    /// The watched access that ended the last run.
    public var stoppedByWatch: WatchHit?
    public var watchpoints: [UInt16: WatchKind] = [:]
    public var trace: [TraceEntry] = []
    public var lines = Lines()
    public var message: String?
    /// False while the listing shows code somewhere other than at the program counter.
    public var isFollowing = true
    /// Registers can be set between instructions, and not while a run is going.
    public var canEditRegisters = false

    public init() {}

    /// The label of an address, or the address in hexadecimal.
    public func name(of address: UInt16) -> String {
        symbols.first { $0.address == address }?.name ?? String(format: "$%04X", address)
    }

    /// Where an address typed as a label or in hexadecimal goes. A label wins, so "$add" is how to
    /// mean the address when both fit.
    public func address(for text: String) -> UInt16? {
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
    private var stoppedByWatch: WatchHit?
    /// Where the listing starts when it is not following the program counter.
    private var listingStart: UInt16?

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
        s.listing = machine.disassembly(from: listingStart ?? s.instructionAddress, count: 16)
        s.isFollowing = listingStart == nil
        s.breakpoints = machine.breakpoints
        s.symbols = machine.symbols
        s.stoppedAt = stoppedAt
        s.stoppedByWatch = stoppedByWatch
        s.watchpoints = machine.watchpoints
        // Left out of a run: a table replacing 200 rows at screen rate stalls the UI.
        s.trace = isRunning ? [] : machine.trace
        s.lines = machine.lines
        s.canEditRegisters = !isRunning && machine.canEditRegisters
        return s
    }

    private func perform(_ action: (Machine) throws -> Void) -> Snapshot {
        do {
            message = nil
            stoppedAt = nil
            stoppedByWatch = nil
            listingStart = nil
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

    public func setRegisters(_ registers: Registers) -> Snapshot {
        perform { try $0.set(registers) }
    }

    /// Writes into RAM without moving the machine, so the listing and breakpoint stop stay.
    public func poke(_ bytes: [UInt8], at address: UInt16) -> Snapshot {
        do {
            message = nil
            try machine.poke(bytes, at: address)
        } catch {
            message = "\(error)"
        }
        return snapshot()
    }

    public func type(_ bytes: [UInt8]) -> Snapshot {
        machine.type(bytes)
        return snapshot()
    }

    /// Lists code from `address` until the machine next moves.
    public func showCode(at address: UInt16) -> Snapshot {
        listingStart = address
        return snapshot()
    }

    public func followProgramCounter() -> Snapshot {
        listingStart = nil
        return snapshot()
    }

    /// What a step over runs to, or nil if the next instruction is not a subroutine call.
    public func stepOverTarget() -> RunTarget? { machine.stepOverTarget }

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

    /// Watches an address for reads, writes or both; a nil kind stops watching it.
    public func watch(_ address: UInt16, _ kind: WatchKind?) -> Snapshot {
        machine.watchpoints[address] = kind
        return snapshot()
    }

    public func view(page: UInt8) -> Snapshot {
        viewedPage = page
        return snapshot()
    }

    /// Runs until the calling task is cancelled, a breakpoint, `target` or a failure, reporting
    /// after each batch and once more when it stops.
    public func run(until target: RunTarget? = nil, update: @Sendable (Snapshot) async -> Void) async {
        isRunning = true
        message = nil
        stoppedAt = nil
        stoppedByWatch = nil
        listingStart = nil
        while isRunning && !Task.isCancelled {
            await update(runBatch(until: target))
            // Cancellation ends the sleep early, and then the loop.
            try? await Task.sleep(for: .milliseconds(16))
        }
        isRunning = false
        await update(snapshot())
    }

    private func runBatch(until target: RunTarget?) -> Snapshot {
        var stop: Stop?
        let result = perform { stop = try $0.run(cycles: Self.batch, until: target) }
        switch stop {
        case let .address(address): stoppedAt = address
        case let .watch(hit): stoppedByWatch = hit
        case nil: return result
        }
        isRunning = false
        return snapshot()
    }
}
