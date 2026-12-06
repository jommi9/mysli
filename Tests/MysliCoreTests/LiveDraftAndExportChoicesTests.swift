import XCTest
@testable import MysliCore

final class LiveDraftTests: XCTestCase {
    private let started = SessionRecovery.nameDate("2026.11.11-1511")!

    func testClipboardHasHeaderLinesAndWhatIsBeingSaid() {
        let text = LiveDraft.clipboard(
            title: "Weekly sync",
            startedAt: started,
            elapsed: "34:50",
            themLabel: "Them",
            lines: [
                .init(clock: "0:10", speaker: "Them", text: "How is the launch going?"),
                .init(clock: "0:14", speaker: "Me", text: "Pretty well."),
                .init(clock: "34:50", speaker: "Them", text: "because this is blocking", inProgress: true),
            ]
        )
        XCTAssertTrue(text.hasPrefix("# Transcript so far: Weekly sync\n"))
        XCTAssertTrue(text.contains("started 2026-11-11 15:11, 34:50 in"))
        XCTAssertTrue(text.contains("\"Them\" is the other side of the call"))
        XCTAssertTrue(text.contains("**[0:10] Them:** How is the launch going?\n\n**[0:14] Me:** Pretty well."))
        XCTAssertTrue(text.hasSuffix("**[34:50] Them (still talking):** because this is blocking…\n"))
    }

    func testClipboardNamesTheOtherPersonAndHandlesNoLines() {
        let text = LiveDraft.clipboard(title: nil, startedAt: started, elapsed: "0:03", themLabel: "Anna", lines: [])
        XCTAssertTrue(text.hasPrefix("# Transcript so far\n"))
        XCTAssertTrue(text.contains("\"Anna\" is the other person"))
        XCTAssertTrue(text.contains("(Nothing transcribed yet.)"))
    }

    func testClipboardAfterTheCallSaysHowLongItLasted() {
        let text = LiveDraft.clipboard(title: nil, startedAt: started, elapsed: "58:41", ongoing: false,
                                       themLabel: "Them", lines: [])
        XCTAssertTrue(text.contains("started 2026-11-11 15:11, and lasted 58:41."))
        XCTAssertFalse(text.contains("still going"))
    }

    func testLiveFileLineFormatIsUnchanged() {
        XCTAssertEqual(LiveDraft.line(.init(clock: "1:28", speaker: "Them", text: "well")), "**[1:28] Them:** well")
    }
}

final class ExportChoicesTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mysli-choices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testNoFileMeansEverythingIsOn() {
        let choices = ExportChoices.read(from: dir)
        XCTAssertTrue(choices.isEnabled("notion:abc"))
        XCTAssertTrue(choices.isEnabled("folder:/Users/me/Drive"))
    }

    func testSwitchingOffAndOnRoundTrips() throws {
        var choices = ExportChoices.read(from: dir)
        choices.set("notion:abc", enabled: false)
        choices.set("folder:/b", enabled: false)
        choices.set("folder:/b", enabled: false)
        try choices.write(to: dir)

        var read = ExportChoices.read(from: dir)
        XCTAssertEqual(read.skip, ["folder:/b", "notion:abc"])
        XCTAssertFalse(read.isEnabled("notion:abc"))
        XCTAssertTrue(read.isEnabled("folder:/a"))

        read.set("notion:abc", enabled: true)
        try read.write(to: dir)
        XCTAssertEqual(ExportChoices.read(from: dir).skip, ["folder:/b"])
        let json = String(decoding: try Data(contentsOf: dir.appendingPathComponent("destinations.json")), as: UTF8.self)
        XCTAssertTrue(json.contains("\"folder:/b\""))
    }

    func testUnreadableFileMeansEverythingIsOn() throws {
        try Data("not json".utf8).write(to: dir.appendingPathComponent("destinations.json"))
        XCTAssertTrue(ExportChoices.read(from: dir).isEnabled("notion:abc"))
    }
}
