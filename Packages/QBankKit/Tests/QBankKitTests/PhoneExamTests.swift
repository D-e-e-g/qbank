import Foundation
import Testing

@testable import QBankKit

/// Exams taken on the phone without a connection: drawn from the saved copy by the server's rules,
/// timed by its clock rules, scored by the result rules the on-phone bank shares, and kept in a file
/// through a force-quit. Invented data only.
@Suite struct PhoneExamTests {
    // MARK: The plan, as the server's exam.test.ts holds it

    private func drawn(_ sizes: [Int]) -> [Int] {
        ExamPlanner.plan(sizes.enumerated().map { ExamPlanner.Pool(label: "Week \($0.offset + 1)", questionCount: $0.element) }).draws.map(\.drawn)
    }

    @Test func theServersPlanCasesHold() {
        let split = ExamPlanner.plan([22, 27, 37].enumerated().map { ExamPlanner.Pool(label: "Week \($0.offset + 1)", questionCount: $0.element) })
        #expect(split.draws.map(\.drawn) == [10, 13, 17] && split.questionCount == 40 && split.timeLimitSeconds == 60 * 60)
        #expect(split.draws.map(\.label) == ["Week 1", "Week 2", "Week 3"])

        let few = ExamPlanner.plan([12, 10].map { ExamPlanner.Pool(label: "w", questionCount: $0) })
        #expect(few.draws.map(\.drawn) == [12, 10] && few.questionCount == 22 && few.timeLimitSeconds == 33 * 60)

        let forty = ExamPlanner.plan([25, 15].map { ExamPlanner.Pool(label: "w", questionCount: $0) })
        #expect(forty.draws.map(\.drawn) == [25, 15] && forty.timeLimitSeconds == 60 * 60)

        #expect(drawn([1, 200]) == [1, 39])

        let sizes = [3, 41, 7, 19, 1, 88, 2]
        let many = drawn(sizes)
        #expect(many.reduce(0, +) == 40)
        #expect(zip(many, sizes).allSatisfy { $0 > 0 && $0 <= $1 })

        #expect(drawn([30, 30, 30]) == [14, 13, 13])
        #expect(drawn([30, 30, 30]) == [14, 13, 13])

        let none = ExamPlanner.plan([])
        #expect(none.questionCount == 0 && none.timeLimitSeconds == 0 && none.draws.isEmpty)
        #expect(drawn([0]) == [0])
    }

    private func plan(_ sizes: [Int], _ length: ExamLength) -> ExamPlanner.Plan {
        ExamPlanner.plan(sizes.enumerated().map { ExamPlanner.Pool(label: "Week \($0.offset + 1)", questionCount: $0.element) }, length: length)
    }

    @Test func theServersPlanCasesAtAChosenLengthHold() {
        #expect(ExamPlanner.rules.lengths == [.questions(20), .questions(40), .questions(60), .all])
        let twenty = plan([22, 27, 37], .questions(20))
        #expect(twenty.draws.map(\.drawn) == [5, 6, 9] && twenty.questionCount == 20 && twenty.timeLimitSeconds == 30 * 60)
        #expect(plan([22, 27, 37], .questions(40)) == ExamPlanner.plan([22, 27, 37].enumerated().map { ExamPlanner.Pool(label: "Week \($0.offset + 1)", questionCount: $0.element) }))
        #expect(plan([22, 27, 37], .questions(40)).timeLimitSeconds == ExamPlanner.rules.fullTimeSeconds)
        let sixty = plan([22, 27, 37], .questions(60))
        #expect(sixty.draws.map(\.drawn) == [15, 19, 26] && sixty.questionCount == 60 && sixty.timeLimitSeconds == 90 * 60)
        let all = plan([22, 27, 37], .all)
        #expect(all.draws.map(\.drawn) == [22, 27, 37] && all.questionCount == 86 && all.timeLimitSeconds == 86 * 90)

        let capped = plan([600, 900, 1], .all)
        #expect(capped.draws.map(\.drawn) == [400, 599, 1] && capped.questionCount == 1000 && capped.timeLimitSeconds == 1000 * 90)
        #expect(plan([1000], .all).questionCount == 1000)

        let small = plan([45], .questions(60))
        #expect(small.draws.map(\.drawn) == [45] && small.timeLimitSeconds == 45 * 90)

        let sizes = [3, 41, 7, 19, 1, 88, 2]
        for length in [20, 60] {
            let drawn = plan(sizes, .questions(length)).draws.map(\.drawn)
            #expect(drawn.reduce(0, +) == length)
            #expect(zip(drawn, sizes).allSatisfy { $0 > 0 && $0 <= $1 })
        }
    }

    // MARK: A recorded server exam, replayed on the phone

    /// The recorded exam's course as the phone saves it: Week 1 has an exam bank, Week 2 does not.
    private struct Recorded {
        let exam: Exam
        let body: JSONValue
        let pools: CourseExamPools
        let sets: [PracticeSet]

        static let weekOne = "f0000000-0000-4000-8000-000000000201"
        static let weekTwo = "f0000000-0000-4000-8000-000000000202"

