import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import QBankKit

/// The exam length chosen at the start, against the server's recordings: the rules that offer it,
/// the preview and the start at each length, a length the server does not offer, and an exam of 60
/// taken on the phone. The phone's own plan gives the server's numbers at each length.
@Suite("Contract: exam length")
struct ExamLengthContractTests {
    /// Week 1 holds 30 questions, Week 2 holds 45.
    static let week1 = "f0000000-0000-4000-8000-000000000a01"
    static let week2 = "f0000000-0000-4000-8000-000000000a02"

    @Test func theRulesOfferTheLengthsInOrder() throws {
        let rules = try Fixture.load("exam-setup-lengths").decodeBody(ExamSetup.self).rules
        #expect(rules.lengths == [.questions(20), .questions(40), .questions(60), .all])
        #expect(rules.defaultLength == .questions(40) && rules.secondsPerQuestion == 90 && rules.allMaxQuestions == 1000)
        #expect(rules == ExamPlanner.rules)
    }

    @Test(arguments: [
        ("exam-setup-length-20", ExamLength.questions(20), 20, 1800),
        ("exam-setup-length-fewer", ExamLength.questions(60), 45, 4050),
        ("exam-setup-length-all", ExamLength.all, 45, 4050),
    ])
    func thePreviewAsksForTheLength(name: String, length: ExamLength, questions: Int, seconds: Int) async throws {
        let fixture = try Fixture.load(name)
        let transport = try FixtureTransport([fixture])
        let (client, _) = TestClient.make(transport)
        let setup = try await client.examSetup(courseID: courseID(of: fixture), folderIDs: [Self.week2], pool: .all, length: length)
        try expectRequest(transport.requests.first, matches: fixture)
        let preview = try #require(setup.preview)
        #expect(preview.questionCount == questions && preview.timeLimitSeconds == seconds && preview.folders.map(\.drawn) == [questions])
        let phone = ExamPlanner.plan([ExamPlanner.Pool(label: Self.week2, questionCount: 45)], length: length, rules: setup.rules)
        #expect(phone.questionCount == questions && phone.timeLimitSeconds == seconds)
    }

    @Test(arguments: [
        ("exam-start-length-20", ExamLength.questions(20), [8, 12]),
        ("exam-start-length-60", ExamLength.questions(60), [24, 36]),
        ("exam-start-length-all", ExamLength.all, [30, 45]),
    ])
    func theStartSendsTheLength(name: String, length: ExamLength, split: [Int]) async throws {
        let fixture = try Fixture.load(name)
        let transport = try FixtureTransport([fixture])
        let (client, _) = TestClient.make(transport)
        let started = try await client.startExam(courseID: courseID(of: fixture), folderIDs: [Self.week1, Self.week2], pool: .all, length: length, replaces: nil)
        try expectRequest(transport.requests.first, matches: fixture)
        guard case .started(let exam) = started else {
            Issue.record("no exam started: \(started)")
            return
        }
        let count = split.reduce(0, +)
        #expect(exam.questions.count == count && exam.timeLimitSeconds == count * 90)
        #expect(["Week 1", "Week 2"].map { week in exam.questions.count { $0.weekLabel == week } } == split)
        let phone = ExamPlanner.plan([ExamPlanner.Pool(label: Self.week1, questionCount: 30), ExamPlanner.Pool(label: Self.week2, questionCount: 45)], length: length)
        #expect(phone.draws.map(\.drawn) == split && phone.timeLimitSeconds == exam.timeLimitSeconds)
    }

    @Test func aLengthTheServerDoesNotOfferIsRefused() async throws {
        let fixture = try Fixture.load("exam-start-length-invalid")
        let transport = try FixtureTransport([fixture])
        let (client, _) = TestClient.make(transport)
        do {
            _ = try await client.startExam(courseID: courseID(of: fixture), folderIDs: [Self.week1, Self.week2], pool: .all, length: .questions(30), replaces: nil)
            Issue.record("a length of 30 started an exam")
        } catch {
            guard case .server(let server) = error else {
                Issue.record("not a server refusal: \(error)")
                return
            }
            #expect(server.status == 400 && server.code.rawValue == "invalid_request")
        }
        try expectRequest(transport.requests.first, matches: fixture)
    }

    @Test func anExamOfSixtyTakenOnThePhoneIsTimedAtNinetySecondsAQuestion() throws {
        let recorded = try Fixture.load("exam-record-length-60").decodeBody(RecordedExam.self)
        #expect(recorded.exam.questions.count == 60 && recorded.exam.timeLimitSeconds == 5400 && recorded.exam.endReason == .finished)
    }

    @Test func aLengthIsSentAsTheServerWritesIt() throws {
        let encoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode([ExamLength.questions(60), .all]))
        #expect(encoded == .array([.number(60), .string("all")]))
        #expect(try JSONDecoder().decode([ExamLength].self, from: Data(#"[20,"all"]"#.utf8)) == [.questions(20), .all])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ExamLength.self, from: Data(#""40""#.utf8)) }
        #expect(ExamLength.questions(20).queryValue == "20" && ExamLength.all.queryValue == "all")
    }

    /// A setup saved before the choice, or from a server from before it, offers only the default
    /// length; a length this app does not know is left out rather than failing the read.
    @Test func rulesFromBeforeTheChoiceOfferOnlyTheDefault() throws {
        let old = try QBankJSON.decoder.decode(ExamRules.self, from: Data(#"{"maxQuestions":40,"fullTimeSeconds":3600,"secondsPerQuestion":90}"#.utf8))
        #expect(old.lengths == [.questions(40)] && old.allMaxQuestions == 40)
        let unknown = try QBankJSON.decoder.decode(
            ExamRules.self, from: Data(#"{"maxQuestions":40,"fullTimeSeconds":3600,"secondsPerQuestion":90,"lengths":[20,"half",40],"allMaxQuestions":1000}"#.utf8))
        #expect(unknown.lengths == [.questions(20), .questions(40)])
    }
}
