import Foundation
import Testing

@testable import QBankKit

/// Recording an exam taken on the phone and sent once it was over (`PUT /api/exams/{id}`) in the bank
/// on the phone, by the server's rules (`apps/api/src/exams/record.ts`). The server's own transcripts
/// prove the route whole (`LocalBankParityTests`: `exams-sent` and `offline`); these tests hold the
/// corners the recordings do not reach. Invented data only.
@Suite struct LocalBankExamRecordTests {
    static let examID = "e1000000-0000-4000-8000-000000000001"

    /// An answer of choice `choice` to a single-answer question, with its own attempt id.
    private func answer(_ question: String, choice: Int, number: Int, guessed: Bool = false) -> JSONValue {
        .object([
            "clientAttemptId": .string(StudySet.attemptID(900 + number)), "questionId": .string(question),
            "response": .object(["type": .string("single"), "choice": .number(Double(choice))]), "guessed": .bool(guessed),
        ])
    }

    /// The exam as the phone sends it: over `folders`, asking `questions`, from `start` to `end`
    /// seconds after the epoch, with `answers`.
    private func sent(
        _ world: ExamWorld, folders: [String], questions: [String], start: Double = 0, end: Double = 60, reason: String = "finished", answers: [JSONValue] = [],
        changing change: (inout [String: JSONValue]) -> Void = { _ in }
    ) -> JSONValue {
        var body: [String: JSONValue] = [
            "courseId": .string(world.course), "folderIds": .array(folders.map { .string(world.folders[$0] ?? $0) }), "weeks": .array(folders.map(JSONValue.string)),
            "pool": .string("all"), "practiceWeeks": .null, "questionIds": .array(questions.map(JSONValue.string)), "startedAt": .string(world.time(start)),
            "finishedAt": .string(world.time(end)), "endReason": .string(reason), "answers": .array(answers),
        ]
        change(&body)
        return .object(body)
    }

    private func record(_ world: ExamWorld, _ body: JSONValue, id: String = examID) async throws -> (status: Int, body: JSONValue) {
        try await world.harness.send("PUT", "/api/exams/\(id)", body)
    }

    // MARK: A first send

    @Test func anExamSentOnceItWasOverIsRecordedEndedAndScoredAndCountsAsEveryAnswerDoes() async throws {
        var world = try await ExamWorld.make()
        let week = try await world.addFolder("Week 1", questions: 3)
        world.at(600)
        let answers = [answer(week[1], choice: 1, number: 1), answer(week[0], choice: 2, number: 2, guessed: true)]
        let recorded = try await record(world, sent(world, folders: ["Week 1"], questions: [week[1], week[0], week[2]], answers: answers))

        #expect(recorded.status == 201)
        let body = recorded.body
        #expect(body["id"] == .string(Self.examID) && body["status"] == .string("ended") && body["endReason"] == .string("finished"))
        #expect(body["startedAt"] == .string(world.time(0)) && body["finishedAt"] == .string(world.time(60)) && body["receivedAt"] == .string(world.time(600)))
        #expect(body["timeLimitSeconds"] == .number(270) && body["leftOutAnswers"] == .array([]))
        #expect(body["questions"]?.arrayValue?.map { $0["id"]?.stringValue } == [week[1], week[0], week[2]])
        let result = try #require(body["result"])
        #expect(result["answered"] == .number(2) && result["fullyRight"] == .number(1) && result["missed"] == .number(1) && result["unanswered"] == .number(1))
        #expect(result["minutesUsed"] == .number(1) && result["reviewCount"] == .number(1))

        // Each answer counts as any answer does, dated when it arrived: the right one leaves Review, the wrong one is in it.
        #expect(try world.progress(week[1])?.text("last_status") == "correct" && world.progress(week[1])?.bool("in_review") == false)
        #expect(try world.progress(week[0])?.text("last_status") == "incorrect" && world.progress(week[0])?.bool("in_review") == true)
        #expect(try world.progress(week[0])?.text("last_answered_at") == world.time(600))
        #expect(try world.progress(week[2]) == nil, "a question not answered on the exam is not touched")
        let review = try await world.harness.send("GET", "/api/courses/\(world.course)/review").body
        #expect(review["questions"]?.arrayValue?.map { $0["questionId"]?.stringValue } == [week[0]])

        // It is an ordinary past exam: Exam setup lists it, read it reads the same, and its course remembers the study.
        let setup = try await world.setup().body
        #expect(setup["inProgress"] == .null && setup["exams"]?.arrayValue?.map { $0["id"]?.stringValue } == [Self.examID])
        #expect(setup["exams"]?.arrayValue?.first?["receivedAt"] == .string(world.time(600)) && setup["exams"]?.arrayValue?.first?["answeredCount"] == .number(2))
        guard case .object(var read) = try await world.read(Self.examID).body, case .object(var fields) = body else { throw BankRefusal.failed }
        fields["leftOutAnswers"] = nil
        #expect(read.removeValue(forKey: "serverNow") != nil && fields.removeValue(forKey: "serverNow") != nil)
        #expect(read == fields)
        #expect(try world.harness.store.run("SELECT course_id FROM study_place").first?.text("course_id") == world.course)
    }