        init(_ name: String) throws {
            let fixture = try Fixture.load(name)
            body = fixture.response.body
            exam = try fixture.decodeBody(Exam.self)
            let questions = try #require(body["questions"]?.arrayValue)
            let byPublicID = Dictionary(uniqueKeysWithValues: questions.map { ($0["publicId"]?.stringValue ?? "", $0) })
            func saved(_ ids: [String]) throws -> [JSONValue] {
                // A saved set's questions carry no week of their own and their place in the set.
                try ids.enumerated().map { index, id in
                    guard case .object(var fields) = try #require(byPublicID[id]) else { return .null }
                    fields["weekLabel"] = nil
                    fields["position"] = .int(index + 1)
                    return .object(fields)
                }
            }
            let bank = try saved(["E1", "E2"].filter { byPublicID[$0] != nil })
            let practice = try saved(["R1", "R2"].filter { byPublicID[$0] != nil })
            sets = try [
                set("50000000-0000-4000-8000-000000000201", courseID: exam.courseID, folder: Self.weekOne, name: "Week 1", kind: "exam", questions: bank),
                set("50000000-0000-4000-8000-000000000202", courseID: exam.courseID, folder: Self.weekTwo, name: "Week 2", kind: "practice", questions: practice),
            ]
            pools = CourseExamPools(
                courseID: exam.courseID,
                folders: [
                    .init(id: Self.weekOne, name: "Week 1", examPageID: nil, source: .exam, questionIDs: sets[0].questions.map(\.id), wrongQuestionIDs: sets[0].questions.map(\.id)),
                    .init(id: Self.weekTwo, name: "Week 2", examPageID: nil, source: .practice, questionIDs: sets[1].questions.map(\.id), wrongQuestionIDs: []),
                ], rules: ExamPlanner.rules)
        }

        /// The phone's exam over the recorded one's questions, in its order, started when it started.
        func phoneExam() throws -> PhoneExam {
            let saved = Dictionary(uniqueKeysWithValues: sets.flatMap { set in set.questions.map { ($0.id, ($0, set)) } })
            return PhoneExam(
                id: exam.id, courseID: exam.courseID, courseCode: exam.courseCode, courseTitle: exam.courseTitle, weeks: exam.weeks, folderIDs: exam.folderIDs ?? [],
                pool: exam.pool, practiceWeeks: exam.practiceWeeks, timeLimitSeconds: exam.timeLimitSeconds, startedAt: exam.startedAt,
                items: try exam.questions.map { served in
                    let (question, set) = try #require(saved[served.id])
                    return PhoneExam.Item(question: question, weekLabel: question.weekLabel ?? set.weekLabel, fromExamBank: set.kind == .exam, folderID: set.folderID)
                },
                folders: pools.folders.map { PhoneExam.Folder(id: $0.id, name: $0.name) })
        }
    }

    @Test func aRecordedFinishedExamReplayedThroughThePhonesScorerGivesTheServersResultFieldForField() throws {
        let recorded = try Recorded("exam-finish")
        let attempt = try Fixture.load("exam-attempt")
        let sent = try #require(attempt.request.body)
        var exam = try recorded.phoneExam()
        let answeredAt = recorded.exam.startedAt.addingTimeInterval(0.05)
        try exam.answer(
            try #require(sent["questionId"]?.stringValue), response: try #require(sent["response"]).decode(AnswerResponse.self),
            shuffle: try sent["shuffle"].map { try $0.decode(Layout.self) }, guessed: false, at: answeredAt)
        // The server refused the second answer to the same question; the phone does too.
        let second = try Fixture.load("exam-attempt-again")
        let again = try #require(second.request.body)
        #expect(throws: PhoneExamRefusal.alreadyAnswered) {
            try exam.answer(
                try #require(again["questionId"]?.stringValue), response: try #require(again["response"]).decode(AnswerResponse.self), shuffle: nil,
                guessed: false, at: answeredAt)
        }
        exam.finish(.finished, at: try #require(recorded.exam.finishedAt))

        #expect(try exam.resultJSON() == recorded.body["result"])
        #expect(try exam.exam(at: recorded.exam.serverNow) == recorded.exam)
    }

    @Test func aRecordedTimedOutExamReplayedOnThePhoneGivesTheServersResultFieldForField() throws {
        let recorded = try Recorded("exam-time-up")
        let exam = try recorded.phoneExam()
        // Nothing ended it: the phone reads it as the server does, a timeout at its end.
        #expect(try exam.result(at: recorded.exam.serverNow) == recorded.exam.result)
        #expect(try exam.exam(at: recorded.exam.serverNow) == recorded.exam)
    }

    @Test func theRecordedCourseDrawsTheRecordedExamsShape() throws {
        let recorded = try Recorded("exam-finish")
        let started = recorded.exam.startedAt
        let exam = try PhoneExamDraw.start(
            id: recorded.exam.id, courseCode: "NURS 101", courseTitle: "Invented Nursing Basics", pools: recorded.pools,
            folderIDs: [Recorded.weekTwo, Recorded.weekOne], pool: .all, sets: recorded.sets, now: started)
        #expect(exam.weeks == recorded.exam.weeks && exam.folderIDs == recorded.exam.folderIDs && exam.practiceWeeks == recorded.exam.practiceWeeks)
        #expect(exam.timeLimitSeconds == recorded.exam.timeLimitSeconds && exam.endsAt == recorded.exam.endsAt)
        #expect(Set(exam.items.map(\.question.id)) == Set(recorded.exam.questions.map(\.id)))
        #expect(exam.items.filter(\.fromExamBank).map(\.question.publicID).sorted() == ["E1", "E2"])
    }

