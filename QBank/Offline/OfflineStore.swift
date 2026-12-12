import Foundation
import Observation
import QBankKit

/// A value a screen loaded, and whether it is the copy saved on the phone.
struct Loaded<Value> {
    let value: Value
    /// When the copy on screen was saved on the phone, or nil when it came from the server just now.
    let savedAt: Date?
}

/// What happened to an answer she checked.
enum Delivery: Equatable {
    /// The server scored and saved it.
    case sent(SavedAttempt)
    /// It waits on the phone and is sent when QBank can be reached. `reason` is why it could not go now.
    case waiting(reason: QBankError)
    /// QBank took it but its reply could not be read, so the phone's score stands.
    case accepted
}

/// Waiting answers from one set, as Saved for offline lists them: "3 answers", "Rights, Law, and
/// Ethics · answered 8:02 to 8:06".
nonisolated struct WaitingGroup: Identifiable, Equatable {
    /// The set's id, or the course's when the set is not saved on the phone.
    let id: String
    let title: String
    let count: Int
    let firstAnsweredAt: Date
    let lastAnsweredAt: Date
}

/// A course or topic saved on the phone, as Saved for offline lists it.
nonisolated struct SavedCourse: Identifiable, Equatable, CourseNaming {
    let id: String
    let kind: CourseKind
    let code: String
    let title: String
    /// The course's practice questions.
    let questionCount: Int
    /// The questions of its practice sets saved on the phone.
    let savedQuestionCount: Int
    /// Whether every one of its practice sets is saved.
    let isComplete: Bool
    let savedAt: Date
}

/// What this phone keeps for one signed-in account, so she can study without signal: the courses,
/// sets and questions she has loaded, what each course's exams and Review list are made of, and her
/// answers until QBank has them.
///
/// Screens read from the server when they can and keep a copy; without a connection they show the
/// copy saved last. Practice answers go through QBankKit's `AttemptQueue`: saved on the phone first,
/// sent oldest first, and sent again until the server has them, which is safe because every answer
/// carries its own `clientAttemptId`. A Review list is shown with the waiting answers counted in,
/// and without a connection a Review run is built here from that list and the saved sets. An exam
/// taken on the phone (`PhoneExams`) is written to its file at Start and after every answer, joins
/// the same queue when it ends, and goes up whole under the id it got at Start; its file stays until
/// QBank has it. An answer to an exam QBank runs also waits here when the connection drops midway
/// (`heldAnswers`), and goes with when she gave it.
@Observable
final class OfflineStore {
    let accountID: String
    /// Answers on this phone that QBank does not have yet, oldest first, practice and held exam answers alike.
    private(set) var waiting: [PendingAttempt]
    private(set) var isSending = false
    /// Answers QBank refused while they were being sent, so they were not saved. Kept until she
    /// dismisses them or the app closes.
    private(set) var notSaved: [RefusedAttempt] = []
    /// Every exam taken on this phone that QBank does not have yet, oldest first: open, waiting to
    /// send, or refused. Each reads as it stands now, so one whose time ran out reads as a timeout.
    private(set) var phoneExams: [PhoneExam] = []
    /// Finished exams waiting to be sent, oldest first.
    private(set) var waitingExams: [PendingExam]
    /// Exams QBank refused while they were being sent. Each stays readable on the phone until she
    /// dismisses it.
    private(set) var notSavedExams: [RefusedExam] = []
    /// Goes up each time a send delivers answers, so screens reload the server's counts.
    private(set) var deliveries = 0
    /// Goes up each time the saved courses change.
    private(set) var savedRevision = 0
    private(set) var isSavingCourses = false
    /// Why the answers waiting on this phone could not be read at launch, said on Home, in the
    /// runner, and in Saved for offline.
    let problem: String?
    /// False when the phone cannot keep answers in a file: they wait only until the app closes.
    let keepsAnswers: Bool
    /// The exams taken on this phone, each in its own file.
    let exams: PhoneExams

    private let client: QBankClient
    private let connection: Connection
    private let cache: any ContentCache
    private let queue: AttemptQueue
    private let now: @Sendable () -> Date
    private let sleep: (Duration) async throws -> Void
    @ObservationIgnored private var sending: Task<FlushReport, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryDelay = OfflineStore.firstRetryDelay
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// The answers QBank took since this store opened, oldest first, so a Review list it wrote
    /// before it had one of them still counts it.
    @ObservationIgnored private var delivered: [ReviewAnswer] = []
    /// The last change to a saved Review list, which the next one waits for.
    @ObservationIgnored private var changingReview: Task<Void, Never>?
    @ObservationIgnored private var coursesSavedAt: Date?
    /// Exams QBank refused since the app opened, so they are not sent again until the next launch.
    @ObservationIgnored private var refusedExamIDs: Set<String> = []
    /// Set once she signs out or her session ends: nothing more is sent or saved.
    @ObservationIgnored private var isClosed = false
    /// Told each time the exams on the phone are read again, as when one ended.
    @ObservationIgnored var examsDidChange: (() -> Void)?

