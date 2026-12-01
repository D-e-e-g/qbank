import Foundation

/// Anything that can send one answer or one finished exam. `QBankClient` is the real one.
public protocol AttemptSender: Sendable {
    func recordAttempt(_ attempt: AttemptSubmission) async throws(QBankError) -> SavedAttempt
    func recordExam(id: String, _ record: ExamRecord) async throws(QBankError) -> RecordedExam
}

extension QBankClient: AttemptSender {}

/// What happened to an answer handed to `AttemptQueue.submit`.
public enum SubmitOutcome: Sendable, Equatable {
    /// The server scored and saved it.
    case sent(SavedAttempt)
    /// It is saved on the phone and will be sent later. `reason` is why it could not go now.
    case queued(PendingAttempt, reason: QBankError)
}

/// An answer the queue removed without the server saving it, because sending it again cannot help:
/// the server refused it (a 4xx such as `exam_finished` or `attempt_conflict`), or answered in a
/// way the app cannot read.
public struct RefusedAttempt: Sendable, Equatable {
    public let attempt: PendingAttempt
    public let error: QBankError
}

/// A finished exam the queue removed without the server recording it, for the same reasons as a
/// `RefusedAttempt`: such as `exam_id_taken`, or an exam the server finds not well formed.
public struct RefusedExam: Sendable, Equatable {
    public let exam: PendingExam
    public let error: QBankError
}

/// The outcome of one pass over the queue.
public struct FlushReport: Sendable, Equatable {
    public var sent: [SavedAttempt] = []
    public var refused: [RefusedAttempt] = []
    /// Finished exams the server recorded, or had recorded already, each as it reads now.
    public var sentExams: [RecordedExam] = []
    public var refusedExams: [RefusedExam] = []
    /// Answers and exams still waiting.
    public var remaining: Int = 0
    /// Why the pass stopped with answers or exams still waiting, such as no connection or no session.
    public var stoppedBy: QBankError?

    public init(
        sent: [SavedAttempt] = [], refused: [RefusedAttempt] = [], sentExams: [RecordedExam] = [], refusedExams: [RefusedExam] = [], remaining: Int = 0,
        stoppedBy: QBankError? = nil
    ) {
        self.sent = sent
        self.refused = refused
        self.sentExams = sentExams
        self.refusedExams = refusedExams
        self.remaining = remaining
        self.stoppedBy = stoppedBy
    }
}

