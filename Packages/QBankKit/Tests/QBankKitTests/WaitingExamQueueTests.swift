import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import QBankKit

/// A finished exam over `questions`, as the phone sends one, each answered right.
func finishedExam(_ questions: [String] = ["q1"], courseID: String = "course-1") -> ExamRecord {
    let start = Date(timeIntervalSince1970: 1_796_000_000)
    return ExamRecord(
        courseID: courseID, folderIDs: ["folder-1"], weeks: ["Week 1"], pool: .all, practiceWeeks: nil, questionIDs: questions, startedAt: start,
        finishedAt: start.addingTimeInterval(60), endReason: .finished,
        answers: questions.map { ExamRecord.Answer(clientAttemptID: "answer-\($0)", questionID: $0, response: .single(choice: 0), guessed: false, shuffle: nil) })
}

@Suite("Offline answer queue: finished exams")
struct WaitingExamQueueTests {
    /// Waits on the phone: an answer, then an exam, then an answer.
    private func answerExamAnswer(_ server: FakeServer, store: any PendingAttemptStore = InMemoryPendingAttemptStore()) async throws -> AttemptQueue {
        let queue = try AttemptQueue(store: store, sender: server)
        _ = try await queue.submit(answer("a1"), courseID: "course-1")
        try await queue.enqueue(examID: "e1", finishedExam())
        _ = try await queue.submit(answer("a2"), courseID: "course-1")
        return queue
    }

    @Test func answersAndExamsGoOutOldestFirstInTheOrderTheyWereTaken() async throws {
        let server = FakeServer(mode: .offline)
        let store = InMemoryPendingAttemptStore()
        let queue = try await answerExamAnswer(server, store: store)
        #expect(await queue.pending.map(\.id) == ["a1", "a2"])
        #expect(await queue.pendingExams.map(\.id) == ["e1"])
        #expect(try store.load().map { $0.answer?.id ?? $0.exam?.id } == ["a1", "e1", "a2"])

        server.set(.online)
        let report = await queue.flush()
        #expect(server.savedOrder == ["a1", "e1", "a2"])
        #expect(report.sent.map(\.clientAttemptID) == ["a1", "a2"])
        #expect(report.sentExams.map(\.exam.id) == ["e1"])
        #expect(report.remaining == 0 && report.stoppedBy == nil)
        #expect(await queue.waiting.isEmpty)
        #expect(try store.load().isEmpty)
    }

    @Test func anAnswerGivenAfterAnExamWaitsBehindIt() async throws {
        let server = FakeServer(mode: .offline)
        let queue = try AttemptQueue(store: InMemoryPendingAttemptStore(), sender: server)
        try await queue.enqueue(examID: "e1", finishedExam(["q1"]))
        server.set(.online)
        // Online again: her next answer to the same question goes after the exam that holds her earlier one.
        let outcome = try await queue.submit(answer("later", question: "q1"), courseID: "course-1")
        #expect(outcome == .sent(SavedAttempt.sample(id: "later", questionID: "q1")))
        #expect(server.savedOrder == ["e1", "later"])
    }

    @Test func anExamWhoseReplyWasLostIsSentAgainAndRecordedOnce() async throws {
        let server = FakeServer(mode: .loseReply)
        let queue = try AttemptQueue(store: InMemoryPendingAttemptStore(), sender: server)
        try await queue.enqueue(examID: "e1", finishedExam())
        let lost = await queue.flush()
        #expect(lost.stoppedBy == .transport(.networkConnectionLost))
        #expect(lost.remaining == 1)
        #expect(await queue.pendingExams.map(\.id) == ["e1"], "kept: the phone cannot tell whether it arrived")

        server.set(.online)
        let report = await queue.flush()
        #expect(report.sentExams.map(\.exam.id) == ["e1"])
        #expect(server.calls == 2)
        #expect(server.savedOrder == ["e1"], "recorded once")
        #expect(await queue.waiting.isEmpty)
    }

