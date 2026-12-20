import AppKit
import SwiftUI

/// A request to select a line; `count` tells two requests for the same line apart.
struct Jump: Equatable {
    var line = 0
    var count = 0
}

/// A plain-text view for assembly source that can colour lines with errors and warnings.
/// SwiftUI's TextEditor can do neither.
struct SourceEditor: NSViewRepresentable {
    @Binding var text: String
    /// Line number to highlight colour. Applied when `revision` changes, so that the marks stay on
    /// their text while it is edited.
    let marks: [Int: NSColor]
    let revision: Int
    let jump: Jump

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var revision = 0
        var jump = Jump()

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView {
                text.wrappedValue = view.string
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        // Each of these would change characters that the assembler reads.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let view = scroll.documentView as! NSTextView
        context.coordinator.text = $text
        if view.string != text {
            view.string = text
        }
        if context.coordinator.revision != revision, let layout = view.layoutManager {
            context.coordinator.revision = revision
            let all = NSRange(location: 0, length: (view.string as NSString).length)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            for (line, colour) in marks {
                if let range = range(ofLine: line, in: view.string) {
                    layout.addTemporaryAttribute(
                        .backgroundColor, value: colour, forCharacterRange: range)
                }
            }
        }
        if context.coordinator.jump != jump {
            context.coordinator.jump = jump
            if let range = range(ofLine: jump.line, in: view.string) {
                view.setSelectedRange(range)
                view.scrollRangeToVisible(range)
                view.window?.makeFirstResponder(view)
            }
        }
    }

    private func range(ofLine number: Int, in string: String) -> NSRange? {
        let text = string as NSString
        var start = 0
        var line = 1
        while start < text.length {
            let range = text.lineRange(for: NSRange(location: start, length: 0))
            if line == number {
                return range
            }
            start = NSMaxRange(range)
            line += 1
        }
        return nil
    }
}
