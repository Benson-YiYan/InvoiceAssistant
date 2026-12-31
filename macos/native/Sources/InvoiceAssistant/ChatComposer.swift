import AppKit
import SwiftUI

struct ChatComposer: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    let enabled: Bool
    let enterToSend: Bool
    let size: CGFloat
    let send: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ChatComposerScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let editor = ChatComposerTextView()
        editor.frame = NSRect(x: 0, y: 0, width: 1, height: 42)
        editor.delegate = context.coordinator
        editor.font = .systemFont(ofSize: size)
        editor.isRichText = false
        editor.isEditable = enabled && isEnabled
        editor.isSelectable = isEnabled
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.drawsBackground = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.textContainerInset = NSSize(width: 5, height: 5)
        editor.enterToSend = enterToSend
        editor.send = send
        editor.setAccessibilityIdentifier("invoice-chat-question-editor")
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ChatComposerTextView else { return }
        // A representable's coordinator outlives individual SwiftUI value updates.
        // Refresh its bindings before NSTextView reports edits, otherwise an old
        // draft binding can be written back and make the composer appear inert.
        context.coordinator.parent = self
        if editor.font?.pointSize != size { editor.font = .systemFont(ofSize: size) }
        editor.enterToSend = enterToSend
        editor.send = send
        if !isEnabled && editor.window?.firstResponder === editor {
            editor.window?.makeFirstResponder(nil)
        }
        editor.isEditable = enabled && isEnabled
        editor.isSelectable = isEnabled
        editor.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        Self.synchronizeModelText(text, to: editor)
    }

    static func synchronizeModelText(_ text: String, to editor: NSTextView) {
        // Background state refreshes must not replace AppKit's uncommitted IME text.
        guard !editor.hasMarkedText(), editor.string != text else { return }
        let selection = editor.selectedRange()
        editor.string = text
        editor.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatComposer
        init(_ parent: ChatComposer) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
        }
    }
}

/// NSTextView does not automatically inherit the SwiftUI frame when used as an
/// NSScrollView document view. Keep a real, clickable document frame in sync
/// with the representable's viewport after SwiftUI lays it out.
private final class ChatComposerScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let editor = documentView as? ChatComposerTextView else { return }
        let viewport = contentSize
        let width = max(1, viewport.width)
        editor.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        guard let container = editor.textContainer, let manager = editor.layoutManager else { return }
        manager.ensureLayout(for: container)
        let usedHeight = manager.usedRect(for: container).height + editor.textContainerInset.height * 2
        let height = max(1, max(viewport.height, usedHeight))
        if abs(editor.frame.width - width) > 0.5 || abs(editor.frame.height - height) > 0.5 {
            editor.setFrameSize(NSSize(width: width, height: height))
        }
    }
}

private final class ChatComposerTextView: NSTextView {
    var enterToSend = false
    var send: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        guard isEditable else { return }
        let isEnter = event.keyCode == 36 || event.keyCode == 76
        if isEnter, !hasMarkedText(), enterToSend || event.modifierFlags.contains(.command) {
            if event.modifierFlags.contains(.shift) {
                insertNewline(nil)
            } else {
                send?()
            }
            return
        }
        super.keyDown(with: event)
    }
}
