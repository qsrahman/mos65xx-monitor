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

@Test func anUndocumentedOpcodeIsReported() throws {
    let machine = Machine()
    try machine.load([0xA7], at: 0x8000)
    #expect(throws: MachineError.unimplemented(opcode: 0xA7)) { try machine.stepInstruction() }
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
    #expect(try machine.run(cycles: 1000) == 0x8008)
    #expect(machine.lastCycle == BusCycle(address: 0x8008, data: 0x8D, isWrite: false, isOpcodeFetch: true))
    #expect(machine.instructionAddress == 0x8008 && machine.output.isEmpty)
    #expect(try machine.run(cycles: 1000) == 0x8008)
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
    #expect(try machine.run(cycles: 5) == 0x8000)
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
    var seen: [String] = []
    for _ in 0..<(Machine.traceLimit + 50) {
        try machine.tick()
        let cycle = try #require(machine.lastCycle)
        seen.append(
            String(format: "%llu %@ $%04X $%02X ", machine.cycles, cycle.isWrite ? "W" : "R",
                   cycle.address, cycle.data))
    }
    #expect(machine.trace.count == Machine.traceLimit)
    for (line, expected) in zip(machine.trace, seen.suffix(Machine.traceLimit)) {
        #expect(line.hasPrefix(expected))
    }
}

@Test func disassemblyListsInstructionsWithoutTakingInput() throws {
    let machine = Machine()
    try machine.load(sample(), at: 0x8000)
    machine.type([0x41])
    let listing = machine.disassembly(from: 0x8000, count: 3)
    #expect(listing.map(\.text) == ["CLD", "LDX #$00", "LDA $8019,X"])
    #expect(listing[2] == Instruction(address: 0x8003, bytes: [0xBD, 0x19, 0x80], text: "LDA $8019,X"))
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