    @Test(arguments: [
        QBankError.server(ServerError(status: 409, code: .init(rawValue: "exam_id_taken"), message: "That exam id belongs to another exam. Nothing was saved.")),
        .server(ServerError(status: 400, code: .init(rawValue: "repeated_question"), message: "A question is on this exam twice. Nothing was saved.")),
        .server(ServerError(status: 404, code: .courseNotFound, message: "That course is not in the app.")),
        .server(ServerError(status: 403, code: .adminReadOnly, message: "Read only.")),
        .unexpectedResponse(status: 201, detail: "not JSON"),
    ])
    func aRefusedExamLeavesTheQueueAsNotSavedAndTheRestGoOn(refusal: QBankError) async throws {
        let server = FakeServer(mode: .offline)
        let store = InMemoryPendingAttemptStore()
        let queue = try await answerExamAnswer(server, store: store)
        server.refuse("e1", with: refusal)
        server.set(.online)
        let report = await queue.flush()
        #expect(report.refusedExams.map(\.exam.id) == ["e1"])
        #expect(report.refusedExams.first?.error == refusal)
        #expect(report.refusedExams.first?.exam.record == finishedExam(), "the refusal names the exam as it was sent")
        #expect(report.sentExams.isEmpty)
        #expect(report.sent.map(\.clientAttemptID) == ["a1", "a2"])
        #expect(report.remaining == 0)
        #expect(try store.load().isEmpty)
    }

    @Test(arguments: [
        QBankError.server(ServerError(status: 401, code: .unauthenticated, message: "Sign in to continue.")),
        // A store account whose Cloud ended: the exam goes into its bank once that is back on the phone.
        .server(ServerError(status: 403, code: .cloudRequired, message: "This needs Cloud. Your question bank is on this device.")),
        .server(ServerError(status: 403, code: .mustChangePassword, message: "New password.")),
        .server(ServerError(status: 503, code: .authUnavailable, message: "Down.")),
        .server(ServerError(status: 429, code: .tooManyAttempts, message: "Later.")),
        .transport(.notConnectedToInternet),
        .unexpectedResponse(status: 502, detail: "Bad Gateway"),
        .notSignedIn,
        .cancelled,
    ])
    func anExamWaitsThroughErrorsThatPassAndKeepsItsPlace(error: QBankError) async throws {
        let server = FakeServer(mode: .offline)
        let queue = try AttemptQueue(store: InMemoryPendingAttemptStore(), sender: server)
        try await queue.enqueue(examID: "e1", finishedExam())
        _ = try await queue.submit(answer("a1"), courseID: "course-1")
        server.set(.error(error))
        let report = await queue.flush()
        #expect(report.stoppedBy == error)
        #expect(report.remaining == 2)
        #expect(report.refusedExams.isEmpty && report.sentExams.isEmpty)
        #expect(await queue.waiting.map { $0.exam?.id ?? $0.answer?.id } == ["e1", "a1"], "nothing behind it went first")
    }

    @Test func theSameExamIsQueuedOnce() async throws {
        let store = InMemoryPendingAttemptStore()
        let queue = try AttemptQueue(store: store, sender: FakeServer(mode: .offline))
        let first = try await queue.enqueue(examID: "e1", finishedExam())
        let again = try await queue.enqueue(examID: "e1", finishedExam())
        #expect(again == first)
        #expect(try store.load().count == 1)
    }

    @Test func concurrentPassesSendAnExamOnce() async throws {
        let server = FakeServer(mode: .offline, gate: { try? await Task.sleep(for: .milliseconds(5)) })
        let queue = try await answerExamAnswer(server)
        let tried = server.calls
        server.set(.online)
        async let first = queue.flush()
        async let second = queue.flush()
        let reports = await [first, second]
        #expect(server.calls - tried == 3)
        #expect(server.savedOrder == ["a1", "e1", "a2"])
        #expect(reports.allSatisfy { $0.remaining == 0 })
    }

    @Test func signingOutForgetsWaitingExamsToo() async throws {
        let store = InMemoryPendingAttemptStore()
        let queue = try await answerExamAnswer(FakeServer(mode: .offline), store: store)
        try await queue.removeAll()
        #expect(await queue.waiting.isEmpty)
        #expect(try store.load().isEmpty)
    }

    @Test func pendingCountsOnlyAnswers() async throws {
        let queue = try await answerExamAnswer(FakeServer(mode: .offline))
        #expect(await queue.pendingCount() == 2)
        #expect(await queue.pendingCount(courseID: "course-1") == 2)
        #expect(await queue.pendingExams.map(\.courseID) == ["course-1"])
    }

    // MARK: The file

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("QBankKitTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func todaysFile() throws -> URL {
        try #require(Bundle.module.url(forResource: "pending-attempts-before-exams", withExtension: "json", subdirectory: "Fixtures/waiting"))
    }