    static let firstRetryDelay = Duration.seconds(5)
    static let longestRetryDelay = Duration.seconds(120)
    /// How long Home waits before saving every course again, unless she pulls to refresh.
    static let saveInterval: TimeInterval = 10 * 60

    init(
        accountID: String,
        client: QBankClient,
        connection: Connection,
        storage: PhoneStorage.Account,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.accountID = accountID
        self.client = client
        self.connection = connection
        self.cache = storage.cache
        self.now = now
        self.sleep = sleep
        exams = PhoneExams(store: storage.exams, now: now)
        let queue: AttemptQueue
        if let opened = try? AttemptQueue(store: storage.pending, sender: client, now: now) {
            queue = opened
            let items = (try? storage.pending.load()) ?? []
            waiting = items.compactMap(\.answer)
            waitingExams = items.compactMap(\.exam)
            problem = nil
            keepsAnswers = true
        } else if storage.setAsideUnreadableAnswers(), let fresh = try? AttemptQueue(store: storage.pending, sender: client, now: now) {
            // Written by a version that saved answers differently: kept aside rather than deleted.
            // An exam taken on the phone still has its own file, so it joins the new queue again.
            queue = fresh
            waiting = []
            waitingExams = []
            problem = "Some answers waiting on this \(Device.model) could not be read, so they cannot be sent. New answers are saved as usual."
            keepsAnswers = true
        } else {
            // Answers she makes now still wait, in memory until the app closes.
            queue = Self.queueInMemory(sender: client, now: now)
            waiting = []
            waitingExams = []
            problem = "This \(Device.model) cannot save answers right now. Answers you give without a connection wait only until the app closes."
            keepsAnswers = false
        }
        self.queue = queue
        let at = now()
        phoneExams = ((try? storage.exams.exams()) ?? []).map { exam in
            var read = exam
            read.settle(at: at)
            return read
        }
    }

    private static func queueInMemory(sender: QBankClient, now: @escaping @Sendable () -> Date) -> AttemptQueue {
        do {
            return try AttemptQueue(store: InMemoryPendingAttemptStore(), sender: sender, now: now)
        } catch {
            preconditionFailure("An empty in-memory store always reads: \(error)")
        }
    }

    // MARK: Content

    /// Reads from the server and keeps a copy. Without a connection, or when QBank cannot be reached,
    /// it is the copy saved last; only a failure with nothing saved is thrown.
    func load<Value: Codable & Sendable>(
        _ key: CacheKey<Value>,
        from fetch: () async throws(QBankError) -> Value
    ) async throws(QBankError) -> Loaded<Value> {
        try await load(key, from: fetch) { value in
            // A copy that cannot be written only means less is saved for later; the screen goes on.
            try? await cache.store(value, for: key, savedAt: now())
            return value
        }
    }

    /// - Parameter keep: Keeps the server's value on the phone, and returns what to show of it.
    private func load<Value: Codable & Sendable>(
        _ key: CacheKey<Value>,
        from fetch: () async throws(QBankError) -> Value,
        keeping keep: (Value) async -> Value
    ) async throws(QBankError) -> Loaded<Value> {
        if !connection.isOnline, let saved = try? await cache.value(for: key) {
            return Loaded(value: saved.value, savedAt: saved.savedAt)
        }
        do {
            let value = await keep(try await fetch())
            sendIfWaiting()
            return Loaded(value: value, savedAt: nil)
        } catch  where Self.fallsBackToSaved(error) {
            guard let saved = try? await cache.value(for: key) else { throw error }
            return Loaded(value: saved.value, savedAt: saved.savedAt)
        }
    }

    /// The copy saved on the phone, without asking the server.
    func saved<Value: Codable & Sendable>(_ key: CacheKey<Value>) async -> Cached<Value>? {
        try? await cache.value(for: key)
    }

    /// Keeps a set's copy on the phone with her place in it, as the runner counts it.
    func keep(_ set: PracticeSet) async {
        guard !isClosed else { return }
        try? await cache.store(set, for: .practiceSet(set.id), savedAt: now())
    }

    /// Saves every course and topic she studies on Home with its sets and questions, so any set can
    /// be practiced without signal, not only the ones she opened. With each it saves what its exams
    /// and Review need: its exam banks' sets, its exam pools, its Exam setup and its Review list.
    ///
    /// Runs in the background, at most every few minutes unless `force`. The pools, the setup and
    /// the list change as she studies, so each save reads them again. A saved set is not loaded
    /// again, since its questions never change (a new version of a set is a new set), unless it moved
    /// to another folder, or it is a practice set whose row says she has got further, or begun again,
    /// elsewhere, so without signal it opens at the place the row promises. While answers wait, a
    /// practice set's copy stays: it counts them, and the server does not have them yet.
    func saveCourses(in catalog: Catalog, force: Bool = false) {
        guard !isClosed, saving == nil, connection.isOnline else { return }
        if !force, let coursesSavedAt, now().timeIntervalSince(coursesSavedAt) < Self.saveInterval { return }
        let studied = catalog.semesters.filter { $0.archivedAt == nil }.flatMap(\.courses) + catalog.topics
        let ids = studied.filter { $0.archivedAt == nil }.map(\.id)
        isSavingCourses = true
        saving = Task {
            if await saveAll(ids) {
                coursesSavedAt = now()
            }
            isSavingCourses = false
            saving = nil
            savedRevision += 1
        }
    }

