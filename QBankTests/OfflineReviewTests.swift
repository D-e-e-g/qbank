import Foundation
import QBankKit
import Testing
@testable import QBank

/// A phone that saved course c1: the practice set `set1` with `q-sata` and `q-single`, and a
/// Review list holding both and `q-away`, a question of no saved set.
@MainActor
private struct ReviewPhone {
    static let course = CourseRef(id: "c1", code: "NURS 101", title: "Invented Basics")

    let server: StubServer
    let connection = Connection()
    let storage = PhoneStorage.memory()
    let app: AppModel

    /// The list as QBank sends it, newest first.
    static func list(without gone: Set<String> = []) -> String {
        let rows = [("q-single", "incorrect"), ("q-sata", "partial"), ("q-away", "incorrect")].filter { !gone.contains($0.0) }
        let missed = rows.count { $0.1 == "incorrect" }
        return StudyBodies.review(
            counts: (rows.count, missed, rows.count - missed, 0), questions: rows.map { StudyBodies.reviewQuestion($0.0, status: $0.1) })
    }

    /// QBank's reply to an answer it saved.
    static func taken(_ id: String, question: String, status: String = "correct", inReview: Bool = false) -> StubServer.Reply {
        let body = PracticeModelTests.saved(id: id, question: question, status: status, points: status == "correct" ? 1 : 0, max: 1)
        return StubServer.Reply(status: 201, body: body.replacingOccurrences(of: #""inReview":true"#, with: #""inReview":\#(inReview)"#))
    }

    /// - Parameter saved: Whether the phone has saved the course.
    init(saved: Bool = true) async throws {
        server = StubServer(StudyBodies.examAndReviewReads())
        server["GET /api/courses/c1"] = .ok(Bodies.courseDetail(sets: [Bodies.set(id: "set1", questionIDs: ["q-sata", "q-single"])]))
        server["GET /api/practice-sets/set1"] = .ok(PracticeModelTests.practiceSet())
        server["GET /api/courses/c1/review"] = .ok(Self.list())
        app = TestApp.make(server, account: .student(), storage: storage, connection: connection).0
        guard saved else { return }
        let offline = try #require(app.offline)
        offline.saveCourses(in: try Bodies.decodeCatalog(Bodies.semesters()), force: true)
        await offline.finishSavingCourses()
    }

    func goOffline() {
        connection.update(isOnline: false)
    }

    func runner(_ filter: ReviewFilter = .all, question: String? = nil) -> PracticeModel {
        var next = 0
        return PracticeModel(
            app: app, source: .review(filter: filter, questionID: question), courseID: "c1", title: "Review",
            newAttemptID: {
                next += 1
                return "review-\(filter.rawValue)-\(question ?? "all")-\(next)"
            },
            shuffle: { $0.reversed() }
        )
    }

    /// Answers `q-single` in a Review run of its own: choice 0 is right.
    func answerSingle(choice: Int, guessed: Bool = false) async {
        let model = runner(question: "q-single")
        await model.load()
        model.update(.single(choice))
        model.setGuessed(guessed)
        await model.check()
    }

    func review() async -> ReviewModel {
        let model = ReviewModel(app: app, course: Self.course)
        await model.load()
        return model
    }
}

@MainActor
extension PracticeModelTests {
    @Test func withoutAConnectionAReviewRunComesFromTheSavedListAndSetsShuffled() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        let calls = phone.server.calls.count

        let model = phone.runner()
        await model.load()
        #expect(model.phase == .answering)
        #expect(model.title == "Review")
        #expect(model.questions.map(\.id) == ["q-sata", "q-single"], "the list is q-single, q-sata, turned around by the shuffle")
        #expect(model.questions.map(\.position) == [1, 2])

        let missed = phone.runner(.missed)
        await missed.load()
        #expect(missed.questions.map(\.id) == ["q-single"])

        let one = phone.runner(question: "q-sata")
        await one.load()
        #expect(one.title == "Review question")
        #expect(one.questions.map(\.id) == ["q-sata"])
        #expect(phone.server.calls.count == calls, "nothing was asked of QBank")
    }

    @Test func anAnswerInAnOfflineReviewRunWaitsAsAReviewAnswer() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        await phone.answerSingle(choice: 0)
        let waiting = try #require(phone.app.offline?.waiting.first)
        #expect(waiting.submission.fromReview)
        #expect(waiting.courseID == "c1")

        let next = phone.runner()
        await next.load()
        #expect(next.questions.map(\.id) == ["q-sata"], "answered right, it is not asked again")
    }

    @Test func whenQBankCannotBeReachedTheReviewRunComesFromThePhone() async throws {
        let phone = try await ReviewPhone()
        phone.server["GET /api/courses/c1/review/practice"] = .offline
        let model = phone.runner()
        await model.load()
        #expect(model.phase == .answering)
        #expect(model.questions.map(\.id) == ["q-sata", "q-single"])
        #expect(phone.server.calls.last == "GET /api/courses/c1/review/practice", "it asked QBank first")
    }

    @Test func aReviewRunFromQBankLeavesOutWhatWasAnsweredRightAndStillWaits() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        await phone.answerSingle(choice: 0)
        phone.server["POST /api/attempts"] = .offline
        phone.server["GET /api/courses/c1/review/practice"] = .ok(PracticeModelTests.practiceSet())
        phone.connection.update(isOnline: true)

