import Foundation
import Testing

@testable import Machine

private func sample(_ name: String = "hello") throws -> [UInt8] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    return [UInt8](try Data(contentsOf: root.appending(path: "Samples/\(name).bin")))
}

private func text(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }

@Test func loadingResetsToTheLoadAddress() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    #expect(machine.registers.pc == 0x8000)
    #expect(machine.cycles == 7)
    #expect(machine.page(0x80)[0] == 0xD8)
}

@Test func steppingGoesByCycleAndByInstruction() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    try machine.tick()
    #expect(machine.lastCycle == BusCycle(address: 0x8000, data: 0xD8, isWrite: false, isOpcodeFetch: true))
    try machine.stepInstruction()
    #expect(machine.cycles == 9 && machine.registers.pc == 0x8001)
    try machine.stepInstruction()
    #expect(machine.registers.pc == 0x8003 && machine.registers.x == 0)
}

@Test func theSamplePrintsAndEchoes() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    try machine.run(cycles: 1000)
    #expect(text(machine.output) == "Hello from the 6502\n")
    machine.type([UInt8]("ok".utf8))
    try machine.run(cycles: 100)
    #expect(text(machine.output) == "Hello from the 6502\nok")
}

@Test func aBinaryThatDoesNotFitIsRefused() {
    #expect(throws: MachineError.doesNotFit(size: 2, address: 0xFFFF)) {
        try Machine().load([0, 0], at: 0xFFFF)
    }
}

@Test func aJamIsReported() throws {
    let machine = Machine()
    try machine.load([0x02], at: 0x8000)
    #expect(throws: MachineError.jammed) { try machine.stepInstruction() }
    try machine.reset()
    #expect(machine.registers.pc == 0x8000)
}

private actor Updates {
    var last = Snapshot()
    func record(_ snapshot: Snapshot) { last = snapshot }
}

@Test(.timeLimit(.minutes(1))) func runningCanBePausedAndThenStepped() async throws {
    let emulator = Emulator()
    _ = await emulator.load(try sample(), at: 0x8000)
    let updates = Updates()
    let run = Task { await emulator.run { await updates.record($0) } }
    while await updates.last.output.isEmpty {
        try await Task.sleep(for: .milliseconds(5))
    }
    run.cancel()
    await run.value
    let paused = await emulator.snapshot()
    #expect(!paused.isRunning && text(paused.output) == "Hello from the 6502\n")
    #expect(await emulator.snapshot().cycles == paused.cycles)
    #expect(await emulator.stepCycle().cycles == paused.cycles + 1)
}

@Test func aBreakpointStopsOnItsOpcodeFetchAndRunningGoesOn() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    machine.breakpoints = [0x8008]  // STA OUT, once per character
    #expect(try machine.run(cycles: 1000) == .address(0x8008))
    #expect(machine.lastCycle == BusCycle(address: 0x8008, data: 0x8D, isWrite: false, isOpcodeFetch: true))
    #expect(machine.instructionAddress == 0x8008 && machine.output.isEmpty)
    #expect(try machine.run(cycles: 1000) == .address(0x8008))
    #expect(text(machine.output) == "H")
}

@Test func aHeldFetchDoesNotHitABreakpointAndEndsAStep() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    machine.breakpoints = [0x8000]
    machine.set(Lines(ready: false))
    #expect(try machine.run(cycles: 5) == nil)
    let cycles = machine.cycles
    try machine.stepInstruction()
    #expect(machine.cycles == cycles + 1 && machine.lastCycle?.isHeld == true)
    machine.set(Lines())
    #expect(try machine.run(cycles: 5) == .address(0x8000))
}

@Test func irqAndNmiReachTheirHandlers() throws {
    let machine = Machine()
    try machine.load(sample("interrupts"), at: 0x8000)
    try machine.run(cycles: 200)
    #expect(machine.output.isEmpty)
    machine.set(Lines(nmi: true))
    try machine.run(cycles: 200)
    #expect(text(machine.output) == "N")  // an edge, so only once
    machine.set(Lines(irq: true))
    try machine.run(cycles: 100)
    #expect(text(machine.output).hasPrefix("NII"))  // a level, so again after each RTI
}

