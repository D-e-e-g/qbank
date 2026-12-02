import Foundation
import Testing

@testable import QBankKit

/// Answers the phone held while it had no connection, sent late with `givenAt`, as the server's
/// `takesAnswer` takes them: one she gave before the exam's end counts also after its time ran out,
/// and the exam is scored again with it; one given at or after the end, or to an exam that ended
/// before its time did, is refused. Invented data only.
@Suite struct LocalBankLateAnswerTests {
    private func words(_ reply: (status: Int, body: JSONValue)) -> String {
        "\(reply.status) \(reply.body["error"]?.stringValue ?? "") \(reply.body["message"]?.stringValue ?? "")"
    }

    private static let finished = "409 exam_finished This exam has ended. That answer was not saved."

    @Test func anAnswerGivenBeforeTheEndCountsAfterTheTimeRanOutAndTheExamIsScoredAgain() async throws {
        var world = try await ExamWorld.make()
        try await world.addFolder("Week 1")
        let exam = try await world.start(["Week 1"]).body
        let id = try #require(exam["id"]?.stringValue)
        #expect(exam["timeLimitSeconds"] == .number(270))
        // Long past its time, its end not recorded yet: the held answer ends it as a timeout and counts.
        world.at(5000)
        #expect(try await world.answer(try world.question(exam, "Week 1-1"), choice: 0, exam: id, givenAt: 100).status == 201)
        let first = try await world.read(id).body
        #expect(first["endReason"] == .string("timeout") && first["finishedAt"] == .string(world.time(270)))
        #expect(first["result"]?["answered"] == .number(1) && first["result"]?["fullyRight"] == .number(1))
        // Its end recorded now: another held one still counts, and how and when it ended stay.
        world.at(9000)
        #expect(try await world.answer(try world.question(exam, "Week 1-2"), choice: 1, exam: id, givenAt: 260).status == 201)
        let again = try await world.read(id).body
        #expect(again["endReason"] == .string("timeout") && again["finishedAt"] == .string(world.time(270)))
        #expect(again["result"]?["answered"] == .number(2))
        let setup = try await world.setup().body
        #expect(setup["exams"]?.arrayValue?.first?["answeredCount"] == .number(2), "past exams read the score again")
    }

    @Test func anAnswerGivenAtTheEndOrSentLiveAfterItIsRefused() async throws {
        var world = try await ExamWorld.make()
        try await world.addFolder("Week 1")
        let exam = try await world.start(["Week 1"]).body
        let id = try #require(exam["id"]?.stringValue)
        world.at(280)
        #expect(words(try await world.answer(try world.question(exam, "Week 1-1"), choice: 0, exam: id, givenAt: 270)) == Self.finished, "also in the grace")
        world.at(1000)
        #expect(words(try await world.answer(try world.question(exam, "Week 1-1"), choice: 0, exam: id)) == Self.finished, "no givenAt: only while open")
        #expect(try await world.read(id).body["result"]?["answered"] == .number(0))
    }

    @Test func anExamThatEndedBeforeItsTimeTakesNoHeldAnswer() async throws {
        var world = try await ExamWorld.make()
        try await world.addFolder("Week 1")
        let exam = try await world.start(["Week 1"]).body
        let id = try #require(exam["id"]?.stringValue)
        world.at(50)
        _ = try await world.finish(id, "left")
        world.at(60)
        #expect(words(try await world.answer(try world.question(exam, "Week 1-1"), choice: 0, exam: id, givenAt: 40)) == Self.finished)
    }

    @Test func theStatedTimeIsHeldToTheBanksClock() async throws {
        var world = try await ExamWorld.make()
        try await world.addFolder("Week 1")
        let exam = try await world.start(["Week 1"]).body
        let id = try #require(exam["id"]?.stringValue)
        // A time in the bank's future is now, while the exam runs; one before it started is its start.
        world.at(100)
        #expect(try await world.answer(try world.question(exam, "Week 1-1"), choice: 0, exam: id, givenAt: 99_999).status == 201)
        world.at(4000)
        #expect(try await world.answer(try world.question(exam, "Week 1-2"), choice: 0, exam: id, givenAt: -500).status == 201)
        let garbled = try await world.harness.send(
            "POST", "/api/attempts",
            .object([
                "clientAttemptId": .string("00000000-0000-4000-8000-0000000000ff"), "questionId": .string(try world.question(exam, "Week 1-3")),
                "response": .object(["type": .string("single"), "choice": .number(0)]), "studySessionId": .string(id), "givenAt": .string("soon"),
            ]))
        #expect(garbled.status == 400)
    }
}
