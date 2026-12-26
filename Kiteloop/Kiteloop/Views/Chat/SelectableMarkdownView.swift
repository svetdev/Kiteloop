import AppKit
import Highlightr
import KiteloopCore
import SwiftUI

struct SelectableMarkdownView: NSViewRepresentable {
    let markdown: String
    /// Set in the terminal look: every run of the rendered reply is monospaced.
    var monospaced = false
    /// Set on the reply a turn is still writing: a code block it has not
    /// closed yet is drawn plain until it is, or until the stream ends.
    var isStreaming = false
    /// Set on a chat row's reply: the text's right-click menu offers Branch from Here.
    var onBranchFromHere: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SelectableTextHost {
        let host = SelectableTextHost()
        context.coordinator.host = host
        host.onBranchFromHere = onBranchFromHere
        host.setContent(rendered(by: context.coordinator))
        return host
    }

    func updateNSView(_ host: SelectableTextHost, context: Context) {
        host.onBranchFromHere = onBranchFromHere
        if context.coordinator.last != input {
            host.setContent(rendered(by: context.coordinator))
        }
    }

    /// Everything the rendered text depends on.
    struct Input: Equatable {
        let markdown: String
        let isDark: Bool
        let monospaced: Bool
        let isStreaming: Bool
    }

    private var input: Input {
        Input(markdown: markdown, isDark: colorScheme == .dark, monospaced: monospaced, isStreaming: isStreaming)
    }

    private func rendered(by coordinator: Coordinator) -> NSAttributedString {
        coordinator.last = input
        return MainThreadWork.shared.measure("markdown render", size: markdown.utf8.count) {
            let text = MarkdownRenderer.render(markdown, isDark: colorScheme == .dark,
                                               cache: coordinator.blocks, isStreaming: isStreaming)
            return monospaced ? TerminalStyle.monospaced(text) : text
        }
    }

    class Coordinator {
        weak var host: SelectableTextHost?
        var last: Input?
        /// Kept across updates, which is the point of it: a chunk renders the
        /// block it landed in and takes the rest from here.
        let blocks = MarkdownRenderer.BlockCache()
    }

}

// MARK: - Replacing only what changed

extension NSAttributedString {
    /// How many UTF-16 units `self` and `other` share from the start, text and
    /// attributes both, ending on a whole character of each.
    func commonPrefixLength(with other: NSAttributedString) -> Int {
        let mine = string as NSString, theirs = other.string as NSString
        var shared = (mine.commonPrefix(with: theirs as String, options: .literal) as NSString).length
        for text in [mine, theirs] where shared < text.length {
            shared = min(shared, text.rangeOfComposedCharacterSequence(at: shared).location)
        }
        var index = 0
        while index < shared {
            var myRun = NSRange(), theirRun = NSRange()
            let myAttributes = attributes(at: index, effectiveRange: &myRun) as NSDictionary
            guard myAttributes.isEqual(to: other.attributes(at: index, effectiveRange: &theirRun)) else { return index }
            index = min(NSMaxRange(myRun), NSMaxRange(theirRun))
        }
        return shared
    }
}

extension NSTextStorage {
    /// Makes the storage read as `text` by replacing only what follows the
    /// part the two already share, and says whether anything changed.
    ///
    /// `setAttributedString` throws away the layout of everything, so a reply
    /// that grew by a line was laid out again from its first character on
    /// every chunk. An edit at the tail leaves the layout above it standing.
    ///
    /// `text` is put through `fixAttributes` first. A storage fixes what it
    /// holds — one paragraph style to a paragraph, a font that has the glyph —
    /// so text that is not already fixed never matches what the storage made
    /// of it last time, and the storage widens an edit of unfixed text to
    /// everything it has to fix: measured on a 21,000-character reply, the
    /// edit for one appended line came back as the whole reply.
    @discardableResult
    func setKeepingCommonPrefix(_ unfixed: NSAttributedString) -> Bool {
        let text = NSMutableAttributedString(attributedString: unfixed)
        text.fixAttributes(in: NSRange(location: 0, length: text.length))
        let shared = commonPrefixLength(with: text)
        guard shared < length || shared < text.length else { return false }
        beginEditing()
        replaceCharacters(in: NSRange(location: shared, length: length - shared),
                          with: text.attributedSubstring(from: NSRange(location: shared, length: text.length - shared)))
        endEditing()
        return true
    }
}

