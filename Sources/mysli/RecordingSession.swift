import AVFoundation
import Foundation
import MysliCore

/// One meeting recording: a timestamped folder holding two independent tracks
/// (mic = you, system = them) plus a meta.json written on clean stop. Tracks
/// are separate on purpose — whisper does better on clean single-source audio,
/// and two tracks give free two-party diarization.
final class RecordingSession {
    let dir: URL
    let startedAt = Date()

    private let mic = MicRecorder()
    private let system = SystemAudioRecorder()
    /// Last watchdog restart per track, so a dead device isn't hammered.
    private var lastRestart: [String: Date] = [:]

    /// A track with no audio for this long gets its capture rebuilt...
    static let stallSeconds: TimeInterval = 5
    /// ...at most this often...
    static let restartInterval: TimeInterval = 10
    /// ...and after this long without audio the user is told.
    static let warnSeconds: TimeInterval = 30

    private static let folderFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy.MM.dd-HHmm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Create the session folder under `root` (yyyy.MM.dd-HHmm, suffixed on
    /// collision) without starting capture yet.
    init(root: URL) throws {
        let base = Self.folderFormat.string(from: startedAt)
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
        dir = candidate
        let dir = candidate
        mic.onRestart = { SessionLog.append(dir, "mic: capture restarted (\($0))") }
        system.onRestart = { SessionLog.append(dir, "call audio: capture restarted (\($0))") }
    }

    /// The watchdog, called every second while recording. Both recorders
    /// deliver buffers continuously, silence included, so a track that has
    /// had none for a few seconds has stopped: rebuild its capture. Returns
    /// the tracks that have been without audio long enough to warn about
    /// ("mic", "call audio").
    func checkHealth(now: Date = Date()) -> [String] {
        var stalled: [String] = []
        let tracks: [(String, Date?, (String) -> Void)] = [
            ("mic", mic.lastBufferAt, { [mic] in mic.restart(reason: $0) }),
            ("call audio", system.lastBufferAt, { [system] in system.restart(reason: $0) }),
        ]
        for (name, last, restart) in tracks {
            let silentFor = now.timeIntervalSince(last ?? startedAt)
            guard silentFor >= Self.stallSeconds else { continue }
            if now.timeIntervalSince(lastRestart[name] ?? .distantPast) >= Self.restartInterval {
                lastRestart[name] = now
                restart("no audio for \(Int(silentFor)) s")
            }
            if silentFor >= Self.warnSeconds { stalled.append(name) }
        }
        return stalled
    }

    /// Route both tracks' buffers into a live transcript. Call before `start`.
    func attachLive(_ live: LiveSession) {
        mic.onBuffer = { live.mic.push($0) }
        system.onBuffer = { live.system.push($0) }
    }

    /// Start both tracks. If the mic fails after the system tap started, the
    /// tap is torn down so we never run half a session silently.
    func start() throws {
        try system.start(writingTo: dir.appendingPathComponent("system.caf"))
        do {
            try mic.start(writingTo: dir.appendingPathComponent("mic.caf"))
        } catch {
            system.stop()
            throw error
        }
    }

    /// Stop both tracks and write meta.json.
    func stop() {
        mic.stop()
        system.stop()

        // The tracks don't start on the same buffer; record how far each
        // lags the earliest so transcript timestamps share one clock.
        let micStart = mic.firstBufferAt ?? startedAt
        let systemStart = system.firstBufferAt ?? startedAt
        let earliest = min(micStart, systemStart)

        try? SessionMetaFile.write(
            to: dir,
            started: startedAt,
            ended: Date(),
            offsetsMs: [
                "mic": Int(micStart.timeIntervalSince(earliest) * 1000),
                "system": Int(systemStart.timeIntervalSince(earliest) * 1000),
            ]
        )
    }

    /// Give sessions that lost their meta.json to a crash or forced quit a
    /// rebuilt one, so they transcribe and show in the window. Run at launch.
    @discardableResult
    static func recoverUnfinished(in root: URL) -> [SessionRecovery.Recovered] {
        let recovered = SessionRecovery.recover(in: root) { track in
            ((try? AVAudioFile(forReading: track))?.length ?? 0) > 0
        }
        for session in recovered {
            let minutes = Int((session.ended.timeIntervalSince(session.started) / 60).rounded())
            SessionLog.append(
                session.dir,
                "recovered: mysli quit while recording, so meta.json was rebuilt (\(minutes) min of audio)"
            )
            FileHandle.standardError.write(Data(
                "recovered unfinished recording \(session.dir.lastPathComponent)\n".utf8
            ))
        }
        return recovered
    }
}

/// transcribe.log in a session folder: what happened to the recording after
/// it was made.
enum SessionLog {
    static func append(_ dir: URL, _ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let url = dir.appendingPathComponent("transcribe.log")
        if let handle = FileHandle(forWritingAtPath: url.path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
