import Foundation

/// One message from ca65 or ld65.
public struct SourceProblem: Sendable, Equatable {
    /// An included file's name, or nil for the source being edited.
    public let file: String?
    public let line: Int?
    public let message: String
    public let isError: Bool

    public init(file: String? = nil, line: Int? = nil, message: String, isError: Bool = true) {
        self.file = file
        self.line = line
        self.message = message
        self.isError = isError
    }
}

/// A name the source gives to an address.
public struct Symbol: Sendable, Equatable {
    public let name: String
    public let address: UInt16

    public init(name: String, address: UInt16) {
        self.name = name
        self.address = address
    }
}

public struct Assembly: Sendable {
    public let bytes: [UInt8]
    /// Where one address has several names, the one to show comes first.
    public let symbols: [Symbol]
    public let warnings: [SourceProblem]
}

public enum AssemblyError: Error, Equatable, CustomStringConvertible {
    case missingTool(String)
    case failed([SourceProblem])

    public var description: String {
        switch self {
        case let .missingTool(name):
            "Cannot find \(name). Install cc65 (brew install cc65)."
        case let .failed(problems):
            problems.map(\.message).joined(separator: "\n")
        }
    }
}

/// Turns source text into a raw binary with the ca65 and ld65 of a local cc65 install.
public struct Assembler: Sendable {
    /// PATH, plus the usual install directories: an app opened from the Finder has a short PATH.
    public static var defaultSearchPaths: [String] {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return path.split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
    }

    private static let sourceName = "main.s"
    private let searchPaths: [String]

    public init(searchPaths: [String] = Assembler.defaultSearchPaths) {
        self.searchPaths = searchPaths
    }

    /// Code without its own `.org` is linked to run at `address`. `.include` and `.incbin` also
    /// look in `includeDirectory`. Blocks until both tools finish.
    public func assemble(_ source: String, at address: UInt16, includeDirectory: URL?) throws
        -> Assembly
    {
        let ca65 = try tool("ca65")
        let ld65 = try tool("ld65")
        let work = FileManager.default.temporaryDirectory
            .appending(path: "monitor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try source.write(to: work.appending(path: Self.sourceName), atomically: true, encoding: .utf8)

        var options = ["-g", "-o", "main.o"]
        if let includeDirectory {
            options += ["-I", includeDirectory.path, "--bin-include-dir", includeDirectory.path]
        }
        var problems = try run(ca65, options + [Self.sourceName], in: work)
        problems += try run(
            ld65,
            [
                "-t", "none", "-S", String(format: "$%04X", address), "--dbgfile", "main.dbg",
                "-o", "main.bin", "main.o",
            ], in: work)
        let debug = try String(contentsOf: work.appending(path: "main.dbg"), encoding: .utf8)

        let bytes = [UInt8](try Data(contentsOf: work.appending(path: "main.bin")))
        guard !bytes.isEmpty else {
            throw AssemblyError.failed([SourceProblem(message: "The source produces no bytes.")])
        }
        return Assembly(bytes: bytes, symbols: Self.symbols(in: debug), warnings: problems)
    }

    private func tool(_ name: String) throws -> URL {
        for directory in searchPaths {
            let url = URL(fileURLWithPath: directory).appending(path: name)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        throw AssemblyError.missingTool(name)
    }

    /// Runs a tool, returning its warnings, or throwing all its messages if it fails.
    private func run(_ tool: URL, _ arguments: [String], in directory: URL) throws -> [SourceProblem]
    {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // Drain before waiting: a tool with much to say would otherwise fill the pipe and stall.
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        let problems = Self.parse(output)
        guard process.terminationStatus == 0 else {
            throw AssemblyError.failed(
                problems.isEmpty
                    ? [SourceProblem(message: "\(tool.lastPathComponent) failed: \(output)")]
                    : problems)
        }
        return problems
    }

    /// Reads the labels and constants from an ld65 debug file. A constant below $100 is left out:
    /// it is more often a count or a character than a zero page address.
    static func symbols(in debug: String) -> [Symbol] {
        let symbol = /^sym\t.*?name="([^"]+)".*?,val=0x([0-9A-F]+),.*?type=(lab|equ)/
        var used: [Symbol] = []
        var unused: [Symbol] = []
        for line in debug.split(separator: "\n") {
            guard let match = line.firstMatch(of: symbol),
                let address = UInt16(match.2, radix: 16),
                match.3 == "lab" || address > 0xFF
            else {
                continue
            }
            let found = Symbol(name: String(match.1), address: address)
            // A name the code refers to is the better one to show.
            if line.contains(",ref=") {
                used.append(found)
            } else {
                unused.append(found)
            }
        }
        return used + unused
    }

    /// ca65 writes "file(line): Error: text" (newer versions "file:line:"). ld65 names unresolved
    /// symbols and then lists the places on indented lines of their own.
    static func parse(_ output: String) -> [SourceProblem] {
        let message = /^(.+?)(?:\((\d+)\)|:(\d+)): (Error|Fatal|Warning|Note): (.*)$/
        let reference = /^\s+(.+?)(?:\((\d+)\)|:(\d+))$/
        var problems: [SourceProblem] = []
        var unresolved: String?

        func name(_ file: Substring) -> String? {
            file == sourceName ? nil : String(file)
        }
        for line in output.split(separator: "\n") {
            if let match = line.wholeMatch(of: message) {
                let (_, file, old, new, kind, text) = match.output
                problems.append(
                    SourceProblem(
                        file: name(file), line: (old ?? new).flatMap { Int($0) },
                        message: String(text), isError: kind == "Error" || kind == "Fatal"))
            } else if line.hasPrefix("Unresolved external") {
                unresolved = String(line.replacing(" referenced in:", with: ""))
            } else if let text = unresolved, let match = line.wholeMatch(of: reference) {
                let (_, file, old, new) = match.output
                problems.append(
                    SourceProblem(
                        file: name(file), line: (old ?? new).flatMap { Int($0) }, message: text))
            } else if let range = line.range(of: "ld65: ") {
                unresolved = nil
                let text = line[range.upperBound...]
                problems.append(
                    SourceProblem(message: String(text), isError: !text.hasPrefix("Warning")))
            }
        }
        return problems
    }
}