    /// Waits for a save that is running.
    func finishSavingCourses() async {
        await saving?.value
    }

    /// - Returns: Whether every course was saved, with everything of it.
    private func saveAll(_ ids: [String]) async -> Bool {
        var listedSets: Set<String> = []
        var complete = true
        do {
            for id in ids {
                let course = try await save(.course(id)) { () async throws(QBankError) in try await client.course(id: id) }
                guard let course else {
                    complete = false
                    continue
                }
                for folder in course.folders {
                    for row in folder.sets {
                        listedSets.insert(row.id)
                        if let saved = await saved(.practiceSet(row.id)), saved.savedAt >= row.importedAt,
                            !waiting.isEmpty || Self.copy(saved.value, matches: row, in: folder)
                        {
                            continue
                        }
                        if try await saveSet(row.id) == nil { complete = false }
                    }
                    for row in folder.examSets {
                        listedSets.insert(row.id)
                        if let saved = await saved(.practiceSet(row.id)), Self.copy(saved.value, isFiledIn: folder) { continue }
                        if try await saveSet(row.id) == nil { complete = false }
                    }
                }
                let pools = try await save(.examPools(courseID: id)) { () async throws(QBankError) in try await client.examPools(courseID: id) }
                let setup = try await save(.examSetup(courseID: id)) { () async throws(QBankError) in try await client.examSetup(courseID: id) }
                let mark = delivered.count
                let review = try await read { () async throws(QBankError) in try await client.review(courseID: id) }
                if let review { _ = await keepReview(review, courseID: id, deliveredSince: mark) }
                if pools == nil || setup == nil || review == nil { complete = false }
            }
        } catch {
            return false
        }
        if complete {
            await removeUnlisted(courses: ids, sets: listedSets)
        }
        return complete
    }

    /// Nothing more can be saved now: there is no signal, QBank cannot answer, her session ended, or
    /// the save was cancelled.
    private struct SaveStopped: Error {}

    private func saveSet(_ id: String) async throws(SaveStopped) -> PracticeSet? {
        try await save(.practiceSet(id)) { () async throws(QBankError) in try await client.practiceSet(id: id) }
    }

    /// Reads one value from QBank and keeps its copy.
    ///
    /// - Returns: The value, or nil when QBank refused this read, so the save goes on without it.
    private func save<Value: Codable & Sendable>(
        _ key: CacheKey<Value>,
        from fetch: () async throws(QBankError) -> Value
    ) async throws(SaveStopped) -> Value? {
        guard let value = try await read(from: fetch) else { return nil }
        try? await cache.store(value, for: key, savedAt: now())
        return value
    }

    /// Reads one value from QBank for a save.
    ///
    /// - Returns: The value, or nil when QBank refused this read.
    private func read<Value>(from fetch: () async throws(QBankError) -> Value) async throws(SaveStopped) -> Value? {
        guard !Task.isCancelled else { throw SaveStopped() }
        let value: Value
        do {
            value = try await fetch()
        } catch {
            if Self.fallsBackToSaved(error) || error.needsSignIn { throw SaveStopped() }
            return nil
        }
        guard !Task.isCancelled else { throw SaveStopped() }
        return value
    }

    /// Whether the copy of a practice set saved on the phone still says what its folder and row say:
    /// the same folder, the same sitting, and the same run when the copy has one.
    private static func copy(_ copy: PracticeSet, matches row: PracticeSetSummary, in folder: Folder) -> Bool {
        Self.copy(copy, isFiledIn: folder) && copy.sitting?.answeredQuestionIDs.count == row.sitting?.answeredCount
            && (copy.run == nil || copy.run == row.run)
    }

    /// Whether the saved copy of a set names the folder that lists it now, or, saved from a server
    /// older than folders, none.
    private static func copy(_ copy: PracticeSet, isFiledIn folder: Folder) -> Bool {
        copy.folderID == nil || copy.folderID == folder.id
    }

