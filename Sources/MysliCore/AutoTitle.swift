import Foundation

/// Naming a meeting that has neither your title nor a calendar event: what
/// the on-device model is asked and how its answer is tidied, the topic
/// for when there's no model (only one that runs through the whole call),
/// and who it was with.
public enum AutoTitle {
    /// The title shown: who the call was with and what it was about, "Chat
    /// with Anna on Hyperliquid and EigenLayer". Either half alone when the
    /// other is missing; nil with neither. The topic is stored without the
    /// names, so naming people later still changes the title.
    public static func compose(topic: String?, people names: [String]) -> String? {
        guard let who = people(names) else { return topic }
        guard let topic else { return "Chat with \(who)" }
        return "Chat with \(who) on \(topic)"
    }

    /// "Chat with Anna", "Chat with Anna and Ben"; nil without names.
    public static func withPeople(_ names: [String]) -> String? {
        compose(topic: nil, people: names)
    }

    /// "Anna", "Anna and Ben", "Anna, Ben and Cem", "Anna, Ben and 2 others".
    static func people(_ names: [String]) -> String? {
        switch names.count {
        case 0: return nil
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        case 3: return "\(names[0]), \(names[1]) and \(names[2])"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) others"
        }
    }

    public static let instructions = """
        You name recorded calls for someone's meeting notes. Reply with only \
        the title: 3 to 7 words saying what the call as a whole was about, \
        its main purpose or subject, not a product, company or detail that \
        only came up along the way. No dates, no \
        quotation marks, no trailing period, no "Call about" or "Meeting on", \
        and no names of the people talking, since who the call was with is \
        added to the title separately. Ignore greetings and small talk. Write the title in the language the \
        people on the call speak.
        """

    /// What the model is given: who's who and an excerpt of the transcript.
    /// Nil when nothing was said, so there's nothing to name.
    public static func prompt(for document: TranscriptDocument, maxCharacters: Int = 6_000) -> String? {
        let text = excerpt(of: document, maxCharacters: maxCharacters)
        guard !text.isEmpty else { return nil }
        let them = document.label(for: "them")
        let who: String
        if let people = document.session.participants, people.count > 1 {
            who = "\"Them\" is the others on the call: \(people.joined(separator: ", "))."
        } else if them != "Them" {
            who = "\"\(them)\" is the other person."
        } else {
            who = "\"Them\" is the other side of the call."
        }
        return """
            Transcript of a call. "Me" is the person who recorded it; \(who)

            \(text)

            Title:
            """
    }

    /// The transcript as "Speaker: text" turns. A long call is cut to three
    /// stretches, from the start, the middle and near the end, since what a
    /// call is about is rarely all said in its first minutes.
    public static func excerpt(of document: TranscriptDocument, maxCharacters: Int) -> String {
        let lines = document.turns().map { "\(document.label(for: $0.speaker)): \($0.text)" }
        let total = lines.reduce(0) { $0 + $1.count + 1 }
        if total <= maxCharacters { return lines.joined(separator: "\n") }

        let budget = maxCharacters / 3
        var parts: [String] = []
        var next = 0
        for fraction in [0.0, 0.4, 0.75] {
            var i = max(next, Int(Double(lines.count) * fraction))
            var used = 0
            var part: [String] = []
            while i < lines.count, used < budget {
                let line = String(lines[i].prefix(budget - used))
                part.append(line)
                used += line.count + 1
                i += 1
            }
            next = i
            if !part.isEmpty { parts.append(part.joined(separator: "\n")) }
        }
        return parts.joined(separator: "\n[…]\n")
    }

    // MARK: - Without a model

    /// A title from what the whole call kept coming back to: "Bitcoin". Nil
    /// when no subject runs through the call, which is most of
    /// the time: a name that comes up in one stretch is a detail, not what
    /// the call was about, and a wrong title is worse than none.
    public static func fromTopics(
        in document: TranscriptDocument,
        knownTerms: [String] = []
    ) -> String? {
        let found = topics(in: document, knownTerms: knownTerms)
        switch found.count {
        case 0: return nil
        case 1: return found[0]
        default: return found.dropLast().joined(separator: ", ") + " and " + found[found.count - 1]
        }
    }

    /// How much a term has to dominate to be what a call is about.
    public struct Dominance: Sendable {
        /// Times it's said...
        public var minMentions = 10
        /// ...per thousand words of the call...
        public var minPerThousandWords = 2.5
        /// ...and in how many of the call's fifths.
        public var minFifths = 4

        public init() {}
    }

    /// The subject that runs through the call (at most `limit` of them;
    /// one by default, since a second is usually a detail or a place): names written
    /// with a capital mid-sentence (products, companies, places) or terms
    /// from your vocabulary, said often and in most of the call, not just in
    /// one stretch. People on the call, ordinary words capitalized by
    /// chance, and days and months don't count. Inflections ("Twitterin")
    /// and abbreviations ("BTC") count for their full word. Most said first.
    public static func topics(
        in document: TranscriptDocument,
        knownTerms: [String] = [],
        limit: Int = 1,
        dominance: Dominance = Dominance()
    ) -> [String] {
        var people = Set(["me", "them"])
        for name in (document.session.participants ?? [])
            + (document.session.calendar?.attendees.compactMap(\.displayName) ?? [])
            + document.speakers.map(\.label) {
            for part in name.split(separator: " ") { people.insert(part.lowercased()) }
        }

        // Every word of the call in order, with whether it starts a sentence.
        var words: [(token: String, sentenceStart: Bool)] = []
        for segment in document.segments {
            var sentenceStart = true
            for word in segment.words {
                words.append((bareWord(word.text), sentenceStart))
                sentenceStart = word.text.last.map { ".?!".contains($0) } ?? false
            }
        }
        guard !words.isEmpty else { return [] }

        // Where each candidate is said (word positions), how it's spelled,
        // and how often the same word is written in lowercase.
        var spelling: [String: String] = [:]
        var positions: [String: [Int]] = [:]
        var lowercase: [String: Int] = [:]
        for (i, word) in words.enumerated() {
            // "AI/ML" and the like are two words run together.
            guard word.token.count >= 2, !word.token.contains("/"), let first = word.token.first else { continue }
            let key = word.token.lowercased()
            if first.isLowercase {
                lowercase[key, default: 0] += 1
            } else if first.isUppercase, !word.sentenceStart, word.token.count >= 3 || isAbbreviation(word.token) {
                positions[key, default: []].append(i)
                if spelling[key] == nil { spelling[key] = word.token }
            }
        }
        for key in Array(positions.keys)
        where positions[key]!.count <= lowercase[key, default: 0]
            || people.contains(key) || commonCapitalized.contains(key) {
            positions[key] = nil
        }

        // Your vocabulary terms count wherever they're said, any case, and
        // keep your spelling.
        let lowered = words.map { $0.token.lowercased() }
        for term in MeetingLabels.cleanNames(knownTerms) {
            let parts = term.lowercased().split(separator: " ").map(String.init)
            guard !parts.isEmpty, lowered.count >= parts.count else { continue }
            var hits: [Int] = []
            for i in 0...(lowered.count - parts.count) where Array(lowered[i..<i + parts.count]) == parts {
                hits.append(i)
            }
            guard !hits.isEmpty else { continue }
            let key = parts.joined(separator: " ")
            positions[key] = Array(Set(hits + (positions[key] ?? []))).sorted()
            spelling[key] = term
        }

        // Fold inflections and abbreviations into the word they stand for:
        // "Twitterin" into "Twitter", "AMMs" into "AMM", "BTC" into "Bitcoin".
        for key in positions.keys.sorted(by: { $0.count > $1.count }) {
            let base = positions.keys
                .filter { $0 != key && $0.count < key.count && key.hasPrefix($0) && ($0.count >= 4 || key == $0 + "s") }
                .min(by: { $0.count < $1.count })
                ?? (isAbbreviation(spelling[key] ?? "")
                    ? positions.keys.filter { $0.count > key.count && abbreviates(key, $0) }
                        .max(by: { positions[$0]!.count < positions[$1]!.count })
                    : nil)
            guard let base, let moving = positions[key] else { continue }
            positions[base, default: []] += moving
            positions[key] = nil
        }

        let total = Double(words.count)
        let dominant = positions.filter { _, at in
            let fifths = Set(at.map { min(4, $0 * 5 / words.count) }).count
            return at.count >= dominance.minMentions
                && Double(at.count) * 1000 / total >= dominance.minPerThousandWords
                && fifths >= dominance.minFifths
        }
        return dominant
            .sorted { ($0.value.count, -($0.value.min() ?? 0)) > ($1.value.count, -($1.value.min() ?? 0)) }
            .prefix(limit)
            .map { spelling[$0.key] ?? $0.key }
    }

    /// "BTC", "ETH": two to five capitals.
    private static func isAbbreviation(_ token: String) -> Bool {
        (2...5).contains(token.count) && token.allSatisfy { $0.isUppercase || $0.isNumber }
    }

    /// Whether `short`'s letters appear in order in `long`, starting with
    /// its first: "btc" in "bitcoin", "eth" in "ethereum".
    private static func abbreviates(_ short: String, _ long: String) -> Bool {
        guard short.first == long.first else { return false }
        var rest = Substring(long)
        for c in short {
            guard let i = rest.firstIndex(of: c) else { return false }
            rest = rest[rest.index(after: i)...]
        }
        return true
    }

    /// Terms from a vocabulary file: one per line, "Term: mishearing, …",
    /// "#" comments.
    public static func vocabularyTerms(_ file: String) -> [String] {
        file.split(whereSeparator: \.isNewline).compactMap { line in
            let content = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let term = (content.split(separator: ":", maxSplits: 1).first ?? "").trimmingCharacters(in: .whitespaces)
            return term.isEmpty ? nil : term
        }
    }

    /// A transcript word without surrounding punctuation or a possessive.
    private static func bareWord(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespaces))
        for suffix in ["'s", "’s"] where t.hasSuffix(suffix) { t.removeLast(2) }
        return t
    }

    /// Capitalized mid-sentence without being what a call is about.
    private static let commonCapitalized: Set<String> = [
        "i'm", "i'll", "i've", "i'd", "ok", "okay", "yeah", "yes", "hey", "thanks", "hello",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december",
        "english", "finnish", "swedish", "german", "zoom", "teams", "meet", "slack",
    ]

    /// The model's answer as a title, or nil if it isn't one: first line
    /// only, without "Title:", quotes, Markdown or a closing period, and
    /// short enough for a file name.
    public static func clean(_ raw: String) -> String? {
        guard var t = raw.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty })
        else { return nil }

        let wrappers = CharacterSet(charactersIn: "\"'“”‘’«»*_#`")
        t = t.trimmingCharacters(in: wrappers.union(.whitespaces))
        if let colon = t.range(of: "title:", options: [.caseInsensitive, .anchored]) {
            t = String(t[colon.upperBound...])
        }
        t = t.trimmingCharacters(in: wrappers.union(.whitespaces))
        while let last = t.last, ".!,;:".contains(last) { t.removeLast() }
        t = t.trimmingCharacters(in: wrappers.union(.whitespaces))
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        let refusals = ["i'm sorry", "i am sorry", "sorry", "i can't", "i cannot", "as an ai"]
        guard !t.isEmpty, !refusals.contains(where: { t.lowercased().hasPrefix($0) }) else { return nil }

        // A rambling answer: keep the first words that fit.
        let limit = 70
        if t.count > limit {
            var out = ""
            for word in t.split(separator: " ") {
                if out.count + word.count + 1 > limit { break }
                out += out.isEmpty ? String(word) : " " + word
            }
            t = out.isEmpty ? String(t.prefix(limit)) : out
        }
        return t
    }
}
