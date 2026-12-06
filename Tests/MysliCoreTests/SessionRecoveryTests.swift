import XCTest
@testable import MysliCore

final class SessionRecoveryTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mysli-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A session folder with the given tracks, last written `minutesAgo`.
    @discardableResult
    private func session(_ name: String, tracks: [String] = ["mic.caf", "system.caf"],
                         created: Date? = nil, minutesAgo: Double) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for track in tracks {
            let url = dir.appendingPathComponent(track)
            try Data("audio".utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-minutesAgo * 60)], ofItemAtPath: url.path)
        }
        if let created {
            try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: dir.path)
        }
        return dir
    }

    private func meta(_ dir: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: dir.appendingPathComponent("meta.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRebuildsMetaForAbandonedRecording() throws {
        let started = try XCTUnwrap(SessionRecovery.nameDate("2026.11.11-1511")).addingTimeInterval(20)
        let ended = now.addingTimeInterval(-10 * 60)
        let dir = try session("2026.11.11-1511", created: started, minutesAgo: 10)

        let recovered = SessionRecovery.recover(in: root, now: now) { _ in true }

        XCTAssertEqual(recovered.map(\.dir.lastPathComponent), ["2026.11.11-1511"])
        let json = try meta(dir)
        let iso = ISO8601DateFormatter()
        XCTAssertEqual(json["started"] as? String, iso.string(from: started))
        XCTAssertEqual(json["ended"] as? String, iso.string(from: ended))
        XCTAssertEqual(json["duration_seconds"] as? Int, Int(ended.timeIntervalSince(started)))
        XCTAssertEqual(json["files"] as? [String: String], ["mic": "mic.caf", "system": "system.caf"])
        XCTAssertEqual(json["start_offset_ms"] as? [String: Int], ["mic": 0, "system": 0])
        XCTAssertEqual(json["recovered"] as? Bool, true)
    }

    func testLeavesOtherFoldersAlone() throws {
        // Finished normally.
        let finished = try session("2026.11.10-0900", minutesAgo: 600)
        try Data("{}".utf8).write(to: finished.appendingPathComponent("meta.json"))
        // Written a minute ago: may still be recording.
        try session("2026.11.11-1600", minutesAgo: 1)
        // Recording never started: no tracks, or tracks without audio.
        try session("2026.11.11-1300", tracks: [], minutesAgo: 60)
        try session("2026.10.05-1908", minutesAgo: 60 * 24)

        let recovered = SessionRecovery.recover(in: root, now: now) { $0.path.contains("1908") == false }

        XCTAssertTrue(recovered.isEmpty)
        XCTAssertEqual(String(decoding: try Data(contentsOf: finished.appendingPathComponent("meta.json")), as: UTF8.self), "{}")
        for name in ["2026.11.11-1600", "2026.11.11-1300", "2026.10.05-1908"] {
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: root.appendingPathComponent(name).appendingPathComponent("meta.json").path), name)
        }
    }

    func testOneTrackIsEnough() throws {
        let dir = try session("2026.11.11-1200", tracks: ["system.caf"], minutesAgo: 30)
        let recovered = SessionRecovery.recover(in: root, now: now) { _ in true }
        XCTAssertEqual(recovered.count, 1)
        XCTAssertNotNil(try meta(dir)["started"])
    }

    func testStartDatePrefersCreationUnlessItDisagreesWithName() throws {
        let named = try XCTUnwrap(SessionRecovery.nameDate("2026.11.11-1511-2"))
        let created = named.addingTimeInterval(33)
        XCTAssertEqual(SessionRecovery.startDate(name: "2026.11.11-1511-2", created: created), created)
        // Copied from a backup a week later: the name wins.
        XCTAssertEqual(SessionRecovery.startDate(name: "2026.11.11-1511", created: created.addingTimeInterval(7 * 86400)), named)
        XCTAssertEqual(SessionRecovery.startDate(name: "renamed", created: created), created)
        XCTAssertNil(SessionRecovery.startDate(name: "renamed", created: nil))
    }
}