@Test func theTraceMatchesEveryCycleTheCoreReports() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    var seen: [BusCycle] = []
    for _ in 0..<(Machine.traceLimit + 50) {
        try machine.tick()
        seen.append(try #require(machine.lastCycle))
    }
    let trace = machine.trace
    #expect(trace.map(\.bus) == Array(seen.suffix(Machine.traceLimit)))
    #expect(trace.first?.cycle == machine.cycles - UInt64(Machine.traceLimit - 1))
    #expect(trace.last?.cycle == machine.cycles && trace.last?.registers == machine.registers)
}

@Test func disassemblyListsInstructionsWithoutTakingInput() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    machine.type([0x41])
    let listing = machine.disassembly(from: 0x8000, count: 3)
    #expect(listing.map(\.text) == ["CLD", "LDX #$00", "LDA $8019,X"])
    #expect(listing[2] == Instruction(address: 0x8003, bytes: [0xBD, 0x19, 0x80], text: "LDA $8019,X", label: nil))
    _ = machine.disassembly(from: Machine.inputAddress, count: 4)
    try machine.run(cycles: 1000)
    #expect(text(machine.output).hasSuffix("A"))
}

@Test(.timeLimit(.minutes(1))) func aRunStopsAtABreakpoint() async throws {
    let emulator = Emulator()
    _ = await emulator.load(try sample(), at: 0x8000)
    _ = await emulator.toggleBreakpoint(0x800E)
    await emulator.run { _ in }
    let stopped = await emulator.snapshot()
    #expect(!stopped.isRunning && stopped.stoppedAt == 0x800E && stopped.instructionAddress == 0x800E)
    #expect(await emulator.stepInstruction().stoppedAt == nil)
}

// JSR $8008; LDA #$42; JMP *; then the subroutine: INX; INX; RTS.
private let subroutineCall: [UInt8] = [
    0x20, 0x08, 0x80, 0xA9, 0x42, 0x4C, 0x05, 0x80, 0xE8, 0xE8, 0x60,
]

@Test func aStepOverRunsASubroutineToItsReturn() throws {
    let machine = Machine()
    try machine.load(subroutineCall, at: 0x8000)
    let target = try #require(machine.stepOverTarget)
    #expect(target == RunTarget(address: 0x8003, minimumSP: 0xFD))
    #expect(try machine.run(cycles: 1000, until: target) == .address(0x8003))
    #expect(machine.registers.x == 2 && machine.registers.a == 0 && machine.registers.sp == 0xFD)
    // LDA is no call, so a step over of it is an ordinary step.
    #expect(machine.stepOverTarget == nil)
}

// JSR $8006; JMP *; then a subroutine that calls itself until X is 3, so that $800E is reached
// three times, from deeper and deeper in the stack: INX; CPX #3; BCS $800E; JSR $8006; RTS.
private let recursion: [UInt8] = [
    0x20, 0x06, 0x80, 0x4C, 0x03, 0x80, 0xE8, 0xE0, 0x03, 0xB0, 0x03, 0x20, 0x06, 0x80, 0x60,
]

@Test func aStepOverIgnoresTheSameAddressDeeperInTheStack() throws {
    /// Steps over the subroutine's own call at $800B, with or without the stack check.
    func run(unwinding: Bool) throws -> (cycles: UInt64, sp: UInt8) {
        let machine = Machine()
        try machine.load(recursion, at: 0x8000)
        machine.breakpoints = [0x800B]
        #expect(try machine.run(cycles: 1000) == .address(0x800B))
        machine.breakpoints = []
        let call = try #require(machine.stepOverTarget)
        #expect(call.address == 0x800E)
        let target = RunTarget(address: call.address, minimumSP: unwinding ? call.minimumSP : 0)
        #expect(try machine.run(cycles: 1000, until: target) == .address(0x800E))
        return (machine.cycles, machine.registers.sp)
    }
    let anywhere = try run(unwinding: false)
    let overTheCall = try run(unwinding: true)
    #expect(overTheCall.cycles > anywhere.cycles)
    #expect(overTheCall.sp > anywhere.sp)  // the stack has unwound to where the call began
}

@Test func theTraceCarriesTheCoresOwnText() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    try machine.stepInstruction()
    let trace = machine.trace
    #expect(trace.allSatisfy { !$0.text.isEmpty })
    #expect(Set(trace.map(\.text)).count == trace.count)
}