    @Test func anExamBankQuestionAnsweredWrongOnARecordedExamStaysOutOfReview() async throws {
        var world = try await ExamWorld.make()
        try await world.addFolder("Week 1", questions: 2)
        let bank = try await world.addFolder("Week 1", questions: 2, kind: "exam")
        let recorded = try await record(world, sent(world, folders: ["Week 1"], questions: bank, answers: [answer(bank[0], choice: 2, number: 1)]))
        #expect(recorded.status == 201 && recorded.body["result"]?["examBankWrong"] == .number(1))
        #expect(try world.progress(bank[0])?.text("last_status") == "incorrect" && world.progress(bank[0])?.bool("in_review") == false)
    }

    @Test func theTimesAreSettledOnTheBanksClockAndItsOwnLimit() async throws {
        var world = try await ExamWorld.make()
        let week = try await world.addFolder("Week 1", questions: 2)
        world.at(10_000)
        // Two questions: 180 seconds. A finish after the limit is a timeout at that moment.
        let late = try await record(world, sent(world, folders: ["Week 1"], questions: week, start: 0, end: 500))
        #expect(late.body["finishedAt"] == .string(world.time(180)) && late.body["endReason"] == .string("timeout"))
        // A finish before the start is the start.
        let early = try await record(world, sent(world, folders: ["Week 1"], questions: [week[0]], start: 100, end: 40), id: "e1000000-0000-4000-8000-000000000002")
        #expect(early.body["startedAt"] == .string(world.time(100)) && early.body["finishedAt"] == .string(world.time(100)))
        // A finish in the bank's future moves the exam back, start and all, keeping the time used.
        let ahead = try await record(world, sent(world, folders: ["Week 1"], questions: week, start: 9_950, end: 10_050), id: "e1000000-0000-4000-8000-000000000003")
        #expect(ahead.body["startedAt"] == .string(world.time(9_900)) && ahead.body["finishedAt"] == .string(world.time(10_000)))
        #expect(ahead.body["endReason"] == .string("finished") && ahead.body["status"] == .string("ended"))
        // Nothing bounds how long ago it was.
        let old = try await record(world, sent(world, folders: ["Week 1"], questions: [week[1]], start: -3_000_000, end: -2_999_950), id: "e1000000-0000-4000-8000-000000000004")
        #expect(old.status == 201 && old.body["startedAt"] == .string(world.time(-3_000_000)))
        #expect(ExamRecordRules.settle(startedAt: 0, finishedAt: 50, endReason: "left", limitSeconds: 90, now: 1_000) == (0, 50, "left"))
    }

