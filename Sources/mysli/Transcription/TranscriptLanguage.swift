import FluidAudio
import Foundation

/// Which model a meeting is transcribed with. English uses Parakeet v2, the
/// most accurate on English; every other language (Finnish, German,
/// Swedish and 22 more European ones) uses v3, which detects the language
/// itself. The language is picked when a recording starts and kept in
/// transcription.json; "Redo transcript" changes it. A meeting without the
/// file (recorded before the choice existed) uses the config's model.
enum TranscriptLanguage: String, Sendable {
    case english
    case other

    static let fileName = "transcription.json"

    var model: AsrModelVersion { self == .english ? .v2 : .v3 }

    /// How the choice reads on a button or menu item.
    var title: String { self == .english ? "English" : "Finnish or another language" }

    /// The live transcript's streaming model only knows English.
    var hasLiveTranscript: Bool { self == .english }

    /// The meeting's own choice, if it has one.
    static func read(from dir: URL) -> TranscriptLanguage? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = json["language"] as? String
        else { return nil }
        return TranscriptLanguage(rawValue: raw)
    }

    func write(to dir: URL) throws {
        let data = try JSONSerialization.data(
            withJSONObject: ["language": rawValue, "model": model == .v3 ? "v3" : "v2"],
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }

    /// The model a meeting's transcript was made with, from its engine name.
    static func of(model name: String) -> TranscriptLanguage {
        name.contains("-v3") ? .other : .english
    }
}
