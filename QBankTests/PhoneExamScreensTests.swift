import Foundation
import QBankKit
import Testing
@testable import QBank

/// An exam taken on the phone without a connection, through the screens' models: Exam setup working
/// from the saved copy, the runner writing each answer to the exam's file, a relaunch mid-exam, the
/// time running out, and the result waiting to be sent until QBank has it. Invented data only.
extension ExamModelTests {
    /// A runner over the phone's exam, with its shuffles keeping the stored order and its ids counting up.
    static func phoneModel(
        _ app: AppModel, examID: String = "e0000000-0000-4000-8000-000000000001", clock: @escaping () -> ContinuousClock.Instant = { .now }
    ) -> ExamModel {
        var next = 0
        return ExamModel(
            app: app, examID: examID, clock: clock, sleep: { _ in },
            makeLayout: { body in
                if case .single(let options) = body { return .options(order: Array(options.indices)) }
                return .plain
            },
            newAttemptID: {
                next += 1
                return "attempt-\(next)"
            })
    }

    static func phoneApp(_ storage: PhoneStorage, server: StubServer = StubServer(), online: Bool = false) -> AppModel {
        TestApp.make(server, account: .student(), storage: storage, connection: Connection(isOnline: online)).0
    }

    static let phoneExamID = "e0000000-0000-4000-8000-000000000001"

    @Test func aPhoneExamWritesEachAnswerToItsFileAndFinishesOnThePhone() async throws {
        let storage = try await PhoneExamCourse.storage()
        try await PhoneExamCourse.startExam(in: storage, at: Date())
        let server = StubServer()
        let app = Self.phoneApp(storage, server: server)
        let model = Self.phoneModel(app)
        await model.load()
        #expect(model.isOnPhone && model.running == .answering(problem: nil))
        #expect(model.questions.map(\.id) == ["set1-q0", "set1-q1", "set1-q2"])
        #expect(abs(model.secondsLeft - 270) < 2, "3 questions at 90 seconds, on the phone's clock")

        model.update(.single(0))
        await model.submit()
        #expect(model.items[0].submitted && model.index == 1)
        let kept = try #require(try storage.open("a1").exams.exams().first)
        #expect(kept.answers.map(\.questionID) == ["set1-q0"], "written to the exam's file before it counts")
        #expect(kept.answers.first?.clientAttemptID == "attempt-1")

        await model.skip()
        #expect(model.index == 2)
        model.update(.single(1))
        await model.submit()
        #expect(model.index == 1 && model.isReturning, "back to the skipped one")
        #expect(!model.isHolding, "nothing is held for QBank: the exam is on the phone")
        model.update(.single(0))
        await model.submit()
        for _ in 0..<300 where !model.isEnded { try? await Task.sleep(for: .milliseconds(10)) }

        #expect(model.isEnded)
        #expect(model.exam?.endReason == .finished)
        #expect(model.exam?.result?.fullyRight == 2 && model.exam?.result?.missed == 1)
        #expect(model.isWaitingToSend)
        #expect(app.offline?.waitingExams.map(\.id) == [Self.phoneExamID])
        #expect(server.requests.allSatisfy { $0.url?.path().hasPrefix("/api/exams") == false }, "nothing asked of QBank")
    }

    @Test func aRelaunchMidExamCarriesOnWithItsAnswersAndTheTimeReallyLeft() async throws {
        let storage = try await PhoneExamCourse.storage()
        try await PhoneExamCourse.startExam(in: storage, at: Date().addingTimeInterval(-100))
        let first = Self.phoneModel(Self.phoneApp(storage))
        await first.load()
        first.update(.single(0))
        await first.submit()

        // The app is force-quit and opened again: a new app over the same files.
        let again = Self.phoneModel(Self.phoneApp(storage))
        await again.load()
        #expect(again.isOnPhone && again.isRunning)
        #expect(again.items.map(\.submitted) == [true, false, false])
        #expect(again.index == 1 && again.countText == "2 of 3")
        #expect(abs(again.secondsLeft - 170) < 2, "the time kept running while the app was closed")
    }

