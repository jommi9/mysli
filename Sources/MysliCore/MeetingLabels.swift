import Foundation

/// What you've called a meeting, the tags you've put on it and who was on
/// the call, labels.json in its session folder. Also holds the title mysli
/// suggested from the transcript, which yours and the calendar's beat. All
/// optional: without any of them a meeting is named after when it started.
public struct MeetingLabels: Codable, Equatable, Sendable {
    public static let fileName = "labels.json"

    public private(set) var title: String?
    public private(set) var tags: [String]
    /// The other people on the call, as you named them. One name replaces
    /// "Them" in the transcript.
    public private(set) var participants: [String]
    /// What the call was about, made from the transcript: the model's
    /// title or the topics that came up, without names (they're added from
    /// `participants` when the title is shown).
    public private(set) var autoTitle: String?

    enum CodingKeys: String, CodingKey {
        case title, tags, participants
        case autoTitle = "auto_title"
    }

    public init(title: String? = nil, tags: [String] = [], participants: [String] = [], autoTitle: String? = nil) {
        self.title = Self.cleanTitle(title)
        self.tags = Self.cleanTags(tags)
        self.participants = Self.cleanNames(participants)
        self.autoTitle = Self.cleanTitle(autoTitle)
    }

    /// Files written before participants and auto titles existed lack
    /// their keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            title: try c.decodeIfPresent(String.self, forKey: .title),
            tags: try c.decodeIfPresent([String].self, forKey: .tags) ?? [],
            participants: try c.decodeIfPresent([String].self, forKey: .participants) ?? [],
            autoTitle: try c.decodeIfPresent(String.self, forKey: .autoTitle)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encode(tags, forKey: .tags)
        if !participants.isEmpty { try c.encode(participants, forKey: .participants) }
        try c.encodeIfPresent(autoTitle, forKey: .autoTitle)
    }

    public var isEmpty: Bool { title == nil && tags.isEmpty && participants.isEmpty && autoTitle == nil }

    /// The meeting's name, best first: yours, the calendar event's, then
    /// who it was with and what the transcript was about ("Chat with Anna on
    /// pricing"). Nil when only the start time is left.
    public func resolvedTitle(calendarTitle: String?) -> String? {
        title ?? calendarTitle ?? AutoTitle.compose(topic: autoTitle, people: participants)
    }

    /// Blank clears it, so the default title comes back.
    public mutating func setTitle(_ title: String?) {
        self.title = Self.cleanTitle(title)
    }

    public mutating func setAutoTitle(_ title: String?) {
        autoTitle = Self.cleanTitle(title)
    }

    public mutating func add(_ tag: String) {
        tags = Self.cleanTags(tags + [tag])
    }

    public mutating func remove(_ tag: String) {
        tags.removeAll { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    public mutating func setParticipants(_ names: [String]) {
        participants = Self.cleanNames(names)
    }

    public mutating func addParticipant(_ name: String) {
        participants = Self.cleanNames(participants + [name])
    }

    public mutating func removeParticipant(_ name: String) {
        participants.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// One spacing, no leading "#", nothing blank, and no duplicates that
    /// differ only in case (the first spelling wins). Order is kept: tags
    /// read in the order you added them.
    public static func cleanTags(_ tags: [String]) -> [String] {
        cleanNames(tags.map { tag in
            var t = tag.trimmingCharacters(in: .whitespaces)
            while t.hasPrefix("#") { t.removeFirst() }
            return t
        })
    }

    /// Like tags without the "#" rule: one spacing, nothing blank, no
    /// duplicates in another case, in the order given.
    public static func cleanNames(_ names: [String]) -> [String] {
        var out: [String] = []
        for name in names {
            let n = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !n.isEmpty,
                  !out.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame })
            else { continue }
            out.append(String(n.prefix(60)))
        }
        return out
    }

    private static func cleanTitle(_ title: String?) -> String? {
        guard let t = title?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !t.isEmpty
        else { return nil }
        return t
    }

    public static func read(from dir: URL) -> MeetingLabels {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
              let labels = try? JSONDecoder().decode(MeetingLabels.self, from: data)
        else { return MeetingLabels() }
        return labels
    }

    /// Write labels.json, or remove it once there's nothing left in it.
    public func write(to dir: URL) throws {
        let url = dir.appendingPathComponent(Self.fileName)
        if isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

extension TranscriptDocument {
    /// The document with your title, tags and people in it, or without them
    /// again once they're cleared.
    public func labeled(_ labels: MeetingLabels) -> TranscriptDocument {
        var doc = self
        doc.session.title = labels.resolvedTitle(calendarTitle: session.calendar?.title)
            ?? session.timeTitle ?? session.id
        doc.session.tags = labels.tags.isEmpty ? nil : labels.tags
        doc.session.participants = labels.participants.isEmpty ? nil : labels.participants
        for i in doc.speakers.indices where doc.speakers[i].id == "them" {
            doc.speakers[i].label = Self.themLabel(calendar: session.calendar, participants: labels.participants)
        }
        return doc
    }
}

extension TranscriptDocument.Session {
    /// "Meeting 2026-09-26 14:00", from the local start time; nil without one.
    public var timeTitle: String? {
        guard let started_at, started_at.count >= 16 else { return nil }
        let date = started_at.prefix(10)
        let time = started_at.dropFirst(11).prefix(5)
        return "Meeting \(date) \(time)"
    }

    /// The title without labels: the calendar event, else the start time,
    /// else the session id.
    public var defaultTitle: String {
        calendar?.title ?? timeTitle ?? id
    }
}