    // MARK: Drawing from the saved copy

    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Course {
        var folders: [CourseExamPools.Folder] = []
        var sets: [PracticeSet] = []
        var rules = ExamPlanner.rules

        /// A folder of `count` practice questions, the first `wrong` of them wrong, with an exam bank of `bank` when that is above 0.
        mutating func add(_ name: String, count: Int, wrong: Int = 0, bank: Int = 0, step: String? = "Analyze cues") throws {
            let index = folders.count + 1
            let folderID = String(format: "f0000000-0000-4000-8000-%012d", index)
            let practice = try (1...max(1, count)).prefix(count).map { try question("\(name)-P\($0)", step: step) }
            let exam = try (0..<bank).map { try question("\(name)-E\($0 + 1)", step: step) }
            sets.append(try set(String(format: "50000000-0000-4000-8000-%012d", index), folder: folderID, name: name, kind: "practice", questions: practice.map(json)))
            if bank > 0 {
                sets.append(try set(String(format: "50000000-0000-4000-8001-%012d", index), folder: folderID, name: name, kind: "exam", questions: exam.map(json)))
            }
            let pool = bank > 0 ? exam : practice
            folders.append(
                .init(id: folderID, name: name, examPageID: nil, source: bank > 0 ? .exam : .practice, questionIDs: pool.map(\.id), wrongQuestionIDs: pool.prefix(wrong).map(\.id)))
        }

        var pools: CourseExamPools { CourseExamPools(courseID: "c0000000-0000-4000-8000-000000000001", folders: folders, rules: rules) }

        func start(
            _ names: [String], pool: ExamPool = .all, length: ExamLength? = nil, sets: [PracticeSet]? = nil, random: (Int) -> Int = { $0 - 1 }
        ) throws(PhoneExamRefusal) -> PhoneExam {
            let ids = names.map { name in folders.first { $0.name == name }?.id ?? "f0000000-0000-4000-8000-999999999999" }
            return try PhoneExamDraw.start(
                id: "e0000000-0000-4000-8000-000000000001", courseCode: "NURS 101", courseTitle: "Invented Nursing Basics", pools: pools, folderIDs: ids, pool: pool,
                length: length, sets: sets ?? self.sets, now: PhoneExamTests.start, random: random)
        }

        func folder(_ name: String) -> String { folders.first { $0.name == name }!.id }
    }

    @Test func anExamDrawsFromTheTickedFoldersInTheCoursesOrderByThePlan() throws {
        var course = Course()
        try course.add("Week 1", count: 22)
        try course.add("Week 2", count: 27)
        try course.add("Week 3", count: 37)
        try course.add("Week 4", count: 5)
        let exam = try course.start(["Week 3", "Week 1", "Week 2", "Week 1"])
        #expect(exam.weeks == ["Week 1", "Week 2", "Week 3"] && exam.folderIDs == ["Week 1", "Week 2", "Week 3"].map(course.folder))
        #expect(exam.items.count == 40 && Set(exam.items.map(\.question.id)).count == 40 && exam.timeLimitSeconds == 3600)
        let perFolder = ["Week 1", "Week 2", "Week 3"].map { name in exam.items.count { $0.folderID == course.folder(name) } }
        #expect(perFolder == [10, 13, 17])
        #expect(exam.practiceWeeks == nil, "a course without an exam bank names no practice weeks")
        #expect(exam.items.allSatisfy { item in item.weekLabel == course.folders.first { $0.id == item.folderID }?.name })
        #expect(exam.status(at: Self.start) == .running && exam.answers.isEmpty && exam.finishedAt == nil)
    }

    /// Offline, the length chosen draws as the server would at it, by the rules the server
    /// published: 90 seconds a question, all of them when the folders hold fewer, and `all` capped.
    @Test func anExamDrawsTheLengthChosenInProportionAndPreviewsTheSame() throws {
        var course = Course()
        try course.add("Week 1", count: 22)
        try course.add("Week 2", count: 27)
        try course.add("Week 3", count: 37)
        let names = ["Week 1", "Week 2", "Week 3"]
        let cases: [(ExamLength, [Int], Int)] = [(.questions(20), [5, 6, 9], 1800), (.questions(40), [10, 13, 17], 3600), (.questions(60), [15, 19, 26], 5400), (.all, [22, 27, 37], 7740)]
        for (length, split, seconds) in cases {
            let exam = try course.start(names, length: length)
            #expect(names.map { name in exam.items.count { $0.folderID == course.folder(name) } } == split, "\(length)")
            #expect(exam.timeLimitSeconds == seconds && Set(exam.items.map(\.question.id)).count == split.reduce(0, +), "\(length)")
            let preview = PhoneExamDraw.preview(course.pools, folderIDs: names.map(course.folder), pool: .all, length: length)
            #expect(preview.folders.map(\.drawn) == split && preview.questionCount == exam.items.count && preview.timeLimitSeconds == seconds, "\(length)")
        }
        #expect(try course.start(names).items.count == 40, "no length is the default length")
    }

    @Test func aFolderHoldingFewerThanTheLengthGivesAllOfItsQuestions() throws {
        var course = Course()
        try course.add("Week 1", count: 45)
        let exam = try course.start(["Week 1"], length: .questions(60))
        #expect(exam.items.count == 45 && exam.timeLimitSeconds == 45 * 90)
        #expect(PhoneExamDraw.preview(course.pools, folderIDs: [course.folder("Week 1")], pool: .all, length: .questions(60)).questionCount == 45)
    }

