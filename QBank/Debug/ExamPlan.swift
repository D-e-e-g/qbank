#if DEBUG
import Foundation
import QBankKit

/// The fake server's `planExam`: how many questions an exam over the ticked folders takes from each,
/// and its time. It is QBankKit's own `ExamPlanner`, the port of the server's rules that the on-phone
/// bank answers with, so a UI test sees the exams the server would give. Online, the app shows the
/// plan the server sends; it works one out itself only for an exam it draws on the phone.
nonisolated struct ExamPlan: Equatable {
    /// A ticked folder with the questions it holds.
    struct Pool: Equatable {
        let id: String
        let name: String
        let questionCount: Int
    }

    /// One row per ticked folder, in the order given.
    struct Draw: Equatable {
        let id: String
        let name: String
        let questionCount: Int
        /// How many of the folder's questions the exam takes.
        let drawn: Int
    }

    /// The rules the fake server plans by and sends as `ExamSetup.rules`.
    static let rules = ExamPlanner.rules

    /// The length a preview's query asks for, as the server takes it: nil when none is sent, and a
    /// refusal for one the rules do not offer.
    static func length(query: String?) -> Result<ExamLength?, Refusal> {
        guard let query else { return .success(nil) }
        return rules.lengths.first { $0.queryValue == query }.map { .success($0) } ?? .failure(Refusal())
    }

    /// The length a start's body sends: a number the rules offer, or `all`.
    static func length(body value: Any?) -> Result<ExamLength?, Refusal> {
        guard let value else { return .success(nil) }
        let length: ExamLength? =
            switch value {
            case let text as String where text == "all": .all
            // JSONSerialization reads `true` as a number too, so a Bool is told apart first.
            case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID() && number.doubleValue == number.doubleValue.rounded(): .questions(number.intValue)
            default: nil
            }
        guard let length, rules.lengths.contains(length) else { return .failure(Refusal()) }
        return .success(length)
    }

    /// A length the server refuses with 400 `invalid_request`.
    struct Refusal: Error, Equatable {}

    let questionCount: Int
    let timeLimitSeconds: Int
    let draws: [Draw]

    /// The plan at `length`, the default length when nil.
    init(_ pools: [Pool], length: ExamLength? = nil, rules: ExamRules = Self.rules) {
        let plan = ExamPlanner.plan(pools.map { ExamPlanner.Pool(label: $0.id, questionCount: $0.questionCount) }, length: length, rules: rules)
        questionCount = plan.questionCount
        timeLimitSeconds = plan.timeLimitSeconds
        draws = zip(pools, plan.draws).map { Draw(id: $0.id, name: $0.name, questionCount: $1.questionCount, drawn: $1.drawn) }
    }
}
#endif
