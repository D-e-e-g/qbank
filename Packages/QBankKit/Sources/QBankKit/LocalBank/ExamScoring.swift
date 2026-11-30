import Foundation

/// An exam's result from the answers saved on it, read from the bank's rows and scored by the
/// shared result rules (`ExamResultRules`).
enum ExamScoring {
    typealias Result = ExamResultRules.Result

    /// `folders`, in the course's order, name the by-folder rows.
    static func score(_ exam: ExamRow, served: ExamStore.Served, answers: [StoreRow], finishedAt: String, folders: [FolderRow]) throws -> Result {
        var byQuestion: [String: ExamResultRules.Answer] = [:]
        for answer in answers {
            byQuestion[answer.string("question_id")] = ExamResultRules.Answer(
                status: answer.string("status"), points: answer.integer("points"), maxPoints: answer.integer("max_points"), guessed: answer.flag("guessed"),
                response: json(answer, "response") ?? .null, shuffle: json(answer, "shuffle") ?? .null)
        }
        let questions = served.rows.map { row in
            ExamResultRules.Question(
                id: row.string("id"), weekLabel: row.string("week_label"), step: row.text("cj"), fromExamBank: served.bank.contains(row.string("id")),
                folderID: served.folderOf[row.string("id")], maxPoints: maximum(of: row))
        }
        let started = ExamClock.milliseconds(exam.startedAt) ?? 0
        return ExamResultRules.score(
            questions: questions, answers: byQuestion, weeks: exam.weeks ?? [], limitSeconds: exam.limitSeconds, startedAt: started,
            finishedAt: ExamClock.milliseconds(finishedAt) ?? started, folders: folders.map { ExamResultRules.Folder(id: $0.id, name: $0.name) })
    }

    /// The mark a saved answer earned.
    static func score(of answer: StoreRow) -> Score {
        Score(points: answer.integer("points"), maxPoints: answer.integer("max_points"), status: ScoreStatus(rawValue: answer.string("status")) ?? .incorrect, answered: true)
    }

    private static func json(_ row: StoreRow, _ column: String) -> JSONValue? {
        row.text(column).flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    /// The most a question can earn, or 0 for one that cannot be read.
    static func maximum(of question: StoreRow) -> Int {
        guard let node = try? JSParser.parse(question.string("body")), case .object = node,
            let body = try? QuestionBody(typeName: question.string("type"), json: node.json), let score = try? Scoring.score(body, response: nil)
        else { return 0 }
        return score.maxPoints
    }
}