        let model = phone.runner()
        await model.load()
        #expect(model.questions.map(\.id) == ["q-sata"])
    }

    @Test func aReviewRunWithNothingSavedSaysSo() async throws {
        let phone = try await ReviewPhone(saved: false)
        phone.goOffline()
        phone.server["GET /api/courses/c1/review/practice"] = .offline
        let model = phone.runner()
        await model.load()
        #expect(
            model.phase
                == .failed("No connection, and what Review needs is not saved on this \(Device.noun) yet. Open QBank once with a connection to practice it offline."))
    }

    @Test func aReviewRunWithNothingLeftSaysThereIsNothingToReview() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        let model = phone.runner(.guessed)
        await model.load()
        #expect(model.phase == .answering)
        #expect(model.questions.isEmpty)
    }
}

@MainActor
extension ReviewModelTests {
    @Test func aQuestionAnsweredRightWithoutAConnectionLeavesTheListAtOnce() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        await phone.answerSingle(choice: 0)

        let model = await phone.review()
        #expect(model.questions.map(\.questionID) == ["q-sata", "q-away"])
        #expect(model.allCount == 2)
        #expect(model.list?.counts.missed == 1)
        #expect(model.savedAt != nil)
    }

    @Test func aMissOrAGuessWaitingToSendUpdatesItsRow() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        await phone.answerSingle(choice: 0, guessed: true)

        let model = await phone.review()
        let row = try #require(model.questions.first)
        #expect(row.questionID == "q-single")
        #expect(row.mark == (.guessed, "Guessed"))
        #expect(row.setTitle == "Invented set")
        #expect(model.list?.counts.guessed == 1)
        #expect(model.allCount == 3)
    }

    @Test func practiceFromTheSavedListLeavesOutQuestionsThatAreNotSaved() async throws {
        let phone = try await ReviewPhone()
        let online = await phone.review()
        #expect(online.practiceCount == 3, "QBank has every question")
        #expect(online.leftOutNote == nil)

        phone.goOffline()
        let model = await phone.review()
        #expect(model.selectedCount == 3)
        #expect(model.practiceTitle == "Practice these 2 (shuffled)")
        #expect(model.leftOutNote == "1 question is not saved on this \(Device.noun) yet, so practice leaves it out.")
        model.choose(.partial)
        #expect(model.leftOutNote == nil)
    }

    @Test func onceItsAnswerIsSentTheQuestionStaysOffTheSavedList() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        await phone.answerSingle(choice: 0)
        let offline = try #require(phone.app.offline)
        let savedAt = await offline.saved(.review(courseID: "c1"))?.savedAt
        #expect(await offline.saved(.review(courseID: "c1"))?.value.counts.all == 3, "waiting answers are not written into the copy")

        let id = try #require(offline.waiting.first?.id)
        phone.server["POST /api/attempts"] = ReviewPhone.taken(id, question: "q-single")
        phone.connection.update(isOnline: true)
        await offline.send()
        #expect(offline.waiting.isEmpty)
        #expect(await offline.saved(.review(courseID: "c1"))?.value.questions.map(\.questionID) == ["q-sata", "q-away"])
        #expect(await offline.saved(.review(courseID: "c1"))?.savedAt == savedAt, "the copy keeps its age")

        // Signal is lost again before the list is read from QBank.
        phone.goOffline()
        let model = await phone.review()
        #expect(model.questions.map(\.questionID) == ["q-sata", "q-away"])
    }

    @Test func aRefusedAnswerPutsTheQuestionBack() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        await phone.answerSingle(choice: 0)
        phone.server["POST /api/attempts"] = .error(404, "question_not_found", "That question is not in the bank.")
        phone.connection.update(isOnline: true)
        await phone.app.offline?.send()
        phone.goOffline()

        let model = await phone.review()
        #expect(model.questions.map(\.questionID) == ["q-single", "q-sata", "q-away"])
    }

    @Test func aListQBankWroteBeforeItHadAnAnswerStillCountsIt() async throws {
        let phone = try await ReviewPhone()
        let offline = try #require(phone.app.offline)
        let listed = phone.server.calls.count { $0 == "GET /api/courses/c1/review" }
        phone.server.hold("GET /api/courses/c1/review")
        let model = ReviewModel(app: phone.app, course: ReviewPhone.course)
        let load = Task { await model.load() }
        try await waitUntil { phone.server.calls.count { $0 == "GET /api/courses/c1/review" } > listed }

        // The answer reaches QBank while the old list is still on its way.
        phone.server["POST /api/attempts"] = ReviewPhone.taken("meanwhile", question: "q-single")
        _ = try await offline.submit(
            AttemptSubmission(clientAttemptID: "meanwhile", questionID: "q-single", response: .single(choice: 0), fromReview: true), courseID: "c1")
        phone.server.release("GET /api/courses/c1/review")
        await load.value

        #expect(model.questions.map(\.questionID) == ["q-sata", "q-away"])
        #expect(await offline.saved(.review(courseID: "c1"))?.value.questions.map(\.questionID) == ["q-sata", "q-away"])
    }

    @Test func theCourseCountsOneFewerToReviewWhileTheAnswerWaits() async throws {
        let phone = try await ReviewPhone()
        phone.goOffline()
        let before = CourseModel(app: phone.app, id: "c1")
        await before.load()
        #expect(before.course?.reviewCount == 2)

        await phone.answerSingle(choice: 0)
        await before.load()
        #expect(before.course?.reviewCount == 1)
    }
}
