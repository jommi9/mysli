import AppKit
import MysliCore
import SwiftUI

/// The main window: meetings on the left, the selected transcript on the
/// right, the record button on top of the list.
struct MainView: View {
    @Bindable var state: AppState

    var body: some View {
        NavigationSplitView {
            Sidebar(state: state)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            if let meeting = state.selectedMeeting {
                MeetingDetail(meeting: meeting, state: state)
                    .id(meeting.id)
            } else {
                EmptyDetail()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    state.showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings")
            }
        }
        .sheet(isPresented: $state.showingSettings) {
            SettingsView(
                model: SettingsModel.fromConfig(),
                recordingsRoot: state.recordingsRoot,
                onNotionReady: { state.onNotionReady() }
            ) {
                state.showingSettings = false
            }
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            RecordButton(state: state)
                .padding(12)
            if !state.allTags.isEmpty {
                TagFilter(state: state)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            List(selection: $state.selection) {
                ForEach(state.days, id: \.title) { day in
                    Section(day.title) {
                        ForEach(day.meetings) { meeting in
                            MeetingRow(meeting: meeting)
                                .tag(meeting.id as String?)
                        }
                    }
                }
            }
            .overlay {
                if state.meetings.isEmpty {
                    Text("No meetings yet")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Narrows the list to meetings with one tag.
private struct TagFilter: View {
    let state: AppState

    var body: some View {
        Picker(selection: Binding(get: { state.tagFilter }, set: { state.filter(byTag: $0) })) {
            Text("All meetings").tag(String?.none)
            Divider()
            ForEach(state.allTags, id: \.self) { tag in
                Text(tag).tag(String?.some(tag))
            }
        } label: {
            Label("Show", systemImage: "tag")
        }
        .pickerStyle(.menu)
        .frame(maxWidth: .infinity)
    }
}

/// Stop while recording; before that, two buttons, one per language, so
/// every recording starts with its language picked and is transcribed with
/// the right model.
private struct RecordButton: View {
    let state: AppState

    var body: some View {
        if state.isRecording {
            Button {
                state.onStopRecording()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "stop.fill")
                    Text("Stop · \(state.elapsed)")
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .keyboardShortcut("r", modifiers: .command)
            .help(state.recordingLanguage == .english
                  ? "Recording in English"
                  : "Recording in Finnish or another language (no live transcript)")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Start recording in")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                start("English", .english, key: "e")
                start("Finnish / other language", .other, key: "f")
            }
        }
    }

    private func start(_ title: String, _ language: TranscriptLanguage, key: KeyEquivalent) -> some View {
        Button {
            state.onStartRecording(language)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "record.circle")
                Text(title).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(key, modifiers: .command)
        .help(language == .english
              ? "Record a meeting in English (⌘E)"
              : "Record a meeting in Finnish, German, Swedish or another European language (⌘F). The transcript comes after the call; there's no live transcript.")
    }
}

private struct MeetingRow: View {
    let meeting: Meeting

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title)
                    .font(.headline)
                if !meeting.subtitle.isEmpty {
                    Text(meeting.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !meeting.labels.tags.isEmpty {
                    Text(meeting.labels.tags.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                }
            }
            Spacer()
            statusIcon
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var statusIcon: some View {
        switch meeting.status {
        case .recording:
            Image(systemName: "record.circle.fill").foregroundStyle(.red)
        case .transcribing:
            ProgressView().controlSize(.small)
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .exportFailed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .ready:
            EmptyView()
        }
    }
}

// MARK: - Detail

private struct EmptyDetail: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform")
                .font(.system(size: 36))
                .foregroundStyle(.tertiary)
            Text("Press Start recording when your call begins.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MeetingDetail: View {
    let meeting: Meeting
    let state: AppState

    var body: some View {
        let document = meeting.status == .ready || meeting.status == .exportFailed
            ? state.document(for: meeting) : nil
        VStack(alignment: .leading, spacing: 0) {
            header(document)
                .padding(20)
            Divider()
            if let document {
                TranscriptList(document: document)
            } else {
                placeholder
            }
        }
    }

    private func header(_ document: TranscriptDocument?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let when = meeting.started?.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
                ?? meeting.id
            TitleEditor(meeting: meeting, fallback: meeting.titleWithoutYours ?? when, state: state)
            Text(([meeting.isNamed ? when : nil,
                   meeting.details.isEmpty ? nil : meeting.details] as [String?])
                .compactMap { $0 }
                .joined(separator: " · "))
                .foregroundStyle(.secondary)
            PeopleEditor(meeting: meeting, state: state)
            TagEditor(meeting: meeting, state: state)
            if let document, document.speakers.contains(where: { $0.talk_seconds > 0 }) {
                TalkShareBar(speakers: document.speakers)
            }
            HStack {
                if document != nil {
                    // Read at click time: a new title or tags rewrite the file.
                    CopyButton(title: "Copy transcript") { state.document(for: meeting)?.markdown() }
                } else if meeting.status == .recording {
                    CopyButton(title: "Copy transcript so far") { state.liveText() }
                        .disabled(!state.liveAvailable)
                        .help("What's been said so far, ready to paste into an LLM")
                } else if meeting.hasLiveDraft {
                    CopyButton(title: "Copy live draft") { state.liveDraft(for: meeting) }
                        .help("The rough transcript made during the call, until the final one is ready")
                }
                if !meeting.destinations.isEmpty {
                    DestinationsMenu(meeting: meeting, state: state)
                }
                if meeting.transcribed {
                    RedoMenu(meeting: meeting, current: document.map { TranscriptLanguage.of(model: $0.engine.model) },
                             state: state)
                }
                if meeting.status == .exportFailed {
                    Label("Export failed, retries on next launch", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
            }
            .controlSize(.small)
            StorageInfo(meeting: meeting)
        }
    }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: 10) {
            switch meeting.status {
            case .recording:
                Text("Recording…").font(.headline)
                Button("Show live transcript") { state.onShowLive() }
            case .transcribing:
                ProgressView()
                Text("Transcribing, usually under a minute.").foregroundStyle(.secondary)
            case .waiting:
                Text("Waiting to be transcribed.").foregroundStyle(.secondary)
            case .ready, .exportFailed:
                Text("This transcript was made by an older version.\nUse Redo transcript above to make it again.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The meeting's title with a pencil to rename it. Saving it empty goes
/// back to the calendar event's title, the one made from the transcript,
/// or the time.
private struct TitleEditor: View {
    let meeting: Meeting
    let fallback: String
    let state: AppState
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        if editing {
            VStack(alignment: .leading, spacing: 4) {
                TextField(fallback, text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.title2.weight(.semibold))
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused { commit() }
                    }
                    .task { focused = true }
                Text("Return saves · empty uses \u{201C}\(fallback)\u{201D} · Esc cancels")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(meeting.labels.title ?? fallback)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                Button {
                    draft = meeting.labels.title ?? meeting.titleWithoutYours ?? ""
                    editing = true
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Rename this meeting")
            }
        }
    }

    private func commit() {
        guard editing else { return }
        editing = false
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // Saving the calendar or suggested title unchanged isn't a title of
        // your own.
        if meeting.labels.title == nil, text == meeting.titleWithoutYours { return }
        state.setTitle(text, for: meeting)
    }
}

/// The meeting's tags as removable chips, plus a field to add one: type a
/// new tag, or pick one used on other meetings.
private struct TagEditor: View {
    let meeting: Meeting
    let state: AppState
    @State private var draft = ""

    var body: some View {
        let suggestions = state.allTags.filter { tag in
            !meeting.labels.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
        FlowLayout(spacing: 6) {
            ForEach(meeting.labels.tags, id: \.self) { tag in
                HStack(spacing: 4) {
                    Text(tag)
                    Button {
                        state.removeTag(tag, from: meeting)
                    } label: {
                        Image(systemName: "xmark").font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.borderless)
                    .help("Remove \u{201C}\(tag)\u{201D}")
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            }
            HStack(spacing: 4) {
                Image(systemName: "tag").foregroundStyle(.secondary)
                TextField("Add label", text: $draft)
                    .textFieldStyle(.plain)
                    .frame(width: 92)
                    .onSubmit { add(draft) }
                if !suggestions.isEmpty {
                    Menu {
                        ForEach(suggestions, id: \.self) { tag in
                            Button(tag) { add(tag) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Labels on other meetings")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .overlay(Capsule().strokeBorder(.quaternary))
        }
        .font(.callout)
    }

    private func add(_ tag: String) {
        state.addTag(tag, to: meeting)
        draft = ""
    }
}

/// Who was on the call: the people you named, each removable, and a field
/// to add one, typed or picked from earlier calls. One name replaces "Them"
/// in the transcript; until you name anyone, the invite's guests show.
private struct PeopleEditor: View {
    let meeting: Meeting
    let state: AppState
    @State private var draft = ""

    var body: some View {
        let named = meeting.labels.participants
        let suggestions = state.allPeople.filter { person in
            !named.contains { $0.caseInsensitiveCompare(person) == .orderedSame }
        }
        FlowLayout(spacing: 6) {
            Image(systemName: "person.2")
                .foregroundStyle(.secondary)
                .padding(.vertical, 3)
            if named.isEmpty, !meeting.calendarGuests.isEmpty {
                Text(meeting.calendarGuests.joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 3)
                    .help("Guests on the calendar invite")
            }
            ForEach(named, id: \.self) { person in
                HStack(spacing: 4) {
                    Text(person)
                    Button {
                        state.removeParticipant(person, from: meeting)
                    } label: {
                        Image(systemName: "xmark").font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.borderless)
                    .help("Remove \u{201C}\(person)\u{201D}")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            HStack(spacing: 4) {
                TextField(named.isEmpty ? "Who was on the call?" : "Add person", text: $draft)
                    .textFieldStyle(.plain)
                    .frame(width: named.isEmpty ? 140 : 92)
                    .onSubmit { add(draft) }
                if !suggestions.isEmpty {
                    Menu {
                        ForEach(suggestions.prefix(20), id: \.self) { person in
                            Button(person) { add(person) }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("People from earlier calls")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .overlay(Capsule().strokeBorder(.quaternary))
            .help("One name replaces \u{201C}Them\u{201D} in the transcript")
        }
        .font(.callout)
    }

    private func add(_ person: String) {
        state.addParticipant(person, to: meeting)
        draft = ""
    }
}

/// Where the meeting is stored: its folder on this Mac and every finished
/// export, each clickable.
private struct StorageInfo: View {
    let meeting: Meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(icon: "internaldrive", place: "This Mac", text: Self.tilde(meeting.dir.path),
                help: "Show in Finder") {
                let transcript = meeting.dir.appendingPathComponent("transcript.md")
                Self.reveal(FileManager.default.fileExists(atPath: transcript.path) ? transcript : meeting.dir)
            }
            ForEach(meeting.destinations.filter { $0.location != nil }) { destination in
                let location = destination.location ?? ""
                if location.hasPrefix("http"), let url = URL(string: location) {
                    row(icon: "link", place: destination.name, text: location, help: "Open in Notion") {
                        NSWorkspace.shared.open(url)
                    }
                } else if location.hasPrefix("/") {
                    row(icon: "folder", place: destination.name, text: Self.tilde(location),
                        help: "Show in Finder") {
                        Self.reveal(URL(fileURLWithPath: location))
                    }
                } else {
                    row(icon: "link", place: destination.name, text: location, help: nil, action: nil)
                }
            }
        }
        .font(.callout)
    }

    private func row(icon: String, place: String, text: String, help: String?,
                     action: (() -> Void)?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.tertiary)
                .frame(width: 16)
            Text(place)
                .foregroundStyle(.secondary)
            if let action {
                Button(action: action) {
                    Text(text).lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.link)
                .help(help ?? "")
            } else {
                Text(text).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
        }
    }

    private static func tilde(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// Lays children out left to right, wrapping onto new rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Transcribe the meeting again: in English (the most accurate model for
/// it) or in another language, for a call that came out as nonsense because
/// it wasn't in English.
private struct RedoMenu: View {
    let meeting: Meeting
    let current: TranscriptLanguage?
    let state: AppState

    var body: some View {
        Menu {
            Section("Transcribe again") {
                item("In English", .english)
                item("In another language (Finnish, German, Swedish…)", .other)
            }
        } label: {
            Label("Redo transcript", systemImage: "arrow.clockwise")
        }
        .fixedSize()
        .help("Make the transcript again from the recording, e.g. when the call wasn't in English")
    }

    @ViewBuilder private func item(_ title: String, _ language: TranscriptLanguage) -> some View {
        Button {
            state.redo(meeting, in: language)
        } label: {
            if current == language {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// Copies text and says so for a moment.
private struct CopyButton: View {
    let title: String
    let text: () -> String?
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc") {
            guard let text = text() else { return }
            Clipboard.copy(text)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }
}

/// Where this meeting's transcript goes: every configured export
/// destination, switchable for this meeting alone, with how its export went.
private struct DestinationsMenu: View {
    let meeting: Meeting
    let state: AppState

    var body: some View {
        Menu {
            Section("Send this meeting to") {
                ForEach(meeting.destinations) { destination in
                    Toggle(isOn: Binding(
                        get: { destination.isOn },
                        set: { state.setDestination(destination.id, enabled: $0, for: meeting) }
                    )) {
                        Text(itemTitle(destination))
                    }
                    // Already out there; switching it off wouldn't take it back.
                    .disabled(destination.status == .done)
                }
            }
            if meeting.transcribed, meeting.destinations.contains(where: needsSending) {
                Divider()
                Button("Export now") { state.onExport(meeting.dir) }
            }
        } label: {
            Label(summary, systemImage: "square.and.arrow.up")
        }
        .fixedSize()
        .help(meeting.destinations.map { "\($0.name): \($0.detail)" }.joined(separator: "\n"))
    }

    private var summary: String {
        let on = meeting.destinations.filter(\.isOn).map(\.name)
        if on.isEmpty { return "Not exported" }
        return on.count > 2 ? "Export: \(on.count) places" : "Export: " + on.joined(separator: ", ")
    }

    private func itemTitle(_ destination: Exporter.Destination) -> String {
        switch destination.status {
        case .done: return "\(destination.name) · exported"
        case .failed: return "\(destination.name) · failed, retries on next launch"
        case .pending where meeting.transcribed: return "\(destination.name) · not sent yet"
        case .pending, .off: return destination.name
        }
    }

    private func needsSending(_ destination: Exporter.Destination) -> Bool {
        switch destination.status {
        case .pending, .failed: return true
        case .done, .off: return false
        }
    }
}

private struct TalkShareBar: View {
    let speakers: [TranscriptDocument.Speaker]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(speakers, id: \.id) { speaker in
                        Rectangle()
                            .fill(SpeakerStyle.color(speaker.id))
                            .frame(width: max(2, geo.size.width * speaker.talk_share))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 6)
            HStack(spacing: 14) {
                ForEach(speakers, id: \.id) { speaker in
                    HStack(spacing: 5) {
                        Circle().fill(SpeakerStyle.color(speaker.id)).frame(width: 7, height: 7)
                        Text("\(speaker.label) \(Int((speaker.talk_share * 100).rounded()))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: 360)
    }
}

private struct TranscriptList: View {
    let document: TranscriptDocument

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(document.turns(), id: \.segmentIDs) { turn in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(TranscriptDocument.clock(turn.start_ms))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(document.label(for: turn.speaker))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(SpeakerStyle.color(turn.speaker))
                            Text(turn.text)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
        }
    }
}

enum SpeakerStyle {
    static func color(_ speaker: String) -> Color {
        speaker == "me" ? .blue : .orange
    }
}