    @Test func whenTheTimeRunsOutOnThePhoneTheExamEndsAsATimeoutAndWaits() async throws {
        let storage = try await PhoneExamCourse.storage()
        try await PhoneExamCourse.startExam(in: storage, at: Date().addingTimeInterval(-268))
        let app = Self.phoneApp(storage)
        var time = ContinuousClock.now
        let model = Self.phoneModel(app, clock: { time })
        await model.load()
        #expect(model.isRunning && model.secondsLeft < 3)
        time = time.advanced(by: .seconds(3))
        model.tick()
        for _ in 0..<300 where !model.isEnded { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isEnded && model.exam?.endReason == .timeout)
        #expect(model.isWaitingToSend)
        #expect(app.offline?.waitingExams.count == 1)
    }

    @Test func anExamWhoseTimeRanOutWhileTheAppWasClosedOpensOnItsResultAndJoinsTheQueue() async throws {
        let storage = try await PhoneExamCourse.storage()
        try await PhoneExamCourse.startExam(in: storage, at: Date().addingTimeInterval(-400))
        let app = Self.phoneApp(storage)
        for _ in 0..<300 where app.offline?.waitingExams.isEmpty == true { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(app.offline?.waitingExams.map(\.id) == [Self.phoneExamID], "counted as waiting once the app opens, before any screen shows it")
        let model = Self.phoneModel(app)
        await model.load()
        #expect(model.isEnded && model.exam?.endReason == .timeout && model.exam?.result?.unanswered == 3)
        #expect(app.offline?.waitingExams.map(\.id) == [Self.phoneExamID])
    }

    @Test func onceQBankHasItTheResultIsQBanks() async throws {
        let storage = try await PhoneExamCourse.storage()
        try await PhoneExamCourse.startExam(in: storage, at: Date())
        let server = StubServer()
        let connection = Connection(isOnline: false)
        let app = TestApp.make(server, account: .student(), storage: storage, connection: connection).0
        let model = Self.phoneModel(app)
        await model.load()
        await model.end(.left)
        #expect(model.isEnded && model.isWaitingToSend && model.isHeldOnPhone)

        let recorded = StudyBodies.exam(id: Self.phoneExamID, ended: "left", result: StudyBodies.result())
        server["PUT /api/exams/\(Self.phoneExamID)"] = .ok(String(recorded.dropLast()) + #","leftOutAnswers":[]}"#)
        server["GET /api/exams/\(Self.phoneExamID)"] = .ok(recorded)
        connection.update(isOnline: true)
        await app.offline?.send()
        #expect(app.offline?.waitingExams.isEmpty == true)
        #expect(!model.isHeldOnPhone, "the phone's copy goes once QBank has it")
        #expect(try storage.open("a1").exams.exams().isEmpty)
        await model.readSent()
        #expect(!model.isOnPhone && !model.isWaitingToSend)
        let serverResult = try PhoneExamCourse.decode(ExamResult.self, StudyBodies.result())
        #expect(model.exam?.result == serverResult)
    }
}

/// Exam setup working from the copy saved on the phone.
@MainActor
struct ExamSetupOnPhoneTests {
    private func model(_ app: AppModel) -> ExamSetupModel {
        ExamSetupModel(app: app, route: ExamSetupRoute(course: PhoneExamCourse.course), sleep: { _ in throw CancellationError() })
    }

    private func folder(_ model: ExamSetupModel, _ name: String) throws -> ExamSetup.Folder {
        try #require(model.folders.first { $0.name == name })
    }

    @Test func withoutAConnectionTheSetupWorksFromTheSavedCopyWithThePlanWorkedOutOnThePhone() async throws {
        let app = ExamModelTests.phoneApp(try await PhoneExamCourse.storage())
        let model = model(app)
        await model.load()
        #expect(model.isOnPhone && model.onPhone?.reason == .noConnection)
        #expect(model.folders.map(\.name) == ["Week 1", "Week 2"])
        #expect(model.running == RunningExam.none, "known, so Start is not held back")
        #expect(!model.canStart, "nothing ticked yet")
        let weekOne = try folder(model, "Week 1")
        model.toggle(weekOne)
        model.toggle(try folder(model, "Week 2"))
        #expect(model.summaryCount == "5 questions" && model.summaryTime == "in 7.5 minutes")
        #expect(model.drawn(weekOne) == 3)
        #expect(model.summarySplit == "3 from Week 1 · 2 from Week 2 · Fewer than 40, so it’s all of them at 1.5 minutes each.")
        #expect(!model.isPlanUpdating && model.canStart)

        let started = try #require(await model.start())
        #expect(started.questions.count == 5 && started.isRunning)
        #expect(app.offline?.holds(examID: started.id) == true, "written to its file before it opens")
        #expect(model.running.exam?.id == started.id, "Exam setup offers Resume")
    }

    /// Offline, the length chosen is drawn on the phone as the server would draw it, by the rules
    /// saved with the pools: in proportion, 90 seconds a question, and All of them.
    @Test func withoutAConnectionTheLengthChosenIsPlannedAndDrawnOnThePhone() async throws {
        let app = ExamModelTests.phoneApp(try await PhoneExamCourse.storage(sizes: (30, 45)))
        let model = model(app)
        await model.load()
        #expect(model.isOnPhone && model.lengths == [.questions(20), .questions(40), .questions(60), .all])
        #expect(model.length == .questions(40))
        model.toggle(try folder(model, "Week 1"))
        model.toggle(try folder(model, "Week 2"))
        #expect(model.summaryCount == "40 questions" && model.summaryTime == "in 60 minutes" && model.summarySplit == "16 from Week 1 · 24 from Week 2")
        model.length = .questions(20)
        #expect(model.summaryCount == "20 questions" && model.summaryTime == "in 30 minutes" && model.summarySplit == "8 from Week 1 · 12 from Week 2")
        model.length = .all
        #expect(model.summaryCount == "75 questions" && model.summaryTime == "in 112.5 minutes")
        #expect(model.summarySplit == "30 from Week 1 · 45 from Week 2 · All of them at 1.5 minutes each.")
        model.length = .questions(60)
        #expect(model.summaryCount == "60 questions" && model.summaryTime == "in 90 minutes" && model.summarySplit == "24 from Week 1 · 36 from Week 2")
        #expect(!model.isPlanUpdating, "worked out on the phone, with nothing to wait for")

        let started = try #require(await model.start())
        #expect(started.questions.count == 60 && started.timeLimitSeconds == 60 * 90)
        #expect(started.questions.count { $0.id.hasPrefix("set1-") } == 24)
        let held = try #require(app.offline?.phoneExams.first { $0.id == started.id })
        #expect(held.items.count == 60 && held.timeLimitSeconds == 5400, "the exam waiting to be sent is the one the server would have drawn")
    }

    @Test func offlineFoldersHoldingFewerThanTheLengthGiveAllOfThem() async throws {
        let app = ExamModelTests.phoneApp(try await PhoneExamCourse.storage())
        let model = model(app)
        await model.load()
        model.toggle(try folder(model, "Week 1"))
        model.toggle(try folder(model, "Week 2"))
        model.length = .questions(60)
        #expect(model.summaryCount == "5 questions" && model.summaryTime == "in 7.5 minutes")
        #expect(model.summarySplit == "3 from Week 1 · 2 from Week 2 · Fewer than 60, so it’s all of them at 1.5 minutes each.")
        let started = try #require(await model.start())
        #expect(started.questions.count == 5 && started.timeLimitSeconds == 5 * 90)
    }

    @Test func aFolderNotAllSavedCannotBeTickedAndSaysSo() async throws {
        let app = ExamModelTests.phoneApp(try await PhoneExamCourse.storage(savesWeekTwo: false))
        let model = model(app)
        await model.load()
        let weekTwo = try folder(model, "Week 2")
        let weekOne = try folder(model, "Week 1")
        #expect(!model.canTick(weekTwo) && model.canTick(weekOne))
        #expect(model.meta(weekTwo) == "2 questions · not all saved on this \(Device.noun) yet")
        model.wrongOnly = true
        #expect(model.meta(weekTwo) == "0 wrong of 2", "nothing to draw, so saving is not why")
        #expect(model.meta(weekOne) == "1 wrong of 3")
    }

    @Test func whenAStartCannotReachQBankItIsOfferedOnThePhone() async throws {
        let storage = try await PhoneExamCourse.storage()
        let server = StubServer([
            "GET /api/courses/c1/exams": .ok(PhoneExamCourse.setup()),
            "GET /api/courses/c1": .ok(PhoneExamCourse.detail),
            "POST /api/courses/c1/exams": .error(503, "unavailable", "QBank is restarting."),
        ])
        let app = ExamModelTests.phoneApp(storage, server: server, online: true)
        let model = model(app)
        await model.load()
        #expect(!model.isOnPhone)
        model.toggle(try folder(model, "Week 1"))
        #expect(await model.start() == nil)
        #expect(model.asksToStartOnPhone && model.problem == nil)
        #expect(!model.isOnPhone, "still the server's setup until she agrees")
        #expect(
            model.startOnPhoneMessage
                == "Start this exam on this \(Device.noun) instead? It runs here from what is saved, and sends when QBank can be reached.")

        let started = try #require(await model.startOnPhoneInstead())
        #expect(model.onPhone?.reason == .unreachable)
        #expect(Set(started.questions.map(\.id)) == ["set1-q0", "set1-q1", "set1-q2"])
        #expect(app.offline?.holds(examID: started.id) == true)
    }

    private func unreachableApp(_ storage: PhoneStorage) -> (AppModel, StubServer) {
        let server = StubServer([
            "GET /api/courses/c1/exams": .ok(PhoneExamCourse.setup()),
            "GET /api/courses/c1": .ok(PhoneExamCourse.detail),
            "POST /api/courses/c1/exams": .error(503, "unavailable", "QBank is restarting."),
        ])
        return (ExamModelTests.phoneApp(storage, server: server, online: true), server)
    }

    @Test func theOfferOnThePhoneNamesTheTickedFoldersItLeavesOut() async throws {
        let (app, _) = unreachableApp(try await PhoneExamCourse.storage(savesWeekTwo: false))
        let model = model(app)
        await model.load()
        model.toggle(try folder(model, "Week 1"))
        model.toggle(try folder(model, "Week 2"))
        #expect(await model.start() == nil)
        #expect(model.asksToStartOnPhone && model.problem == nil)
        #expect(
            model.startOnPhoneMessage
                == "Week 2 is not saved on this \(Device.noun), so this exam covers Week 1 only. Start it on this \(Device.noun) instead? It runs here from what is saved, and sends when QBank can be reached."
        )

        let started = try #require(await model.startOnPhoneInstead())
        #expect(Set(started.questions.map(\.id)) == ["set1-q0", "set1-q1", "set1-q2"], "Week 1 only, as the offer said")
    }