    /// Forgets courses no longer on Home, with their exam pools, Exam setup and Review lists, and
    /// sets no longer in a course. While anything waits, it all stays: the sets name the waiting
    /// answers and score them on the phone.
    private func removeUnlisted(courses: [String], sets: Set<String>) async {
        guard waiting.isEmpty, let entries = try? await cache.entries() else { return }
        let listed = Set(courses.flatMap(Self.names(ofCourse:)) + sets.map { CacheKey<PracticeSet>.practiceSet($0).name })
        // Every name that is one course's or one set's starts as these do, with its id after.
        let prefixes = Self.names(ofCourse: "") + [CacheKey<PracticeSet>.practiceSet("").name]
        for entry in entries where !listed.contains(entry.name) && prefixes.contains(where: entry.name.hasPrefix) {
            try? await cache.remove(named: entry.name)
        }
    }

    /// The names a save keeps one course under.
    private static func names(ofCourse id: String) -> [String] {
        [
            CacheKey<CourseDetail>.course(id).name, CacheKey<CourseExamPools>.examPools(courseID: id).name,
            CacheKey<ExamSetup>.examSetup(courseID: id).name, CacheKey<ReviewList>.review(courseID: id).name,
        ]
    }

    /// The courses saved on the phone, in Home's order.
    func savedCourses() async -> [SavedCourse] {
        guard let entries = try? await cache.entries() else { return [] }
        let names = Set(entries.map(\.name))
        let coursePrefix = CacheKey<CourseDetail>.course("").name
        let catalog = await saved(.catalog)?.value
        let homeOrder =
            (catalog?.semesters.flatMap { semester in
                semester.courses.sorted { ($0.sortOrder, $0.code) < ($1.sortOrder, $1.code) }.map(\.id)
            } ?? []) + (catalog?.topics.map(\.id) ?? [])
        var courses: [SavedCourse] = []
        for entry in entries where entry.name.hasPrefix(coursePrefix) {
            guard let saved = try? await cache.value(for: .course(String(entry.name.dropFirst(coursePrefix.count)))) else { continue }
            let sets = saved.value.folders.flatMap(\.sets)
            let savedSets = sets.filter { names.contains(CacheKey<PracticeSet>.practiceSet($0.id).name) }
            courses.append(
                SavedCourse(
                    id: saved.value.id,
                    kind: saved.value.kind,
                    code: saved.value.code,
                    title: saved.value.title,
                    questionCount: saved.value.questionCount,
                    savedQuestionCount: savedSets.reduce(0) { $0 + $1.questionCount },
                    isComplete: savedSets.count == sets.count,
                    savedAt: saved.savedAt
                ))
        }
        let position = { (course: SavedCourse) in homeOrder.firstIndex(of: course.id) ?? homeOrder.count }
        return courses.sorted { (position($0), $0.code) < (position($1), $1.code) }
    }

    // MARK: Answers

    /// Saves her answer on the phone, then sends every waiting answer, this one last. Without a
    /// connection it only saves it.
    ///
    /// - Throws: QBank's refusal when it answered that this answer cannot be saved, or `.storage`
    ///   when the phone could not keep it.
    func submit(_ submission: AttemptSubmission, courseID: String) async throws(QBankError) -> Delivery {
        let id = submission.clientAttemptID
        do {
            try await queue.enqueue(submission, courseID: courseID)
        } catch {
            throw .storage(error)
        }
        waiting = await queue.pending
        guard connection.isOnline else {
            return .waiting(reason: .transport(.notConnectedToInternet))
        }
        var report = await send()
        if report.stoppedBy == nil, waiting.contains(where: { $0.id == id }) {
            // It joined a pass that had already sent everything before it: send it now.
            report = await send()
        }
        if let saved = report.sent.first(where: { $0.clientAttemptID == id }) {
            return .sent(saved)
        }
        if let refused = report.refused.first(where: { $0.attempt.id == id }) {
            if Self.wasAccepted(refused.error) { return .accepted }
            // Said on her screen instead.
            notSaved.removeAll { $0.attempt.id == id }
            throw refused.error
        }
        if waiting.contains(where: { $0.id == id }) {
            return .waiting(reason: report.stoppedBy ?? .transport(.notConnectedToInternet))
        }
        // Another pass sent it. Asking again returns its score: the server answers a repeated id
        // with the attempt it saved.
        return .sent(try await client.recordAttempt(submission))
    }

    /// Sends the waiting answers, oldest first, until none is left or one cannot go yet. A pass
    /// already running is joined. Answers QBank refuses leave the phone and are listed in `notSaved`.
    @discardableResult
    func send() async -> FlushReport {
        if let sending {
            return await sending.value
        }
        guard !isClosed else { return FlushReport(remaining: waiting.count) }
        retry?.cancel()
        retry = nil
        isSending = true
        let task = Task {
            await queueEndedExams()
            let report = await queue.flush()
            let accepted = report.refused.filter { Self.wasAccepted($0.error) }
            // Before they stop counting as waiting, so no screen reads a list without them.
            await countInSavedReviews(sent: report.sent, accepted: accepted.map(\.attempt))
            waiting = await queue.pending
            notSaved.append(contentsOf: report.refused.filter { !Self.wasAccepted($0.error) })
            // QBank has these exams now, or took one with a reply the app cannot read: the phone's
            // copy goes. One it refused stays readable until she dismisses it.
            let deliveredExams = report.sentExams.map(\.exam.id) + report.refusedExams.filter { Self.wasAccepted($0.error) }.map(\.exam.id)
            for id in deliveredExams {
                try? await exams.remove(examID: id)
            }
            let refusedExams = report.refusedExams.filter { !Self.wasAccepted($0.error) }
            refusedExamIDs.formUnion(refusedExams.map(\.exam.id))
            notSavedExams.append(contentsOf: refusedExams)
            await readExams()
            if !report.sent.isEmpty || !accepted.isEmpty || !deliveredExams.isEmpty {
                deliveries += 1
            }
            isSending = false
            sending = nil
            scheduleRetry(after: report)
            return report
        }
        sending = task
        return await task.value
    }

