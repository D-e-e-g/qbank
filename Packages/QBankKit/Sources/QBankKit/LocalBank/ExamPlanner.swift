import Foundation

/// How many questions an exam takes from each folder it is over, and its time: the server's `planExam`.
///
/// The exam takes the length chosen (40 when none is), at 1.5 minutes a question, so 40 get 60
/// minutes. Length `all` is every question, up to `allMaxQuestions` (1000). When the folders hold no
/// more than the length, the exam is all of them. A larger pool is split in proportion to each
/// folder's size by largest remainder, so folders holding 22, 27 and 37 give 10 + 13 + 17 of 40. A
/// folder with questions gives at least one while the length allows, so every ticked folder stays
/// represented.
public enum ExamPlanner {
    /// The rules every exam keeps, as Exam setup sends them.
    public static let rules = ExamRules(
        maxQuestions: 40, fullTimeSeconds: 40 * 90, secondsPerQuestion: 90, lengths: [.questions(20), .questions(40), .questions(60), .all], allMaxQuestions: 1000)

    /// A ticked folder and how many questions it holds in the pool.
    public struct Pool: Sendable, Equatable {
        public let label: String
        public let questionCount: Int

        public init(label: String, questionCount: Int) {
            self.label = label
            self.questionCount = questionCount
        }
    }

    /// What the exam takes from one ticked folder.
    public struct Draw: Sendable, Equatable {
        public let label: String
        public let questionCount: Int
        /// How many of the folder's questions the exam takes.
        public let drawn: Int
    }

    public struct Plan: Sendable, Equatable {
        public let questionCount: Int
        public let timeLimitSeconds: Int
        /// One per ticked folder, in the order given.
        public let draws: [Draw]
    }

    /// The plan for these folders at `length` (the default length when nil) under `rules`, which
    /// are the server's unless a test plays another server.
    public static func plan(_ pools: [Pool], length: ExamLength? = nil, rules: ExamRules = ExamPlanner.rules) -> Plan {
        let sizes = pools.map { max(0, $0.questionCount) }
        let pool = sizes.reduce(0, +)
        let most =
            switch length ?? rules.defaultLength {
            case .questions(let count): count
            case .all: min(pool, rules.allMaxQuestions)
            }
        guard pool > most else {
            return Plan(
                questionCount: pool, timeLimitSeconds: pool * rules.secondsPerQuestion,
                draws: zip(pools, sizes).map { Draw(label: $0.label, questionCount: $1, drawn: $1) })
        }

        let quotas = sizes.map { Double($0 * most) / Double(pool) }
        var drawn = quotas.map { Int($0.rounded(.down)) }
        var left = most - drawn.reduce(0, +)
        let remainder = { (index: Int) in quotas[index] - quotas[index].rounded(.down) }
        let byRemainder = quotas.indices.sorted { a, b in
            if remainder(a) != remainder(b) { return remainder(a) > remainder(b) }
            if sizes[a] != sizes[b] { return sizes[a] > sizes[b] }
            return a < b
        }
        for index in byRemainder where left > 0 {
            drawn[index] += 1
            left -= 1
        }

        // A small folder next to large ones can round to 0. It borrows one from the folder that is
        // furthest over its share, so the total stays the length.
        let surplus = { (index: Int) in Double(drawn[index]) - quotas[index] }
        for index in drawn.indices where sizes[index] != 0 && drawn[index] == 0 {
            var lender: Int?
            for other in drawn.indices where drawn[other] > 1 {
                if let current = lender, surplus(other) <= surplus(current) { continue }
                lender = other
            }
            guard let lender else { break }
            drawn[lender] -= 1
            drawn[index] = 1
        }
        return Plan(
            questionCount: most, timeLimitSeconds: most * rules.secondsPerQuestion,
            draws: pools.indices.map { Draw(label: pools[$0].label, questionCount: sizes[$0], drawn: drawn[$0]) })
    }
}

/// Where a timed exam stands. Only its end is stored (`finished_at`, or a phone exam's `finishedAt`);
/// the rest is told from the clock, here and nowhere else, so every reader agrees on the moment an
/// exam stops being open.
enum ExamClock {
    /// How long after an exam's time runs out an answer sent before the end is still taken.
    static let graceMilliseconds = 30_000

    /// - running: before its end time.
    /// - grace: its time has run out, and an answer sent before the end is still taken. Nothing ends it but the person's own app asking to.
    /// - expired: time up, past the grace, and its end is not recorded yet. It takes nothing more, so what it scores is settled, and every reader is shown it as ended.
    /// - ended: its end is recorded.
    enum Status: String {
        case running, grace, expired, ended

        /// What a reader is told: an exam whose time is up reads as ended, whether or not its end is recorded yet.
        var read: String { self == .expired ? "ended" : rawValue }
    }

    static func milliseconds(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }

    static func milliseconds(_ text: String) -> Int? { QBankJSON.parseDate(text).map(milliseconds) }

    /// When the exam's time runs out, in milliseconds since 1970.
    static func endsAt(startedAt: String, limitSeconds: Int?) -> Int { (milliseconds(startedAt) ?? 0) + (limitSeconds ?? 0) * 1000 }

    static func text(milliseconds: Int) -> String { QBankJSON.formatDate(Date(timeIntervalSince1970: Double(milliseconds) / 1000)) }

    static func status(startedAt: String, limitSeconds: Int?, finishedAt: String?, now: Date) -> Status {
        status(endsAt: endsAt(startedAt: startedAt, limitSeconds: limitSeconds), ended: finishedAt != nil, now: milliseconds(now))
    }

    /// Where an exam whose time runs out at `endsAt` stands at `now`, both in milliseconds since 1970.
    static func status(endsAt end: Int, ended: Bool, now at: Int) -> Status {
        if ended { return .ended }
        if at < end { return .running }
        return at <= end + graceMilliseconds ? .grace : .expired
    }

    /// Still open, running or in its grace: it takes an answer, and what would end it waits.
    static func isOpen(_ status: Status) -> Bool { status == .running || status == .grace }

    /// Whether the exam takes an answer that arrives at `now`, as the server's `takesAnswer` says. One
    /// sent live, with no `givenAt`, is taken only while the exam is open. One the device held says when
    /// she gave it, and is taken when she gave it while the exam was running, however late it arrives:
    /// also once the exam has ended, when it is one the bank ran whose time ran out. The stated time is
    /// the device's, so a time after `now` is now and one before the exam started is its start.
    static func takesAnswer(_ exam: ExamRow, givenAt: Date?, now: Date) -> Bool {
        guard let givenAt else { return isOpen(exam.status(now)) }
        let given = max(milliseconds(exam.startedAt) ?? 0, min(milliseconds(now), milliseconds(givenAt)))
        if given >= exam.endsAt { return false }
        if isOpen(exam.status(now)) { return true }
        return exam.receivedAt == nil && (exam.finishedAt == nil || exam.endReason == "timeout")
    }
}
