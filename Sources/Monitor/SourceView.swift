import AppKit
import Machine
import SwiftUI
import UniformTypeIdentifiers

/// The source being edited and the result of the last assembly.
@MainActor @Observable
final class SourceDocument {
    var text = SourceDocument.template
    var url: URL?
    private(set) var problems: [SourceProblem] = []
    /// Counts assemblies and opens, so that the editor knows when to redraw its marks.
    private(set) var revision = 0
    var jump = Jump()
    private(set) var status = ""
    private(set) var isAssembling = false
    private var savedText = SourceDocument.template

    var isEdited: Bool { text != savedText }
    var name: String { url?.lastPathComponent ?? "Untitled" }

    private static let template = """
        ; Writes to $F001 appear in the output. Reads of $F004 take typed input.
        OUT     = $F001

        start:  ldx #0
        next:   lda message,x
                beq done
                sta OUT
                inx
                bne next
        done:   jmp done

        message:
                .byte "Hi", 10, 0

        """

    /// Asks before unsaved changes are lost. True if it is fine to go on.
    func mayDiscard() -> Bool {
        guard isEdited else {
            return true
        }
        let alert = NSAlert()
        alert.messageText = "Discard the unsaved changes to \(name)?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.data]
        if mayDiscard(), panel.runModal() == .OK, let url = panel.url {
            open(url)
        }
    }

    func open(_ url: URL) {
        do {
            text = try String(contentsOf: url, encoding: .utf8)
            savedText = text
            self.url = url
            show([], status: "Opened \(name)")
        } catch {
            status = error.localizedDescription
        }
    }

    func save(asking: Bool = false) {
        var target = asking ? nil : url
        if target == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = url?.lastPathComponent ?? "program.s"
            guard panel.runModal() == .OK else {
                return
            }
            target = panel.url
        }
        guard let target else {
            return
        }
        do {
            try text.write(to: target, atomically: true, encoding: .utf8)
            savedText = text
            url = target
            status = "Saved \(name)"
        } catch {
            status = error.localizedDescription
        }
    }

    /// Assembles the text as it stands, saved or not, and loads the result.
    func assemble(into model: Model) {
        guard let address = model.address() else {
            status = model.error ?? ""
            return
        }
        let source = text
        let folder = url?.deletingLastPathComponent()
        isAssembling = true
        status = "Assembling…"
        Task {
            // The tools block until they finish, so they run off the main thread.
            let result = await Task.detached {
                Result { try Assembler().assemble(source, at: address, includeDirectory: folder) }
            }.value
            isAssembling = false
            switch result {
            case let .success(assembly):
                show(assembly.warnings, status: "Loaded \(assembly.bytes.count) bytes at $\(hex(address))")
                model.load(assembly.bytes, at: address)
            case let .failure(AssemblyError.failed(found)):
                show(found, status: "Assembly failed. Nothing was loaded.")
                if let line = found.first(where: { $0.file == nil && $0.isError })?.line {
                    select(line)
                }
            case let .failure(error):
                show([], status: "\(error)")
            }
        }
    }

    func select(_ line: Int) {
        jump = Jump(line: line, count: jump.count + 1)
    }

    private func show(_ problems: [SourceProblem], status: String) {
        self.problems = problems
        self.status = status
        revision += 1
    }

    /// The lines of this file to colour, errors winning over warnings.
    var marks: [Int: NSColor] {
        var marks: [Int: NSColor] = [:]
        for problem in problems where problem.file == nil {
            guard let line = problem.line, problem.isError || marks[line] == nil else {
                continue
            }
            marks[line] = (problem.isError ? NSColor.systemRed : .systemYellow)
                .withAlphaComponent(0.35)
        }
        return marks
    }
}

struct SourceView: View {
    @Bindable var model: Model
    @Bindable var document: SourceDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Open…") { document.choose() }.keyboardShortcut("o")
                Button("Save") { document.save() }.keyboardShortcut("s")
                Button("Save As…") { document.save(asking: true) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Spacer()
                Text("Load at $")
                TextField("8000", text: $model.loadAddress).frame(width: 60)
                Button("Assemble & Load") { document.assemble(into: model) }
                    .keyboardShortcut("b")
                    .disabled(document.isAssembling)
            }
            SourceEditor(
                text: $document.text, marks: document.marks, revision: document.revision,
                jump: document.jump
            )
            .border(.separator)
            Text(document.status)
            if !document.problems.isEmpty {
                problemList
            }
        }
        .font(.system(.body, design: .monospaced))
        .padding()
        .frame(minWidth: 620, minHeight: 480)
        .navigationTitle(document.name + (document.isEdited ? " — edited" : ""))
    }

    private var problemList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(document.problems.enumerated()), id: \.offset) { _, problem in
                    let place = [problem.file, problem.line.map { "line \($0)" }]
                        .compactMap { $0 }.joined(separator: " ")
                    Button {
                        if problem.file == nil, let line = problem.line {
                            document.select(line)
                        }
                    } label: {
                        Text(place.isEmpty ? problem.message : "\(place): \(problem.message)")
                            .foregroundStyle(problem.isError ? .red : .yellow)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(height: 100)
    }
}