    @Test func allIsCappedAtTheMostThePublishedRulesAllow() throws {
        var course = Course()
        course.rules = ExamRules(
            maxQuestions: 40, fullTimeSeconds: 3600, secondsPerQuestion: 90, lengths: [.questions(20), .questions(40), .questions(60), .all], allMaxQuestions: 50)
        try course.add("Week 1", count: 30)
        try course.add("Week 2", count: 45)
        let exam = try course.start(["Week 1", "Week 2"], length: .all)
        #expect(exam.items.count == 50 && exam.timeLimitSeconds == 50 * 90)
        #expect(["Week 1", "Week 2"].map { name in exam.items.count { $0.folderID == course.folder(name) } } == [20, 30])
    }

    @Test func theDrawIsTheServersShuffleWithinEachFolderAndOfTheWhole() throws {
        var course = Course()
        try course.add("Week 1", count: 3)
        try course.add("Week 2", count: 2)
        // A shuffle that never swaps keeps each folder's pool order, then the folders in order.
        let kept = try course.start(["Week 1", "Week 2"]).items.map(\.question.publicID)
        #expect(kept == ["Week 1-P1", "Week 1-P2", "Week 1-P3", "Week 2-P1", "Week 2-P2"])
        // Always swapping with the first place, from the last to the second, as the server's loop does.
        let swapped = try course.start(["Week 1", "Week 2"], random: { _ in 0 }).items.map(\.question.publicID)
        // Worked by hand: Week 1 becomes P2, P3, P1 and Week 2 becomes P2, P1, then the whole of those five is shuffled the same way.
        #expect(swapped == ["Week 1-P3", "Week 1-P1", "Week 2-P2", "Week 2-P1", "Week 1-P2"])
    }

    @Test func aFolderWithAnExamBankGivesOnlyItsExamBankQuestions() throws {
        var course = Course()
        try course.add("Week 1", count: 4, bank: 2)
        try course.add("Week 2", count: 3)
        let exam = try course.start(["Week 1", "Week 2"])
        #expect(exam.items.filter { $0.folderID == course.folder("Week 1") }.map(\.question.publicID).sorted() == ["Week 1-E1", "Week 1-E2"])
        #expect(exam.items.filter(\.fromExamBank).count == 2 && exam.items.count == 5)
        #expect(exam.practiceWeeks == ["Week 2"])
    }

    @Test func aWrongQuestionsExamDrawsOnlyTheWrongOnesAndRefusesAFolderWithNone() throws {
        var course = Course()
        try course.add("Week 1", count: 5, wrong: 2)
        try course.add("Week 2", count: 3)
        try course.add("Week 3", count: 3)
        let exam = try course.start(["Week 1"], pool: .wrong)
        #expect(exam.items.map(\.question.publicID) == ["Week 1-P1", "Week 1-P2"] && exam.pool == .wrong && exam.timeLimitSeconds == 180)
        #expect(throws: PhoneExamRefusal.noWrongQuestions(["Week 2", "Week 3"])) { try course.start(["Week 1", "Week 3", "Week 2"], pool: .wrong) }
        #expect(PhoneExamRefusal.noWrongQuestions(["Week 2", "Week 3"]).message == "Week 2 and Week 3 have no wrong questions. Untick them, or turn off Wrong questions only.")
    }

    @Test func anExamIsRefusedWithNoFolderAnUnknownOneOrAPoolNotAllSaved() throws {
        var course = Course()
        try course.add("Week 1", count: 3)
        try course.add("Week 2", count: 3)
        #expect(throws: PhoneExamRefusal.noFolders) { try course.start([]) }
        #expect(throws: PhoneExamRefusal.folderNotFound) { try course.start(["Week 1", "Week 9"]) }
        // Week 2's set is not saved on the phone, so drawing from it would not be the server's draw.
        #expect(throws: PhoneExamRefusal.notSaved(["Week 2"])) { try course.start(["Week 1", "Week 2"], sets: [course.sets[0]]) }
        #expect(try course.start(["Week 1"], sets: [course.sets[0]]).items.count == 3)
    }

    @Test func thePreviewIsThePlanStartDrawsByInTheServersShape() throws {
        var course = Course()
        try course.add("Week 1", count: 22)
        try course.add("Week 2", count: 27, wrong: 3, bank: 0)
        try course.add("Week 3", count: 37, bank: 4)
        let preview = PhoneExamDraw.preview(course.pools, folderIDs: [course.folder("Week 3"), course.folder("Week 1")], pool: .all)
        #expect(preview.folders.map(\.name) == ["Week 1", "Week 3"], "in the course's order")
        #expect(preview.folders.map(\.drawn) == [22, 4] && preview.questionCount == 26 && preview.timeLimitSeconds == 26 * 90)
        #expect(preview.folders.map(\.source) == [.practice, .exam])
        #expect(preview.practiceWeeks == ["Week 1"], "named once the course has an exam bank")
        let exam = try course.start(["Week 3", "Week 1"])
        #expect(exam.items.count == preview.questionCount && exam.timeLimitSeconds == preview.timeLimitSeconds)

        let wrong = PhoneExamDraw.preview(course.pools, folderIDs: [course.folder("Week 1"), course.folder("Week 2")], pool: .wrong)
        #expect(wrong.folders.map(\.name) == ["Week 2"], "a folder with nothing in the pool is left out, as the server's preview does")
        #expect(wrong.questionCount == 3)
    }

