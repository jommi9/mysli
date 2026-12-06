import XCTest
@testable import MysliCore

final class ParticipantsAndAutoTitleTests: XCTestCase {
    private let me = MeetingInfo.Attendee(name: "Joakim", email: "j@x.com", is_self: true)
    private let anna = MeetingInfo.Attendee(name: "Anna Korhonen", email: "anna@x.com", is_self: false)

    private func document(
        calendar: MeetingInfo? = nil,
        lines: [(String, String)] = [("them", "Hi there."), ("me", "Hello.")]
    ) -> TranscriptDocument {
        var words: [String: [TimedWord]] = [:]
        var t: TimeInterval = 0
        for (speaker, text) in lines {
            for w in text.split(separator: " ") {
                words[speaker, default: []].append(TimedWord(text: String(w), start: t, end: t + 0.3))
                t += 0.4
            }
            t += 6 // a new turn every line
        }
        return TranscriptDocument.build(
            session: .init(id: "2026.12.01-0930", title: "Meeting 2026-12-01 09:30",
                           started_at: "2026-12-01T09:30:00+02:00", ended_at: nil,
                           duration_seconds: 600, timezone: "Europe/Helsinki", calendar: calendar),
            engine: .init(name: "p", model: "m", vocabulary: false, echo_filter: true, echo_words_removed: 0),
            createdAt: "x",
            words: words
        )
    }

    // MARK: - Participants

    func testOneNamedPersonReplacesThem() throws {
        let doc = document().labeled(MeetingLabels(participants: ["  Anna  Korhonen "]))
        XCTAssertEqual(doc.session.participants, ["Anna Korhonen"])
        XCTAssertEqual(doc.label(for: "them"), "Anna Korhonen")
        XCTAssertEqual(doc.label(for: "me"), "Me")
        let md = doc.markdown()
        XCTAssertTrue(md.contains("participants:\n  - \"Anna Korhonen\"\n"))
        XCTAssertTrue(md.contains("**[0:00] Anna Korhonen:** Hi there."))
        XCTAssertEqual(try TranscriptDocument.decode(from: doc.jsonData()), doc)
    }

    func testSeveralPeopleKeepThemSinceTheyShareATrack() {
        let doc = document().labeled(MeetingLabels(participants: ["Anna", "Ben", "anna"]))
        XCTAssertEqual(doc.session.participants, ["Anna", "Ben"])
        XCTAssertEqual(doc.label(for: "them"), "Them")
    }

    func testNamedPeopleBeatTheInviteAndClearingGoesBackToIt() {
        let invite = MeetingInfo(title: "Sync", starts_at: "", ends_at: "", organizer: nil, attendees: [me, anna])
        let plain = document(calendar: invite).labeled(MeetingLabels())
        XCTAssertEqual(plain.session.title, "Sync")
        XCTAssertEqual(plain.label(for: "them"), "Anna Korhonen")

        let renamed = plain.labeled(MeetingLabels(participants: ["Ben"]))
        XCTAssertEqual(renamed.label(for: "them"), "Ben")

        let cleared = renamed.labeled(MeetingLabels())
        XCTAssertEqual(cleared, plain)
    }

    func testOldLabelFilesStillRead() throws {
        let data = Data(#"{"tags": ["work"], "title": "Pricing"}"#.utf8)
        let labels = try JSONDecoder().decode(MeetingLabels.self, from: data)
        XCTAssertEqual(labels, MeetingLabels(title: "Pricing", tags: ["work"]))
        // And nothing new is written for meetings without people.
        let json = String(decoding: try JSONEncoder().encode(labels), as: UTF8.self)
        XCTAssertFalse(json.contains("participants"))
        XCTAssertFalse(json.contains("auto_title"))
    }

    func testParticipantsAloneKeepTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mysli-people-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var labels = MeetingLabels()
        labels.addParticipant("Anna")
        labels.setAutoTitle("Bridge deposit delays")
        try labels.write(to: dir)
        XCTAssertEqual(MeetingLabels.read(from: dir), labels)

        labels.removeParticipant("ANNA")
        labels.setAutoTitle(nil)
        XCTAssertTrue(labels.isEmpty)
    }

    // MARK: - Titles

