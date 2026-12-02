import Foundation
import Testing
@testable import QBankKit

@Suite("Waiting answers counted into the Review list")
struct WaitingReviewTests {
    static let day = Date(timeIntervalSince1970: 1_790_000_000)

    static func row(_ id: String, _ status: ScoreStatus, guessed: Bool = false, at: Double) throws -> ReviewQuestion {
        let json = """
            {"questionId":"\(id)","topic":"Invented \(id)","weekLabel":"Week 1","folderId":"f1","folderName":"Week 1","format":"Single answer",
             "status":"\(status.rawValue)","guessed":\(guessed),"answeredAt":"\(QBankJSON.formatDate(day.addingTimeInterval(at)))","setTitle":"Exam"}
            """
        return try QBankJSON.decoder.decode(ReviewQuestion.self, from: Data(json.utf8))
    }

    /// Newest first, as the server lists it: `a` missed, `b` partly right, `c` a right guess.
    static func list() throws -> ReviewList {
        let rows = [try row("a", .incorrect, at: 30), try row("b", .partial, at: 20), try row("c", .correct, guessed: true, at: 10)]
        return ReviewList(filter: .all, counts: ReviewList.Counts(rows), questions: rows)
    }

    /// A single-answer question whose first choice is right.
    static func question(_ id: String, position: Int = 1) throws -> Question {
        let json = """
            {"id":"\(id)","publicId":"Q","position":\(position),"type":"single","topic":"Invented \(id)","cj":null,"stem":"Stem.","ask":"Which one?",
             "rationale":"Because.","takeaway":"Remember.","terms":[],"body":{"options":[{"t":"Right","ok":true},{"t":"Wrong"}]}}
            """
        return try QBankJSON.decoder.decode(Question.self, from: Data(json.utf8))
    }

    static func attempt(_ question: String, choice: Int, guessed: Bool = false, at: Double) -> PendingAttempt {
        PendingAttempt(
            submission: AttemptSubmission(
                clientAttemptID: "\(question)-\(at)", questionID: question, response: .single(choice: choice), guessed: guessed),
            courseID: "c1", queuedAt: day.addingTimeInterval(at))
    }

    static func answer(_ question: String, choice: Int, guessed: Bool = false, at: Double, setTitle: String? = "Invented set") throws -> ReviewAnswer {
        let attempt = attempt(question, choice: choice, guessed: guessed, at: at)
        let score = try Scoring.score(try Self.question(question).body, response: attempt.submission.response)
        return ReviewAnswer(waiting: attempt, score: score, setTitle: setTitle)
    }

    @Test func aFullyRightAnswerTakesItsRowOff() throws {
        let counted = try Self.list().counting([try Self.answer("a", choice: 0, at: 100)])
        #expect(counted.questions.map(\.questionID) == ["b", "c"])
        #expect(counted.counts.all == 2)
        #expect(counted.counts.missed == 0)
        #expect(counted.counts.partial == 1)
        #expect(counted.counts.guessed == 1)
    }

    @Test func aRightGuessStaysAndTakesTheNewMark() throws {
        let counted = try Self.list().counting([try Self.answer("b", choice: 0, guessed: true, at: 100)])
        #expect(counted.questions.map(\.questionID) == ["b", "a", "c"], "newest first")
        let row = try #require(counted.questions.first)
        #expect(row.status == .correct)
        #expect(row.guessed)
        #expect(row.answeredAt == Self.day.addingTimeInterval(100))
        #expect(row.setTitle == "Invented set")
        #expect(row.topic == "Invented b")
        #expect(counted.counts.all == 3)
        #expect(counted.counts.partial == 0)
        #expect(counted.counts.guessed == 2)
    }

    @Test func aMissUpdatesTheMarkAndKeepsTheTitleItIsNotGiven() throws {
        let counted = try Self.list().counting([try Self.answer("c", choice: 1, at: 100, setTitle: nil)])
        let row = try #require(counted.questions.first)
        #expect(row.questionID == "c")
        #expect(row.status == .incorrect)
        #expect(!row.guessed)
        #expect(row.setTitle == "Exam")
        #expect(counted.counts.missed == 2)
    }

    @Test func herLatestAnswerToAQuestionDecides() throws {
        let right = try Self.answer("a", choice: 0, at: 100)
        let wrong = try Self.answer("a", choice: 1, at: 110)
        #expect(try Self.list().counting([right, wrong]).questions.map(\.questionID) == ["a", "b", "c"])
        #expect(try Self.list().counting([wrong, right]).questions.map(\.questionID) == ["b", "c"])
    }

