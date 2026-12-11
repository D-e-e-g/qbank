import Foundation

/// Recording an exam taken on the phone and sent once it was over (`PUT /api/exams/{id}`), by the
/// server's rules. The bank on the phone takes one when QBank Cloud hands a bank back while a finished
/// exam was still waiting to be sent: it becomes an ordinary past exam of the bank.
///
/// The exam is checked, not drawn again: its course is the bank's, deleted or not; it asks 1 to 1000
/// questions, none twice, even as two versions of one question; each is in a set of that course, of
/// any version, deleted or not; each folder is the course's; and each answer is for a question on the
/// exam, one per question, with an attempt id of its own. Its times are settled on the bank's clock
/// and its own time limit. Every answer is scored again; one the scorer refuses, or whose attempt id
/// the bank already holds for another answer, is left out and named, and its question reads as Not
/// answered. The exam, its answers and their progress are written in one transaction, once per exam
/// id: sending it again answers with the exam as it was recorded and writes nothing, also once it was
/// deleted. An id another exam has, one the bank ran, is refused.
enum ExamRecordRules {
    static func register(in router: inout BankRouter) {
        router.put("/api/exams/:id", record)
    }

    private static let idTaken = BankRefusal.study(409, "exam_id_taken", "That exam id belongs to another exam. Nothing was saved.")

    /// One answer as the phone sends it, which the bank scores.
    private struct Answer {
        let clientAttemptId: String
        let questionId: String
        let response: JSONValue?
        let guessed: Bool
        let shuffle: JSONValue
    }

    /// The exam as the phone sends it once it is over.
    private struct Sent {
        let courseId: String
        let folderIds: [String]
        let weeks: [String]
        let pool: String
        let practiceWeeks: [String]?
        let questionIds: [String]
        /// In milliseconds since 1970, by the phone's clock.
        let startedAt: Int
        let finishedAt: Int
        let endReason: String
        let answers: [Answer]
    }

    /// An answer the exam does not count, with why.
    private struct LeftOut: Error {
        let answer: Answer
        let error: String
        let message: String

        var json: JSONValue {
            .object([
                "clientAttemptId": .string(answer.clientAttemptId), "questionId": .string(answer.questionId), "error": .string(error), "message": .string(message),
            ])
        }
    }

    /// A question of the exam, of any version and deleted or not, with what scoring and counting an answer to it needs.
    private struct Question {
        let id: String
        let lineageId: String
        let type: String
        let body: String
        let courseId: String
        let kind: String
    }

    private static func record(_ call: BankCall) throws -> BankAnswer {
        let sent = try read(call.body)
        let examID = try BankBody.pathID(call)
        let tx = call.tx
        if let held = try tx.rows("SELECT * FROM study_session WHERE id = ?", [.text(examID)]).first {
            let exam = ExamRow(held)
            guard held.string("mode") == "exam", exam.receivedAt != nil else { throw idTaken }
            return .ok(try view(tx, exam, leftOut: try leftOutBefore(tx, exam, sent.answers), now: call.now))
        }
        let (exam, leftOut) = try insert(call, examID: examID, sent)
        return .created(try view(tx, exam, leftOut: leftOut, now: call.now))
    }

    private static func view(_ tx: StoreTransaction, _ exam: ExamRow, leftOut: [LeftOut], now: Date) throws -> JSONValue {
        guard case .object(var fields) = try ExamViews.view(tx, exam, now: now) else { throw BankRefusal.failed }
        fields["leftOutAnswers"] = .array(leftOut.map(\.json))
        return .object(fields)
    }

    // MARK: The body

    private static func read(_ body: JSONValue?) throws -> Sent {
        let fields = try BankBody(body)
        guard case .array(let answers)? = fields.value("answers"), answers.count <= ExamPlanner.rules.allMaxQuestions else { throw BankRefusal.invalidRequest }
        let practiceWeeks: [String]? =
            switch fields.value("practiceWeeks") {
            case .null?: nil
            case let value?: try BankBody(.object(["weeks": value])).optionalStrings("weeks", max: Int.max)
            case nil: throw BankRefusal.invalidRequest
            }
        guard let pool = try fields.optionalChoice("pool", ["all", "wrong"]),
            let endReason = try fields.optionalChoice("endReason", ["finished", "left", "timeout"])
        else { throw BankRefusal.invalidRequest }
        return Sent(
            courseId: try fields.uuid("courseId"), folderIds: try fields.uuids("folderIds", max: 200), weeks: try strings(fields, "weeks", max: 200), pool: pool,
            practiceWeeks: practiceWeeks, questionIds: try fields.uuids("questionIds", max: ExamPlanner.rules.allMaxQuestions), startedAt: try time(fields, "startedAt"),
            finishedAt: try time(fields, "finishedAt"), endReason: endReason, answers: try answers.map(answer))
    }