    func testTitleOrder() {
        let all = MeetingLabels(title: "Mine", participants: ["Anna"], autoTitle: "Bridge delays")
        XCTAssertEqual(all.resolvedTitle(calendarTitle: "Sync"), "Mine")

        let noMine = MeetingLabels(participants: ["Anna"], autoTitle: "Bridge delays")
        XCTAssertEqual(noMine.resolvedTitle(calendarTitle: "Sync"), "Sync")
        XCTAssertEqual(noMine.resolvedTitle(calendarTitle: nil), "Chat with Anna on Bridge delays")
        XCTAssertEqual(MeetingLabels(autoTitle: "Bridge delays").resolvedTitle(calendarTitle: nil), "Bridge delays")

        XCTAssertEqual(MeetingLabels(participants: ["Anna"]).resolvedTitle(calendarTitle: nil), "Chat with Anna")
        XCTAssertNil(MeetingLabels().resolvedTitle(calendarTitle: nil))

        let doc = document().labeled(noMine)
        XCTAssertEqual(doc.session.title, "Chat with Anna on Bridge delays")
        XCTAssertEqual(doc.exportBaseName, "2026.12.01-0930 Chat with Anna on Bridge delays")
        XCTAssertEqual(document().labeled(MeetingLabels()).session.title, "Meeting 2026-12-01 09:30")
    }

    func testCallWithPeople() {
        XCTAssertNil(AutoTitle.withPeople([]))
        XCTAssertEqual(AutoTitle.withPeople(["Anna"]), "Chat with Anna")
        XCTAssertEqual(AutoTitle.withPeople(["Anna", "Ben"]), "Chat with Anna and Ben")
        XCTAssertEqual(AutoTitle.withPeople(["Anna", "Ben", "Cem"]), "Chat with Anna, Ben and Cem")
        XCTAssertEqual(AutoTitle.withPeople(["Anna", "Ben", "Cem", "Dan", "Eve"]), "Chat with Anna, Ben and 3 others")
        XCTAssertEqual(AutoTitle.compose(topic: "Ethena and Morpho", people: ["Cem", "Dana"]),
                       "Chat with Cem and Dana on Ethena and Morpho")
        XCTAssertEqual(AutoTitle.compose(topic: "Ethena", people: []), "Ethena")
        XCTAssertNil(AutoTitle.compose(topic: nil, people: []))
    }

    func testModelAnswersAreTidied() {
        XCTAssertEqual(AutoTitle.clean("\"Hyperliquid bridge deposit delays.\""), "Hyperliquid bridge deposit delays")
        XCTAssertEqual(AutoTitle.clean("Title: **Q3 pricing review**\n\nThis call covered…"), "Q3 pricing review")
        XCTAssertEqual(AutoTitle.clean("\n  # “Audit report timing”  "), "Audit report timing")
        XCTAssertEqual(AutoTitle.clean("Is the launch on track?"), "Is the launch on track?")
        XCTAssertNil(AutoTitle.clean("   \n "))
        XCTAssertNil(AutoTitle.clean("I'm sorry, but I can't help with that."))

        let long = AutoTitle.clean(String(repeating: "word ", count: 40))!
        XCTAssertLessThanOrEqual(long.count, 70)
        XCTAssertFalse(long.hasSuffix(" "))
    }

    func testPromptNamesPeopleAndSkipsEmptyCalls() throws {
        XCTAssertNil(AutoTitle.prompt(for: document(lines: [])))

        let one = try XCTUnwrap(AutoTitle.prompt(for: document().labeled(MeetingLabels(participants: ["Anna"]))))
        XCTAssertTrue(one.contains("\"Anna\" is the other person."))
        XCTAssertTrue(one.contains("Anna: Hi there.\nMe: Hello."))

        let group = try XCTUnwrap(AutoTitle.prompt(for: document().labeled(MeetingLabels(participants: ["Anna", "Ben"]))))
        XCTAssertTrue(group.contains("the others on the call: Anna, Ben."))
    }

    func testLongCallsAreSampledFromStartMiddleAndEnd() {
        let lines = (0..<300).map { i in (i % 2 == 0 ? "them" : "me", "Line number \(i) of the call.") }
        let excerpt = AutoTitle.excerpt(of: document(lines: lines), maxCharacters: 1_500)
        XCTAssertLessThanOrEqual(excerpt.count, 1_600)
        XCTAssertTrue(excerpt.contains("Line number 0 of"))
        XCTAssertTrue(excerpt.contains("Line number 120 of"))
        XCTAssertTrue(excerpt.contains("Line number 225 of"))
        XCTAssertEqual(excerpt.components(separatedBy: "[…]").count, 3)

        let short = AutoTitle.excerpt(of: document(), maxCharacters: 1_500)
        XCTAssertEqual(short, "Them: Hi there.\nMe: Hello.")
    }

