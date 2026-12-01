import Foundation

/// An answer a copy of the Review list may not know of: one waiting on the phone, scored there with
/// the server's rules, or one QBank took after it wrote that copy.
public struct ReviewAnswer: Sendable, Equatable {
    public let questionID: String
    public let status: ScoreStatus
    public let guessed: Bool
    /// Whether the question is in Review after it.
    public let staysInReview: Bool
    public let answeredAt: Date
    /// The set it was answered in, as the row names it, or nil to keep the row's.
    public let setTitle: String?

    /// An answer waiting on the phone.
    public init(waiting attempt: PendingAttempt, score: Score, setTitle: String?) {
        questionID = attempt.submission.questionID
        status = score.status
        guessed = attempt.submission.guessed
        staysInReview = score.staysInReview(guessed: attempt.submission.guessed)
        answeredAt = attempt.queuedAt
        self.setTitle = setTitle
    }

    /// An answer as QBank saved it.
    public init(saved: SavedAttempt, setTitle: String?) {
        questionID = saved.questionID
        status = saved.status
        guessed = saved.guessed
        staysInReview = saved.inReview
        answeredAt = saved.answeredAt
        self.setTitle = setTitle
    }
}

extension ReviewFilter {
    /// The server's filter rule (`matchesFilter`): missed and partly right by her last mark, guessed
    /// by her last guess.
    public func includes(status: ScoreStatus, guessed: Bool) -> Bool {
        switch self {
        case .all: true
        case .missed: status == .incorrect
        case .partial: status == .partial
        case .guessed: guessed
        }
    }
}

extension ReviewQuestion {
    public func matches(_ filter: ReviewFilter) -> Bool {
        filter.includes(status: status, guessed: guessed)
    }
}

extension ReviewList {
    /// The whole list with these answers counted in, as the server counts them: her latest answer to
    /// a question, the last one here, takes its row off the list when it was fully right and not a
    /// guess, and otherwise gives the row its mark and moves it to the top, newest first. A question
    /// that is not on the list is not added: a new miss shows once the server lists it.
    ///
    /// - Parameter answers: Oldest first.
    public func counting(_ answers: [ReviewAnswer]) -> ReviewList {
        let latest = Dictionary(answers.map { ($0.questionID, $0) }) { _, later in later }
        guard questions.contains(where: { latest[$0.questionID] != nil }) else { return self }
        let rows = questions.compactMap { question -> ReviewQuestion? in
            guard let answer = latest[question.questionID] else { return question }
            guard answer.staysInReview else { return nil }
            var row = question
            row.status = answer.status
            row.guessed = answer.guessed
            row.answeredAt = answer.answeredAt
            row.setTitle = answer.setTitle ?? question.setTitle
            return row
        }
        // Rows answered at the same moment keep the server's order.
        let newestFirst = rows.enumerated().sorted { a, b in
            a.element.answeredAt == b.element.answeredAt ? a.offset < b.offset : a.element.answeredAt > b.element.answeredAt
        }.map(\.element)
        return ReviewList(filter: filter, counts: Counts(newestFirst), questions: newestFirst)
    }

    /// A Review run built on the phone as the server builds one: the list's questions under
    /// `filter`, or the one named, in the order `shuffle` gives them, numbered from 1, under the
    /// course's id. Questions that are not saved on the phone are left out.
    ///
    /// - Parameter saved: The course's practice questions saved on the phone, by id.
    /// - Returns: The run, or nil when it should hold questions and none of them is saved.
    public func practiceRun(
        courseID: String, filter: ReviewFilter, questionID: String?, saved: [String: Question], shuffle: ([Question]) -> [Question]
    ) -> PracticeSet? {
        let wanted = questionID.map { [$0] } ?? questions.filter { $0.matches(filter) }.map(\.questionID)
        let found = wanted.compactMap { saved[$0] }
        guard wanted.isEmpty || !found.isEmpty else { return nil }
        let numbered = shuffle(found).enumerated().map { index, question in
            var question = question
            question.position = index + 1
            return question
        }
        return PracticeSet(id: courseID, courseID: courseID, title: questionID == nil ? "Review" : "Review question", questions: numbered)
    }
}

extension ReviewList.Counts {
    init(_ questions: [ReviewQuestion]) {
        self.init(
            all: questions.count,
            missed: questions.count { $0.matches(.missed) },
            partial: questions.count { $0.matches(.partial) },
            guessed: questions.count { $0.matches(.guessed) }
        )
    }
}

extension PracticeSet {
    /// A Review run QBank chose under `filter`, without the questions her answers still waiting on
    /// the phone take out of it: the server does not have those answers yet.
    ///
    /// - Parameter waiting: The waiting answers, oldest first.
    public func leavingOut(waiting: [PendingAttempt], under filter: ReviewFilter) -> PracticeSet {
        let latest = Dictionary(waiting.map { ($0.submission.questionID, $0.submission) }) { _, later in later }
        var run = self
        run.questions = questions.filter { question in
            guard let answer = latest[question.id], let score = try? Scoring.score(question.body, response: answer.response) else { return true }
            return score.staysInReview(guessed: answer.guessed) && filter.includes(status: score.status, guessed: answer.guessed)
        }
        return run
    }
}
