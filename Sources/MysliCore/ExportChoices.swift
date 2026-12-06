import Foundation

/// One meeting's own export choice, destinations.json in its session folder:
/// the configured destinations switched off for this meeting, by their key in
/// exports.json ("folder:/path", "notion:<database id>"). No file means the
/// meeting goes everywhere, so a destination added to the config later still
/// applies to meetings nobody made a choice for.
public struct ExportChoices: Codable, Equatable, Sendable {
    public static let fileName = "destinations.json"

    public private(set) var skip: [String]

    public init(skip: [String] = []) {
        self.skip = Array(Set(skip)).sorted()
    }

    public func isEnabled(_ key: String) -> Bool {
        !skip.contains(key)
    }

    public mutating func set(_ key: String, enabled: Bool) {
        var keys = Set(skip)
        if enabled { keys.remove(key) } else { keys.insert(key) }
        skip = keys.sorted()
    }

    public static func read(from dir: URL) -> ExportChoices {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)),
              let choices = try? JSONDecoder().decode(ExportChoices.self, from: data)
        else { return ExportChoices() }
        return ExportChoices(skip: choices.skip)
    }

    public func write(to dir: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }
}