    // MARK: - Topics, without a model

    /// `count` lines spread evenly over a call of `total` lines; the rest
    /// are filler.
    private func call(total: Int = 40, _ mentions: [(text: String, count: Int, from: Int?)]) -> [(String, String)] {
        var lines = (0..<total).map { i in (i % 2 == 0 ? "them" : "me", "So we went over the plan for next week together.") }
        for m in mentions {
            for k in 0..<m.count {
                let i = m.from.map { $0 + k } ?? k * total / m.count
                lines[i].1 += " " + m.text
            }
        }
        return lines
    }

    func testOnlyASubjectThatRunsThroughTheCallNamesIt() {
        let doc = document(lines: call([
            ("We looked at Hyperliquid again.", 12, nil),        // all through the call
            ("Then EigenLayer, EigenLayer, EigenLayer.", 6, 0),  // 18 times, but only at the start
            ("Anna said Monday works.", 14, nil),                // the person and a day
        ])).labeled(MeetingLabels(participants: ["Anna"]))
        XCTAssertEqual(AutoTitle.topics(in: doc), ["Hyperliquid"])
        XCTAssertEqual(MeetingLabels(participants: ["Anna"], autoTitle: AutoTitle.fromTopics(in: doc))
            .resolvedTitle(calendarTitle: nil), "Chat with Anna on Hyperliquid")
    }

    func testOnlyTheMostDominantSubjectIsUsed() {
        let doc = document(lines: call([
            ("Back to Bitcoin.", 16, nil),
            ("People in America do it.", 12, nil),
        ]))
        XCTAssertEqual(AutoTitle.fromTopics(in: doc), "Bitcoin")
        XCTAssertEqual(AutoTitle.topics(in: doc, limit: 2), ["Bitcoin", "America"])
    }

    func testASideMentionIsNotTheTopic() {
        // An onboarding call that mentions a database twice is not about it.
        let doc = document(lines: call(total: 20, [("We could store it in Turso maybe.", 2, nil)]))
            .labeled(MeetingLabels(participants: ["Markus"]))
        XCTAssertNil(AutoTitle.fromTopics(in: doc))
        XCTAssertEqual(MeetingLabels(participants: ["Markus"], autoTitle: AutoTitle.fromTopics(in: doc))
            .resolvedTitle(calendarTitle: nil), "Chat with Markus")
        XCTAssertNil(AutoTitle.fromTopics(in: document()))
    }

    func testAbbreviationsAndInflectionsCountForTheFullWord() {
        let bitcoin = document(lines: call([("Mostly about Bitcoin here.", 6, nil), ("And BTC flows.", 6, nil)]))
        XCTAssertEqual(AutoTitle.topics(in: bitcoin), ["Bitcoin"])

        let amm = document(lines: call([("The AMM curve.", 6, nil), ("Most AMMs differ.", 6, nil)]))
        XCTAssertEqual(AutoTitle.topics(in: amm), ["AMM"])

        let twitter = document(lines: call([
            ("Mitä mieltä olet Twitterin algoritmista?", 4, nil),
            ("Se näkyy Twitterissä selvästi.", 4, nil),
            ("Ja Twitter kasvaa.", 4, nil),
        ]))
        XCTAssertEqual(AutoTitle.topics(in: twitter), ["Twitter"])
    }

    func testVocabularyTermsNeedToRunThroughTheCallToo() {
        let doc = document(lines: call([
            ("The order book is the thing.", 12, nil),
            ("Ethena came up once.", 1, nil),
        ]))
        XCTAssertEqual(AutoTitle.topics(in: doc, knownTerms: ["Ethena", "order book"]), ["order book"])
        XCTAssertEqual(AutoTitle.topics(in: doc, knownTerms: ["Ethena"]), [])
    }

    func testVocabularyFileTerms() {
        let file = """
            # protocols
            Hyperliquid: hyper liquid
            EigenLayer: eigen layer, igan layer

            Ethena  # stablecoin
            """
        XCTAssertEqual(AutoTitle.vocabularyTerms(file), ["Hyperliquid", "EigenLayer", "Ethena"])
    }
}