    @Test func aNewMissIsNotAddedAndAnUnrelatedAnswerChangesNothing() throws {
        let list = try Self.list()
        #expect(list.counting([try Self.answer("z", choice: 1, at: 100)]) == list)
        #expect(list.counting([]) == list)
    }

    @Test func aSavedAnswerCountsAsTheServerSaysItStands() throws {
        let json = """
            {"clientAttemptId":"x","questionId":"a","courseId":"c1","status":"correct","points":1,"maxPoints":1,"guessed":false,
             "answeredAt":"\(QBankJSON.formatDate(Self.day.addingTimeInterval(100)))","inReview":false,"label":"Correct","pointsText":null,"ruleText":null,"replayed":false}
            """
        let saved = try QBankJSON.decoder.decode(SavedAttempt.self, from: Data(json.utf8))
        let counted = try Self.list().counting([ReviewAnswer(saved: saved, setTitle: nil)])
        #expect(counted.questions.map(\.questionID) == ["b", "c"])
    }

    @Test func aRunHoldsTheFilteredQuestionsInTheGivenOrderNumberedFromOne() throws {
        let saved = ["a": try Self.question("a", position: 7), "b": try Self.question("b", position: 3), "c": try Self.question("c", position: 5)]
        let run = try #require(
            try Self.list().practiceRun(courseID: "c1", filter: .all, questionID: nil, saved: saved) { $0.reversed() })
        #expect(run.id == "c1")
        #expect(run.courseID == "c1")
        #expect(run.title == "Review")
        #expect(run.kind == .practice)
        #expect(run.sitting == nil)
        #expect(run.run == nil)
        #expect(run.questions.map(\.id) == ["c", "b", "a"])
        #expect(run.questions.map(\.position) == [1, 2, 3])

        let guessed = try #require(try Self.list().practiceRun(courseID: "c1", filter: .guessed, questionID: nil, saved: saved) { $0 })
        #expect(guessed.questions.map(\.id) == ["c"])
    }

    @Test func aNamedQuestionRunsAloneEvenOnceItHasLeftTheList() throws {
        let saved = ["z": try Self.question("z")]
        let run = try #require(try Self.list().practiceRun(courseID: "c1", filter: .missed, questionID: "z", saved: saved) { $0 })
        #expect(run.title == "Review question")
        #expect(run.questions.map(\.id) == ["z"])
    }

    @Test func aRunLeavesOutQuestionsThatAreNotSaved() throws {
        let saved = ["b": try Self.question("b")]
        let list = try Self.list()
        #expect(list.practiceRun(courseID: "c1", filter: .all, questionID: nil, saved: saved) { $0 }?.questions.map(\.id) == ["b"])
        #expect(list.practiceRun(courseID: "c1", filter: .missed, questionID: nil, saved: saved) { $0 } == nil, "none of them is saved")
        #expect(list.practiceRun(courseID: "c1", filter: .all, questionID: "a", saved: saved) { $0 } == nil)
    }

    @Test func aListWithNothingToAskRunsEmpty() throws {
        let empty = ReviewList(filter: .all, counts: ReviewList.Counts([]), questions: [])
        #expect(empty.practiceRun(courseID: "c1", filter: .all, questionID: nil, saved: [:]) { $0 }?.questions.isEmpty == true)
    }

    @Test func aRunFromQBankLeavesOutWhatWaitingAnswersTakeOffItsFilter() throws {
        let questions = [try Self.question("a"), try Self.question("b", position: 2), try Self.question("c", position: 3)]
        let run = PracticeSet(id: "c1", courseID: "c1", title: "Review", questions: questions)
        let waiting = [
            Self.attempt("a", choice: 0, at: 100),  // right: leaves Review
            Self.attempt("b", choice: 0, guessed: true, at: 101),  // a right guess: stays, no longer missed
        ]
        #expect(run.leavingOut(waiting: waiting, under: .all).questions.map(\.id) == ["b", "c"])
        #expect(run.leavingOut(waiting: waiting, under: .missed).questions.map(\.id) == ["c"])
        #expect(run.leavingOut(waiting: waiting, under: .guessed).questions.map(\.id) == ["b", "c"])
        #expect(run.leavingOut(waiting: [], under: .missed) == run)
    }
}
