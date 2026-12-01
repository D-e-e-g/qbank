import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import QBankKit

/// `PUT /api/exams/{id}`: an exam taken on the phone, sent once it is over, against the server's
/// recordings, through the waiting queue and the real client.
@Suite("Contract: recording an exam taken on the phone")
struct ExamRecordContractTests {
    /// The id in a recorded `PUT /api/exams/{id}`.
    private func examID(_ fixture: Fixture) -> String { String(fixture.request.path.split(separator: "/").last ?? "") }

    /// The recorded exam taken again on the phone: its questions in its order, started when it
    /// started, the answers sent given a second in, and ended as sent.
    private func phoneExam(_ name: String) throws -> PhoneExam {
        let fixture = try Fixture.load(name)
        let sent = try #require(fixture.request.body).decode(ExamRecord.self)
        let recorded = try fixture.decodeBody(RecordedExam.self).exam
        let folder = try #require(sent.folderIDs.first)
        var exam = PhoneExam(
            id: examID(fixture), courseID: sent.courseID, courseCode: recorded.courseCode, courseTitle: recorded.courseTitle, weeks: sent.weeks, folderIDs: sent.folderIDs,
            pool: sent.pool, practiceWeeks: sent.practiceWeeks, timeLimitSeconds: recorded.timeLimitSeconds, startedAt: sent.startedAt,
            items: recorded.questions.map { PhoneExam.Item(question: $0, weekLabel: $0.weekLabel ?? "", fromExamBank: false, folderID: folder) },
            folders: [PhoneExam.Folder(id: folder, name: try #require(sent.weeks.first))])
        for answer in sent.answers {
            try exam.answer(
                answer.questionID, response: answer.response, shuffle: answer.shuffle, guessed: answer.guessed, at: sent.startedAt.addingTimeInterval(1),
                clientAttemptID: answer.clientAttemptID)
        }
        exam.finish(sent.endReason, at: sent.finishedAt)
        return exam
    }

    @Test func anOpenExamHasNothingToSend() throws {
        var exam = try phoneExam("exam-record-practice")
        #expect(exam.record != nil)
        exam = PhoneExam(
            id: exam.id, courseID: exam.courseID, courseCode: exam.courseCode, courseTitle: exam.courseTitle, weeks: exam.weeks, folderIDs: exam.folderIDs, pool: exam.pool,
            practiceWeeks: exam.practiceWeeks, timeLimitSeconds: exam.timeLimitSeconds, startedAt: exam.startedAt, items: exam.items, folders: exam.folders)
        #expect(exam.record == nil)
    }

    /// The phone sends exactly what the server took, waiting in the queue and sent through the real
    /// client, and reads the exam the server recorded. The server's result is the one the phone scored.
    @Test func aFinishedExamWaitsThenGoesUpWholeAndReadsBackRecorded() async throws {
        let fixture = try Fixture.load("exam-record-practice")
        let exam = try phoneExam("exam-record-practice")
        let record = try #require(exam.record)
        #expect(try JSONValue(encoding: record) == fixture.request.body)

        let transport = try FixtureTransport([fixture])
        let (client, _) = TestClient.make(transport)
        let queue = try AttemptQueue(store: InMemoryPendingAttemptStore(), sender: client)
        try await queue.enqueue(examID: exam.id, record)
        let report = await queue.flush()
        try expectRequest(transport.requests.first, matches: fixture)
        let recorded = try #require(report.sentExams.first)
        #expect(report.remaining == 0 && report.refusedExams.isEmpty)
        #expect(recorded.exam.id == exam.id)
        #expect(recorded.exam.status == .ended && recorded.exam.endReason == .finished)
        #expect(recorded.leftOutAnswers.isEmpty)
        #expect(try exam.resultJSON() == fixture.response.body["result"])
        #expect(recorded.exam.result == (try exam.result(at: exam.startedAt)))
    }

    /// The reply was lost and the exam sent again: the server answers with the exam it recorded.
    @Test func sendingItAgainReadsTheSameRecordedExam() async throws {
        let first = try Fixture.load("exam-record-practice").decodeBody(RecordedExam.self)
        let fixture = try Fixture.load("exam-record-practice-again")
        #expect(fixture.response.status == 200)
        #expect(fixture.request.body == (try Fixture.load("exam-record-practice").request.body))
        let transport = try FixtureTransport([fixture])
        let (client, _) = TestClient.make(transport)
        let again = try await client.recordExam(id: examID(fixture), try #require(fixture.request.body).decode(ExamRecord.self))
        try expectRequest(transport.requests.first, matches: fixture)
        // The same exam, as it was recorded: only the server's clock in the answer moved on.
        #expect(again.exam.id == first.exam.id && again.exam.result == first.exam.result)
        #expect(again.exam.startedAt == first.exam.startedAt && again.exam.finishedAt == first.exam.finishedAt && again.exam.endReason == first.exam.endReason)
        #expect(again.leftOutAnswers == first.leftOutAnswers)
        #expect(fixture.response.body["receivedAt"] == (try Fixture.load("exam-record-practice").response.body["receivedAt"]))
    }

    @Test func anAnswerTheServerCannotScoreIsLeftOutAndTheExamRecorded() async throws {
        let fixture = try Fixture.load("exam-record-left-out")
        let sent = try #require(fixture.request.body).decode(ExamRecord.self)
        let transport = try FixtureTransport([fixture])
        let (client, _) = TestClient.make(transport)
        let recorded = try await client.recordExam(id: examID(fixture), sent)
        #expect(recorded.leftOutAnswers.map(\.clientAttemptID) == sent.answers.map(\.clientAttemptID))
        #expect(recorded.leftOutAnswers.first?.error == "invalid_response")
        #expect(recorded.exam.result?.answered == 0, "its question reads as Not answered")
        // One question has 90 seconds: the two minutes it took are a timeout at its end.
        #expect(recorded.exam.endReason == .timeout)
    }

    /// A refusal that sending again cannot change leaves the queue, named, and what waits behind it goes on.
    @Test(arguments: ["exam-record-id-taken", "exam-record-repeated-question"])
    func aRefusedExamLeavesTheQueue(name: String) async throws {
        let fixture = try Fixture.load(name)
        let transport = try FixtureTransport([fixture])
        let (client, _) = TestClient.make(transport)
        let queue = try AttemptQueue(store: InMemoryPendingAttemptStore(), sender: client)
        try await queue.enqueue(examID: examID(fixture), try #require(fixture.request.body).decode(ExamRecord.self))
        let report = await queue.flush()
        try expectRequest(transport.requests.first, matches: fixture)
        let refused = try #require(report.refusedExams.first)
        guard case .server(let error) = refused.error else {
            Issue.record("not the server's refusal: \(refused.error)")
            return
        }
        #expect(error.status == fixture.response.status)
        #expect(error.code.rawValue == fixture.response.body["error"]?.stringValue)
        #expect(report.remaining == 0)
        #expect(await queue.waiting.isEmpty)
    }

    /// Without a session the exam stays, to go once she signs in again.
    @Test func withoutASessionTheExamWaits() async throws {
        let fixture = try Fixture.load("exam-record-signed-out")
        let (client, _) = TestClient.make(try FixtureTransport([fixture]))
        let queue = try AttemptQueue(store: InMemoryPendingAttemptStore(), sender: client)
        try await queue.enqueue(examID: examID(fixture), try #require(fixture.request.body).decode(ExamRecord.self))
        let report = await queue.flush()
        #expect(report.stoppedBy?.needsSignIn == true)
        #expect(report.remaining == 1)
        #expect(await queue.pendingExams.map(\.id) == [examID(fixture)])
    }
}