    @Test func anAnswerTheScorerRefusesOrWhoseAttemptIdIsTakenIsLeftOutAndTheRestIsRecorded() async throws {
        var world = try await ExamWorld.make()
        let week = try await world.addFolder("Week 1", questions: 3)
        // An answer given in practice already holds attempt id 901.
        let practised = try await world.harness.send("POST", "/api/attempts", answer(week[2], choice: 2, number: 1))
        #expect(practised.status == 201)
        let wrongFormat: JSONValue = .object([
            "clientAttemptId": .string(StudySet.attemptID(902)), "questionId": .string(week[1]), "response": .object(["type": .string("sata"), "picks": .array([.number(0)])]),
        ])
        let recorded = try await record(
            world, sent(world, folders: ["Week 1"], questions: week, answers: [answer(week[0], choice: 0, number: 1), wrongFormat, answer(week[2], choice: 2, number: 3)]))
        #expect(recorded.status == 201)
        let leftOut = try #require(recorded.body["leftOutAnswers"]?.arrayValue)
        #expect(leftOut.map { $0["error"]?.stringValue } == ["attempt_conflict", "invalid_response"], "named in exam order")
        #expect(leftOut[1]["message"] == .string("Cannot score a single question with a sata answer."))
        #expect(recorded.body["answeredQuestionIds"] == .array([.string(week[2])]))
        #expect(recorded.body["result"]?["unanswered"] == .number(2))
        #expect(try world.count("attempt") == 2, "the practice answer and the one exam answer that counts")
    }

    // MARK: Sending it again

    @Test func theSameIdSentAgainAnswersWithTheExamAsRecordedAndWritesNothingAlsoOnceItWasDeleted() async throws {
        var world = try await ExamWorld.make()
        let week = try await world.addFolder("Week 1", questions: 2)
        let body = sent(world, folders: ["Week 1"], questions: week, answers: [answer(week[0], choice: 0, number: 1)])
        world.at(100)
        let first = try await record(world, body)
        let rows = try world.harness.rows("SELECT * FROM attempt")
        world.at(200)
        let again = try await record(world, body)
        #expect(again.status == 200 && again.body["receivedAt"] == first.body["receivedAt"] && again.body["result"] == first.body["result"])
        #expect(try world.harness.rows("SELECT * FROM attempt") == rows)
        #expect(try world.progress(week[0])?.int("attempts") == 1)

        // Sent again with an answer it was recorded without: named, and still nothing written.
        let more = sent(world, folders: ["Week 1"], questions: week, answers: [answer(week[0], choice: 0, number: 1), answer(week[1], choice: 1, number: 2)])
        let named = try await record(world, more)
        #expect(named.status == 200 && named.body["leftOutAnswers"]?.arrayValue?.map { $0["error"]?.stringValue } == ["not_recorded"])
        #expect(try world.harness.rows("SELECT * FROM attempt") == rows)

        // Deleted since: it stays deleted, and sending it again still answers with it.
        let confirm = try #require(try await world.harness.send("GET", "/api/exams/\(Self.examID)/delete-preview").body["confirm"]?.stringValue)
        #expect(try await world.harness.send("DELETE", "/api/exams/\(Self.examID)?confirm=\(confirm)").status == 204)
        let afterDelete = try await record(world, body)
        #expect(afterDelete.status == 200 && afterDelete.body["id"] == .string(Self.examID))
        #expect(try world.count("study_session", "id = '\(Self.examID)' AND deleted_at IS NOT NULL") == 1)
        #expect(try await world.setup().body["exams"] == .array([]))
    }

    @Test func anIdOfAnExamTheBankRanIsRefused() async throws {
        var world = try await ExamWorld.make()
        let week = try await world.addFolder("Week 1", questions: 2)
        let started = try #require(try await world.start(["Week 1"]).body["id"]?.stringValue)
        let refused = try await record(world, sent(world, folders: ["Week 1"], questions: week), id: started)
        #expect(words(refused) == "409 exam_id_taken That exam id belongs to another exam. Nothing was saved.")
        #expect(try world.count("study_session") == 1)
    }

    // MARK: Refused whole

