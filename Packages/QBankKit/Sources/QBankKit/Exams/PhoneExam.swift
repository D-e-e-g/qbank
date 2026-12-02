import Foundation

/// An exam taken on the phone without a connection, by the server's rules: drawn from the saved
/// copy (`PhoneExamDraw`), timed by the server's clock rules on the phone's clock, and scored by
/// the shared result rules. It holds everything it needs, the questions included, so it can be
/// kept in a file (`PhoneExamStore`), read back after a force-quit, and later sent whole.
///
/// Only its end is stored. Running, grace and time up are told from the clock, as the server
/// tells them: an exam whose time is up reads as ended, a timeout at `endsAt`, whether or not its
/// end is recorded yet (`settle(at:)` records it).
public struct PhoneExam: Codable, Sendable, Equatable, Identifiable {
    /// A question as the exam serves it, with what its result needs from the saved copy.
    public struct Item: Codable, Sendable, Equatable {
        public let question: Question
        /// The question's own week, or its set's folder name when it has none.
        public let weekLabel: String
        /// It came from an exam bank, so it never enters Review.
        public let fromExamBank: Bool
        /// The folder its set was in.
        public let folderID: String?
    }

    /// A folder of the course, in the course's order, for the result's by-folder rows.
    public struct Folder: Codable, Sendable, Equatable {
        public let id: String
        public let name: String
    }

    /// One answer, scored on the phone when it was given.
    public struct Answer: Codable, Sendable, Equatable {
        /// Its id when it is sent, so sending it twice saves it once.
        public let clientAttemptID: String
        public let questionID: String
        public let response: AnswerResponse
        /// The order she saw, or nil.
        public let shuffle: Layout?
        public let guessed: Bool
        public let answeredAt: Date
        public let points: Int
        public let maxPoints: Int
        public let status: ScoreStatus

        /// The mark it earned.
        public var score: Score { Score(points: points, maxPoints: maxPoints, status: status, answered: true) }
    }

    /// The id the phone picked at Start. It is the exam's id once the server has it.
    public let id: String
    public let courseID: String
    public let courseCode: String
    public let courseTitle: String
    /// The names of the folders it covers, as they were when it started.
    public let weeks: [String]
    /// The folders it draws from, in the course's order.
    public let folderIDs: [String]
    public let pool: ExamPool
    /// The folders without an exam bank, so it drew their practice questions. Nil when the course has no exam bank.
    public let practiceWeeks: [String]?
    public let timeLimitSeconds: Int
    public let startedAt: Date
    /// In the order served.
    public let items: [Item]
    /// Every folder of the course with a question, in its order.
    public let folders: [Folder]
    /// In the order given.
    public private(set) var answers: [Answer]
    /// When it ended: for one whose time ran out, `endsAt`. Nil until its end is recorded.
    public private(set) var finishedAt: Date?
    public private(set) var endReason: ExamEndReason?

    init(
        id: String, courseID: String, courseCode: String, courseTitle: String, weeks: [String], folderIDs: [String], pool: ExamPool, practiceWeeks: [String]?,
        timeLimitSeconds: Int, startedAt: Date, items: [Item], folders: [Folder]
    ) {
        self.id = id
        self.courseID = courseID
        self.courseCode = courseCode
        self.courseTitle = courseTitle
        self.weeks = weeks
        self.folderIDs = folderIDs
        self.pool = pool
        self.practiceWeeks = practiceWeeks
        self.timeLimitSeconds = timeLimitSeconds
        self.startedAt = Self.instant(startedAt)
        self.items = items
        self.folders = folders
        answers = []
    }

    enum CodingKeys: String, CodingKey {
        case id, courseCode, courseTitle, weeks, pool, practiceWeeks, timeLimitSeconds, startedAt, items, folders, answers, finishedAt, endReason
        case courseID = "courseId"
        case folderIDs = "folderIds"
    }

    // MARK: The clock

    /// When its time runs out.
    public var endsAt: Date { Self.instant(Date(timeIntervalSince1970: Double(endsAtMilliseconds) / 1000)) }

    private var endsAtMilliseconds: Int { ExamClock.milliseconds(startedAt) + timeLimitSeconds * 1000 }

    private func clock(_ now: Date) -> ExamClock.Status {
        ExamClock.status(endsAt: endsAtMilliseconds, ended: finishedAt != nil, now: ExamClock.milliseconds(now))
    }

    /// Where it stands at `now`: running before `endsAt`, in its grace for 30 seconds after, then ended.
    public func status(at now: Date) -> ExamStatus {
        switch clock(now) {
        case .running: .running
        case .grace: .grace
        case .expired, .ended: .ended
        }
    }

    /// The time left at `now`: none once it has ended or its time has run out, and never more than
    /// its limit, even when the phone's clock was set back after it started.
    public func secondsLeft(at now: Date) -> TimeInterval {
        guard finishedAt == nil else { return 0 }
        return min(TimeInterval(timeLimitSeconds), max(0, endsAt.timeIntervalSince(now)))
    }