    @Test func withNoneOfTheTickedFoldersSavedNoStartIsOfferedOnThePhone() async throws {
        let (app, _) = unreachableApp(try await PhoneExamCourse.storage(savesWeekTwo: false))
        let model = model(app)
        await model.load()
        model.toggle(try folder(model, "Week 2"))
        #expect(await model.start() == nil)
        #expect(!model.asksToStartOnPhone)
        #expect(model.problem == "None of the folders you ticked are saved on this \(Device.noun), so this exam cannot start here.")
        #expect(app.offline?.phoneExams.isEmpty == true)
    }

    @Test func cancellingTheOfferKeepsTheServersSetupWithEveryTick() async throws {
        let (app, server) = unreachableApp(try await PhoneExamCourse.storage(savesWeekTwo: false))
        let model = model(app)
        await model.load()
        let weekOne = try folder(model, "Week 1")
        let weekTwo = try folder(model, "Week 2")
        model.toggle(weekOne)
        model.toggle(weekTwo)
        #expect(await model.start() == nil)
        #expect(model.asksToStartOnPhone)

        model.asksToStartOnPhone = false
        #expect(!model.isOnPhone && model.onPhone == nil)
        #expect(model.isTicked(weekOne) && model.isTicked(weekTwo))
        let starts = { server.requests.filter { $0.httpMethod == "POST" && $0.url?.path() == "/api/courses/c1/exams" }.count }
        #expect(starts() == 1)
        #expect(await model.start() == nil)
        #expect(starts() == 2, "the next Start asks QBank again")
        #expect(app.offline?.phoneExams.isEmpty == true)
    }

