import Foundation

/// meta.json, written when a recording stops. Its presence is what marks a
/// session folder as finished and queues it for transcription.
public enum SessionMetaFile {
    public static let name = "meta.json"
    public static let tracks = ["mic": "mic.caf", "system": "system.caf"]

    public static func write(
        to dir: URL,
        started: Date,
        ended: Date,
        offsetsMs: [String: Int],
        recovered: Bool = false
    ) throws {
        let iso = ISO8601DateFormatter()
        var meta: [String: Any] = [
            "started": iso.string(from: started),
            "ended": iso.string(from: ended),
            "duration_seconds": max(0, Int(ended.timeIntervalSince(started))),
            "files": tracks,
            "start_offset_ms": offsetsMs,
        ]
        if recovered { meta["recovered"] = true }
        let data = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: dir.appendingPathComponent(name), options: .atomic)
    }
}

/// Finds recordings that never got a meta.json because mysli crashed, was
/// killed or the Mac lost power mid-call, and writes one so they transcribe
/// like any other. The tracks stream AAC into CAF, which stays readable up
/// to the last write, so only the metadata is missing.
public enum SessionRecovery {
    /// A track written to more recently than this may still be recording
    /// (another mysli instance, or one that is just starting), so its
    /// session is left alone. A live recording writes several times a second.
    public static let quietPeriod: TimeInterval = 120

    public struct Recovered: Equatable {
        public let dir: URL
        public let started: Date
        public let ended: Date
    }

    /// Recover every unfinished session under `root`. `hasAudio` says whether
    /// a track holds any audio; sessions where no track does (a recording
    /// that failed to start) are skipped, since there is nothing to transcribe.
    public static func recover(
        in root: URL,
        now: Date = Date(),
        hasAudio: (URL) -> Bool
    ) -> [Recovered] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey]
        ) else { return [] }

        var recovered: [Recovered] = []
        for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  !fm.fileExists(atPath: dir.appendingPathComponent(SessionMetaFile.name).path)
            else { continue }

            let tracks = SessionMetaFile.tracks.values
                .map { dir.appendingPathComponent($0) }
                .filter { fm.fileExists(atPath: $0.path) }
            let modified = tracks.compactMap {
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
            guard let ended = modified.max(),
                  now.timeIntervalSince(ended) >= quietPeriod,
                  tracks.contains(where: hasAudio)
            else { continue }

            let created = (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            let started = startDate(name: dir.lastPathComponent, created: created) ?? ended
            do {
                // Which track started first isn't known any more; they start
                // within a few hundred milliseconds of each other.
                try SessionMetaFile.write(
                    to: dir, started: started, ended: max(started, ended),
                    offsetsMs: ["mic": 0, "system": 0], recovered: true
                )
                recovered.append(Recovered(dir: dir, started: started, ended: max(started, ended)))
            } catch {
                continue
            }
        }
        return recovered
    }

    /// When the recording started: the folder's creation time (to the
    /// second), unless it disagrees with the minute in the folder's name, as
    /// it does for a folder that was copied or restored from a backup.
    static func startDate(name: String, created: Date?) -> Date? {
        let named = nameDate(name)
        switch (created, named) {
        case let (created?, named?):
            return abs(created.timeIntervalSince(named)) < 120 ? created : named
        case let (created?, nil):
            return created
        case let (nil, named):
            return named
        }
    }

    /// "2026.11.11-1511" or "2026.11.11-1511-2" in local time.
    static func nameDate(_ name: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: String(name.prefix(15)))
    }
}