@Test(.timeLimit(.minutes(1))) func aRunStopsAtAnAddressThatIsNoBreakpoint() async throws {
    let emulator = Emulator()
    _ = await emulator.load(try sample(), at: 0x8000)
    await emulator.run(until: RunTarget(address: 0x800E)) { _ in }
    let stopped = await emulator.snapshot()
    #expect(stopped.stoppedAt == 0x800E && stopped.breakpoints.isEmpty && !stopped.isRunning)
}

@Test func theListingCanShowOtherCodeUntilTheMachineMoves() async throws {
    let emulator = Emulator()
    _ = await emulator.load(try sample(), at: 0x8000)
    let elsewhere = await emulator.showCode(at: 0x8008)
    #expect(elsewhere.listing.first?.address == 0x8008 && !elsewhere.isFollowing)
    #expect(await emulator.toggleBreakpoint(0x8008).isFollowing == false)
    #expect(await emulator.type([0x41]).isFollowing == false)
    let moved = await emulator.stepInstruction()
    #expect(moved.isFollowing && moved.listing.first?.address == moved.instructionAddress)
    #expect(await emulator.showCode(at: 0x8008).isFollowing == false)
    #expect(await emulator.followProgramCounter().isFollowing)
}

@Test func registersCanBeSetBetweenInstructions() throws {
    let machine = Machine()
    try machine.load([0xA9, 0x11, 0xEA, 0xEA], at: 0x8000)
    #expect(machine.canEditRegisters)
    var set = machine.registers
    set.a = 0x55
    set.pc = 0x8002
    try machine.set(set)
    #expect(machine.registers.a == 0x55 && machine.registers.pc == 0x8002)
    try machine.stepInstruction()
    // The NOP at $8002 ran, so A is as set and the LDA never did.
    #expect(machine.registers.pc == 0x8003 && machine.registers.a == 0x55)
}

@Test func registersCannotBeSetInTheMiddleOfAnInstruction() throws {
    let machine = Machine()
    try machine.load([0xA9, 0x11, 0xEA], at: 0x8000)
    try machine.tick()
    #expect(!machine.canEditRegisters)
    var set = machine.registers
    set.a = 0x55
    #expect(throws: MachineError.midInstruction) { try machine.set(set) }
    #expect(machine.registers.a == 0)
}

@Test func theBitsOfPThatAreNoRegisterBitsAreDropped() throws {
    let machine = Machine()
    try machine.load([0xEA], at: 0x8000)
    let before = machine.registers
    var set = before
    set.p |= 0x10  // B is no register bit
    try machine.set(set)
    #expect(machine.registers == before)
}

@Test func aPokeChangesRamWithoutOutputOrOtherEffects() throws {
    let machine = Machine()
    try machine.load([0xAD, 0x00, 0x90], at: 0x8000)  // LDA $9000
    try machine.poke([0x7E], at: 0x9000)
    try machine.stepInstruction()
    #expect(machine.registers.a == 0x7E)
    try machine.poke([0x41], at: Machine.outputAddress)
    #expect(machine.output.isEmpty && machine.page(0xF0)[1] == 0x41)
    #expect(throws: MachineError.doesNotFit(size: 2, address: 0xFFFF)) {
        try machine.poke([1, 2], at: 0xFFFF)
    }
}

@Test func hexBytesAreParsedInTheFormsPeopleType() {
    #expect(Machine.bytes(fromHex: "A9 01") == [0xA9, 0x01])
    #expect(Machine.bytes(fromHex: "$a9,$01") == [0xA9, 0x01])
    #expect(Machine.bytes(fromHex: "a901") == [0xA9, 0x01])
    for bad in ["", "A", "A9 0", "G1", "A9 -1"] {
        #expect(Machine.bytes(fromHex: bad) == nil, "\(bad)")
    }
}

@Test func theTraceNamesTheInstructionOfEachCycle() throws {
    let machine = Machine()
    try machine.load([0xA9, 0x11, 0xEA, 0xEA], at: 0x8000)
    try machine.stepInstruction()
    let trace = machine.trace
    #expect(trace.prefix(7).allSatisfy { $0.instruction == nil })
    #expect(trace.suffix(2).map(\.instruction) == ["LDA #$11", "LDA #$11"])
}