    /// Clears the list of answers and exams QBank refused, once she has seen it. A refused exam
    /// leaves the phone with it.
    func dismissNotSaved() async {
        let refused = notSavedExams
        notSaved.removeAll()
        notSavedExams.removeAll()
        for exam in refused {
            try? await exams.remove(examID: exam.exam.id)
        }
        await readExams()
    }

    /// Sends in the background when answers or exams wait and the phone is online, such as at
    /// launch or when the app comes back to the front.
    func sendIfWaiting() {
        guard !isClosed, sending == nil, connection.isOnline else { return }
        guard !waiting.isEmpty || !waitingExams.isEmpty || phoneExams.contains(where: isUnqueuedEnded) else { return }
        Task { await send() }
    }

    /// Her answers to an exam QBank runs that wait on this phone, oldest first.
    func heldAnswers(examID: String) -> [PendingAttempt] {
        waiting.filter { $0.submission.studySessionID == examID }
    }

    /// The waiting answers given outside an exam. An exam's answers count in Review and the course's
    /// numbers once QBank has the exam's, as an exam taken on the phone does.
    private static func practice(_ attempts: [PendingAttempt]) -> [PendingAttempt] {
        attempts.filter { $0.submission.studySessionID == nil }
    }

    // MARK: Exams on the phone

    /// The exam taken on this phone with this id, as it stands now, or nil when there is none.
    func phoneExam(id: String) async -> PhoneExam? {
        try? await exams.exam(id: id)
    }

    /// Whether an exam with this id is taken on this phone and QBank does not have it yet.
    func holds(examID: String) -> Bool {
        phoneExams.contains { $0.id == examID }
    }

    /// Whether this exam waits on the phone to be sent: it ended, and QBank neither has it nor refused it.
    func isWaitingToSend(examID: String) -> Bool {
        !refusedExamIDs.contains(examID) && phoneExams.contains { $0.id == examID && $0.finishedAt != nil }
    }

    /// Why QBank refused this exam, when it did since the app opened.
    func refusal(examID: String) -> RefusedExam? {
        notSavedExams.first { $0.exam.id == examID }
    }

    /// Draws an exam from the saved copy and writes it before it starts (`PhoneExams.start`). An
    /// open exam on the phone it `replaces` ends as left, and joins the queue.
    func startExam(
        courseCode: String, courseTitle: String, pools: CourseExamPools, folderIDs: [String], pool: ExamPool, length: ExamLength, sets: [PracticeSet],
        replaces: Bool
    ) async throws(PhoneExamError) -> PhoneExam {
        guard !isClosed else { throw .storage(StorageError(operation: "save the exam", reason: "signed out")) }
        let started: Result<PhoneExam, PhoneExamError>
        do {
            started = .success(
                try await exams.start(
                    courseCode: courseCode, courseTitle: courseTitle, pools: pools, folderIDs: folderIDs, pool: pool, length: length, sets: sets, replaces: replaces))
        } catch {
            started = .failure(error)
        }
        // Also after a failed start: one that replaced an open exam may have ended it.
        await examsChanged()
        return try started.get()
    }

    /// Scores her answer and writes the exam with it before it counts (`PhoneExams.answer`).
    @discardableResult
    func answerExam(
        examID: String, questionID: String, response: AnswerResponse, shuffle: Layout?, guessed: Bool, clientAttemptID: String
    ) async throws(PhoneExamError) -> Score {
        guard !isClosed else { throw .storage(StorageError(operation: "save the exam", reason: "signed out")) }
        let score = try await exams.answer(
            examID: examID, questionID: questionID, response: response, shuffle: shuffle, guessed: guessed, clientAttemptID: clientAttemptID)
        await readExams()
        return score
    }

    /// Ends the exam, writes its end, and puts it in the queue to send, behind what already waits.
    func finishExam(examID: String, reason: ExamEndReason) async throws(PhoneExamError) -> PhoneExam {
        guard !isClosed else { throw .storage(StorageError(operation: "save the exam", reason: "signed out")) }
        let ended = try await exams.finish(examID: examID, reason: reason)
        await examsChanged()
        return ended
    }