    private static func answer(_ value: JSONValue) throws -> Answer {
        let fields = try BankBody(value)
        return Answer(
            clientAttemptId: try fields.uuid("clientAttemptId"), questionId: try fields.uuid("questionId"), response: fields.value("response"),
            guessed: try fields.bool("guessed", default: false), shuffle: fields.value("shuffle") ?? .null)
    }

    private static func strings(_ fields: BankBody, _ key: String, max: Int) throws -> [String] {
        guard let strings = try fields.optionalStrings(key, max: max) else { throw BankRefusal.invalidRequest }
        return strings
    }

    /// A time as the server's schema takes one: ISO 8601 with its offset, `Z` or `+hh:mm`.
    private static func time(_ fields: BankBody, _ key: String) throws -> Int {
        let text = try fields.string(key)
        guard text.wholeMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})/) != nil, let date = QBankJSON.parseDate(text) else {
            throw BankRefusal.invalidRequest
        }
        return ExamClock.milliseconds(date)
    }

    // MARK: A first send

    /// The checks, the grading and every write of a first send.
    private static func insert(_ call: BankCall, examID: String, _ sent: Sent) throws -> (ExamRow, [LeftOut]) {
        let tx = call.tx
        let asked = try check(tx, sent)
        let taken = try takenAttemptIDs(tx, sent.answers, outside: nil)
        let answeredAt = call.nowText
        var leftOut: [LeftOut] = []
        var graded: [(answer: Answer, question: Question, score: Score)] = []
        for answer in inExamOrder(sent.questionIds, sent.answers) {
            guard let question = asked[answer.questionId] else { throw BankRefusal.failed }
            switch judge(question, answer, taken: taken) {
            case .success(let score): graded.append((answer, question, score))
            case .failure(let refused): leftOut.append(refused)
            }
        }

        // Every question it asks, as an exam of length `all` over them: 90 seconds each, whatever length the phone drew.
        let limit = ExamPlanner.plan([ExamPlanner.Pool(label: "", questionCount: sent.questionIds.count)], length: .all).timeLimitSeconds
        let times = settle(startedAt: sent.startedAt, finishedAt: sent.finishedAt, endReason: sent.endReason, limitSeconds: limit, now: ExamClock.milliseconds(call.now))
        try tx.execute(
            """
            INSERT INTO study_session (id, course_id, mode, set_id, question_ids, exam_weeks, exam_folder_ids, time_limit_seconds, started_at, finished_at, score, end_reason, exam_pool, exam_practice_weeks, received_at)
            VALUES (?, ?, 'exam', NULL, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?, ?)
            """,
            [
                .text(examID), .text(sent.courseId), .text(list(sent.questionIds)), .text(list(sent.weeks)), .text(list(unique(sent.folderIds))), .integer(Int64(limit)),
                .text(ExamClock.text(milliseconds: times.startedAt)), .text(ExamClock.text(milliseconds: times.finishedAt)), .text(times.endReason), .text(sent.pool),
                sent.practiceWeeks.map { .text(list($0)) } ?? .null, .text(answeredAt),
            ])
        for (answer, question, score) in graded {
            let id = call.newID()
            try tx.execute(
                """
                INSERT INTO attempt (id, client_attempt_id, study_session_id, question_id, response, shuffle, status, points, max_points, guessed, answered_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(id), .text(answer.clientAttemptId), .text(examID), .text(question.id), .text(Stored.json(answer.response ?? .null)),
                    answer.shuffle == .null ? .null : .text(Stored.json(answer.shuffle)), .text(score.status.rawValue), .integer(Int64(score.points)),
                    .integer(Int64(score.maxPoints)), .bool(answer.guessed), .text(answeredAt),
                ])
            // An exam-bank question never enters Review; a practice question enters or leaves it by the usual rule.
            let inReview = question.kind != "exam" && score.staysInReview(guessed: answer.guessed)
            try AnswerRules.writeProgress(
                tx, lineageID: question.lineageId, attemptID: id, score: score, guessed: answer.guessed, answeredAt: answeredAt, inReview: inReview)
        }
        // Ended, with its score from the answers just saved, as the server stores it.
        let exam = try storedExam(tx, examID)
        guard let finishedAt = exam.finishedAt else { throw BankRefusal.failed }
        let score = try ExamScoring.score(exam, served: try ExamStore.served(tx, exam), answers: try ExamStore.answers(tx, examID), finishedAt: finishedAt, folders: [])
        try tx.execute("UPDATE study_session SET score = ? WHERE id = ?", [.text(Stored.json(score.stored)), .text(examID)])
        try PlaceRules.remember(tx, courseID: sent.courseId, at: answeredAt)
        return (try storedExam(tx, examID), leftOut)
    }

    private static func storedExam(_ tx: StoreTransaction, _ id: String) throws -> ExamRow {
        guard let row = try tx.rows("SELECT * FROM study_session WHERE id = ?", [.text(id)]).first else { throw BankRefusal.failed }
        return ExamRow(row)
    }

    /// The start, finish and end recorded for an exam the phone timed, in milliseconds. The limit is
    /// the bank's own, never the phone's. A finish before the start is the start; a finish after the
    /// limit ran out is a timeout at that moment; and a finish in the bank's future moves the exam
    /// back, start and all, so the time used stays what the phone measured.
    static func settle(startedAt start: Int, finishedAt: Int, endReason: String, limitSeconds: Int, now: Int) -> (startedAt: Int, finishedAt: Int, endReason: String) {
        let end = start + limitSeconds * 1000
        var finish = max(start, finishedAt)
        var reason = endReason
        if finish > end {
            finish = end
            reason = "timeout"
        }
        let ahead = max(0, finish - now)
        return (start - ahead, finish - ahead, reason)
    }

    /// Refuses an exam that is not well formed, writing nothing, and answers its questions by id.
    private static func check(_ tx: StoreTransaction, _ sent: Sent) throws -> [String: Question] {
        if try tx.rows("SELECT id FROM course WHERE id = ?", [.text(sent.courseId)]).isEmpty { throw BankRefusal.courseNotFound }
        let count = sent.questionIds.count
        let most = ExamPlanner.rules.allMaxQuestions
        if count < 1 || count > most {
            throw BankRefusal.study(400, "exam_size", "An exam asks 1 to \(most) questions, and this one asks \(count). Nothing was saved.")
        }
        if Set(sent.questionIds).count != count { throw BankRefusal.study(400, "repeated_question", "A question is on this exam twice. Nothing was saved.") }
        let asked = try questions(tx, sent.questionIds)
        for id in sent.questionIds where asked[id]?.courseId != sent.courseId {
            throw BankRefusal.study(400, "question_not_in_course", "A question on this exam is not in its course. Nothing was saved.")
        }
        if Set(asked.values.map(\.lineageId)).count != count {
            throw BankRefusal.study(400, "repeated_question", "A question is on this exam twice, in two versions of its set. Nothing was saved.")
        }

        let folderIDs = unique(sent.folderIds)
        if folderIDs.isEmpty { throw BankRefusal.study(400, "no_folders", "This exam names no folder. Nothing was saved.") }
        var held = 0
        for chunk in Chunks.of(folderIDs) {
            held += try tx.rows("SELECT id FROM folder WHERE course_id = ? AND id IN \(Chunks.marks(chunk))", [.text(sent.courseId)] + chunk.map(StoreValue.text)).count
        }
        if held != folderIDs.count { throw BankRefusal.study(400, "folder_not_found", "A folder of this exam is not in its course. Nothing was saved.") }

        let onExam = Set(sent.questionIds)
        if sent.answers.contains(where: { !onExam.contains($0.questionId) }) {
            throw BankRefusal.study(400, "question_not_in_exam", "An answer is for a question that is not on this exam. Nothing was saved.")
        }
        if Set(sent.answers.map(\.questionId)).count != sent.answers.count || Set(sent.answers.map(\.clientAttemptId)).count != sent.answers.count {
            throw BankRefusal.study(400, "repeated_answer", "Two answers are for one question, or share an attempt id. Nothing was saved.")
        }
        return asked
    }

    /// Whether an answer counts, and its score: the scorer's verdict, or why it is left out. An attempt
    /// id the bank already holds for another answer is left out, as `POST /api/attempts` refuses it, and
    /// so is an answer the scorer refuses.
    private static func judge(_ question: Question, _ answer: Answer, taken: Set<String>) -> Result<Score, LeftOut> {
        if taken.contains(answer.clientAttemptId) {
            return .failure(LeftOut(answer: answer, error: "attempt_conflict", message: "That attempt id was already saved with a different answer."))
        }
        do {
            return .success(try AnswerScoring.score(typeName: question.type, body: question.body, response: answer.response).score)
        } catch let refusal as BankRefusal {
            return .failure(LeftOut(answer: answer, error: refusal.code, message: refusal.message))
        } catch {
            return .failure(LeftOut(answer: answer, error: BankRefusal.failed.code, message: BankRefusal.failed.message))
        }
    }

    /// On a repeat, the answers sent that the recorded exam does not hold, named as recording it named
    /// them: the same checks again, which give the same reasons, since a question is never changed in
    /// place. One they would take now (sent this time only) is `not_recorded`.
    private static func leftOutBefore(_ tx: StoreTransaction, _ exam: ExamRow, _ sent: [Answer]) throws -> [LeftOut] {
        let saved = Set(try ExamStore.answers(tx, exam.id).map { $0.string("client_attempt_id") })
        let missing = inExamOrder(exam.questionIds, sent).filter { !saved.contains($0.clientAttemptId) }
        if missing.isEmpty { return [] }
        let onExam = Set(exam.questionIds)
        let asked = try questions(tx, missing.map(\.questionId).filter { onExam.contains($0) })
        let taken = try takenAttemptIDs(tx, missing, outside: exam.id)
        return missing.map { answer in
            guard let question = asked[answer.questionId] else {
                return LeftOut(answer: answer, error: "question_not_in_exam", message: "That question is not on this exam.")
            }
            switch judge(question, answer, taken: taken) {
            case .failure(let refused): return refused
            case .success: return LeftOut(answer: answer, error: "not_recorded", message: "This exam was recorded without this answer.")
            }
        }
    }

    /// The answers in the order their questions were asked, so they are saved, and named, in that order.
    private static func inExamOrder(_ questionIDs: [String], _ answers: [Answer]) -> [Answer] {
        let position = Dictionary(questionIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let at = { (answer: Answer) in position[answer.questionId] ?? questionIDs.count }
        return answers.enumerated().sorted { a, b in at(a.element) != at(b.element) ? at(a.element) < at(b.element) : a.offset < b.offset }.map(\.element)
    }

    /// The attempt ids among these answers that the bank already holds for an answer, outside `exam` when one is named.
    private static func takenAttemptIDs(_ tx: StoreTransaction, _ answers: [Answer], outside exam: String?) throws -> Set<String> {
        var taken = Set<String>()
        for chunk in Chunks.of(answers.map(\.clientAttemptId)) {
            let outside = exam == nil ? "" : " AND (study_session_id IS NULL OR study_session_id <> ?)"
            let rows = try tx.rows(
                "SELECT client_attempt_id FROM attempt WHERE client_attempt_id IN \(Chunks.marks(chunk))\(outside)", chunk.map(StoreValue.text) + (exam.map { [.text($0)] } ?? []))
            taken.formUnion(rows.map { $0.string("client_attempt_id") })
        }
        return taken
    }

    private static func questions(_ tx: StoreTransaction, _ ids: [String]) throws -> [String: Question] {
        var found: [String: Question] = [:]
        for chunk in Chunks.of(ids) {
            for row in try tx.rows(
                """
                SELECT q.id, q.lineage_id, q.type, q.body, ps.course_id, ps.kind
                FROM question q JOIN practice_set ps ON ps.id = q.set_id WHERE q.id IN \(Chunks.marks(chunk))
                """, chunk.map(StoreValue.text))
            {
                found[row.string("id")] = Question(
                    id: row.string("id"), lineageId: row.string("lineage_id"), type: row.string("type"), body: row.string("body"), courseId: row.string("course_id"),
                    kind: row.string("kind"))
            }
        }
        return found
    }

    private static func list(_ items: [String]) -> String { Stored.json(.array(items.map(JSONValue.string))) }

    private static func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}