    @Test func aFolderIsSavedWhenEveryQuestionOfItsPoolIsInASavedSet() throws {
        var course = Course()
        try course.add("Week 1", count: 3)
        try course.add("Week 2", count: 3, wrong: 1)
        try course.add("Week 3", count: 2, bank: 2)
        #expect(PhoneExamDraw.savedFolders(course.pools, pool: .all, sets: course.sets) == Set(course.folders.map(\.id)))
        // Week 3's exam bank is not saved: its practice set alone gives none of its exam questions.
        let withoutBank = course.sets.filter { $0.kind != .exam }
        #expect(PhoneExamDraw.savedFolders(course.pools, pool: .all, sets: withoutBank) == [course.folder("Week 1"), course.folder("Week 2")])
        let withoutWeekTwo = course.sets.filter { $0.folderID != course.folder("Week 2") }
        #expect(!PhoneExamDraw.savedFolders(course.pools, pool: .all, sets: withoutWeekTwo).contains(course.folder("Week 2")))
        #expect(PhoneExamDraw.savedFolders(course.pools, pool: .wrong, sets: []).contains(course.folder("Week 1")), "nothing wrong, so nothing to save")
    }

    @Test func aPhoneExamReadsAsAPastExamRowWithItsScoreOnceItEnds() throws {
        var exam = try oneFolderExam(3)
        let running = try exam.summary(at: Self.start.addingTimeInterval(10))
        #expect(running.status == .running && !running.hasEnded && running.fullyRight == nil && running.questionCount == 3)
        try exam.answer(exam.items[0].question.id, response: right, shuffle: nil, guessed: false, at: Self.start.addingTimeInterval(20))
        try exam.answer(exam.items[1].question.id, response: .single(choice: 1), shuffle: nil, guessed: true, at: Self.start.addingTimeInterval(30))
        exam.finish(.finished, at: Self.start.addingTimeInterval(130))
        let ended = try exam.summary(at: Self.start.addingTimeInterval(200))
        #expect(ended.id == exam.id && ended.courseID == exam.courseID && ended.weeks == ["Week 1"] && ended.folderIDs == exam.folderIDs)
        #expect(ended.hasEnded && ended.endReason == .finished && ended.finishedAt == Self.start.addingTimeInterval(130))
        #expect(ended.answeredCount == 2 && ended.fullyRight == 1 && ended.points == 1 && ended.maxPoints == 3 && ended.minutesUsed == 2)

        // Time ran out while the app was closed: the row reads as a timeout at its end.
        let left = try oneFolderExam(3)
        let timedOut = try left.summary(at: left.endsAt.addingTimeInterval(60))
        #expect(timedOut.hasEnded && timedOut.endReason == .timeout && timedOut.finishedAt == left.endsAt && timedOut.fullyRight == 0)
    }

    // MARK: The clock

    private func oneFolderExam(_ count: Int = 2) throws -> PhoneExam {
        var course = Course()
        try course.add("Week 1", count: count)
        return try course.start(["Week 1"])
    }

    private let right = AnswerResponse.single(choice: 0)

    @Test func anExamRunsUntilItsEndThenHasThirtySecondsOfGraceThenReadsAsATimeout() throws {
        let exam = try oneFolderExam()
        let end = Self.start.addingTimeInterval(180)
        #expect(exam.endsAt == end)
        #expect(exam.status(at: end.addingTimeInterval(-0.001)) == .running && exam.secondsLeft(at: end.addingTimeInterval(-60)) == 60)
        #expect(exam.status(at: end) == .grace && exam.secondsLeft(at: end) == 0)
        #expect(exam.status(at: end.addingTimeInterval(30)) == .grace)
        #expect(exam.status(at: end.addingTimeInterval(30.001)) == .ended)
        #expect(try exam.result(at: end.addingTimeInterval(29)) == nil, "open in its grace, so no result yet")
        let read = try exam.exam(at: end.addingTimeInterval(31))
        #expect(read.status == .ended && read.endReason == .timeout && read.finishedAt == end && read.result?.minutesUsed == 3)
    }

    @Test func aClockSetBackNeverGivesMoreThanTheLimitOrEndsBeforeTheStart() throws {
        var exam = try oneFolderExam()
        #expect(exam.secondsLeft(at: Self.start.addingTimeInterval(-600)) == 180)
        exam.finish(.finished, at: Self.start.addingTimeInterval(-600))
        #expect(exam.finishedAt == Self.start && exam.endReason == .finished)
        #expect(try exam.result(at: Self.start)?.minutesUsed == 1)
    }

