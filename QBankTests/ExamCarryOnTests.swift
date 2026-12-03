import Foundation
import QBankKit
import Testing
@testable import QBank

/// An exam QBank runs carries on when the connection drops midway: each answer is held on the phone
/// with when she gave it by the server's clock, she moves on, and the held answers go when the
/// connection is back, before the end, so QBank scores them, also once the time ran out.
@MainActor
struct ExamCarryOnTests {
    /// The exam's clock, which the test moves on.
    final class Clock {
        let start = ContinuousClock.now
        var elapsed = Duration.zero
        var now: ContinuousClock.Instant { start.advanced(by: elapsed) }
    }

    /// A runner over `app` whose shuffles keep the stored order and whose ids count up.
    static func model(_ app: AppModel, clock: Clock) -> ExamModel {
        var next = 0
        return ExamModel(
            app: app, examID: "e1", clock: { clock.now }, sleep: { _ in },
            makeLayout: { body in
                if case .single(let options) = body { return .options(order: Array(options.indices)) }
                return .plain
            },
            newAttemptID: {
                next += 1
                return "attempt-\(next)"
            }
        )
    }

    static func app(_ server: StubServer, storage: PhoneStorage = .memory(), connection: Connection = Connection()) -> AppModel {
        TestApp.make(server, account: .student(), storage: storage, connection: connection).0
    }

    /// The exam's `serverNow` in `StudyBodies.exam`, plus `seconds`.
    static func serverTime(_ seconds: Int) -> String {
        QBankJSON.formatDate(Date(timeIntervalSince1970: 1_791_763_500 + Double(seconds)))
    }