    // MARK: Answering and ending

    /// Scores and keeps her answer to one question, taken as the server takes one: only while the
    /// exam is open (running, or in its grace), only for a question on it, and once per question.
    @discardableResult
    public mutating func answer(
        _ questionID: String, response: AnswerResponse, shuffle: Layout?, guessed: Bool, at now: Date, clientAttemptID: String = UUID().uuidString.lowercased()
    ) throws(PhoneExamRefusal) -> Score {
        guard ExamClock.isOpen(clock(now)) else { throw .examFinished }
        guard let item = items.first(where: { $0.question.id == questionID }) else { throw .questionNotInExam }
        guard !answers.contains(where: { $0.questionID == questionID }) else { throw .alreadyAnswered }
        let score: Score
        do {
            score = try Scoring.score(item.question.body, response: response)
        } catch {
            throw .cannotScore(error.message)
        }
        answers.append(
            Answer(
                clientAttemptID: clientAttemptID, questionID: questionID, response: response, shuffle: shuffle, guessed: guessed, answeredAt: Self.instant(now),
                points: score.points, maxPoints: score.maxPoints, status: score.status))
        return score
    }

    /// Ends it and scores what was answered, as the server ends one. Ending one that has already
    /// ended changes nothing. Once its time has run out, the end is a timeout at `endsAt`, whatever
    /// was asked. An end before the start, from a clock set back, is recorded at the start.
    public mutating func finish(_ reason: ExamEndReason, at now: Date) {
        guard finishedAt == nil else { return }
        let timedOut = clock(now) != .running
        finishedAt = Self.instant(timedOut ? endsAt : max(now, startedAt))
        endReason = timedOut ? .timeout : reason
    }

    /// Records the end of an exam whose time is up while nothing ended it, such as when the app was
    /// closed: a timeout at `endsAt`. One in its grace is left open. True when it recorded the end.
    @discardableResult
    public mutating func settle(at now: Date) -> Bool {
        guard clock(now) == .expired else { return false }
        finish(.timeout, at: now)
        return true
    }

    // MARK: Reading

    /// The exam as it reads at `now`, the result included once it has ended, in the shape the
    /// server sends, so the exam screens show it as they show one from the server. `serverNow` is `now`.
    public func exam(at now: Date) throws -> Exam {
        var read = self
        read.settle(at: now)
        let questions = try read.items.enumerated().map { index, item -> JSONValue in
            guard case .object(var fields) = try JSONValue(encoding: item.question) else { return .null }
            fields["position"] = .int(index + 1)
            fields["weekLabel"] = .string(item.weekLabel)
            return .object(fields)
        }
        let view: JSONValue = .object([
            "id": .string(id), "courseId": .string(courseID), "courseCode": .string(courseCode), "courseTitle": .string(courseTitle),
            "weeks": .array(weeks.map(JSONValue.string)), "folderIds": .array(folderIDs.map(JSONValue.string)), "pool": .string(pool.rawValue),
            "practiceWeeks": practiceWeeks.map { .array($0.map(JSONValue.string)) } ?? .null, "timeLimitSeconds": .int(timeLimitSeconds),
            "startedAt": .string(QBankJSON.formatDate(startedAt)), "endsAt": .string(QBankJSON.formatDate(endsAt)), "status": .string(read.status(at: now).rawValue),
            "finishedAt": read.finishedAt.map { .string(QBankJSON.formatDate($0)) } ?? .null, "endReason": read.endReason.map { .string($0.rawValue) } ?? .null,
            "serverNow": .string(QBankJSON.formatDate(now)), "questions": .array(questions),
            "answeredQuestionIds": .array(answers.map { .string($0.questionID) }), "result": try read.resultJSON() ?? .null,
        ])
        return try view.decode(Exam.self)
    }

    /// Its row in her exam history at `now`, in the server's shape, with its score once it has ended.
    public func summary(at now: Date) throws -> ExamSummary {
        var read = self
        read.settle(at: now)
        let result = try read.resultJSON()?.decode(ExamResult.self)
        let view: JSONValue = .object([
            "id": .string(id), "courseId": .string(courseID), "weeks": .array(weeks.map(JSONValue.string)),
            "folderIds": .array(folderIDs.map(JSONValue.string)), "courseExamId": .null, "pool": .string(pool.rawValue),
            "practiceWeeks": practiceWeeks.map { .array($0.map(JSONValue.string)) } ?? .null, "questionCount": .int(items.count),
            "timeLimitSeconds": .int(timeLimitSeconds), "startedAt": .string(QBankJSON.formatDate(startedAt)),
            "endsAt": .string(QBankJSON.formatDate(endsAt)), "status": .string(read.status(at: now).rawValue),
            "finishedAt": read.finishedAt.map { .string(QBankJSON.formatDate($0)) } ?? .null, "endReason": read.endReason.map { .string($0.rawValue) } ?? .null,
            "answeredCount": .int(answers.count), "fullyRight": result.map { .int($0.fullyRight) } ?? .null,
            "points": result.map { .int($0.points) } ?? .null, "maxPoints": result.map { .int($0.maxPoints) } ?? .null,
            "minutesUsed": result.map { .int($0.minutesUsed) } ?? .null,
        ])
        return try view.decode(ExamSummary.self)
    }