    @Test func anAnswerIsTakenWhileTheExamIsOpenOnlyForItsQuestionsAndOnceEach() throws {
        var exam = try oneFolderExam()
        let first = exam.items[0].question.id
        let score = try exam.answer(first, response: right, shuffle: .options(order: [1, 0, 2]), guessed: true, at: Self.start.addingTimeInterval(10), clientAttemptID: "a1")
        #expect(score.status == .correct && exam.answers.map(\.clientAttemptID) == ["a1"] && exam.answers[0].shuffle == .options(order: [1, 0, 2]))
        #expect(throws: PhoneExamRefusal.alreadyAnswered) { try exam.answer(first, response: right, shuffle: nil, guessed: false, at: Self.start) }
        #expect(throws: PhoneExamRefusal.questionNotInExam) { try exam.answer("00000000-0000-4000-8000-00000000ffff", response: right, shuffle: nil, guessed: false, at: Self.start) }
        #expect(throws: PhoneExamRefusal.cannotScore("Cannot score a single question with a sata answer.")) {
            try exam.answer(exam.items[1].question.id, response: .sata(picks: [0]), shuffle: nil, guessed: false, at: Self.start)
        }
        // In its grace an answer is still taken; after it, not.
        var late = exam
        try late.answer(exam.items[1].question.id, response: right, shuffle: nil, guessed: false, at: exam.endsAt.addingTimeInterval(30))
        #expect(throws: PhoneExamRefusal.examFinished) {
            try exam.answer(exam.items[1].question.id, response: right, shuffle: nil, guessed: false, at: exam.endsAt.addingTimeInterval(31))
        }
        exam.finish(.finished, at: Self.start.addingTimeInterval(20))
        #expect(throws: PhoneExamRefusal.examFinished) { try exam.answer(exam.items[1].question.id, response: right, shuffle: nil, guessed: false, at: Self.start.addingTimeInterval(21)) }
    }

    @Test func endingIsRecordedOnceAndAfterTheTimeRanOutItIsATimeoutAtTheEnd() throws {
        var exam = try oneFolderExam()
        var left = exam
        left.finish(.left, at: Self.start.addingTimeInterval(65))
        #expect(left.finishedAt == Self.start.addingTimeInterval(65) && left.endReason == .left)
        left.finish(.finished, at: Self.start.addingTimeInterval(100))
        #expect(left.finishedAt == Self.start.addingTimeInterval(65) && left.endReason == .left, "ending one that ended changes nothing")
        exam.finish(.finished, at: exam.endsAt.addingTimeInterval(5))
        #expect(exam.finishedAt == exam.endsAt && exam.endReason == .timeout)
        var closed = try oneFolderExam()
        #expect(closed.settle(at: closed.endsAt.addingTimeInterval(30)) == false)
        #expect(closed.settle(at: closed.endsAt.addingTimeInterval(31)) && closed.endReason == .timeout && closed.finishedAt == closed.endsAt)
    }

    // MARK: The result

    @Test func theResultCountsEveryQuestionAndKeepsExamBankQuestionsOutOfReview() throws {
        var course = Course()
        try course.add("Week 1", count: 0, bank: 2, step: nil)
        try course.add("Week 2", count: 4)
        var exam = try course.start(["Week 1", "Week 2"])
        let bank = exam.items.filter(\.fromExamBank).map(\.question.id)
        let practice = exam.items.filter { !$0.fromExamBank }.map(\.question.id)
        let at = Self.start.addingTimeInterval(1)
        try exam.answer(bank[0], response: .single(choice: 1), shuffle: nil, guessed: false, at: at)
        try exam.answer(bank[1], response: right, shuffle: nil, guessed: true, at: at)
        try exam.answer(practice[0], response: .single(choice: 2), shuffle: nil, guessed: false, at: at)
        try exam.answer(practice[1], response: right, shuffle: nil, guessed: true, at: at)
        try exam.answer(practice[2], response: right, shuffle: nil, guessed: false, at: at)
        exam.finish(.finished, at: Self.start.addingTimeInterval(150))
        let result = try #require(try exam.result(at: Self.start.addingTimeInterval(150)))
        #expect(result.questionCount == 6 && result.answered == 5 && result.unanswered == 1)
        #expect(result.fullyRight == 3 && result.missed == 2 && result.guessed == 2 && result.points == 3 && result.maxPoints == 6)
        #expect(result.reviewCount == 2, "the practice miss and the practice guess")
        #expect(result.examBankWrong == 1)
        #expect(result.minutesUsed == 3 && result.byFolder?.map(\.label) == ["Week 1", "Week 2"] && result.byFolder?.map(\.total) == [2, 4])
        #expect(result.byStep.map(\.label) == ["Analyze cues", "Not labeled"] && result.byStep.map(\.total) == [4, 2])
        #expect(result.items.map(\.questionID) == exam.items.map(\.question.id))
    }

    // MARK: The file

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("phone-exams-\(UUID().uuidString)", isDirectory: true)
    }

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    @Test func anExamSurvivesAReopenWithItsAnswersAndTheTimeReallyLeft() async throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        var course = Course()
        try course.add("Week 1", count: 3)
        let clock = Clock(Self.start)
        let exams = PhoneExams(store: FilePhoneExamStore(directory: directory), now: { clock.now })
        let started = try await exams.start(
            courseCode: "NURS 101", courseTitle: "Invented Nursing Basics", pools: course.pools, folderIDs: [course.folder("Week 1")], pool: .all, sets: course.sets, replaces: false,
            id: "e0000000-0000-4000-8000-000000000009")
        clock.now = Self.start.addingTimeInterval(12.3456)
        try await exams.answer(examID: started.id, questionID: started.items[0].question.id, response: right, shuffle: .plain, guessed: false, clientAttemptID: "a1")

        // A force-quit: nothing in memory is kept, the file is read again.
        clock.now = Self.start.addingTimeInterval(100)
        let reopened = PhoneExams(store: FilePhoneExamStore(directory: directory), now: { clock.now })
        let back = try #require(try await reopened.exam(id: started.id))
        #expect(back.items == started.items && back.answers.map(\.clientAttemptID) == ["a1"] && back.answers[0].answeredAt == PhoneExam.instant(Self.start.addingTimeInterval(12.3456)))
        #expect(back.status(at: clock.now) == .running && back.secondsLeft(at: clock.now) == 170)
        try await reopened.answer(examID: started.id, questionID: started.items[1].question.id, response: right, shuffle: nil, guessed: false)
        let finished = try await reopened.finish(examID: started.id, reason: .finished)
        #expect(try await PhoneExams(store: FilePhoneExamStore(directory: directory)).exams() == [finished])
        #expect(finished.endReason == .finished && finished.answers.count == 2)
    }

    @Test func anExamWhoseTimeRanOutWhileTheAppWasClosedEndsAsATimeoutWithItsResult() async throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FilePhoneExamStore(directory: directory)
        var exam = try oneFolderExam()
        try exam.answer(exam.items[0].question.id, response: right, shuffle: nil, guessed: false, at: Self.start.addingTimeInterval(5))
        try store.save(exam)
        let later = Self.start.addingTimeInterval(86_400)
        let read = try #require(try await PhoneExams(store: store, now: { later }).exams().first)
        #expect(read.endReason == .timeout && read.finishedAt == exam.endsAt)
        #expect(try store.exams().first?.finishedAt == exam.endsAt, "the end is written back")
        let result = try #require(try read.result(at: later))
        #expect(result.answered == 1 && result.fullyRight == 1 && result.minutesUsed == 3)
    }

    @Test func aWriteThatFailsLeavesTheExamAsItWasAndTheAnswerUntaken() async throws {
        let directory = scratch()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        var course = Course()
        try course.add("Week 1", count: 2)
        let exams = PhoneExams(store: FilePhoneExamStore(directory: directory), now: { Self.start })
        let started = try await exams.start(
            courseCode: "NURS 101", courseTitle: "Invented Nursing Basics", pools: course.pools, folderIDs: [course.folder("Week 1")], pool: .all, sets: course.sets, replaces: false)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        await #expect {
            try await exams.answer(examID: started.id, questionID: started.items[0].question.id, response: right, shuffle: nil, guessed: false)
        } throws: { error in
            guard case .storage = error as? PhoneExamError else { return false }
            return true
        }
        await #expect(throws: PhoneExamError.self) { try await exams.finish(examID: started.id, reason: .finished) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

        let kept = try #require(try await exams.exam(id: started.id))
        #expect(kept == started, "nothing the failed writes held was kept")
        try await exams.answer(examID: started.id, questionID: started.items[0].question.id, response: right, shuffle: nil, guessed: false)
        #expect(try await exams.exam(id: started.id)?.answers.count == 1)
    }

    @Test func anExamThatCannotBeWrittenAtStartIsNotStarted() async throws {
        let parent = scratch()
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        // Where the folder should be there is a file, so nothing can be written under it.
        let directory = parent.appendingPathComponent("Exams")
        try Data("not a folder".utf8).write(to: directory)
        var course = Course()
        try course.add("Week 1", count: 2)
        let exams = PhoneExams(store: FilePhoneExamStore(directory: directory), now: { Self.start })
        await #expect {
            try await exams.start(
                courseCode: "NURS 101", courseTitle: "Invented Nursing Basics", pools: course.pools, folderIDs: [course.folder("Week 1")], pool: .all, sets: course.sets, replaces: false)
        } throws: { error in
            guard case .storage = error as? PhoneExamError else { return false }
            return true
        }
        await #expect(throws: PhoneExamError.refused(.noFolders)) {
            try await exams.start(courseCode: "NURS 101", courseTitle: "Invented Nursing Basics", pools: course.pools, folderIDs: [], pool: .all, sets: course.sets, replaces: false)
        }
    }

    // MARK: One open exam at a time

    private func startWeek1(_ exams: PhoneExams, _ course: Course, replaces: Bool, id: String) async throws -> PhoneExam {
        try await exams.start(
            courseCode: "NURS 101", courseTitle: "Invented Nursing Basics", pools: course.pools, folderIDs: [course.folder("Week 1")], pool: .all, sets: course.sets,
            replaces: replaces, id: id)
    }

    @Test func startingWhileAnExamIsOpenIsRefusedUnlessItReplacesItAndThenTheOpenOneEndsAsLeft() async throws {
        var course = Course()
        try course.add("Week 1", count: 2)
        let clock = Clock(Self.start)
        let store = InMemoryPhoneExamStore()
        let exams = PhoneExams(store: store, now: { clock.now })
        let first = try await startWeek1(exams, course, replaces: false, id: "e0000000-0000-4000-8000-000000000001")
        clock.now = Self.start.addingTimeInterval(60)

        await #expect(throws: PhoneExamError.refused(.examInProgress(first))) {
            try await self.startWeek1(exams, course, replaces: false, id: "e0000000-0000-4000-8000-000000000002")
        }
        #expect(try store.exams() == [first], "the refused start changed nothing")

        // Its time is up but its grace is not: it is still open.
        clock.now = first.endsAt.addingTimeInterval(10)
        await #expect(throws: PhoneExamError.refused(.examInProgress(first))) {
            try await self.startWeek1(exams, course, replaces: false, id: "e0000000-0000-4000-8000-000000000002")
        }

        clock.now = Self.start.addingTimeInterval(60)
        let second = try await startWeek1(exams, course, replaces: true, id: "e0000000-0000-4000-8000-000000000002")
        let kept = try store.exams()
        #expect(kept.map(\.id) == [first.id, second.id])
        #expect(kept[0].endReason == .left && kept[0].finishedAt == PhoneExam.instant(clock.now))
        #expect(kept[1] == second && second.status(at: clock.now) == .running)
    }

    @Test func anExamWhoseTimeIsUpDoesNotBlockAStartAndEndsAsATimeout() async throws {
        var course = Course()
        try course.add("Week 1", count: 2)
        let clock = Clock(Self.start)
        let store = InMemoryPhoneExamStore()
        let exams = PhoneExams(store: store, now: { clock.now })
        let first = try await startWeek1(exams, course, replaces: false, id: "e0000000-0000-4000-8000-000000000001")
        clock.now = first.endsAt.addingTimeInterval(31)
        let second = try await startWeek1(exams, course, replaces: false, id: "e0000000-0000-4000-8000-000000000002")
        let kept = try store.exams()
        #expect(kept[0].endReason == .timeout && kept[0].finishedAt == first.endsAt)
        #expect(kept[1] == second)
    }

    @Test func anOpenExamWhoseEndCannotBeWrittenIsNotReplaced() async throws {
        let directory = scratch()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        var course = Course()
        try course.add("Week 1", count: 2)
        let exams = PhoneExams(store: FilePhoneExamStore(directory: directory), now: { Self.start })
        let first = try await startWeek1(exams, course, replaces: false, id: "e0000000-0000-4000-8000-000000000001")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        await #expect {
            try await self.startWeek1(exams, course, replaces: true, id: "e0000000-0000-4000-8000-000000000002")
        } throws: { error in
            guard case .storage = error as? PhoneExamError else { return false }
            return true
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #expect(try await exams.exams() == [first], "the open exam is still open and nothing new started")
    }

    @Test func aFileThatCannotBeReadIsAnErrorAndIsKept() throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FilePhoneExamStore(directory: directory)
        #expect(try store.exams().isEmpty, "no folder yet is no exam")
        try store.save(try oneFolderExam())
        let broken = directory.appendingPathComponent("exam-broken.json")
        try Data("{".utf8).write(to: broken)
        #expect(throws: StorageError.self) { try store.exams() }
        #expect(FileManager.default.fileExists(atPath: broken.path))
        try store.remove(id: "broken")
        try store.remove(id: "broken")
        #expect(try store.exams().count == 1)
    }

    @Test func anExamIsKeptInBackups() throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FilePhoneExamStore(directory: directory).save(try oneFolderExam())
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == false)
    }

    @Test func theServersExamPoolsShapeIsRead() throws {
        // The shape of `GET /api/courses/{id}/exam-pools` as the server's openapi.json gives it. It is
        // not pinned to a recording yet: the contract is recorded once the phone saves it.
        let body = Data(
            """
            {"courseId":"c0000000-0000-4000-8000-000000000001","rules":{"maxQuestions":40,"fullTimeSeconds":3600,"secondsPerQuestion":90,
             "lengths":[20,40,60,"all"],"allMaxQuestions":1000},
             "folders":[{"id":"f0000000-0000-4000-8000-000000000001","name":"Week 1","examPageId":null,"source":"exam",
               "questionIds":["00000000-0000-4000-8000-000000000001","00000000-0000-4000-8000-000000000002"],"wrongQuestionIds":["00000000-0000-4000-8000-000000000002"]}]}
            """.utf8)
        let pools = try QBankJSON.decoder.decode(CourseExamPools.self, from: body)
        #expect(pools.rules == ExamPlanner.rules && pools.folders.map(\.source) == [.exam] && pools.folders[0].examPageID == nil)
        #expect(pools.folders[0].questions(.wrong) == ["00000000-0000-4000-8000-000000000002"] && pools.folders[0].questions(.all).count == 2)
        #expect(try QBankJSON.decoder.decode(CourseExamPools.self, from: QBankJSON.encoder.encode(pools)) == pools)
    }
}

