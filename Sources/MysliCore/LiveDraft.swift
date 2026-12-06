import Foundation

/// Text of the live transcript: the lines in live.md, and the copy you paste
/// into an LLM mid-call to ask about what has been said so far.
public enum LiveDraft {
    public struct Line: Equatable {
        /// Time since the recording started, e.g. "12:48".
        public let clock: String
        public let speaker: String
        public let text: String
        /// Still being said: the recognizer hasn't finished the utterance.
        public let inProgress: Bool

        public init(clock: String, speaker: String, text: String, inProgress: Bool = false) {
            self.clock = clock
            self.speaker = speaker
            self.text = text
            self.inProgress = inProgress
        }
    }

    public static func line(_ line: Line) -> String {
        line.inProgress
            ? "**[\(line.clock)] \(line.speaker) (still talking):** \(line.text)…"
            : "**[\(line.clock)] \(line.speaker):** \(line.text)"
    }

    /// The transcript so far with a short header that tells the reader (or
    /// the LLM) what it is looking at: which meeting, how far in (or how long
    /// it lasted, once `ongoing` is false), who "Me" is, and that it's a
    /// rough draft.
    public static func clipboard(
        title: String?,
        startedAt: Date,
        elapsed: String,
        ongoing: Bool = true,
        themLabel: String,
        lines: [Line]
    ) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        let other = themLabel == "Them" ? "\"Them\" is the other side of the call" : "\"\(themLabel)\" is the other person"
        var out = [
            "# Transcript so far" + (title.map { ": \($0)" } ?? ""),
            "",
            "Live draft of a call that started \(f.string(from: startedAt)), "
                + (ongoing ? "\(elapsed) in and still going. " : "and lasted \(elapsed). ")
                + "\"Me\" is the person recording; \(other). "
                + "Speech recognition made it in real time, so expect misheard words, especially names.",
            "",
        ]
        if lines.isEmpty {
            out.append("(Nothing transcribed yet.)")
        }
        for l in lines {
            out.append(line(l))
            out.append("")
        }
        return out.joined(separator: "\n")
    }
}