    @Test func anExamThatIsNotWellFormedIsRefusedAndNothingIsSaved() async throws {
        var world = try await ExamWorld.make()
        let week = try await world.addFolder("Week 1", questions: 2)
        // A question of another course.
        let other = try await world.harness.makeCourse(number: 2, code: "NURS 202")
        let imported = try await world.harness.importFile(Files.make("Elsewhere", [Files.single("E1")]), into: other, folderName: "Week 9")
        let set = try await world.harness.send("GET", "/api/practice-sets/\(try #require(imported.body["setId"]?.stringValue))")
        let theirs = try #require(set.body["questions"]?.arrayValue).compactMap { $0["id"]?.stringValue }
        let missing = "00000000-0000-4000-8000-0000000000aa"
        let cases: [(String, JSONValue)] = [
            ("404 course_not_found That course is not in the app.", sent(world, folders: ["Week 1"], questions: week) { $0["courseId"] = .string(missing) }),
            ("400 exam_size An exam asks 1 to 1000 questions, and this one asks 0. Nothing was saved.", sent(world, folders: ["Week 1"], questions: [])),
            ("400 repeated_question A question is on this exam twice. Nothing was saved.", sent(world, folders: ["Week 1"], questions: [week[0], week[0]])),
            ("400 question_not_in_course A question on this exam is not in its course. Nothing was saved.", sent(world, folders: ["Week 1"], questions: [week[0], theirs[0]])),
            ("400 question_not_in_course A question on this exam is not in its course. Nothing was saved.", sent(world, folders: ["Week 1"], questions: [missing])),
            ("400 no_folders This exam names no folder. Nothing was saved.", sent(world, folders: [], questions: week)),
            ("400 folder_not_found A folder of this exam is not in its course. Nothing was saved.", sent(world, folders: [missing], questions: week)),
            (
                "400 question_not_in_exam An answer is for a question that is not on this exam. Nothing was saved.",
                sent(world, folders: ["Week 1"], questions: [week[0]], answers: [answer(week[1], choice: 0, number: 1)])
            ),
            (
                "400 repeated_answer Two answers are for one question, or share an attempt id. Nothing was saved.",
                sent(world, folders: ["Week 1"], questions: week, answers: [answer(week[0], choice: 0, number: 1), answer(week[0], choice: 1, number: 2)])
            ),
            (
                "400 repeated_answer Two answers are for one question, or share an attempt id. Nothing was saved.",
                sent(world, folders: ["Week 1"], questions: week, answers: [answer(week[0], choice: 0, number: 1), answer(week[1], choice: 1, number: 1)])
            ),
            ("400 invalid_request Check the fields and try again.", sent(world, folders: ["Week 1"], questions: week) { $0["startedAt"] = .string("yesterday") }),
            ("400 invalid_request Check the fields and try again.", sent(world, folders: ["Week 1"], questions: week) { $0["practiceWeeks"] = nil }),
            ("400 invalid_request Check the fields and try again.", sent(world, folders: ["Week 1"], questions: week) { $0["endReason"] = .string("abandoned") }),
            ("400 invalid_request Check the fields and try again.", sent(world, folders: ["Week 1"], questions: week) { $0["answers"] = nil }),
        ]
        // More than any exam asks, 1000, is not well formed, as the server's schema refuses it.
        let tooMany = sent(world, folders: ["Week 1"], questions: (0..<1001).map { _ in UUID().uuidString.lowercased() })
        #expect(words(try await record(world, tooMany)) == "400 invalid_request Check the fields and try again.")
        for (expected, body) in cases {
            #expect(words(try await record(world, body)) == expected)
        }
        #expect(words(try await world.harness.send("PUT", "/api/exams/nope", sent(world, folders: ["Week 1"], questions: week))) == "400 invalid_request Check the fields and try again.")
        #expect(try world.count("study_session") == 0 && world.count("attempt") == 0)
    }

