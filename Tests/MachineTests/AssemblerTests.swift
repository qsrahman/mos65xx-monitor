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
