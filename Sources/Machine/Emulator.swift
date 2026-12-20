/// Everything the UI shows, copied out of the machine.
public struct Snapshot: Sendable, Equatable {
    public var registers = Registers()
    public var cycles: UInt64 = 0
    public var lastCycle: BusCycle?
    public var page: UInt8 = 0
    public var memory = [UInt8](repeating: 0, count: 256)
    public var output: [UInt8] = []
    public var isRunning = false
    public var message: String?

    public init() {}
}

/// The one owner of the machine. Being an actor keeps emulation off the main thread.
public actor Emulator {
    /// Cycles between screen updates; with the pause below, a few million cycles a second.
    private static let batch = 100_000

    private let machine = Machine()
    private var viewedPage: UInt8 = 0
    private var message: String?
    /// Counts run and pause requests, so that a superseded run loop ends.
    private var generation = 0
    private var isRunning = false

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
        return s
    }

    private func perform(_ action: (Machine) throws -> Void) -> Snapshot {
        do {
            message = nil
            try action(machine)
        } catch {
            message = "\(error)"
            isRunning = false
            generation += 1
        }
        return snapshot()
    }

    public func load(_ bytes: [UInt8], at address: UInt16) -> Snapshot {
        _ = pause()
        viewedPage = UInt8(address >> 8)
        return perform { try $0.load(bytes, at: address) }
    }

    public func reset() -> Snapshot { perform { try $0.reset() } }
    public func stepCycle() -> Snapshot { perform { try $0.tick() } }
    public func stepInstruction() -> Snapshot { perform { try $0.stepInstruction() } }
    public func type(_ bytes: [UInt8]) -> Snapshot { perform { $0.type(bytes) } }

    public func view(page: UInt8) -> Snapshot {
        viewedPage = page
        return snapshot()
    }

    public func pause() -> Snapshot {
        generation += 1
        isRunning = false
        return snapshot()
    }

    /// Runs until paused or until the machine fails, reporting after each batch.
    public func run(update: @Sendable (Snapshot) async -> Void) async {
        generation += 1
        let mine = generation
        isRunning = true
        message = nil
        while mine == generation {
            await update(perform { try $0.run(cycles: Self.batch) })
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}
