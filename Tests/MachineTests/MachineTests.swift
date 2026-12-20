import Foundation
import Testing

@testable import Machine

private func sample() throws -> [UInt8] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    return [UInt8](try Data(contentsOf: root.appending(path: "Samples/hello.bin")))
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
    let paused = await emulator.pause()
    await run.value
    #expect(!paused.isRunning && text(paused.output) == "Hello from the 6502\n")
    #expect(await emulator.snapshot().cycles == paused.cycles)
    #expect(await emulator.stepCycle().cycles == paused.cycles + 1)
}