/// A single-answer question with three options, the first right.
private func question(_ publicID: String, step: String? = "Analyze cues") throws -> Question {
    // A stable id from the name (FNV-1a), so a test reads the same on every run.
    let hash = publicID.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    let id = String(format: "00000000-0000-4000-8000-%012llx", hash & 0xFFFF_FFFF_FFFF)
    return try json(id: id, publicID: publicID, step: step).decode(Question.self)
}

private func json(id: String, publicID: String, step: String?) -> JSONValue {
    .object([
        "id": .string(id), "publicId": .string(publicID), "position": .int(1), "type": .string("single"), "topic": .string("Invented topic"),
        "cj": step.map(JSONValue.string) ?? .null, "stem": .string("An invented stem."), "ask": .string("Which is right?"), "rationale": .string("Invented."),
        "takeaway": .string("Invented."), "terms": .array([]),
        "body": .object(["options": .array([.object(["t": .string("Right"), "ok": .bool(true)]), .object(["t": .string("Wrong")]), .object(["t": .string("Also wrong")])])]),
    ])
}

private func json(_ question: Question) throws -> JSONValue { try JSONValue(encoding: question) }

private func set(
    _ id: String, courseID: String = "c0000000-0000-4000-8000-000000000001", folder: String, name: String, kind: String, questions: [JSONValue]
) throws -> PracticeSet {
    try JSONValue.object([
        "id": .string(id), "courseId": .string(courseID), "title": .string(name), "weekLabel": .string(name),
        "folderId": .string(folder), "kind": .string(kind), "questions": .array(questions),
    ]).decode(PracticeSet.self)
}
