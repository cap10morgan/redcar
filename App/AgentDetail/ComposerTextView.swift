import SwiftUI
import UniformTypeIdentifiers

/// Keys the composer may want before the text view uses them.
enum ComposerKey { case send, complete, up, down, escape }

/// A growing text view. SwiftUI's own can't take pasted images or say where the cursor is on both platforms.
/// Command-Return sends everywhere. On the Mac so does Return, unless `returnSends` is off, and then
/// Shift- or Option-Return starts a line.
struct ComposerTextView {
    @Binding var text: String
    /// In UTF-16 units.
    @Binding var cursor: Int
    @Binding var isFocused: Bool
    var label: String
    /// Suggestions are open, so arrows and Tab choose among them.
    var isCompleting = false
    var returnSends = true
    /// Returns whether it used the key.
    var onKey: (ComposerKey) -> Bool
    var onPasteImages: ([Data]) -> Void = { _ in }

    static let mostLines: CGFloat = 9

    @MainActor final class Coordinator: NSObject {
        var parent: ComposerTextView
        /// Set while SwiftUI's value is being copied into the view, so it doesn't echo back.
        var isUpdating = false

        /// Where the view last said the cursor was.
        private var knownCursor = 0

        init(_ parent: ComposerTextView) { self.parent = parent }

        /// After text put there by something else: where that wants the cursor, or else at the end.
        var newCursor: Int { parent.cursor == knownCursor ? parent.text.utf16.count : min(parent.cursor, parent.text.utf16.count) }

        func changed(text: String, cursor: Int) {
            knownCursor = cursor
            guard !isUpdating else { return }
            if parent.text != text { parent.text = text }
            if parent.cursor != cursor { parent.cursor = cursor }
        }

        /// What the view was last told, so an update that comes between a tap and its report doesn't undo it.
        var knownFocus = false

        func focused(_ isFocused: Bool) {
            knownFocus = isFocused
            // Focus moves during view updates, when state can't change.
            Task { if parent.isFocused != isFocused { parent.isFocused = isFocused } }
        }
    }

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(self) }
}

extension ComposerTextView {
    /// With its label showing where the text will be, as long as there is none.
    func labelled() -> some View {
        overlay(alignment: .topLeading) {
            if text.isEmpty {
                Text(label)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

#if os(macOS)
extension ComposerTextView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let view = TextView(usingTextLayoutManager: false)
        view.coordinator = context.coordinator
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = .labelColor
        view.string = text
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.setAccessibilityLabel(label)
        let scroll = ScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? TextView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.isUpdating = true
        if view.string != text {
            let cursor = coordinator.newCursor
            // As if typed, so that Undo knows about it. Setting `string` leaves it with steps that no longer fit.
            view.breakUndoCoalescing()
            view.insertText(text, replacementRange: NSRange(location: 0, length: view.string.utf16.count))
            view.breakUndoCoalescing()
            view.setSelectedRange(NSRange(location: cursor, length: 0))
        }
        view.setAccessibilityLabel(label)
        coordinator.isUpdating = false
        view.takeFocusSoon()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let view = nsView.documentView as? NSTextView, let words = view.textStorage else { return nil }
        let width = proposal.width ?? 300
        guard width.isFinite, width > 0 else { return nil }
        // Never by the view itself: SwiftUI asks about widths that the view then doesn't get.
        let layout = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let line = layout.defaultLineHeight(for: view.font ?? .preferredFont(forTextStyle: .body)), most = line * Self.mostLines
        // Something this long was pasted, and takes a while to measure.
        guard words.length < 20_000 else { return CGSize(width: width, height: most) }
        let copy = NSTextStorage(attributedString: words)
        copy.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: min(max(layout.usedRect(for: container).height, line), most))
    }

    /// Keeps its text as wide as itself.
    final class ScrollView: NSScrollView {
        override func tile() {
            super.tile()
            guard let documentView, documentView.frame.width != contentSize.width else { return }
            documentView.setFrameSize(NSSize(width: contentSize.width, height: documentView.frame.height))
        }
    }

    final class TextView: NSTextView {
        weak var coordinator: Coordinator?

        /// Not at once: a field that has just taken the keyboard may be the reason for this update, and `isFocused`
        /// only hears of that a turn later.
        func takeFocusSoon() {
            guard isBehind else { return }
            Task { takeFocusIfWanted() }
        }

        private var isBehind: Bool {
            guard window != nil, let coordinator else { return false }
            return coordinator.parent.isFocused != coordinator.knownFocus
        }

        /// Also called on joining a window, since focus is often asked for before there is one.
        private func takeFocusIfWanted() {
            guard isBehind, let window, let coordinator else { return }
            coordinator.knownFocus = coordinator.parent.isFocused
            if coordinator.parent.isFocused { window.makeFirstResponder(self) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            takeFocusIfWanted()
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { coordinator?.focused(true) }
            return became
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { coordinator?.focused(false) }
            return resigned
        }

        // Dropped files belong to the composer, not in the text as paths.
        override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self, event.charactersIgnoringModifiers == "\r", event.modifierFlags.contains(.command),
               coordinator?.parent.onKey(.send) == true { return true }
            return super.performKeyEquivalent(with: event)
        }

        override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste(_:)), Self.pasteboardHasImage { return true }
            return super.validateUserInterfaceItem(item)
        }