    /// What every answer sent said: its id and when she gave it, in order.
    static func sent(_ server: StubServer) -> [[String]] {
        server.requests.filter { $0.url?.path() == "/api/attempts" }.compactMap { request in
            guard let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] else { return nil }
            return [body["clientAttemptId"] as? String ?? "", body["givenAt"] as? String ?? "none"]
        }
    }

    private func settle(_ until: () -> Bool) async {
        for _ in 0..<300 where !until() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Answers the question on screen with its first choice, `seconds` after the exam was read.
    private func answer(_ model: ExamModel, at seconds: Int, clock: Clock) async {
        clock.elapsed = .seconds(seconds)
        model.update(.single(0))
        await model.submit()
    }

    @Test func aDroppedConnectionHoldsEachAnswerOnThePhoneAndSheMovesOn() async throws {
        let server = StubServer(["GET /api/exams/e1": .ok(StudyBodies.exam()), "POST /api/attempts": .offline])
        let app = Self.app(server)
        let clock = Clock()
        let model = Self.model(app, clock: clock)
        await model.load()
        await answer(model, at: 30, clock: clock)
        #expect(model.items[0].submitted, "held on the phone, it counts as given")
        #expect(model.index == 1)
        #expect(model.isAnswering)
        #expect(model.problem == nil)
        #expect(model.isHolding)
        await answer(model, at: 75, clock: clock)
        #expect(model.index == 2)
        #expect(model.heldCount == 2)
        #expect(model.progress == 2.0 / 3)
        let held = try #require(app.offline).heldAnswers(examID: "e1")
        #expect(held.map(\.id) == ["attempt-1", "attempt-2"])
        #expect(held.map(\.submission.givenAt) == [QBankJSON.parseDate(Self.serverTime(30)), QBankJSON.parseDate(Self.serverTime(75))])
        #expect(held.allSatisfy { $0.submission.studySessionID == "e1" && $0.courseID == "c1" })
        // Like an exam taken on the phone, they count in the course once QBank has them.
        #expect(await app.offline?.waitingProgress().isEmpty == true)
        #expect(server.calls.filter { $0 == "POST /api/exams/e1/finish" }.isEmpty)
    }

    @Test func backBeforeTheEndTheHeldAnswersGoInOrderBeforeTheFinish() async throws {
        let server = StubServer(["GET /api/exams/e1": .ok(StudyBodies.exam()), "POST /api/attempts": .offline])
        let app = Self.app(server)
        let clock = Clock()
        let model = Self.model(app, clock: clock)
        await model.load()
        await answer(model, at: 30, clock: clock)
        await answer(model, at: 75, clock: clock)
        // Back online: the last answer goes behind the two held ones, then the exam finishes.
        server.script(
            "POST /api/attempts",
            (1...3).map { StubServer.Reply(status: 201, body: StudyBodies.saved(question: "e1-q\($0 - 1)", attempt: "attempt-\($0)")) })
        server["POST /api/exams/e1/finish"] = .ok(StudyBodies.exam(ended: "finished", result: StudyBodies.result()))
        await answer(model, at: 120, clock: clock)
        await settle { model.phase == .ended }
        #expect(model.phase == .ended)
        let tries = Self.sent(server)
        #expect(Array(tries.suffix(3)) == [["attempt-1", Self.serverTime(30)], ["attempt-2", Self.serverTime(75)], ["attempt-3", Self.serverTime(120)]])
        #expect(server.calls.last == "POST /api/exams/e1/finish")
        #expect(model.heldCount == 0)
    }

    @Test func endingWithoutAConnectionWaitsForTheHeldAnswersThenFinishes() async throws {
        let server = StubServer(["GET /api/exams/e1": .ok(StudyBodies.exam()), "POST /api/attempts": .offline])
        let connection = Connection()
        let app = Self.app(server, connection: connection)
        let clock = Clock()
        let model = Self.model(app, clock: clock)
        await model.load()
        connection.update(isOnline: false)
        await answer(model, at: 30, clock: clock)
        #expect(model.isHolding)
        #expect(WaitingBanner.message(isOnline: model.isOnline) == "No connection. Keep going: your answers are kept on this \(Device.noun) and send when you are back online.")
        await model.end(.left)
        #expect(model.running == .endPending(.left, problem: ExamModel.heldProblem(isOnline: false), isTrying: false))
        #expect(model.problem == "No connection. Your answers are kept on this \(Device.noun), and the exam finishes once they are sent. QBank keeps trying.")
        #expect(!server.calls.contains("POST /api/exams/e1/finish"), "the end would leave her held answer out")

        server["POST /api/attempts"] = StubServer.Reply(status: 201, body: StudyBodies.saved(question: "e1-q0", attempt: "attempt-1"))
        server["POST /api/exams/e1/finish"] = .ok(StudyBodies.exam(ended: "left", result: StudyBodies.result()))
        connection.update(isOnline: true)
        clock.elapsed = .seconds(32)
        model.tick()
        await settle { model.phase == .ended }
        #expect(model.phase == .ended)
        #expect(server.calls.suffix(2) == ["POST /api/attempts", "POST /api/exams/e1/finish"])
        #expect(Self.sent(server).last == ["attempt-1", Self.serverTime(30)])
    }

    @Test func theResultSaysWhyItsHeldAnswersWait() {
        #expect(
            OfflineBanner.examAnswersWaiting(2, isOnline: false).message
                == "Kept on this \(Device.noun) when the connection dropped. QBank adds them to this result when you are back online.")
        #expect(
            OfflineBanner.examAnswersWaiting(1, isOnline: true).message
                == "Kept on this \(Device.noun) because QBank cannot be reached. QBank adds it to this result once it is back.")
    }

    @Test func backAfterTheEndTheHeldAnswersCountAndQBanksRescoredResultShows() async throws {
        let server = StubServer(["GET /api/exams/e1": .ok(StudyBodies.exam()), "POST /api/attempts": .offline, "POST /api/exams/e1/finish": .offline])
        let app = Self.app(server)
        let clock = Clock()
        let model = Self.model(app, clock: clock)
        await model.load()
        await answer(model, at: 300, clock: clock)
        await answer(model, at: 590, clock: clock)
        // The time runs out with no connection: the end waits, as a timeout, for the held answers.
        clock.elapsed = .seconds(601)
        model.tick()
        await settle { !model.isBusy }
        #expect(model.pendingEnd == .timeout)
        #expect(model.problem == ExamModel.heldProblem(isOnline: true))
        #expect(WaitingBanner.message(isOnline: model.isOnline) == "QBank cannot be reached. Keep going: your answers are kept on this \(Device.noun) and send when QBank is back.")
        #expect(model.pendingEndNote(.timeout) == "Time is up. Finish the exam to see your result.")

        // Back long after the end: QBank takes both, as given before it, and scores the exam again.
        server.script(
            "POST /api/attempts",
            (1...2).map { StubServer.Reply(status: 201, body: StudyBodies.saved(question: "e1-q\($0 - 1)", attempt: "attempt-\($0)")) })
        let rescored = StudyBodies.result().replacingOccurrences(of: #""answered":1"#, with: #""answered":2"#)
        server["POST /api/exams/e1/finish"] = .ok(StudyBodies.exam(ended: "timeout", result: rescored))
        clock.elapsed = .seconds(3600)
        model.tick()
        await settle { model.phase == .ended }
        #expect(model.phase == .ended)
        #expect(Array(Self.sent(server).suffix(2)) == [["attempt-1", Self.serverTime(300)], ["attempt-2", Self.serverTime(590)]])
        #expect(server.calls.last == "POST /api/exams/e1/finish")
        #expect(try #require(server.requests.last?.httpBody).contains(Data(#""reason":"timeout""#.utf8)))
        #expect(model.exam?.endReason == .timeout)
        #expect(model.exam?.result?.answered == 2, "the result is QBank's, scored with the held answers")
    }

    @Test func anExamFoundEndedWhileAnswersAreHeldReadsItsResultAgainOnceTheyAreSent() async throws {
        let server = StubServer(["GET /api/exams/e1": .ok(StudyBodies.exam()), "POST /api/attempts": .offline])
        let app = Self.app(server)
        let clock = Clock()
        let model = Self.model(app, clock: clock)
        await model.load()
        await answer(model, at: 30, clock: clock)
        // She comes back to the app after the time ran out; QBank ended the exam without her answer.
        server["GET /api/exams/e1"] = .ok(StudyBodies.exam(ended: "timeout", result: StudyBodies.result()))
        await model.resync()
        #expect(model.isEnded)
        #expect(model.heldCount == 1, "the result says an answer still waits")
        #expect(!model.isHolding)

        server["POST /api/attempts"] = StubServer.Reply(status: 201, body: StudyBodies.saved(question: "e1-q0", attempt: "attempt-1"))
        let rescored = StudyBodies.result().replacingOccurrences(of: #""answered":1"#, with: #""answered":2"#)
        server["GET /api/exams/e1"] = .ok(StudyBodies.exam(ended: "timeout", result: rescored))
        await app.offline?.send()
        #expect(model.heldCount == 0)
        await model.readRescored()
        #expect(model.exam?.result?.answered == 2)
    }

    @Test func aForceQuitWhileAnswersAreHeldLosesNothing() async throws {
        let storage = PhoneStorage.memory()
        let server = StubServer(["GET /api/exams/e1": .ok(StudyBodies.exam()), "POST /api/attempts": .offline])
        let clock = Clock()
        do {
            let model = Self.model(Self.app(server, storage: storage), clock: clock)
            await model.load()
            await answer(model, at: 30, clock: clock)
            #expect(model.heldCount == 1)
        }
        // Relaunched, still without a connection: QBank does not have the answer, the phone does.
        let app = Self.app(server, storage: storage)
        #expect(app.offline?.heldAnswers(examID: "e1").map(\.id) == ["attempt-1"])
        let model = Self.model(app, clock: Clock())
        await model.load()
        #expect(model.items.map(\.submitted) == [true, false, false], "her held answer is not asked again")
        #expect(model.index == 1)
        #expect(model.isHolding)
        await app.offline?.send()
        #expect(model.heldCount == 1)

        server["POST /api/attempts"] = StubServer.Reply(status: 201, body: StudyBodies.saved(question: "e1-q0", attempt: "attempt-1"))
        await app.offline?.send()
        #expect(Self.sent(server).last == ["attempt-1", Self.serverTime(30)], "sent once back, with its own id and when she gave it")
        #expect(model.heldCount == 0)
    }

    @Test func aHeldAnswerShowsUnderItsExamInSavedForOffline() async throws {
        let server = StubServer(["GET /api/exams/e1": .ok(StudyBodies.exam()), "POST /api/attempts": .offline])
        let app = Self.app(server)
        let clock = Clock()
        let model = Self.model(app, clock: clock)
        await model.load()
        await answer(model, at: 30, clock: clock)
        await answer(model, at: 60, clock: clock)
        let groups = try #require(await app.offline?.waitingGroups())
        #expect(groups.map(\.id) == ["e1"])
        #expect(groups.map(\.count) == [2])
        #expect(groups.map(\.title) == ["Exam"], "the course is not saved on this \(Device.noun), so it is not named")
    }
}
