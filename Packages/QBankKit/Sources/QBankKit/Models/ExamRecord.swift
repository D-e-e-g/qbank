import Foundation

/// An exam taken on the phone, as `PUT /api/exams/{id}` takes it once it is over: what it was over,
/// its questions in exam order, when it started and ended by the phone's clock, how it ended, and
/// her answers. The server is the record: it checks the exam, settles its times by its own limit,
/// and scores every answer again.
public struct ExamRecord: Codable, Sendable, Equatable {
    /// One answer, as `POST /api/attempts` takes one. The server scores it.
    public struct Answer: Codable, Sendable, Equatable {
        /// Its own id, unique in the account, so sending the exam twice saves the answer once.
        public let clientAttemptID: String
        public let questionID: String
        public let response: AnswerResponse
        public let guessed: Bool
        /// The order she saw, or nil.
        public let shuffle: Layout?

        public init(clientAttemptID: String, questionID: String, response: AnswerResponse, guessed: Bool, shuffle: Layout?) {
            self.clientAttemptID = clientAttemptID
            self.questionID = questionID
            self.response = response
            self.guessed = guessed
            self.shuffle = shuffle
        }

        enum CodingKeys: String, CodingKey {
            case response, guessed, shuffle
            case clientAttemptID = "clientAttemptId"
            case questionID = "questionId"
        }
    }

    public let courseID: String
    /// The folders it was over, in the course's order.
    public let folderIDs: [String]
    /// Their names, as the phone saw them.
    public let weeks: [String]
    public let pool: ExamPool
    /// The folders without an exam bank, so it drew their practice questions. Nil when the course has none.
    public let practiceWeeks: [String]?
    /// In exam order.
    public let questionIDs: [String]
    public let startedAt: Date
    public let finishedAt: Date
    public let endReason: ExamEndReason
    /// In the order given, at most one per question.
    public let answers: [Answer]

    public init(
        courseID: String, folderIDs: [String], weeks: [String], pool: ExamPool, practiceWeeks: [String]?, questionIDs: [String], startedAt: Date, finishedAt: Date,
        endReason: ExamEndReason, answers: [Answer]
    ) {
        self.courseID = courseID
        self.folderIDs = folderIDs
        self.weeks = weeks
        self.pool = pool
        self.practiceWeeks = practiceWeeks
        self.questionIDs = questionIDs
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.endReason = endReason
        self.answers = answers
    }

    enum CodingKeys: String, CodingKey {
        case weeks, pool, practiceWeeks, startedAt, finishedAt, endReason, answers
        case courseID = "courseId"
        case folderIDs = "folderIds"
        case questionIDs = "questionIds"
    }

    /// `practiceWeeks` is sent as null rather than left out: the server requires the key.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(courseID, forKey: .courseID)
        try container.encode(folderIDs, forKey: .folderIDs)
        try container.encode(weeks, forKey: .weeks)
        try container.encode(pool, forKey: .pool)
        try container.encode(practiceWeeks, forKey: .practiceWeeks)
        try container.encode(questionIDs, forKey: .questionIDs)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(finishedAt, forKey: .finishedAt)
        try container.encode(endReason, forKey: .endReason)
        try container.encode(answers, forKey: .answers)
    }
}

/// The server's answer to a recorded exam: the exam with its result, as `GET /api/exams/{id}` reads
/// it, and the answers it does not count.
public struct RecordedExam: Decodable, Sendable, Equatable {
    /// An answer sent that the exam does not count, such as one the server's scorer refuses. Its
    /// question reads as Not answered.
    public struct LeftOutAnswer: Codable, Sendable, Equatable {
        public let clientAttemptID: String
        public let questionID: String
        /// Why, as a code: `invalid_response`, `attempt_conflict`, and on a repeat `not_recorded` or `question_not_in_exam`.
        public let error: String
        public let message: String

        enum CodingKeys: String, CodingKey {
            case error, message
            case clientAttemptID = "clientAttemptId"
            case questionID = "questionId"
        }
    }

    public let exam: Exam
    /// Empty when every answer counts.
    public let leftOutAnswers: [LeftOutAnswer]

    public init(exam: Exam, leftOutAnswers: [LeftOutAnswer]) {
        self.exam = exam
        self.leftOutAnswers = leftOutAnswers
    }

    enum CodingKeys: String, CodingKey {
        case leftOutAnswers
    }

    public init(from decoder: any Decoder) throws {
        exam = try Exam(from: decoder)
        leftOutAnswers = try decoder.container(keyedBy: CodingKeys.self).decode([LeftOutAnswer].self, forKey: .leftOutAnswers)
    }
}
