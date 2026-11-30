import Foundation
import QBankKit
import Testing
@testable import QBank

/// The sample set the app ships with: the file passes the import check cleanly, a new free bank is
/// given it as an ordinary set, and a bank that is not new, or is on the server, is left alone.
/// Invented data only.
@MainActor
struct SampleSetTests {
    private func source() throws -> String {
        try #require(SampleSet.bundledSource(), "the app bundle carries the sample set")
    }

    private func freeApp(bank: LocalBank, sampleSet: String?) -> AppModel {
        TestApp.free(bank: bank, sampleSet: sampleSet).0
    }

    // MARK: The file

    @Test func theFilePassesTheImportCheckWithNoWarning() throws {
        let report = ImportChecker.report(for: try source())
        #expect(report.errors.isEmpty, "\(report.errors)")
        #expect(report.warnings.isEmpty, "\(report.warnings)")
        #expect(report.ok)
        #expect(report.kind == .practice)
        #expect(report.questionCount == 11)
        #expect(report.formats.map(\.type) == ["single", "sata", "hotspot"], "single answer (true or false is one), select all that apply and hot spot")
        #expect(report.formats.map(\.count) == [8, 2, 1])
    }

    @Test func everyQuestionIsAskedAndExplained() throws {
        let file = try #require(try JSONSerialization.jsonObject(with: Data(source().utf8)) as? [String: Any])
        let questions = try #require(file["questions"] as? [[String: Any]])
        let ids = questions.compactMap { $0["id"] as? String }
        #expect(Set(ids).count == questions.count, "each question has its own id")
        for question in questions {
            for field in ["stem", "ask", "rationale", "takeaway"] {
                let text = (question[field] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                #expect(!text.isEmpty, "\(question["id"] ?? "?") has no \(field)")
            }
        }
        let trueOrFalse = questions.filter { question in
            let choices = (question["options"] as? [[String: Any]])?.compactMap { $0["t"] as? String } ?? []
            return Set(choices) == ["True", "False"]
        }
        #expect(trueOrFalse.count == 2)
    }

    @Test func itsDiagramsAreOnesTheAppDraws() throws {
        let file = try JSONDecoder().decode(JSONValue.self, from: Data(source().utf8))
        let questions = try #require(file["questions"]?.arrayValue)
        var shown: [String: [QuestionImage.Placement]] = [:]
        for question in questions {
            guard let listed = question["images"] else { continue }
            let id = try #require(question["id"]?.stringValue)
            let images = QuestionImage.read(listed)
            #expect(images.count == listed.arrayValue?.count, "\(id) has an image the app would leave out")
            shown[id] = images.map(\.placement)
        }
        #expect(shown == ["G1": [.stem], "G3": [.rationale]], "one diagram with the question, one with the answer")
    }

    // MARK: The hot spot question

    @Test func itsHotSpotQuestionLoadsAndCanBeAnswered() async throws {
        let app = freeApp(bank: try LocalBank(store: LocalStore.inMemory()), sampleSet: try source())
        let topic = try #require(try await app.client.catalog().topics.first)
        let filed = try #require(try await app.client.course(id: topic.id).folders.flatMap(\.sets).first)
        let set = try await app.client.practiceSet(id: filed.id)
        #expect(set.questions.indices.filter { set.questions[$0].type == .hotspot } == [5], "one, after the other geography question")
        let question = set.questions[5]
        guard case .hotspot(let hotspot) = question.body else {
            Issue.record("the app cannot show the hot spot question: \(question.body)")
            return
        }
        #expect(hotspot.spots.map(\.label) == ["Southwest"])
        #expect(HotspotImages.size(of: hotspot.picture) == CGSize(width: 300, height: 300))
        #expect(await HotspotImages.image(of: hotspot.picture) != nil, "the picture is drawn")

        let found = try await app.client.recordAttempt(
            AttemptSubmission(questionID: question.id, response: .hotspot(marks: [Self.onTheCompass(bearing: 225)]))
        )
        #expect(found.status == .correct && found.points == 1 && found.maxPoints == 1)
        let missed = try await app.client.recordAttempt(
            AttemptSubmission(questionID: question.id, response: .hotspot(marks: [Self.onTheCompass(bearing: 45)]))
        )
        #expect(missed.status == .incorrect && missed.points == 0)

        // Only the southwest point is right, anywhere along it, and the middle of the dial is not.
        for radius in [40.0, 70, 105] {
            let right = stride(from: 0.0, to: 360, by: 45).filter { hotspot.spot(at: Self.onTheCompass(bearing: $0, radius: radius)) != nil }
            #expect(right == [225], "\(radius) points from the middle")
        }
        #expect(hotspot.spot(at: Self.onTheCompass(bearing: 225, radius: 0)) == nil)
    }

    /// A point of the compass picture: a bearing in degrees clockwise from north, and a distance
    /// from the dial's middle, in the points of the 300 by 300 drawing.
    private static func onTheCompass(bearing: Double, radius: Double = 70) -> HotspotPoint {
        let angle = bearing * .pi / 180
        return HotspotPoint(x: (150 + radius * sin(angle)) / 300, y: (162 - radius * cos(angle)) / 300)
    }

    // MARK: Filing it

    @Test func aNewFreeBankIsGivenItAsAnOrdinarySet() async throws {
        let bank = try LocalBank(store: LocalStore.inMemory())
        let app = freeApp(bank: bank, sampleSet: try source())
        let catalog = try await app.client.catalog()
        let topic = try #require(catalog.topics.first)
        #expect(catalog.topics.count == 1 && topic.title == SampleSet.topic && catalog.semesters.isEmpty)
        let course = try await app.client.course(id: topic.id)
        let sets = course.folders.flatMap(\.sets)
        #expect(sets.map(\.title) == ["General knowledge sampler"])
        #expect(sets.first?.questionCount == 11)

        // An ordinary set: the person can delete it, and the sample does not come back.
        let setID = try #require(sets.first?.id)
        let deletion = try await app.client.practiceSetDeletion(id: setID)
        try await app.client.deletePracticeSet(id: setID, confirm: deletion.confirm)
        let relaunched = freeApp(bank: bank, sampleSet: try source())
        #expect(try await relaunched.client.course(id: topic.id).folders.flatMap(\.sets).isEmpty)
    }

    @Test func aBankThatIsNotNewIsLeftAlone() async throws {
        let bank = try LocalBank(store: LocalStore.inMemory())
        let setup = freeApp(bank: bank, sampleSet: nil)
        let made = try await setup.client.createTopic(title: "Pharmacology")
        let before = try await setup.client.catalog()
        let app = freeApp(bank: bank, sampleSet: try source())
        let after = try await app.client.catalog()
        #expect(after == before, "the person's own topic is all there is")
        #expect(try await app.client.course(id: made.id).folders.flatMap(\.sets).isEmpty)
    }

    @Test func aFreeModelAskedForNoSampleStartsEmpty() async throws {
        let app = freeApp(bank: try LocalBank(store: LocalStore.inMemory()), sampleSet: nil)
        let catalog = try await app.client.catalog()
        #expect(catalog.topics.isEmpty && catalog.semesters.isEmpty)
    }

    @Test func anInvitedAccountIsNeverGivenIt() async throws {
        let server = StubServer(["GET /api/semesters": .ok(#"{"semesters":[],"topics":[]}"#)])
        let (app, _) = TestApp.make(server, account: .student())
        _ = try await app.client.catalog()
        #expect(app.kind == .invited)
        #expect(server.calls == ["GET /api/semesters"], "its bank is on the server and nothing is imported into it")
    }
}