@Test func anInterruptEntryBelongsToNoInstruction() throws {
    let machine = Machine()
    try machine.load([0xEA, 0xEA, 0xEA], at: 0x8000)
    machine.set(Lines(nmi: true))
    try machine.stepInstruction()
    try machine.stepInstruction()
    // The NOP ran first; the next step is the seven cycles of the NMI entry.
    let trace = machine.trace
    #expect(trace.suffix(7).allSatisfy { $0.instruction == nil })
    #expect(trace.dropLast(7).last?.instruction == "NOP")
}

@Test func theActorSetsRegistersAndPokesWithoutMovingTheListing() async throws {
    let emulator = Emulator()
    _ = await emulator.load([0xEA, 0xEA, 0xEA], at: 0x8000)
    var set = await emulator.snapshot().registers
    set.x = 0x42
    let edited = await emulator.setRegisters(set)
    #expect(edited.registers.x == 0x42 && edited.canEditRegisters && edited.message == nil)
    _ = await emulator.showCode(at: 0x8002)
    let poked = await emulator.poke([0xA9, 0x01], at: 0x8002)
    #expect(!poked.isFollowing && poked.listing.first?.text == "LDA #$01")
    let stepped = await emulator.stepCycle()
    #expect(!stepped.canEditRegisters)
    #expect(await emulator.setRegisters(set).message != nil)
}

/// LDA #5, STA $0200, LDA $0200, INX, JMP $8008: a write, a read, then a loop.
private let watched: [UInt8] = [0xA9, 0x05, 0x8D, 0x00, 0x02, 0xAD, 0x00, 0x02, 0xE8, 0x4C, 0x08, 0x80]

@Test func aWriteWatchStopsAfterTheInstructionThatWrites() throws {
    let machine = Machine()
    try machine.load(watched, at: 0x8000)
    machine.watchpoints[0x0200] = .write
    let stop = try machine.run(cycles: 1000)
    #expect(stop == .watch(WatchHit(address: 0x0200, isWrite: true, value: 5, instruction: 0x8002)))
    // The STA has ended: PC is on the next instruction and registers can be edited.
    #expect(machine.registers.pc == 0x8005 && machine.canEditRegisters)
}

@Test func aReadWatchIgnoresWritesAndCodeFetches() throws {
    let machine = Machine()
    try machine.load(watched, at: 0x8000)
    // $8001 is only ever fetched as an operand, which is not the program reading data.
    machine.watchpoints[0x8001] = .read
    #expect(try machine.run(cycles: 200) == nil)
    machine.watchpoints = [0x0200: .read]
    try machine.load(watched, at: 0x8000)
    let stop = try machine.run(cycles: 1000)
    #expect(stop == .watch(WatchHit(address: 0x0200, isWrite: false, value: 5, instruction: 0x8005)))
}

@Test func aWatchOfBothKindsStopsAtTheFirstAccess() throws {
    let machine = Machine()
    try machine.load(watched, at: 0x8000)
    machine.watchpoints[0x0200] = .access
    let write = WatchHit(address: 0x0200, isWrite: true, value: 5, instruction: 0x8002)
    let read = WatchHit(address: 0x0200, isWrite: false, value: 5, instruction: 0x8005)
    #expect(try machine.run(cycles: 1000) == .watch(write))
    #expect(try machine.run(cycles: 1000) == .watch(read))
}

@Test func watchpointsStayAcrossLoadsLikeBreakpoints() throws {
    let machine = Machine()
    machine.watchpoints[0x0200] = .write
    try machine.load(watched, at: 0x8000)
    #expect(machine.watchpoints == [0x0200: .write])
    #expect(try machine.run(cycles: 1000) != nil)
}

@Test func theActorReportsTheWatchThatStoppedARun() async throws {
    let emulator = Emulator()
    _ = await emulator.load(watched, at: 0x8000)
    #expect(await emulator.watch(0x0200, .write).watchpoints == [0x0200: .write])
    await emulator.run { _ in }
    let stopped = await emulator.snapshot()
    #expect(stopped.stoppedByWatch?.address == 0x0200 && stopped.stoppedAt == nil && !stopped.isRunning)
    let moved = await emulator.stepInstruction()
    #expect(moved.stoppedByWatch == nil)
    #expect(await emulator.watch(0x0200, nil).watchpoints.isEmpty)
}
