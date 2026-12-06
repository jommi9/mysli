import AppKit
import Foundation
import MysliCore
import Observation

/// One recording as the main window lists it. Built from meta.json and file
/// presence only; the transcript itself loads when the meeting is opened.
struct Meeting: Identifiable, Equatable {
    enum Status: Equatable {
        case recording
        case transcribing
        case waiting
        case ready
        case exportFailed
    }

    let id: String
    let dir: URL
    let started: Date?
    let durationSeconds: Int?
    var status: Status
    /// Title of the matched calendar event, if any.
    var calendarTitle: String? = nil
    /// The invite's guests other than you.
    var calendarGuests: [String] = []
    /// Your title and tags (labels.json).
    var labels = MeetingLabels()
    /// Configured export destinations with this meeting's choice for each.
    var destinations: [Exporter.Destination] = []
    /// live.md exists: the draft made during the call, copyable until the
    /// final transcript replaces it.
    var hasLiveDraft = false

    var transcribed: Bool { status == .ready || status == .exportFailed }

    var time: String {
        started?.formatted(date: .omitted, time: .shortened) ?? id
    }

    var title: String {
        labels.resolvedTitle(calendarTitle: calendarTitle) ?? time
    }

    /// The title it goes back to when yours is cleared: the calendar's, the
    /// one made from the transcript, who it was with, or nil for the time.
    var titleWithoutYours: String? {
        var labels = labels
        labels.setTitle(nil)
        return labels.resolvedTitle(calendarTitle: calendarTitle)
    }

    /// Named by you, the calendar or the transcript, rather than just by
    /// its time.
    var isNamed: Bool {
        labels.resolvedTitle(calendarTitle: calendarTitle) != nil
    }

    /// Length and, unless done, where it is in the pipeline.
    var details: String {
        var parts: [String] = []
        if let durationSeconds {
            parts.append("\(max(1, Int((Double(durationSeconds) / 60).rounded()))) min")
        }
        switch status {
        case .recording: parts.append("recording")
        case .transcribing: parts.append("transcribing…")
        case .waiting: parts.append("not transcribed yet")
        case .exportFailed: parts.append("export failed")
        case .ready: break
        }
        return parts.joined(separator: " · ")
    }

