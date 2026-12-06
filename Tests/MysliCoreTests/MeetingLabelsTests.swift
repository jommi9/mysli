import XCTest
@testable import MysliCore

final class MeetingLabelsTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mysli-labels-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func document(calendar: MeetingInfo? = nil) -> TranscriptDocument {
        TranscriptDocument.build(
            session: .init(id: "2026.11.13-1804", title: calendar?.title ?? "Meeting 2026-11-13 18:04",
                           started_at: "2026-11-13T18:04:12+01:00", ended_at: nil,
                           duration_seconds: 600, timezone: "Europe/Helsinki", calendar: calendar),
            engine: .init(name: "p", model: "m", vocabulary: false, echo_filter: true, echo_words_removed: 0),
            createdAt: "x",
            words: ["them": [TimedWord(text: "Hi.", start: 0, end: 0.3)]]
        )
    }

    func testTagsAreTidiedAndDeduplicated() {
        var labels = MeetingLabels(tags: ["  work ", "#Acme   Corp", "WORK", "", "##hiring"])
        XCTAssertEqual(labels.tags, ["work", "Acme Corp", "hiring"])
        labels.add("acme corp")
        labels.add("1:1")
        XCTAssertEqual(labels.tags, ["work", "Acme Corp", "hiring", "1:1"])
        labels.remove("ACME CORP")
        XCTAssertEqual(labels.tags, ["work", "hiring", "1:1"])
    }

    func testBlankTitleClearsIt() {
        var labels = MeetingLabels(title: "  Pricing call \n with Anna ")
        XCTAssertEqual(labels.title, "Pricing call with Anna")
        labels.setTitle("   ")
        XCTAssertNil(labels.title)
        XCTAssertTrue(labels.isEmpty)
    }

    func testFileRoundTripsAndGoesAwayWhenEmpty() throws {
        var labels = MeetingLabels(title: "Pricing", tags: ["work"])
        try labels.write(to: dir)
        XCTAssertEqual(MeetingLabels.read(from: dir), labels)

        labels.setTitle(nil)
        labels.remove("work")
        try labels.write(to: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("labels.json").path))
        XCTAssertEqual(MeetingLabels.read(from: dir), MeetingLabels())
    }

    func testLabelsGoIntoTheDocumentAndComeBackOut() throws {
        let plain = document()
        XCTAssertEqual(plain.exportBaseName, "2026.11.13-1804")

        let labeled = plain.labeled(MeetingLabels(title: "Pricing call: Anna", tags: ["work", "Acme"]))
        XCTAssertEqual(labeled.session.title, "Pricing call: Anna")
        XCTAssertEqual(labeled.session.tags, ["work", "Acme"])
        XCTAssertEqual(labeled.exportBaseName, "2026.11.13-1804 Pricing call Anna")
        let md = labeled.markdown()
        XCTAssertTrue(md.contains("title: \"Pricing call: Anna\"\n"))
        XCTAssertTrue(md.contains("tags:\n  - \"work\"\n  - \"Acme\"\n"))
        XCTAssertTrue(md.contains("\n# Pricing call: Anna\n"))
        XCTAssertEqual(try TranscriptDocument.decode(from: labeled.jsonData()), labeled)

        // Cleared again: back to the default title, and no tags key at all.
        let cleared = labeled.labeled(MeetingLabels())
        XCTAssertEqual(cleared, plain)
        XCTAssertFalse(String(decoding: try cleared.jsonData(), as: UTF8.self).contains("\"tags\""))
        XCTAssertFalse(cleared.markdown().contains("tags:"))
    }

    func testClearedTitleFallsBackToTheCalendarEvent() {
        let event = MeetingInfo(title: "Weekly sync", starts_at: "2026-11-13T18:00:00+01:00",
                                ends_at: "2026-11-13T18:30:00+01:00", organizer: nil, attendees: [])
        let doc = document(calendar: event).labeled(MeetingLabels(title: "Mine")).labeled(MeetingLabels())
        XCTAssertEqual(doc.session.title, "Weekly sync")
        XCTAssertEqual(doc.exportBaseName, "2026.11.13-1804 Weekly sync")
    }

    func testNotionTagsGoToATagsOrLabelsColumnOnly() {
        XCTAssertEqual(NotionPayload.tagsProperty(multiSelectNames: ["Status", "Tags"]), "Tags")
        XCTAssertEqual(NotionPayload.tagsProperty(multiSelectNames: ["labels"]), "labels")
        XCTAssertNil(NotionPayload.tagsProperty(multiSelectNames: ["Status", "Team"]))

        let doc = document().labeled(MeetingLabels(tags: ["Acme, Inc", "work"]))
        let props = NotionPayload.properties(document: doc, titleProperty: "Name", dateProperty: nil, tagsProperty: "Tags")
        XCTAssertEqual(props["Tags"], .object(["multi_select": .array([
            .object(["name": .string("Acme  Inc")]),
            .object(["name": .string("work")]),
        ])]))
        let untagged = NotionPayload.properties(document: document(), titleProperty: "Name", dateProperty: nil, tagsProperty: "Tags")
        XCTAssertNil(untagged["Tags"])
    }
}
