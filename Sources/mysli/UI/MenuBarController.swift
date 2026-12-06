import AppKit

/// Status bar item in the top-right of the menu bar. Shows recording state at
/// a glance and provides the only persistent control surface for the daemon
/// (since we run as `.accessory` — no dock icon, no main window).
@MainActor
final class MenuBarController {
    private let statusItem: NSStatusItem
    private let stateLabel: NSMenuItem
    private let transcriptionLabel: NSMenuItem
    private let startEnglishItem: NSMenuItem
    private let startOtherItem: NSMenuItem
    private let stopItem: NSMenuItem
    private let copyLiveItem: NSMenuItem
    private let askWhoItem: NSMenuItem

    var onStart: ((TranscriptLanguage) -> Void)?
    var onStop: (() -> Void)?
    var onCopyLive: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onShowLive: (() -> Void)?
    var onAskWho: (() -> Void)?
    var onOpenWindow: (() -> Void)?
    var onQuit: (() -> Void)?

    init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let menu = NSMenu()
        menu.autoenablesItems = false

        stateLabel = NSMenuItem(title: "idle", action: nil, keyEquivalent: "")
        stateLabel.isEnabled = false
        menu.addItem(stateLabel)

        transcriptionLabel = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        transcriptionLabel.isEnabled = false
        transcriptionLabel.isHidden = true
        menu.addItem(transcriptionLabel)

        menu.addItem(.separator())

        // Starting asks for the meeting's language: one item per choice.
        startEnglishItem = NSMenuItem(
            title: "Record in English",
            action: #selector(startEnglishClicked),
            keyEquivalent: "e"
        )
        menu.addItem(startEnglishItem)
        startOtherItem = NSMenuItem(
            title: "Record in Finnish or another language",
            action: #selector(startOtherClicked),
            keyEquivalent: "f"
        )
        menu.addItem(startOtherItem)
        stopItem = NSMenuItem(
            title: "Stop recording",
            action: #selector(stopClicked),
            keyEquivalent: "r"
        )
        stopItem.isHidden = true
        menu.addItem(stopItem)

        askWhoItem = NSMenuItem(
            title: "Who's on this call…",
            action: #selector(askWhoClicked),
            keyEquivalent: "p"
        )
        askWhoItem.isHidden = true
        menu.addItem(askWhoItem)

        let openWindow = NSMenuItem(
            title: "Open mysli…",
            action: #selector(openWindowClicked),
            keyEquivalent: "m"
        )
        menu.addItem(openWindow)

        let showLive = NSMenuItem(
            title: "Show live transcript",
            action: #selector(showLiveClicked),
            keyEquivalent: "l"
        )
        menu.addItem(showLive)

        copyLiveItem = NSMenuItem(
            title: "Copy transcript so far",
            action: #selector(copyLiveClicked),
            keyEquivalent: "c"
        )
        copyLiveItem.isEnabled = false
        menu.addItem(copyLiveItem)

        let openFolder = NSMenuItem(
            title: "Open recordings folder",
            action: #selector(openFolderClicked),
            keyEquivalent: "o"
        )
        menu.addItem(openFolder)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit mysli",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        menu.addItem(quit)

        for item in [startEnglishItem, startOtherItem, stopItem, askWhoItem, openWindow, showLive, copyLiveItem, openFolder, quit] {
            item.target = self
        }

        statusItem.menu = menu

        if let button = statusItem.button {
            let image = Self.featherImage()
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeft
        }
    }

    /// Reflect recording state in the icon tint and menu item titles. The
    /// menu bar shows only the feather (red while recording); the elapsed
    /// counter lives in the menu's state label. Call once a second while
    /// recording.
    func update(recording: Bool, elapsed: String?) {
        stateLabel.title = recording ? "● recording · \(elapsed ?? "0:00")" : "idle"
        startEnglishItem.isHidden = recording
        startOtherItem.isHidden = recording
        stopItem.isHidden = !recording
        askWhoItem.isHidden = !recording
        statusItem.button?.contentTintColor = recording ? .systemRed : nil
    }

    /// Whether a live transcript is running that "Copy transcript so far"
    /// can copy.
    func setCanCopyLive(_ enabled: Bool) {
        copyLiveItem.isEnabled = enabled
    }

    /// Show transcription progress/failure as a second status line in the
    /// menu; nil hides it. Independent of recording state — a new recording
    /// can run while the last one transcribes.
    func updateTranscription(_ text: String?) {
        transcriptionLabel.title = text ?? ""
        transcriptionLabel.isHidden = text == nil
    }

    // Inlined Lucide feather SVG. Keeping it in source means the executable
    // has no separate resource bundle to install alongside it — true
    // single-binary.
    private static let featherSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" \
    viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" \
    stroke-linecap="round" stroke-linejoin="round">\
    <path d="M12.67 19a2 2 0 0 0 1.416-.588l6.154-6.172a6 6 0 0 0-8.49-8.49L5.586 9.914A2 2 0 0 0 5 11.328V18a1 1 0 0 0 1 1z"/>\
    <path d="M16 8 2 22"/>\
    <path d="M17.5 15H9"/>\
    </svg>
    """

    private static func featherImage() -> NSImage? {
        guard let data = featherSVG.data(using: .utf8),
              let image = NSImage(data: data)
        else { return nil }
        // Menu-bar status icons are nominally 18pt tall; size the SVG to match.
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    @objc private func startEnglishClicked() { onStart?(.english) }
    @objc private func startOtherClicked() { onStart?(.other) }
    @objc private func stopClicked() { onStop?() }
    @objc private func openWindowClicked() { onOpenWindow?() }
    @objc private func showLiveClicked() { onShowLive?() }
    @objc private func askWhoClicked() { onAskWho?() }
    @objc private func copyLiveClicked() { onCopyLive?() }
    @objc private func openFolderClicked() { onOpenFolder?() }
    @objc private func quitClicked() { onQuit?() }
}