    /// An exam started, ended or ran out of time: the ended ones join the queue, the lists are read
    /// again, and what waits goes when QBank can be reached.
    func examsChanged() async {
        guard !isClosed else { return }
        await queueEndedExams()
        await readExams()
        sendIfWaiting()
        examsDidChange?()
    }

    /// Puts in the queue every exam on the phone that has ended but is not in it: one that ended
    /// while the app was closed (its time ran out), or whose place in the queue could not be
    /// written. One QBank refused since the app opened is left out until she dismisses it.
    private func queueEndedExams() async {
        guard let kept = try? await exams.exams() else { return }
        let queued = Set(await queue.pendingExams.map(\.id))
        for exam in kept where !queued.contains(exam.id) && !refusedExamIDs.contains(exam.id) {
            guard let record = exam.record else { continue }
            _ = try? await queue.enqueue(examID: exam.id, record)
        }
        waitingExams = await queue.pendingExams
    }

    /// Everything this phone keeps that QBank does not have yet, for a bank that comes back from QBank
    /// Cloud to keep: the waiting answers and finished exams in the order they happened, then any exam
    /// that ended on this phone but is not in that line, such as one whose place in it could not be
    /// written, or one QBank refused since the app opened, in the order they ended. An exam still open
    /// is not among them.
    func waitingForHandBack() async -> [WaitingItem] {
        if !isClosed { await queueEndedExams() }
        var items = await queue.waiting
        let queued = Set(items.compactMap(\.exam?.id))
        let ended = ((try? await exams.exams()) ?? []).compactMap { exam -> PendingExam? in
            guard !queued.contains(exam.id), let record = exam.record else { return nil }
            return PendingExam(id: exam.id, record: record, queuedAt: record.finishedAt)
        }
        items += ended.sorted { $0.record.finishedAt < $1.record.finishedAt }.map(WaitingItem.exam)
        return items
    }

    private func readExams() async {
        if let kept = try? await exams.exams() {
            phoneExams = kept
        }
        waitingExams = await queue.pendingExams
    }

    private func isUnqueuedEnded(_ exam: PhoneExam) -> Bool {
        exam.finishedAt != nil && !refusedExamIDs.contains(exam.id) && !waitingExams.contains { $0.id == exam.id }
    }

    /// The phone's network came or went.
    func connectionChanged(isOnline: Bool) {
        retry?.cancel()
        retry = nil
        retryDelay = Self.firstRetryDelay
        if isOnline {
            sendIfWaiting()
        }
    }

    /// Stops sending and saving, such as when her session ends. What is on the phone stays.
    func stop() {
        isClosed = true
        retry?.cancel()
        retry = nil
        saving?.cancel()
    }

    /// Stops, then waits for a send or save already under way, so nothing writes to the phone
    /// after this returns. Signing out erases the files next.
    func close() async {
        stop()
        await saving?.value
        _ = await sending?.value
        await changingReview?.value
    }