    /// The exam as `PUT /api/exams/{id}` takes it, once its end is recorded; nil before. One whose
    /// time ran out while nothing ended it needs `settle(at:)` first, as `PhoneExams` reads it.
    public var record: ExamRecord? {
        guard let finishedAt, let endReason else { return nil }
        return ExamRecord(
            courseID: courseID, folderIDs: folderIDs, weeks: weeks, pool: pool, practiceWeeks: practiceWeeks, questionIDs: items.map(\.question.id),
            startedAt: startedAt, finishedAt: finishedAt, endReason: endReason,
            answers: answers.map {
                ExamRecord.Answer(clientAttemptID: $0.clientAttemptID, questionID: $0.questionID, response: $0.response, guessed: $0.guessed, shuffle: $0.shuffle)
            })
    }

    /// Its result once it has ended, or once its time is up at `now`; nil while it is open.
    public func result(at now: Date) throws -> ExamResult? {
        var read = self
        read.settle(at: now)
        return try read.resultJSON()?.decode(ExamResult.self)
    }

    /// The result in the server's shape, by the shared result rules.
    func resultJSON() throws -> JSONValue? {
        guard let finishedAt else { return nil }
        var byQuestion: [String: ExamResultRules.Answer] = [:]
        for answer in answers {
            byQuestion[answer.questionID] = ExamResultRules.Answer(
                status: answer.status.rawValue, points: answer.points, maxPoints: answer.maxPoints, guessed: answer.guessed,
                response: try JSONValue(encoding: answer.response), shuffle: try answer.shuffle.map { try JSONValue(encoding: $0) } ?? .null)
        }
        let questions = items.map { item in
            ExamResultRules.Question(
                id: item.question.id, weekLabel: item.weekLabel, step: item.question.clinicalJudgmentStep, fromExamBank: item.fromExamBank, folderID: item.folderID,
                maxPoints: (try? Scoring.score(item.question.body, response: nil))?.maxPoints ?? 0)
        }
        return ExamResultRules.score(
            questions: questions, answers: byQuestion, weeks: weeks, limitSeconds: timeLimitSeconds, startedAt: ExamClock.milliseconds(startedAt),
            finishedAt: ExamClock.milliseconds(finishedAt), folders: folders.map { ExamResultRules.Folder(id: $0.id, name: $0.name) }
        ).json
    }

    /// A time as the file keeps it, to the millisecond, so an exam read back from its file equals the one saved.
    static func instant(_ date: Date) -> Date { QBankJSON.parseDate(QBankJSON.formatDate(date)) ?? date }
}

/// Why the phone would not start an exam or take an answer. The words are the server's where it
/// has the same refusal.
public enum PhoneExamRefusal: Error, Sendable, Equatable {
    /// No folder was ticked.
    case noFolders
    /// A ticked folder is not among the course's saved pools.
    case folderNotFound
    /// A ticked folder holds nothing in the `wrong` pool: their names.
    case noWrongQuestions([String])
    /// A ticked folder has questions in its pool that are not saved on the phone: their names.
    case notSaved([String])
    /// The exam has ended, or its time and grace are over.
    case examFinished
    case questionNotInExam
    case alreadyAnswered
    /// The answer is in another format than its question, or the question cannot be scored.
    case cannotScore(String)
    /// An exam on the phone is still open and the start did not agree to end it: this is that exam.
    case examInProgress(PhoneExam)

    public var message: String {
        switch self {
        case .noFolders: "Tick at least one folder."
        case .folderNotFound: "That folder is not in this course."
        case .noWrongQuestions(let names):
            "\(BankText.list(names)) \(names.count == 1 ? "has" : "have") no wrong questions. Untick \(names.count == 1 ? "it" : "them"), or turn off Wrong questions only."
        case .notSaved(let names):
            "\(BankText.list(names)) \(names.count == 1 ? "is" : "are") not all saved on this iPhone yet. Untick \(names.count == 1 ? "it" : "them"), or connect to load \(names.count == 1 ? "it" : "them")."
        case .examFinished: "This exam has ended. That answer was not saved."
        case .questionNotInExam: "That question is not on this exam."
        case .alreadyAnswered: "That question was already answered on this exam."
        case .cannotScore(let reason): reason
        case .examInProgress: "An exam is still running. Starting a new one ends it, so confirm that first."
        }
    }
}

extension JSONValue {
    /// A model as JSON, through the same coders the client uses.
    init(encoding value: some Encodable) throws {
        self = try QBankJSON.decoder.decode(JSONValue.self, from: QBankJSON.encoder.encode(value))
    }
}