        override func paste(_ sender: Any?) {
            let images = ComposerImage.onClipboard()
            if images.isEmpty { pasteAsPlainText(sender) } else { coordinator?.parent.onPasteImages(images) }
        }

        private static var pasteboardHasImage: Bool {
            NSPasteboard.general.canReadItem(withDataConformingToTypes: [UTType.image.identifier])
                || NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: ComposerImage.imageFiles)
        }
    }
}

extension ComposerTextView.Coordinator: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) { report(notification) }
    func textViewDidChangeSelection(_ notification: Notification) { report(notification) }

    private func report(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        changed(text: view.string, cursor: view.selectedRange().upperBound)
    }

    func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                view.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            return parent.onKey(.complete) || (parent.returnSends && parent.onKey(.send))
        case #selector(NSResponder.insertTab(_:)): return parent.onKey(.complete)
        case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
        case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
        case #selector(NSResponder.cancelOperation(_:)): return parent.onKey(.escape)
        default: return false
        }
    }
}
#else
extension ComposerTextView: UIViewRepresentable {
    func makeUIView(context: Context) -> TextView {
        let view = TextView()
        view.coordinator = context.coordinator
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.accessibilityLabel = label
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: TextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.isUpdating = true
        // Replacing the text while a word is being composed would lose it.
        if view.text != text, view.markedTextRange == nil {
            let cursor = coordinator.newCursor
            view.text = text
            view.selectedRange = NSRange(location: cursor, length: 0)
        }
        view.accessibilityLabel = label
        coordinator.isUpdating = false
        view.followFocusSoon()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        guard width.isFinite, width > 0 else { return nil }
        let line = uiView.font?.lineHeight ?? 20
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(max(height, line), line * Self.mostLines))
    }

    final class TextView: UITextView {
        weak var coordinator: Coordinator?

        /// Not at once: the keyboard changes the layout, and in the middle of a view update SwiftUI never gets done with that.
        func followFocusSoon() {
            guard isBehind else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, isBehind, let coordinator else { return }
                coordinator.knownFocus = coordinator.parent.isFocused
                if coordinator.parent.isFocused { becomeFirstResponder() } else { resignFirstResponder() }
            }
        }

        private var isBehind: Bool {
            guard window != nil, let coordinator else { return false }
            return coordinator.parent.isFocused != coordinator.knownFocus
        }

        /// Focus is often asked for before there is a window.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            followFocusSoon()
        }

        override var keyCommands: [UIKeyCommand]? {
            var commands = [UIKeyCommand(title: "Send", action: #selector(send), input: "\r", modifierFlags: .command)]
            if coordinator?.parent.isCompleting == true {
                commands += [
                    UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(complete)),
                    UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(up)),
                    UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(down)),
                ]
            }
            commands.append(UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape)))
            commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
            return commands
        }

        @objc private func send() { _ = coordinator?.parent.onKey(.send) }
        @objc private func complete() { _ = coordinator?.parent.onKey(.complete) }
        @objc private func up() { _ = coordinator?.parent.onKey(.up) }
        @objc private func down() { _ = coordinator?.parent.onKey(.down) }
        @objc private func escape() { _ = coordinator?.parent.onKey(.escape) }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            let images = ComposerImage.onClipboard()
            if images.isEmpty { super.paste(sender) } else { coordinator?.parent.onPasteImages(images) }
        }
    }
}

extension ComposerTextView.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ view: UITextView) { changed(text: view.text, cursor: view.selectedRange.upperBound) }
    func textViewDidChangeSelection(_ view: UITextView) { changed(text: view.text, cursor: view.selectedRange.upperBound) }
    func textViewDidBeginEditing(_ view: UITextView) { focused(true) }
    func textViewDidEndEditing(_ view: UITextView) { focused(false) }
}
#endif
