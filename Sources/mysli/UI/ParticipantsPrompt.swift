import AppKit
import MysliCore
import SwiftUI

/// "Who's on this call?", asked in a small floating panel when a recording
/// starts and the calendar doesn't say. Like the live panel it doesn't
/// bring mysli's window up over the call and stays off screen shares.
@MainActor
final class ParticipantsPrompt {
    private var panel: NSPanel?

    /// The panel, created if needed (UI snapshots).
    var window: NSPanel { panel ?? makePanel() }

    /// Ask about the recording in `dir`. `suggestions` are people from
    /// earlier calls, most recent first; `onSave` gets the names.
    func ask(
        current: [String],
        suggestions: [String],
        onSave: @escaping ([String]) -> Void
    ) {
        let panel = self.panel ?? makePanel()
        let model = PromptModel(names: current, suggestions: suggestions)
        panel.contentViewController = NSHostingController(rootView: PromptView(
            model: model,
            save: { [weak self] names in
                onSave(names)
                self?.close()
            },
            skip: { [weak self] in self?.close() }
        ))
        panel.setContentSize(panel.contentViewController?.view.fittingSize ?? NSSize(width: 380, height: 200))
        place(panel)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 200),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Who's on this call?"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel
        return panel
    }

    /// Top right, under the menu bar, where notifications appear.
    private func place(_ panel: NSPanel) {
        guard let screen = NSScreen.main?.visibleFrame else { panel.center(); return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 16))
    }
}

@MainActor
@Observable
final class PromptModel {
    var names: [String]
    var draft = ""
    let suggestions: [String]

    init(names: [String], suggestions: [String]) {
        self.names = names
        self.suggestions = suggestions
    }

    var unusedSuggestions: [String] {
        suggestions.filter { s in !names.contains { $0.caseInsensitiveCompare(s) == .orderedSame } }
    }

    /// Commas separate several people typed at once.
    func addDraft() {
        add(draft.split(separator: ",").map(String.init))
        draft = ""
    }

    func add(_ new: [String]) {
        names = MeetingLabels.cleanNames(names + new)
    }

    func remove(_ name: String) {
        names.removeAll { $0 == name }
    }

    /// What's listed plus whatever is still in the field.
    var answer: [String] {
        MeetingLabels.cleanNames(names + draft.split(separator: ",").map(String.init))
    }
}

private struct PromptView: View {
    @Bindable var model: PromptModel
    let save: ([String]) -> Void
    let skip: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "person.2.fill")
                    .foregroundStyle(.tint)
                Text("Who's on this call?")
                    .font(.headline)
            }
            Text("One name replaces \u{201C}Them\u{201D} in the transcript, and the meeting is named after who it was with.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !model.names.isEmpty {
                ChipRow(items: model.names, removable: true) { model.remove($0) }
            }
            TextField(model.names.isEmpty ? "Name, then Return" : "Anyone else?", text: $model.draft)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    if model.draft.trimmingCharacters(in: .whitespaces).isEmpty {
                        save(model.answer)
                    } else {
                        model.addDraft()
                    }
                }
                .onExitCommand(perform: skip)

            let recent = Array(model.unusedSuggestions.prefix(6))
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ChipRow(items: recent, removable: false) { model.add([$0]) }
                }
            }

            HStack {
                Spacer()
                Button("Skip", action: skip)
                Button("Done") { save(model.answer) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.answer.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 26)
        .padding(.bottom, 14)
        .frame(width: 380)
        .task { focused = true }
    }
}

/// Names as capsules: removable ones with an ×, suggestions as buttons.
private struct ChipRow: View {
    let items: [String]
    let removable: Bool
    let action: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.self) { item in
                Button {
                    action(item)
                } label: {
                    HStack(spacing: 4) {
                        Text(item)
                        Image(systemName: removable ? "xmark" : "plus")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(removable ? 0.1 : 0.05)))
                }
                .buttonStyle(.plain)
                .help(removable ? "Remove \u{201C}\(item)\u{201D}" : "Add \u{201C}\(item)\u{201D}")
            }
        }
        .font(.callout)
    }
}