// MARK: - NSView host that auto-sizes its height

final class NonScrollingTextView: NSTextView {
    /// Branches the conversation at this text's message; nil leaves the menu without it.
    var onBranchFromHere: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    /// Right-clicking inside a rendered code block adds "Copy Code" on top of the
    /// default menu, and a chat reply adds "Branch from Here" below it.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = addingBranchFromHere(to: super.menu(for: event))
        var point = convert(event.locationInWindow, from: nil)
        point.x -= textContainerOrigin.x
        point.y -= textContainerOrigin.y
        guard let layoutManager, let textContainer, let storage = textStorage else { return menu }
        let index = layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        guard let code = MarkdownRenderer.codeBlock(in: storage, at: index) else { return menu }
        let item = NSMenuItem(title: "Copy Code", action: #selector(copyCode(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = code
        let result = menu ?? NSMenu()
        result.insertItem(item, at: 0)
        if result.items.count > 1 { result.insertItem(.separator(), at: 1) }
        return result
    }

    private func addingBranchFromHere(to menu: NSMenu?) -> NSMenu? {
        guard onBranchFromHere != nil else { return menu }
        let item = NSMenuItem(title: "Branch from Here", action: #selector(branchFromHere(_:)), keyEquivalent: "")
        item.target = self
        let result = menu ?? NSMenu()
        result.insertItem(item, at: 0)
        if result.items.count > 1 { result.insertItem(.separator(), at: 1) }
        return result
    }

    @objc private func branchFromHere(_ sender: NSMenuItem) {
        onBranchFromHere?()
    }

    @objc private func copyCode(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
    }
}

final class SelectableTextHost: NSView {
    private let textView: NonScrollingTextView
    private let textContainer: NSTextContainer
    private let layoutManager: NSLayoutManager
    private let textStorage: NSTextStorage

    var onBranchFromHere: (() -> Void)? {
        get { textView.onBranchFromHere }
        set { textView.onBranchFromHere = newValue }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if bounds.contains(local) {
            return textView
        }
        return nil
    }

    /// Bumped whenever the text changes, so a measured height is known to be
    /// of the text as it stands.
    private var contentVersion = 0
    /// The height last measured, and the width and text it was measured for.
    private var measured: (width: CGFloat, version: Int, height: CGFloat)?
    /// How many times the text was laid out to measure it — for a test to
    /// assert that asking again costs nothing.
    private(set) var measurementCount = 0

    func setContent(_ attributedString: NSAttributedString) {
        guard textStorage.setKeepingCommonPrefix(attributedString) else { return }
        contentVersion += 1
        invalidateIntrinsicContentSize()
    }

    /// What the host shows, for a test to read.
    var content: NSAttributedString { NSAttributedString(attributedString: textStorage) }

    override func layout() {
        super.layout()
        textView.frame = bounds
        // Only a width the height was not measured at is news: invalidating on
        // every pass had each pass lay the whole text out again.
        if measured?.width != bounds.width { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
        guard bounds.width > 0 else { return NSSize(width: NSView.noIntrinsicMetric, height: 20) }
        if let measured, measured.width == bounds.width, measured.version == contentVersion {
            return NSSize(width: NSView.noIntrinsicMetric, height: measured.height)
        }
        let height = MainThreadWork.shared.measure("text layout", size: textStorage.length) { () -> CGFloat in
            textContainer.size = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: textContainer)
            return ceil(layoutManager.usedRect(for: textContainer).height) + 2
        }
        measurementCount += 1
        measured = (bounds.width, contentVersion, height)
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        invalidateIntrinsicContentSize()
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        invalidateIntrinsicContentSize()
    }

    override init(frame: NSRect) {
        textStorage = NSTextStorage()
        layoutManager = NSLayoutManager()
        textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        textView = NonScrollingTextView(frame: .zero, textContainer: textContainer)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .cursor: NSCursor.pointingHand
        ]

        super.init(frame: frame)
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