    @Test func whenQBankCannotBeReachedAndNothingIsSavedItsProblemShows() async throws {
        let server = StubServer(["GET /api/courses/c1/exams": .error(503, "unavailable", "QBank is restarting.")])
        let app = ExamModelTests.phoneApp(.memory(), server: server, online: true)
        let model = model(app)
        await model.load()
        #expect(!model.isOnPhone && model.isNotSaved && model.setup == nil)
        #expect(model.problem != nil, "said, rather than loading for ever")
    }

    @Test func anOpenExamOfAnotherCourseOnThePhoneEndsOnceSheAgrees() async throws {
        let storage = try await PhoneExamCourse.storage()
        let open = try await PhoneExamCourse.startExam(in: storage, at: Date(), courseID: "c9")
        let app = ExamModelTests.phoneApp(storage)
        let model = model(app)
        await model.load()
        #expect(model.running == RunningExam.none, "not of this course")
        model.toggle(try folder(model, "Week 2"))
        #expect(await model.start() == nil)
        #expect(model.asksToReplace)
        let started = try #require(await model.startReplacing())
        #expect(started.id != open.id && started.questions.count == 2)
        #expect(app.offline?.phoneExams.first { $0.id == open.id }?.endReason == .left)
    }

    @Test func aWaitingExamIsFirstAmongPastExamsWithItsTag() async throws {
        let storage = try await PhoneExamCourse.storage(pastExams: [StudyBodies.summary("old", weeks: ["Week 1"])])
        try await PhoneExamCourse.startExam(in: storage, at: Date().addingTimeInterval(-400))
        let app = ExamModelTests.phoneApp(storage)
        await app.offline?.examsChanged()
        let model = model(app)
        await model.load()
        #expect(model.phonePastExams.map(\.tag) == ["Waiting to send"])
        #expect(model.phonePastExams.first?.exam.id == ExamModelTests.phoneExamID)
        #expect(model.phonePastExams.first?.exam.endReason == .timeout)
        #expect(model.serverPastExams.map(\.id) == ["old"])
        #expect(model.running == RunningExam.none)
    }

    @Test func anOpenExamOnThePhoneIsAskedAboutBeforeANewOneStarts() async throws {
        let storage = try await PhoneExamCourse.storage()
        let open = try await PhoneExamCourse.startExam(in: storage, at: Date())
        let app = ExamModelTests.phoneApp(storage)
        let model = model(app)
        await model.load()
        #expect(model.running.exam?.id == open.id)
        model.toggle(try folder(model, "Week 2"))
        #expect(await model.start() == nil)
        #expect(model.asksToReplace)
        let started = try #require(await model.startReplacing())
        #expect(started.id != open.id && started.questions.count == 2)
        #expect(app.offline?.waitingExams.map(\.id) == [open.id], "the one left ends as left and waits to be sent")
        #expect(app.offline?.phoneExams.first { $0.id == open.id }?.endReason == .left)
    }

    @Test func withNothingSavedForTheCoursesExamsNoneCanStartWithoutAConnection() async throws {
        let app = ExamModelTests.phoneApp(.memory())
        let model = model(app)
        await model.load()
        #expect(!model.isOnPhone && model.isNotSaved && !model.canStart)
    }
}
