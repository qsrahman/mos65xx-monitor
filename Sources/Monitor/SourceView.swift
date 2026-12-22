import AppKit
import Machine
import SwiftUI
import UniformTypeIdentifiers

/// An assembly source file. DocumentGroup supplies open, save, revert and unsaved-change handling.
struct SourceFile: FileDocument {
    static let readableContentTypes: [UTType] = [.assemblyLanguageSource, .plainText]

    var text = """
        ; Writes to $F001 appear in the terminal. Reads of $F004 take typed input.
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

    init() {}

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
            let text = String(data: data, encoding: .utf8)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct SourceView: View {
    @Bindable var model: Model
    @Binding var document: SourceFile
    /// Where `.include` and `.incbin` also look; nil until the file is saved.
    let folder: URL?

    /// The editor's copy of the text, which carries the error marks.
    @State private var text = AttributedString()
    @State private var selection = AttributedTextSelection()
    @State private var problems: [SourceProblem] = []
    @State private var selectedProblem: Int?
    @State private var reveal: LineRequest?
    @State private var status = "Not assembled yet"
    @State private var isAssembling = false
    @FocusState private var isEditing: Bool

    init(model: Model, document: Binding<SourceFile>, folder: URL?) {
        self.model = model
        _document = document
        self.folder = folder
        // Set here, not after the view appears: a later change counts as an edit of the document.
        _text = State(initialValue: AttributedString(document.wrappedValue.text))
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            VSplitView {
                TextEditor(text: $text, selection: $selection)
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .focused($isEditing)
                    .background(RevealLine(request: reveal))
                    .frame(minHeight: 240)
                if !problems.isEmpty {
                    problemList.frame(minHeight: 80, idealHeight: 120)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            StatusBar {
                Text(status)
                Spacer()
                LoadAddressField(model: model)
                Button("Assemble & Load", systemImage: "hammer.fill", action: assemble)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("b")
                    .disabled(isAssembling)
                    .help("Assemble & Load (⌘B)")
            }
        }
        .frame(minWidth: 620, minHeight: 440)
        // The document changes underneath the editor on revert and undo.
        .onChange(of: document.text) {
            if String(text.characters) != document.text {
                text = AttributedString(document.text)
                // An empty selection would show as everything selected.
                selection = AttributedTextSelection(insertionPoint: text.endIndex)
            }
        }
        .onChange(of: text) {
            let typed = String(text.characters)
            if typed != document.text {
                document.text = typed
            }
        }
        .onChange(of: selectedProblem) {
            if let index = selectedProblem, problems.indices.contains(index),
                problems[index].file == nil, let line = problems[index].line
            {
                select(line: line)
            }
        }
    }

    private var problemList: some View {
        List(selection: $selectedProblem) {
            ForEach(Array(problems.enumerated()), id: \.offset) { index, problem in
                let place = [problem.file, problem.line.map { "line \($0)" }]
                    .compactMap { $0 }.joined(separator: " ")
                Label(
                    place.isEmpty ? problem.message : "\(place): \(problem.message)",
                    systemImage: problem.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(problem.isError ? .red : .yellow)
                .tag(index)
            }
        }
    }

    private func range(ofLine number: Int) -> Range<AttributedString.Index>? {
        let lines = text.characters.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.indices.contains(number - 1) else {
            return nil
        }
        return lines[number - 1].startIndex..<lines[number - 1].endIndex
    }

    private func select(line: Int) {
        if let range = range(ofLine: line) {
            selection = AttributedTextSelection(range: range)
            isEditing = true
            reveal = LineRequest(line: line)
        }
    }

    /// Lists the problems and marks their lines, errors winning over warnings.
    private func show(_ found: [SourceProblem], status: String) {
        problems = found
        selectedProblem = nil
        self.status = status
        // Marking lines changes the editor's text, which the document counts as an edit. When it
        // was clean before, it is made clean again once the editor has taken the marks.
        let window = NSApp.keyWindow
        let wasClean = window?.isDocumentEdited == false
        defer {
            if wasClean {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    window?.windowController?.document?.updateChangeCount(.changeCleared)
                }
            }
        }
        text.backgroundColor = nil
        for problem in found.sorted(by: { !$0.isError && $1.isError }) {
            if problem.file == nil, let line = problem.line, let range = range(ofLine: line) {
                text[range].backgroundColor = (problem.isError ? Color.red : .yellow).opacity(0.35)
            }
        }
    }

    /// Assembles the text as it stands, saved or not, and loads the result.
    private func assemble() {
        guard let address = model.address() else {
            status = model.error ?? ""
            return
        }
        let source = document.text
        let folder = folder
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
                show(
                    assembly.warnings,
                    status: String(format: "Loaded %d bytes at $%04X", assembly.bytes.count, address))
                model.load(assembly.bytes, at: address, symbols: assembly.symbols)
            case let .failure(AssemblyError.failed(found)):
                show(found, status: "Assembly failed. Nothing was loaded.")
                if let line = found.first(where: { $0.file == nil && $0.isError })?.line {
                    select(line: line)
                }
            case let .failure(error):
                show([], status: "\(error)")
            }
        }
    }
}

/// A request to show a line; each one is new, even for a line asked for before.
private struct LineRequest: Equatable {
    let line: Int
    let id = UUID()
}

/// Scrolls the editor to a line. TextEditor has no way to do it: neither its selection nor
/// scrollPosition moves the view, so this finds its text view in the window.
private struct RevealLine: NSViewRepresentable {
    let request: LineRequest?

    final class Coordinator {
        var handled: LineRequest?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard let request, request != context.coordinator.handled else {
            return
        }
        context.coordinator.handled = request
        // The problem list appears first and resizes the editor, so the scroll waits for that.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak view] in
            guard let textView = view?.window?.contentView?.firstDescendant(of: NSTextView.self) else {
                return
            }
            let text = textView.string as NSString
            var start = 0
            for _ in 1..<max(request.line, 1) {
                start = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0)))
            }
            textView.scrollRangeToVisible(
                text.lineRange(for: NSRange(location: min(start, text.length), length: 0)))
        }
    }
}

extension NSView {
    fileprivate func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        for view in subviews {
            if let match = view as? T ?? view.firstDescendant(of: type) {
                return match
            }
        }
        return nil
    }
}
