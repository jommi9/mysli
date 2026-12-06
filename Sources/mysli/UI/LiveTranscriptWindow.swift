import AppKit

/// Floating panel showing the live transcript. Non-activating, so opening it
/// never pulls focus from the call, and excluded from screen capture, so it
/// stays off screen shares and recordings of your screen.
@MainActor
final class LiveTranscriptWindow {
    private var panel: NSPanel?
    private var scrollView: NSScrollView?
    private var textView: NSTextView?
    private var copyButton: NSButton?
    private var transcript: LiveTranscript?
    private var copiedReset: Task<Void, Never>?

    private static let copyTitle = "Copy transcript so far"

    /// The panel, created if needed (UI snapshots).
    var window: NSPanel { panel ?? makePanel() }

    /// Point the window at a new recording's transcript.
    func attach(_ transcript: LiveTranscript) {
        self.transcript?.onChange = nil
        self.transcript = transcript
        transcript.onChange = { [weak self] in self?.render() }
        render()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        render()
        panel.orderFrontRegardless()
    }

    // MARK: -

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 520),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Live transcript"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setFrameAutosaveName("mysli.live-transcript")
        if !panel.setFrameUsingName("mysli.live-transcript") {
            panel.center()
        }

        let scrollView = NSTextView.scrollableTextView()
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = true
            textView.backgroundColor = .textBackgroundColor
            textView.textContainerInset = NSSize(width: 8, height: 10)
            self.textView = textView
        }

        // A bar under the text: copy everything said so far, to paste into
        // an LLM and ask about the call while it's still going.
        let separator = NSBox()
        separator.boxType = .separator
        let copyButton = NSButton(title: Self.copyTitle, target: self, action: #selector(copyClicked))
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyButton.imagePosition = .imageLeading
        copyButton.controlSize = .small
        copyButton.bezelStyle = .push
        copyButton.toolTip = "Copies the live transcript as Markdown, ready to paste into an LLM"

        let content = NSView()
        for view in [scrollView, separator, copyButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            separator.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            copyButton.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 7),
            copyButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            copyButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
        panel.contentView = content

        self.panel = panel
        self.scrollView = scrollView
        self.copyButton = copyButton
        return panel
    }

    @objc private func copyClicked() {
        guard let transcript else { return }
        Clipboard.copy(transcript.clipboardText())
        copyButton?.title = "Copied"
        copyButton?.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
        copiedReset?.cancel()
        copiedReset = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.copyButton?.title = Self.copyTitle
            self?.copyButton?.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        }
    }

    private func render() {
        copyButton?.isEnabled = transcript != nil
        guard let textView, let scrollView, let storage = textView.textStorage else { return }

        let wasAtBottom = scrollView.documentVisibleRect.maxY >= textView.bounds.maxY - 40
        storage.setAttributedString(Self.attributed(transcript))
        if wasAtBottom {
            textView.scrollToEndOfDocument(nil)
        }
    }

    private static let body = NSFont.systemFont(ofSize: 13)
    private static let bold = NSFont.boldSystemFont(ofSize: 13)
    private static let mono = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    private static func color(_ speaker: LiveTranscript.Speaker) -> NSColor {
        speaker == .me ? .systemBlue : .systemOrange
    }

    private static func attributed(_ transcript: LiveTranscript?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ text: String, _ font: NSFont, _ color: NSColor) {
            out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }

        guard let transcript else {
            add("No recording yet.", body, .secondaryLabelColor)
            return out
        }
        if let status = transcript.status {
            add(status + "\n\n", body, .secondaryLabelColor)
        }
        for line in transcript.lines {
            add("\(transcript.timestamp(line.startedAt))  ", mono, .tertiaryLabelColor)
            add("\(transcript.label(line.speaker)): ", bold, color(line.speaker))
            add(line.text + "\n", body, .labelColor)
        }

        let partials: [(LiveTranscript.Speaker, String?)] = [
            (.them, transcript.partials[.them]),
            (.me, transcript.visibleMicPartial),
        ]
        for case let (speaker, text?) in partials where !text.isEmpty {
            add("\(transcript.label(speaker)): ", bold, color(speaker).withAlphaComponent(0.6))
            add(text + "…\n", body, .secondaryLabelColor)
        }

        if out.length == 0 {
            add("Listening…", body, .secondaryLabelColor)
        }
        return out
    }
}