/// Answers and finished exams made without signal, kept on the phone and sent in order when the
/// connection is back.
///
/// Every answer carries its own `clientAttemptID`, and every exam the id the phone chose at its
/// start, and the server answers a repeated id with what it already saved. So anything whose
/// response was lost on the way back is simply sent again: it is never counted twice, and nothing
/// here needs to know whether the first send arrived.
///
/// Everything goes out oldest first, answers and exams in one line. Something new joins the back
/// while older ones wait, so the server always sees her answers to a question in the order she
/// gave them, also when one was given in an exam: an exam joins the line when it ends.
/// An exam is kept or dropped after an error by the same rules as an answer (`keepsWaiting`).
public actor AttemptQueue {
    private let store: any PendingAttemptStore
    private let sender: any AttemptSender
    private let now: @Sendable () -> Date
    private var items: [WaitingItem]
    private var running: Task<FlushReport, Never>?

    public init(
        store: any PendingAttemptStore,
        sender: any AttemptSender,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws(StorageError) {
        self.store = store
        self.sender = sender
        self.now = now
        self.items = try store.load()
    }

    /// Everything still waiting, answers and exams, oldest first.
    public var waiting: [WaitingItem] { items }

    /// Every answer still waiting, oldest first. An exam's answers are not among them: they wait
    /// inside their exam (`pendingExams`).
    public var pending: [PendingAttempt] { items.compactMap(\.answer) }

    /// Every finished exam still waiting, oldest first.
    public var pendingExams: [PendingExam] { items.compactMap(\.exam) }

    /// How many answers are waiting, for one course or for all of them.
    public func pendingCount(courseID: String? = nil) -> Int {
        pending.count { courseID == nil || $0.courseID == courseID }
    }

    /// Saves an answer on the phone, then sends the queue, so an answer is never lost between
    /// her tap and the server's reply, even if the app is closed mid-send.
    ///
    /// - Returns: `.sent` when the server saved it, `.queued` when it waits on the phone.
    /// - Throws: The server's refusal when it answered that this answer cannot be saved,
    ///   or a storage error when the phone could not keep it.
    public func submit(_ submission: AttemptSubmission, courseID: String?) async throws(QBankError) -> SubmitOutcome {
        let pending: PendingAttempt
        do {
            pending = try enqueue(submission, courseID: courseID)
        } catch {
            throw .storage(error)
        }
        let report = await flush()
        if let saved = report.sent.first(where: { $0.clientAttemptID == pending.id }) {
            return .sent(saved)
        }
        if let refused = report.refused.first(where: { $0.attempt.id == pending.id }) {
            throw refused.error
        }
        if items.contains(where: { $0.answer?.id == pending.id }) {
            return .queued(pending, reason: report.stoppedBy ?? .transport(.notConnectedToInternet))
        }
        // Another pass sent it while this one waited. Send it again to get its receipt: the server
        // answers a repeated id with the attempt it saved.
        return .sent(try await sender.recordAttempt(submission))
    }

    /// Keeps an answer to send later. An id already waiting is not added twice.
    @discardableResult
    public func enqueue(_ submission: AttemptSubmission, courseID: String?) throws(StorageError) -> PendingAttempt {
        if let existing = items.lazy.compactMap(\.answer).first(where: { $0.id == submission.clientAttemptID }) {
            return existing
        }
        let pending = PendingAttempt(submission: submission, courseID: courseID, queuedAt: queueTime())
        try append(.answer(pending))
        return pending
    }

    /// Keeps a finished exam to send later, whole, behind everything already waiting. Call it as
    /// soon as the exam ends, so it takes its place in the order things happened. An exam id
    /// already waiting is not added twice.
    @discardableResult
    public func enqueue(examID: String, _ record: ExamRecord) throws(StorageError) -> PendingExam {
        if let existing = items.lazy.compactMap(\.exam).first(where: { $0.id == examID }) {
            return existing
        }
        let pending = PendingExam(id: examID, record: record, queuedAt: queueTime())
        try append(.exam(pending))
        return pending
    }

    /// Now, to the millisecond the file keeps, so what waits in memory equals what a relaunch reads back.
    private func queueTime() -> Date {
        let at = now()
        return QBankJSON.parseDate(QBankJSON.formatDate(at)) ?? at
    }

    /// Writes the list with `item` at its back before it counts, so a failed write leaves both the
    /// file and the list as they were.
    private func append(_ item: WaitingItem) throws(StorageError) {
        try store.save(items + [item])
        items.append(item)
    }

    /// Sends what waits, oldest first, until nothing is left or something cannot go yet.
    /// A pass already running is joined rather than started twice.
    @discardableResult
    public func flush() async -> FlushReport {
        if let running {
            return await running.value
        }
        let task = Task { await self.sendWaiting() }
        running = task
        return await task.value
    }

    /// Forgets every waiting answer and exam, such as when she signs out.
    public func removeAll() throws(StorageError) {
        try store.save([])
        items.removeAll()
    }

    private func sendWaiting() async -> FlushReport {
        defer { running = nil }
        var report = FlushReport()
        // Read the front of the live list each time, so what is added during the pass goes out in it too.
        while let next = items.first {
            let delivery: Result<Void, QBankError>
            switch next {
            case .answer(let answer):
                do {
                    report.sent.append(try await sender.recordAttempt(answer.submission))
                    delivery = .success(())
                } catch {
                    delivery = .failure(error)
                }
            case .exam(let exam):
                do {
                    report.sentExams.append(try await sender.recordExam(id: exam.id, exam.record))
                    delivery = .success(())
                } catch {
                    delivery = .failure(error)
                }
            }
            if case .failure(let error) = delivery {
                if Self.keepsWaiting(after: error) {
                    report.stoppedBy = error
                    report.remaining = items.count
                    return report
                }
                switch next {
                case .answer(let answer): report.refused.append(RefusedAttempt(attempt: answer, error: error))
                case .exam(let exam): report.refusedExams.append(RefusedExam(exam: exam, error: error))
                }
            }
            let rest = items.filter { $0 != next }
            do {
                try store.save(rest)
            } catch {
                // The server has it or refused it. If the file still lists it, the next pass sends it
                // again and the server answers with what it saved, so stopping here loses nothing.
                items = rest
                report.stoppedBy = .storage(error)
                report.remaining = items.count
                return report
            }
            items = rest
        }
        report.remaining = 0
        return report
    }

    /// Whether an answer or exam should stay on the phone after this error, rather than be dropped.
    /// It stays when trying again later can succeed without her changing it.
    static func keepsWaiting(after error: QBankError) -> Bool {
        switch error {
        case .transport, .cancelled, .notSignedIn, .storage:
            return true
        case .invalidRequest:
            return false
        case .server(let server):
            if server.status >= 500 || server.status == 429 || server.status == 401 { return true }
            // A temporary password: it goes once a new one is chosen. A store account whose Cloud
            // ended: it is kept in the bank once that is back on the phone.
            return server.code == .mustChangePassword || server.code == .cloudRequired
        case .unexpectedResponse(let status, _):
            // A 2xx the app cannot read means the server took it; anything else is a proxy or outage.
            return !(200..<300).contains(status)
        }
    }
}
