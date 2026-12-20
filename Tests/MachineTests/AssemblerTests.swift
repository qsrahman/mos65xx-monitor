import Foundation
import Testing

@testable import Machine

private let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Samples")

private func problems(_ source: String) throws -> [SourceProblem] {
    do {
        _ = try Assembler().assemble(source, at: 0x8000, includeDirectory: nil)
    } catch let AssemblyError.failed(found) {
        return found
    }
    return []
}

@Test(arguments: ["hello", "interrupts"])
func aSampleGoesFromSourceToTheSameBytes(name: String) throws {
    let source = try String(contentsOf: samples.appending(path: "\(name).s"), encoding: .utf8)
    let built = try Assembler().assemble(source, at: 0x8000, includeDirectory: nil)
    #expect(built.bytes == [UInt8](try Data(contentsOf: samples.appending(path: "\(name).bin"))))
    #expect(built.warnings.isEmpty)
}

@Test func assembledSourceRunsAndProducesOutput() throws {
    let source = " lda #'A'\n sta $F001\nstop: jmp stop\n"
    // No .org: the code is linked for the load address.
    let built = try Assembler().assemble(source, at: 0x0400, includeDirectory: nil)
    #expect(built.bytes == [0xA9, 0x41, 0x8D, 0x01, 0xF0, 0x4C, 0x05, 0x04])
    let machine = Machine()
    try machine.load(built.bytes, at: 0x0400)
    try machine.run(cycles: 20)
    #expect(machine.output == [0x41])
}

@Test func syntaxErrorsNameTheirLines() throws {
    let found = try problems(" nop\n lda #\n bogus\n")
    #expect(found.map(\.line) == [2, 3])
    #expect(found.allSatisfy { $0.isError && $0.file == nil })
}

@Test func linkerErrorsNameTheirLines() throws {
    let found = try problems(".import gone\n nop\n jmp gone\n")
    #expect(found.first?.line == 3)
    #expect(found.first?.message == "Unresolved external 'gone'")
}

@Test func messagesWithoutALineAreKept() throws {
    let found = try problems(".segment \"NOPE\"\n .byte 1\n")
    #expect(found.first?.line == nil && found.first?.message.contains("NOPE") == true)
    #expect(try problems("; nothing\n").first?.message == "The source produces no bytes.")
}

@Test func includedFilesAreFoundAndNamed() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try " bogus\n".write(to: folder.appending(path: "bad.inc"), atomically: true, encoding: .utf8)
    #expect {
        try Assembler().assemble(".include \"bad.inc\"\n", at: 0x8000, includeDirectory: folder)
    } throws: { error in
        guard case let AssemblyError.failed(found) = error else { return false }
        return found.first?.file?.hasSuffix("bad.inc") == true && found.first?.line == 1
    }
}

@Test func theNewerMessageFormatIsReadToo() {
    #expect(
        Assembler.parse("main.s:7: Warning: odd\n")
            == [SourceProblem(line: 7, message: "odd", isError: false)])
}

@Test func aMissingAssemblerIsReported() {
    #expect(throws: AssemblyError.missingTool("ca65")) {
        try Assembler(searchPaths: ["/nonexistent"]).assemble(" nop\n", at: 0, includeDirectory: nil)
    }
}

@Test func labelsAndAddressConstantsBecomeSymbols() throws {
    let source = """
        OUT = $F001
        TEN = 10
        start:  ldx #TEN
        next:   sta OUT
                lda table,x
                bne next
                jmp start
        table:  .byte $F0
        """
    let built = try Assembler().assemble(source, at: 0x8000, includeDirectory: nil)
    #expect(Set(built.symbols.map(\.name)) == ["OUT", "start", "next", "table"])

    let machine = Machine()
    try machine.load(built.bytes, at: 0x8000, symbols: built.symbols)
    let listing = machine.disassembly(from: 0x8000, count: 5)
    #expect(listing.map(\.text) == ["LDX #$0A", "STA OUT", "LDA table,X", "BNE next", "JMP start"])
    #expect(listing.map(\.label) == ["start", "next", nil, nil, nil])

    // A raw binary has no names, so none carry over to it.
    try machine.load(built.bytes, at: 0x8000)
    #expect(machine.disassembly(from: 0x8002, count: 1).map(\.text) == ["STA $F001"])
}

@Test func aBreakpointIsGivenByLabelOrAddress() {
    var snapshot = Snapshot()
    snapshot.symbols = [Symbol(name: "add", address: 0x8005)]
    #expect(snapshot.breakpointAddress(for: "add") == 0x8005)
    #expect(snapshot.breakpointAddress(for: "$add") == 0x0ADD)
    #expect(snapshot.breakpointAddress(for: "8000") == 0x8000)
    #expect(snapshot.breakpointAddress(for: "missing") == nil)
    #expect(snapshot.name(of: 0x8005) == "add" && snapshot.name(of: 0x8006) == "$8006")
}

@Test func breakpointsFollowTheirLabelsOnReassembly() throws {
    let machine = Machine()
    func load(_ source: String) throws {
        let built = try Assembler().assemble(source, at: 0x8000, includeDirectory: nil)
        try machine.load(built.bytes, at: 0x8000, symbols: built.symbols)
    }
    try load("start: nop\nkept: nop\ngone: nop\n jmp start\n")
    // On start, on kept, on gone, and on the unlabelled jmp.
    machine.breakpoints = [0x8000, 0x8001, 0x8002, 0x8003]
    try load("start: nop\n nop\n nop\n nop\nkept: nop\n jmp start\n")
    #expect(machine.breakpoints == [0x8000, 0x8004, 0x8003])

    // Loading a binary leaves them be.
    try machine.load([0xEA], at: 0x8000)
    #expect(machine.breakpoints == [0x8000, 0x8004, 0x8003])
}