    /// While the phone is online but QBank cannot take the answers yet, such as a server restart,
    /// tries again later, waiting longer each time. Without a connection it waits for one instead,
    /// and a session that ended waits for her to sign in again.
    private func scheduleRetry(after report: FlushReport) {
        guard report.remaining > 0, let reason = report.stoppedBy else {
            retryDelay = Self.firstRetryDelay
            return
        }
        guard connection.isOnline, !reason.needsSignIn, reason.serverCode != .mustChangePassword else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, Self.longestRetryDelay)
        retry = Task { [weak self, sleep] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.send()
        }
    }

    // MARK: Review

    /// The course's Review list with the answers waiting on this phone counted in: from QBank, or
    /// without a connection the copy saved last.
    func reviewList(courseID: String) async throws(QBankError) -> Loaded<ReviewList> {
        // Read before asking QBank: an answer may reach it after its reply was written.
        let waitingBefore = waiting
        let mark = delivered.count
        let loaded = try await load(.review(courseID: courseID)) { () async throws(QBankError) in
            try await client.review(courseID: courseID)
        } keeping: { list in
            await keepReview(list, courseID: courseID, deliveredSince: mark)
        }
        let later = waiting.filter { attempt in !waitingBefore.contains { $0.id == attempt.id } }
        let pending = Self.practice(waitingBefore + later).filter { $0.courseID == courseID }
        guard !pending.isEmpty else { return loaded }
        let answers = Self.reviewAnswers(pending, questions: await savedQuestions(for: pending))
        return Loaded(value: loaded.value.counting(answers), savedAt: loaded.savedAt)
    }

    /// A Review run: QBank's, in the order it shuffles, without the questions her waiting answers
    /// take off the list. Without a connection, or when QBank cannot be reached, it is built here
    /// from the saved list and sets, with the waiting answers counted in, in the order `shuffle`
    /// gives.
    ///
    /// - Throws: QBank's failure when the phone has not saved what the run needs.
    func reviewRun(
        courseID: String, filter: ReviewFilter, questionID: String?, shuffle: ([Question]) -> [Question]
    ) async throws(QBankError) -> PracticeSet {
        if !connection.isOnline, let run = await savedReviewRun(courseID: courseID, filter: filter, questionID: questionID, shuffle: shuffle) {
            return run
        }
        let waitingBefore = Self.practice(waiting)
        do {
            let run = try await client.reviewPractice(courseID: courseID, filter: filter, questionID: questionID)
            sendIfWaiting()
            // One she named opens whatever she last answered, as QBank opens it.
            return questionID == nil ? run.leavingOut(waiting: waitingBefore, under: filter) : run
        } catch  where Self.fallsBackToSaved(error) {
            guard let run = await savedReviewRun(courseID: courseID, filter: filter, questionID: questionID, shuffle: shuffle) else { throw error }
            return run
        }
    }

    /// The questions of a Review list that are not saved on this phone, which a run built here
    /// leaves out.
    func unsavedQuestionIDs(in list: ReviewList, courseID: String) async -> Set<String> {
        let saved = await savedQuestions(ofCourse: courseID).filter { $0.value.question != nil }
        return Set(list.questions.map(\.questionID)).subtracting(saved.keys)
    }

    private func savedReviewRun(
        courseID: String, filter: ReviewFilter, questionID: String?, shuffle: ([Question]) -> [Question]
    ) async -> PracticeSet? {
        guard let list = await saved(.review(courseID: courseID))?.value else { return nil }
        let questions = await savedQuestions(ofCourse: courseID)
        return list.counting(Self.reviewAnswers(Self.practice(waiting), questions: questions)).practiceRun(
            courseID: courseID, filter: filter, questionID: questionID, saved: questions.compactMapValues(\.question), shuffle: shuffle
        )
    }

    /// Keeps the Review list QBank just sent. It may have written it before it had an answer
    /// delivered meanwhile, so those are counted into the copy.
    ///
    /// - Returns: The list as kept.
    private func keepReview(_ list: ReviewList, courseID: String, deliveredSince mark: Int) async -> ReviewList {
        await changingSavedReview {
            let counted = Self.counting(delivered: Array(self.delivered[mark...]), in: list)
            if !self.isClosed {
                try? await self.cache.store(counted, for: .review(courseID: courseID), savedAt: self.now())
            }
            return counted
        }
    }

    /// Counts the answers QBank just took into the saved Review lists, so a question answered right
    /// stays off the saved list once its answer no longer waits. Each copy keeps its age.
    private func countInSavedReviews(sent: [SavedAttempt], accepted: [PendingAttempt]) async {
        guard !sent.isEmpty || !accepted.isEmpty else { return }
        var answers: [ReviewAnswer] = []
        var courses: Set<String> = []
        for (courseID, saved) in Dictionary(grouping: sent, by: \.courseID) {
            let questions = await savedQuestions(ofCourse: courseID, only: Set(saved.map(\.questionID)))
            answers += saved.map { ReviewAnswer(saved: $0, setTitle: questions[$0.questionID]?.set.title) }
            courses.insert(courseID)
        }
        if !accepted.isEmpty {
            // QBank has these too, but its reply could not be read: the phone's score stands.
            answers += Self.reviewAnswers(accepted, questions: await savedQuestions(for: accepted))
            courses.formUnion(accepted.compactMap(\.courseID))
        }
        delivered += answers
        await changingSavedReview {
            for courseID in courses {
                guard let copy = await self.saved(.review(courseID: courseID)) else { continue }
                let counted = Self.counting(delivered: answers, in: copy.value)
                guard counted != copy.value else { continue }
                try? await self.cache.store(counted, for: .review(courseID: courseID), savedAt: copy.savedAt)
            }
        }
    }

    /// A list QBank wrote, with answers it took counted in. One sent again may be older than what
    /// the list already says of its question, and is passed over.
    private static func counting(delivered: [ReviewAnswer], in list: ReviewList) -> ReviewList {
        list.counting(
            delivered.filter { answer in
                !list.questions.contains { $0.questionID == answer.questionID && $0.answeredAt > answer.answeredAt }
            })
    }

    /// Changes to the saved Review lists run one at a time, so a list just read and an answer just
    /// delivered never overwrite each other.
    private func changingSavedReview<Result: Sendable>(_ change: @escaping () async -> Result) async -> Result {
        let earlier = changingReview
        let task = Task {
            await earlier?.value
            return await change()
        }
        changingReview = Task { _ = await task.value }
        return await task.value
    }

    /// Waiting answers as the Review list counts them, each scored on the phone with the server's
    /// rules. One whose question is not saved on the phone cannot be scored, and is left out.
    private static func reviewAnswers(_ pending: [PendingAttempt], questions: [String: SavedQuestion]) -> [ReviewAnswer] {
        pending.compactMap { attempt in
            guard let found = questions[attempt.submission.questionID], let question = found.question,
                let score = try? Scoring.score(question.body, response: attempt.submission.response)
            else { return nil }
            return ReviewAnswer(waiting: attempt, score: score, setTitle: found.set.title)
        }
    }

    // MARK: Waiting answers on screen

    /// The waiting answers counted into the progress the server last reported, each scored on the
    /// phone with the server's rules from its saved question.
    func waitingProgress() async -> WaitingProgress {
        let pending = Self.practice(waiting)
        guard !pending.isEmpty else { return WaitingProgress(answers: [:]) }
        let lookup = await savedQuestions(for: pending)
        let answers = Self.reviewAnswers(pending, questions: lookup)
        var reviewLeaving: [String: Int] = [:]
        for courseID in Set(pending.compactMap(\.courseID)) {
            guard let list = await saved(.review(courseID: courseID))?.value else { continue }
            reviewLeaving[courseID] = list.questions.count - list.counting(answers).questions.count
        }
        return WaitingProgress(pending: pending, reviewLeaving: reviewLeaving) { attempt in
            guard let question = lookup[attempt.submission.questionID]?.question else { return nil }
            return try? Scoring.score(question.body, response: attempt.submission.response).status
        }
    }

    /// The waiting answers by set, and an exam's by exam, oldest first.
    func waitingGroups() async -> [WaitingGroup] {
        let lookup = await savedQuestions(for: waiting)
        var groups: [WaitingGroup] = []
        var courseNames: [String: String] = [:]
        for attempt in waiting {
            let found = lookup[attempt.submission.questionID]
            let id: String
            let title: String
            if let examID = attempt.submission.studySessionID {
                id = examID
                if let courseID = attempt.courseID, courseNames[courseID] == nil, let course = await saved(.course(courseID))?.value {
                    courseNames[courseID] = Wording.name(course)
                }
                title = attempt.courseID.flatMap { courseNames[$0] }.map { "\($0) exam" } ?? "Exam"
            } else {
                id = found?.set.id ?? attempt.courseID ?? ""
                title = found?.set.title ?? found?.courseName ?? "Practice"
            }
            if let index = groups.firstIndex(where: { $0.id == id }) {
                let group = groups[index]
                groups[index] = WaitingGroup(
                    id: id, title: group.title, count: group.count + 1,
                    firstAnsweredAt: min(group.firstAnsweredAt, attempt.queuedAt),
                    lastAnsweredAt: max(group.lastAnsweredAt, attempt.queuedAt)
                )
            } else {
                groups.append(WaitingGroup(id: id, title: title, count: 1, firstAnsweredAt: attempt.queuedAt, lastAnsweredAt: attempt.queuedAt))
            }
        }
        return groups
    }

    private struct SavedQuestion {
        let set: PracticeSetSummary
        /// Its course's code, or its topic's name.
        let courseName: String
        let question: Question?
    }

    /// Each answer's question as saved on the phone, by question id.
    private func savedQuestions(for attempts: [PendingAttempt]) async -> [String: SavedQuestion] {
        var found: [String: SavedQuestion] = [:]
        for courseID in Set(attempts.compactMap(\.courseID)) {
            let ids = Set(attempts.filter { $0.courseID == courseID }.map(\.submission.questionID))
            found.merge(await savedQuestions(ofCourse: courseID, only: ids)) { first, _ in first }
        }
        return found
    }

    /// A course's practice questions as saved on the phone, by question id: each one's set, from
    /// the saved course, and the question itself, from the saved set.
    ///
    /// - Parameter ids: The questions wanted, or nil for all of them.
    private func savedQuestions(ofCourse courseID: String, only ids: Set<String>? = nil) async -> [String: SavedQuestion] {
        guard let course = await saved(.course(courseID))?.value else { return [:] }
        var found: [String: SavedQuestion] = [:]
        for set in course.folders.flatMap(\.sets) {
            let wanted = set.questionIDs.filter { ids?.contains($0) != false && found[$0] == nil }
            guard !wanted.isEmpty else { continue }
            let questions = await saved(.practiceSet(set.id))?.value.questions ?? []
            let byID = Dictionary(questions.map { ($0.id, $0) }) { first, _ in first }
            for id in wanted {
                found[id] = SavedQuestion(set: set, courseName: Wording.name(course), question: byID[id])
            }
        }
        return found
    }

    /// A reply in the 2xx range the app cannot read: QBank saved the answer. The queue drops it as
    /// it drops a refusal, but it is not one.
    static func wasAccepted(_ error: QBankError) -> Bool {
        if case .unexpectedResponse(let status, _) = error { return (200..<300).contains(status) }
        return false
    }

    /// No connection, or QBank or a proxy in front of it failing: worth showing the saved copy.
    /// A refusal from QBank itself is said as it is.
    static func fallsBackToSaved(_ error: QBankError) -> Bool {
        error.isTemporary && error != .cancelled
    }
}