    @Test func twoVersionsOfOneQuestionAreOneQuestionTwice() async throws {
        var world = try await ExamWorld.make()
        let first = try await world.addFolder("Week 1", questions: 1)
        // The set replaced by a new version with a question added: the question that did not change is a new row of the same lineage.
        let replaced = try await world.harness.importFile(
            Files.make("Week 1 set", [Files.single("Week 1-1", right: 0), Files.single("Week 1-2", right: 1)]), into: world.course,
            folder: .string(try #require(world.folders["Week 1"])), decision: "replace", title: "Week 1 set")
        #expect(replaced.status == 201, "\(replaced.body)")
        let current = try await world.harness.send("GET", "/api/practice-sets/\(try #require(replaced.body["setId"]?.stringValue))")
        let second = try #require(current.body["questions"]?.arrayValue?.first?["id"]?.stringValue)
        let lineages = try world.harness.store.run("SELECT DISTINCT lineage_id FROM question WHERE id IN (?, ?)", [.text(first[0]), .text(second)])
        #expect(second != first[0] && lineages.count == 1, "two versions of one question")
        #expect(
            words(try await record(world, sent(world, folders: ["Week 1"], questions: [first[0], second])))
                == "400 repeated_question A question is on this exam twice, in two versions of its set. Nothing was saved.")
    }

    // MARK: Deleted meanwhile

    @Test func anExamOfACourseDeletedMeanwhileIsRecordedAndHiddenWithItsCourseUntilUndo() async throws {
        var world = try await ExamWorld.make()
        let week = try await world.addFolder("Week 1", questions: 2)
        let preview = try await world.harness.send("GET", "/api/courses/\(world.course)/delete-preview")
        let confirm = try #require(preview.body["confirm"]?.stringValue)
        #expect(try await world.harness.send("DELETE", "/api/courses/\(world.course)?confirm=\(confirm)").status == 204)

        let recorded = try await record(world, sent(world, folders: ["Week 1"], questions: week, answers: [answer(week[0], choice: 0, number: 1)]))
        #expect(recorded.status == 201 && recorded.body["courseCode"] == .string("NURS 101"))
        #expect(words(try await world.read(Self.examID)) == "404 exam_not_found That exam is not in the app.")
        #expect(try await world.harness.send("POST", "/api/courses/\(world.course)/undo-delete").status == 200)
        #expect(try await world.read(Self.examID).body["result"]?["fullyRight"] == .number(1))
    }

    // MARK: What a phone draws from

    @Test func theExamPoolsNameEachFoldersQuestionsAndWrongOnesWithTheRules() async throws {
        var world = try await ExamWorld.make()
        let week1 = try await world.addFolder("Week 1", questions: 2)
        let bank = try await world.addFolder("Week 1", questions: 2, kind: "exam")
        let week2 = try await world.addFolder("Week 2", questions: 2)
        try await world.answer(week2[0], choice: 2)
        let pools = try await world.harness.send("GET", "/api/courses/\(world.course)/exam-pools")
        #expect(pools.status == 200 && pools.body["courseId"] == .string(world.course))
        let folders = try #require(pools.body["folders"]?.arrayValue)
        #expect(folders.map { $0["name"]?.stringValue } == ["Week 1", "Week 2"] && folders.map { $0["source"]?.stringValue } == ["exam", "practice"])
        #expect(folders[0]["questionIds"] == .array(bank.map(JSONValue.string)) && folders[0]["wrongQuestionIds"] == .array([]))
        #expect(folders[1]["questionIds"] == .array(week2.map(JSONValue.string)) && folders[1]["wrongQuestionIds"] == .array([.string(week2[0])]))
        #expect(!week1.isEmpty && folders[0]["examPageId"] == .null)
        #expect(
            pools.body["rules"]
                == .object([
                    "maxQuestions": .number(40), "fullTimeSeconds": .number(3600), "secondsPerQuestion": .number(90),
                    "lengths": .array([.number(20), .number(40), .number(60), .string("all")]), "allMaxQuestions": .number(1000),
                ]))
        #expect(words(try await world.harness.send("GET", "/api/courses/00000000-0000-4000-8000-0000000000aa/exam-pools")) == "404 course_not_found That course is not in the app.")
    }
}