    /// The file a build from before exams wrote, byte for byte: every answer in it reads and is sent
    /// in its order, none twice.
    @Test func aFileWrittenByTodaysBuildsReadsAndEveryAnswerInItIsSentInOrder() async throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("pending-attempts.json")
        try FileManager.default.copyItem(at: try todaysFile(), to: file)
        let store = FilePendingAttemptStore(fileURL: file)

        let waiting = try store.load()
        #expect(waiting.allSatisfy { $0.exam == nil })
        let answers = waiting.compactMap(\.answer)
        #expect(answers.map(\.id) == ["6f1c2a40-0d8e-4b8e-9a51-1f0e7c3d2b11", "8d2e3b51-1e9f-4c9f-ab62-2a1f8d4e3c22", "9e3f4c62-2fa0-4da0-bc73-3b2a9e5f4d33"])
        #expect(answers.map(\.courseID) == ["c0a1b2c3-d4e5-4f60-8172-839405162738", "c0a1b2c3-d4e5-4f60-8172-839405162738", nil])
        #expect(answers[0].queuedAt == Date(timeIntervalSince1970: 1_796_000_000.25))
        #expect(answers[1].submission.guessed && answers[1].submission.shuffle == .match(choices: ["Class B", "Class A"]))
        #expect(answers[1].submission.response == .match(choices: ["Class A", nil]))
        #expect(answers[2].submission.fromReview)

        // An exam joins behind them, and they keep their place.
        let server = FakeServer(mode: .offline)
        let queue = try AttemptQueue(store: store, sender: server)
        try await queue.enqueue(examID: "e1", finishedExam())
        let reopened = try AttemptQueue(store: store, sender: server)
        #expect(await reopened.pending == answers)
        server.set(.online)
        let report = await reopened.flush()
        #expect(server.savedOrder == answers.map(\.id) + ["e1"])
        #expect(report.sent.map(\.clientAttemptID) == answers.map(\.id))
        #expect(try store.load().isEmpty)
    }

    /// Answers alone are written exactly as before exams, so a file with no exam in it still reads
    /// in a build from before them.
    @Test func answersAloneAreWrittenAsTodaysBuildsWriteThem() throws {
        let today = try Data(contentsOf: try todaysFile())
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FilePendingAttemptStore(fileURL: directory.appendingPathComponent("pending-attempts.json"))
        try store.save(try FilePendingAttemptStore(fileURL: try todaysFile()).load())
        #expect(try Data(contentsOf: store.fileURL) == today)
    }

    @Test func waitingExamsAndAnswersSurviveARestartInTheirOrder() async throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FilePendingAttemptStore(fileURL: directory.appendingPathComponent("pending-attempts.json"))
        let before: [WaitingItem]
        do {
            let queue = try await answerExamAnswer(FakeServer(mode: .offline), store: store)
            before = await queue.waiting
        }
        let reopened = try AttemptQueue(store: store, sender: FakeServer(mode: .offline))
        #expect(await reopened.waiting == before)
        #expect(await reopened.pendingExams.first?.record == finishedExam())
    }

    /// A write that fails leaves the file as it was, every waiting answer in it, and the exam not taken.
    @Test func aFailedWriteLeavesThePreviousFileIntact() async throws {
        let directory = scratch()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("pending-attempts.json")
        try FileManager.default.copyItem(at: try todaysFile(), to: file)
        let before = try Data(contentsOf: file)
        let store = FilePendingAttemptStore(fileURL: file)
        let queue = try AttemptQueue(store: store, sender: FakeServer(mode: .offline))

        // The folder takes no new file, so the atomic write cannot replace the old one.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        await #expect(throws: StorageError.self) { try await queue.enqueue(examID: "e1", finishedExam()) }
        await #expect(throws: QBankError.self) { try await queue.submit(answer("a9"), courseID: nil) }

        #expect(try Data(contentsOf: file) == before)
        #expect(await queue.pendingExams.isEmpty)
        #expect(await queue.pending.map(\.id) == (try store.load().compactMap(\.answer).map(\.id)))
        #expect(await queue.pending.count == 3)
    }

    @Test func aFileWithAnEntryOfNoKnownKindDoesNotRead() throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("pending-attempts.json")
        try Data(#"[{"queuedAt":"2026-11-30T00:53:20.250Z","something":{}}]"#.utf8).write(to: file)
        #expect(throws: StorageError.self) { try FilePendingAttemptStore(fileURL: file).load() }
    }
}