    /// Second line in the list: the time when the title is the event name.
    var subtitle: String {
        ([isNamed ? time : nil, details.isEmpty ? nil : details] as [String?])
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// State behind the main window. The AppController pushes recording and
/// transcription changes in; the window reads meetings from disk on refresh.
@MainActor
@Observable
final class AppState {
    let recordingsRoot: URL

    var isRecording = false
    /// The language picked for the current recording.
    var recordingLanguage: TranscriptLanguage = .english
    var elapsed = "0:00"
    /// Session folder currently being recorded / transcribed.
    var recordingSession: String?
    var transcribingSession: String?

    var meetings: [Meeting] = []
    var selection: String?
    var showingSettings = false
    /// A live transcript is running for the current recording.
    var liveAvailable = false
    /// Show only meetings with this tag; nil shows all.
    private(set) var tagFilter: String?

    /// Start recording a meeting held in this language.
    @ObservationIgnored var onStartRecording: (TranscriptLanguage) -> Void = { _ in }
    @ObservationIgnored var onStopRecording: () -> Void = {}
    /// Notion accepted a new key: send failed exports again.
    @ObservationIgnored var onNotionReady: () -> Void = {}
    @ObservationIgnored var onShowLive: () -> Void = {}
    /// The current recording's live transcript for the clipboard, if any.
    @ObservationIgnored var liveText: () -> String? = { nil }
    /// Send a transcribed meeting to its destinations that don't have it yet.
    @ObservationIgnored var onExport: (URL) -> Void = { _ in }
    /// Transcribe a meeting again, in English or another language.
    @ObservationIgnored var onRedo: (URL, TranscriptLanguage) -> Void = { _, _ in }
    /// A meeting's title or tags changed: update its transcript and exports,
    /// then call back so the window reloads it.
    @ObservationIgnored var onRelabel: (URL, @escaping @MainActor () -> Void) -> Void = { _, done in done() }
    @ObservationIgnored private var documents: [String: TranscriptDocument] = [:]

    init(recordingsRoot: URL) {
        self.recordingsRoot = recordingsRoot
    }

    var selectedMeeting: Meeting? {
        meetings.first { $0.id == selection }
    }

    /// Everyone you've had a call with, most recent first: the people you
    /// named and the guests of calendar invites.
    var allPeople: [String] {
        let recent = meetings.sorted { ($0.started ?? .distantPast) > ($1.started ?? .distantPast) }
        return MeetingLabels.cleanNames(recent.flatMap { $0.labels.participants + $0.calendarGuests })
    }

    /// Every tag in use, A to Z.
    var allTags: [String] {
        MeetingLabels.cleanTags(meetings.flatMap(\.labels.tags))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The meetings the list shows: all, or those with the chosen tag.
    var visibleMeetings: [Meeting] {
        guard let tagFilter else { return meetings }
        return meetings.filter { m in m.labels.tags.contains { $0.caseInsensitiveCompare(tagFilter) == .orderedSame } }
    }

    func filter(byTag tag: String?) {
        tagFilter = tag
        if let selection, visibleMeetings.contains(where: { $0.id == selection }) { return }
        selection = days.first?.meetings.first?.id
    }

    /// Meetings grouped by calendar day, newest first.
    var days: [(title: String, meetings: [Meeting])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: visibleMeetings) { m in
            m.started.map { calendar.startOfDay(for: $0) } ?? .distantPast
        }
        return groups.keys.sorted(by: >).map { day in
            let title: String
            if day == .distantPast { title = "Unknown date" }
            else if calendar.isDateInToday(day) { title = "Today" }
            else if calendar.isDateInYesterday(day) { title = "Yesterday" }
            else { title = day.formatted(date: .abbreviated, time: .omitted) }
            let items = groups[day, default: []].sorted { ($0.started ?? .distantPast) > ($1.started ?? .distantPast) }
            return (title, items)
        }
    }

    /// Rescan the recordings folder.
    func refresh() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: recordingsRoot, includingPropertiesForKeys: nil)) ?? []
        let iso = ISO8601DateFormatter()
        var found: [Meeting] = []
        for dir in dirs {
            let id = dir.lastPathComponent
            let metaURL = dir.appendingPathComponent("meta.json")
            let meta = (try? Data(contentsOf: metaURL))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            // A folder without meta.json is only a meeting while it records.
            guard meta != nil || id == recordingSession else { continue }

            let started = (meta?["started"] as? String).flatMap(iso.date(from:))
                ?? (id == recordingSession ? Date() : nil)
            let destinations = Exporter.destinations(for: dir)
            let calendar = SessionCalendar.read(from: dir)
            found.append(Meeting(
                id: id,
                dir: dir,
                started: started,
                durationSeconds: meta?["duration_seconds"] as? Int,
                status: status(of: dir, id: id, destinations: destinations),
                calendarTitle: calendar?.title,
                calendarGuests: calendar?.attendees.filter { !$0.is_self }.compactMap(\.displayName) ?? [],
                labels: MeetingLabels.read(from: dir),
                destinations: destinations,
                hasLiveDraft: fm.fileExists(atPath: dir.appendingPathComponent("live.md").path)
            ))
        }
        meetings = found
        // The filtered tag was removed from its last meeting.
        if let tagFilter, !allTags.contains(where: { $0.caseInsensitiveCompare(tagFilter) == .orderedSame }) {
            self.tagFilter = nil
        }
        if selection == nil || !meetings.contains(where: { $0.id == selection }) {
            selection = days.first?.meetings.first?.id
        }
        // Transcripts may have been redone since they were cached.
        documents = documents.filter { id, _ in meetings.first { $0.id == id }?.status == .ready }
    }

    private func status(of dir: URL, id: String, destinations: [Exporter.Destination]) -> Meeting.Status {
        if id == recordingSession { return .recording }
        if id == transcribingSession { return .transcribing }
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appendingPathComponent("transcript.json").path) else {
            return .waiting
        }
        // A failed destination switched off since doesn't count.
        if destinations.contains(where: { if case .failed = $0.status { return true } else { return false } }) {
            return .exportFailed
        }
        return .ready
    }

    /// Switch an export destination on or off for one meeting. Switching one
    /// on for a meeting that is already transcribed sends it right away.
    func setDestination(_ id: String, enabled: Bool, for meeting: Meeting) {
        do {
            try Exporter.setEnabled(id, enabled, for: meeting.dir)
        } catch {
            notifyUser(title: "mysli — couldn't save the export choice", body: "\(error)")
        }
        if enabled && meeting.transcribed { onExport(meeting.dir) }
        refresh()
    }

    /// Start a meeting's transcript over in `language`.
    func redo(_ meeting: Meeting, in language: TranscriptLanguage) {
        documents[meeting.id] = nil
        onRedo(meeting.dir, language)
    }

    // MARK: - Labels

    /// Rename a meeting; nil or blank goes back to the calendar title or time.
    func setTitle(_ title: String?, for meeting: Meeting) {
        updateLabels(of: meeting) { $0.setTitle(title) }
    }

    func addTag(_ tag: String, to meeting: Meeting) {
        updateLabels(of: meeting) { $0.add(tag) }
    }

    func removeTag(_ tag: String, from meeting: Meeting) {
        updateLabels(of: meeting) { $0.remove(tag) }
    }

    func addParticipant(_ name: String, to meeting: Meeting) {
        updateLabels(of: meeting.dir) { $0.addParticipant(name) }
    }

    func removeParticipant(_ name: String, from meeting: Meeting) {
        updateLabels(of: meeting.dir) { $0.removeParticipant(name) }
    }

    /// The answer to "Who's on this call?" for the session in `dir`.
    func setParticipants(_ names: [String], forSessionAt dir: URL) {
        updateLabels(of: dir) { $0.setParticipants(names) }
    }

    private func updateLabels(of meeting: Meeting, _ change: (inout MeetingLabels) -> Void) {
        updateLabels(of: meeting.dir, change)
    }

    private func updateLabels(of dir: URL, _ change: (inout MeetingLabels) -> Void) {
        var labels = MeetingLabels.read(from: dir)
        let before = labels
        change(&labels)
        guard labels != before else { return }
        do {
            try labels.write(to: dir)
        } catch {
            notifyUser(title: "mysli — couldn't save the meeting's details", body: "\(error)")
            return
        }
        refresh()
        let id = dir.lastPathComponent
        onRelabel(dir) { [weak self] in
            self?.documents[id] = nil
            self?.refresh()
        }
    }

    /// The draft written during the call, from live.md.
    func liveDraft(for meeting: Meeting) -> String? {
        (try? Data(contentsOf: meeting.dir.appendingPathComponent("live.md")))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// The transcript for a meeting, loaded once. Nil if it isn't readable
    /// as the current schema.
    func document(for meeting: Meeting) -> TranscriptDocument? {
        if let cached = documents[meeting.id] { return cached }
        guard let data = try? Data(contentsOf: meeting.dir.appendingPathComponent("transcript.json")),
              let doc = try? TranscriptDocument.decode(from: data)
        else { return nil }
        documents[meeting.id] = doc
        return doc
    }

    /// Inject meetings and transcripts directly (UI snapshots).
    func load(meetings: [Meeting], documents: [String: TranscriptDocument]) {
        self.meetings = meetings
        self.documents = documents
        selection = meetings.first?.id
    }
}
