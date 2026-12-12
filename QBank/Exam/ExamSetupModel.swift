import Foundation
import Observation
import QBankKit

/// Exam setup, as the web's (`apps/web/src/exam/ExamSetupScreen.tsx`): the folders to tick, by
/// exam page, with their question or wrong counts, Wrong questions only, the exam's length, the
/// summary of what Start draws, Write exam twins for the account that may make questions, her running exam, her twin
/// jobs, and her past exams.
///
/// For an account that takes exams offline, without a connection, or when QBank cannot be
/// reached, it works from the copy saved on the phone (`onPhone`): the saved setup, the course's
/// exam pools and its saved sets, with the plan worked out on the phone by the server's rules.
/// Start then draws the exam on the phone; it runs there and is sent once QBank can be reached.
@Observable
final class ExamSetupModel {
    /// What Exam setup works from when it cannot ask QBank: the course's exam pools as last saved,
    /// and its saved sets, from which the phone draws the exam.
    struct PhoneSetup {
        enum Reason: Equatable {
            case noConnection
            /// The phone has a network, but QBank does not answer.
            case unreachable
        }

        let reason: Reason
        let pools: CourseExamPools
        let sets: [PracticeSet]
        /// The folders whose pool is all saved, for each pool.
        let savedAll: Set<String>
        let savedWrong: Set<String>

        func pool(_ id: String) -> CourseExamPools.Folder? {
            pools.folders.first { $0.id == id }
        }

        func isSaved(_ id: String, pool: ExamPool) -> Bool {
            (pool == .wrong ? savedWrong : savedAll).contains(id)
        }
    }

    /// The folders of one exam page, or of none, as the picker groups them.
    struct Group: Identifiable, Equatable {
        /// The page's name, "On no page", or nil when the course's pages are not known.
        let title: String?
        let folders: [ExamSetup.Folder]

        var id: String { title ?? "" }
    }

    /// The ticked folders, the pool and the length: what the summary shows the server's plan for.
    /// A twin job is asked for the folders and the pool.
    struct Pick: Equatable {
        let folderIDs: Set<String>
        let pool: ExamPool
        let length: ExamLength
    }

    let route: ExamSetupRoute
    /// The setup as last read, with the server's plan (`preview`) for `setupPick`.
    private(set) var setup: ExamSetup?
    /// The course, for its exam pages and her order of their folders.
    private(set) var detail: CourseDetail?
    /// Her exam on the server that has not ended, as last read. Starting an exam ends it, so Start
    /// waits until this is known and asks first while it is open.
    private(set) var serverRunning: RunningExam = .unknown
    /// Set while the setup works from the copy saved on the phone.
    private(set) var onPhone: PhoneSetup?
    /// Nothing of the course's exams is saved on the phone, so without QBank none can start here.
    private(set) var isNotSaved = false
    /// "Start on this iPhone?" is open, after a start failed because QBank could not be reached.
    var asksToStartOnPhone = false
    /// The folders she ticked that are not saved on the phone, which the exam there leaves out, by id.
    private(set) var leftOffPhone: Set<String> = []
    /// "Start a new exam?" is open, about `running`'s exam.
    var asksToReplace = false
    /// The ticked folders, by id.
    private(set) var ticked: Set<String> = []
    var wrongOnly = false
    /// The length she chose, or nil for the rules' default. Like Wrong questions only, it starts
    /// over at the default each time Exam setup opens.
    private var chosenLength: ExamLength?
    private(set) var isStarting = false
    private(set) var problem: String?
    /// Whether she may make questions now, which offers Write exam twins.
    private(set) var maker: QuestionMakerStatus?
    /// Her twin jobs over this course, newest first; nil while not read, or for an account that may
    /// not make questions.
    private(set) var twinJobs: [TwinJob]?
    private(set) var isTwinning = false
    /// A refusal of exam twins, with the folders and pool it was about: it shows only until she
    /// changes them.
    private var twinRefusal: (pick: Pick, message: String)?
    /// The folders and pool `setup` was read for.
    private var setupPick: Pick?
    /// The folders and pool of the newest read, done or on its way.
    private var requested: Pick?
    /// Counts reads, so an answer that comes back after a newer read started is dropped.
    private var reads = 0

    private let app: AppModel
    private let now: () -> Date
    private let sleep: (Duration) async throws -> Void
    private var hasTicked = false

    init(
        app: AppModel, route: ExamSetupRoute, now: @escaping () -> Date = { .now },
        sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.app = app
        self.route = route
        self.now = now
        self.sleep = sleep
    }

    var course: CourseRef { route.course }

    /// The phone has no network. An account that takes exams offline starts them on the phone
    /// then (`onPhone`); any other cannot start one.
    var needsConnection: Bool {
        !app.connection.isOnline
    }

    /// Exams can run on this phone for this account.
    var takesExamsOffline: Bool {
        app.kind.takesExamsOffline && app.offline != nil
    }

    /// The setup works from the copy saved on the phone.
    var isOnPhone: Bool {
        onPhone != nil
    }

    /// The exam on this phone of this course that is still open, as it stands now.
    var phoneRunning: PhoneExam? {
        app.offline?.phoneExams.first { $0.courseID == course.id && $0.status(at: now()) != .ended }
    }

    /// Her exam that has not ended: one on this phone first, since it is the one she can carry on
    /// here; on the server's, as last read, while QBank answers.
    var running: RunningExam {
        if let phone = phoneRunning, let summary = try? phone.summary(at: now()) { return .running(summary) }
        return isOnPhone ? .none : serverRunning
    }

    /// Her exams taken on this phone that QBank does not have yet, newest first, each with its tag:
    /// "Waiting to send", or "Not saved" once QBank refused it.
    var phonePastExams: [(exam: ExamSummary, tag: String)] {
        guard let offline = app.offline else { return [] }
        let at = now()
        return offline.phoneExams.filter { $0.courseID == course.id && $0.status(at: at) == .ended }.reversed().compactMap { exam in
            guard let summary = try? exam.summary(at: at) else { return nil }
            return (summary, offline.refusal(examID: exam.id) == nil ? "Waiting to send" : "Not saved")
        }
    }

    /// Her past exams as last read, without those this phone still holds, which `phonePastExams` lists.
    var serverPastExams: [ExamSummary] {
        let held = Set(app.offline?.phoneExams.map(\.id) ?? [])
        return (setup?.exams ?? []).filter { !held.contains($0.id) }
    }

    /// Only she starts exams and asks for twins; for the admin these answer with the frozen note.
    private var isStudent: Bool {
        app.account?.role == .student
    }

    var folders: [ExamSetup.Folder] {
        groups.flatMap(\.folders)
    }

    /// The words of the course's screens, or the topic's.
    var words: KindWords {
        Wording.words(detail?.kind ?? course.kind)
    }

    /// The folders by exam page, in her order, then those on no exam page. Without the course's
    /// pages, the folders as the setup lists them.
    var groups: [Group] {
        guard let setup else { return [] }
        guard let detail else { return [Group(title: nil, folders: setup.folders)] }
        let layout = CourseLayout(course: detail, sittings: [])
        let byID = Dictionary(setup.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var placed = Set<String>()
        var groups: [Group] = []
        let loose = "On no page"
        for (title, folders) in layout.pages.map({ ($0.exam.name, $0.folders) }) + [(loose, layout.looseFolders)] {
            let pools = folders.compactMap { byID[$0.id] }
            placed.formUnion(pools.map(\.id))
            if !pools.isEmpty { groups.append(Group(title: title, folders: pools)) }
        }
        // A folder the course read does not have yet still shows, at the end.
        let rest = setup.folders.filter { !placed.contains($0.id) }
        if !rest.isEmpty {
            if let last = groups.last, last.title == loose {
                groups[groups.count - 1] = Group(title: last.title, folders: last.folders + rest)
            } else {
                groups.append(Group(title: loose, folders: rest))
            }
        }
        return groups
    }

    /// A folder's name, with its exam page when another folder shares the name: "First Pass (Exam 3)".
    func name(_ folder: ExamSetup.Folder) -> String {
        let all = setup?.folders ?? []
        guard all.contains(where: { $0.id != folder.id && $0.name.lowercased() == folder.name.lowercased() }) else { return folder.name }
        let page = detail?.exams.first { $0.id == folder.examPageID }?.name ?? "no page"
        return "\(folder.name) (\(page))"
    }

    /// The questions a folder gives: all of them, or with Wrong questions only her wrong ones. On
    /// the phone, as its saved pools count them.
    func poolSize(_ folder: ExamSetup.Folder) -> Int {
        if let pools = onPhone?.pool(folder.id) { return pools.questions(pool).count }
        return wrongOnly ? folder.wrongCount : folder.questionCount
    }

    /// A folder with nothing to draw cannot be ticked. Its tick comes back when the switch is off.
    /// On the phone, neither can one whose questions are not all saved.
    func canTick(_ folder: ExamSetup.Folder) -> Bool {
        poolSize(folder) > 0 && !isUnsaved(folder)
    }

    /// On the phone, a folder whose questions are not all saved yet, so the phone cannot draw from it.
    func isUnsaved(_ folder: ExamSetup.Folder) -> Bool {
        guard let onPhone else { return false }
        return !onPhone.isSaved(folder.id, pool: pool)
    }

    func isTicked(_ folder: ExamSetup.Folder) -> Bool {
        canTick(folder) && ticked.contains(folder.id)
    }

    func toggle(_ folder: ExamSetup.Folder) {
        guard canTick(folder), !app.frozen.refuses() else { return }
        if ticked.contains(folder.id) {
            ticked.remove(folder.id)
        } else {
            ticked.insert(folder.id)
        }
    }

    /// The ticked folders that give questions, in the picker's order.
    var picked: [ExamSetup.Folder] {
        folders.filter(isTicked)
    }

    var pick: Pick {
        Pick(folderIDs: Set(picked.map(\.id)), pool: pool, length: length)
    }

    /// The rules the plan follows: the saved pools' on the phone, otherwise the setup's as last read.
    private var rules: ExamRules? {
        onPhone?.pools.rules ?? setup?.rules
    }

    /// The lengths to offer, in the rules' order: 20, 40, 60 and All. None until the rules are read.
    var lengths: [ExamLength] {
        rules?.lengths ?? []
    }

    /// The length the exam starts at: the one she chose while the rules offer it, otherwise the
    /// rules' default.
    var length: ExamLength {
        get {
            if let chosenLength, lengths.contains(chosenLength) { return chosenLength }
            return (rules ?? ExamPlanner.rules).defaultLength
        }
        set { chosenLength = newValue }
    }

    /// "20", "40", "60" or "All", as the length control shows a length.
    static func label(_ length: ExamLength) -> String {
        switch length {
        case .questions(let count): "\(count)"
        case .all: "All"
        }
    }

    /// The pool Wrong questions only picks. Read on its own, not through `pick`, which needs the
    /// folders that can be ticked.
    var pool: ExamPool {
        wrongOnly ? .wrong : .all
    }

    /// The server's plan the summary shows. After a tick, the plan for the folders ticked before
    /// stays until the new one arrives (`isPlanUpdating`), as on the web. Without a connection no
    /// new plan can arrive, so then only a plan for the folders ticked now shows. On the phone, the
    /// plan is worked out here, by the same rules, from the saved pools.
    var plan: ExamPreview? {
        guard !picked.isEmpty else { return nil }
        if let onPhone { return PhoneExamDraw.preview(onPhone.pools, folderIDs: picked.map(\.id), pool: pick.pool, length: length) }
        guard let preview = setup?.preview else { return nil }
        return setupPick == pick || !needsConnection ? preview : nil
    }

    /// Whether the plan on screen is still the one for the folders ticked before.
    var isPlanUpdating: Bool {
        !isOnPhone && plan != nil && setupPick != pick
    }

    /// "4 in exam" beside a ticked folder.
    func drawn(_ folder: ExamSetup.Folder) -> Int? {
        guard isTicked(folder) else { return nil }
        return plan?.folders.first { $0.id == folder.id }?.drawn
    }

    /// A folder of the plan by the name its row shows.
    private func name(_ folder: ExamPreview.Folder) -> String {
        setup?.folders.first { $0.id == folder.id }.map(name) ?? folder.name
    }

    /// "27 questions", or "7 wrong of 20" with Wrong questions only on, and "· exam bank" when the
    /// folder has one.
    func meta(_ folder: ExamSetup.Folder) -> String {
        let all = onPhone?.pool(folder.id).map(\.questionIDs.count) ?? folder.questionCount
        let wrong = onPhone?.pool(folder.id).map(\.wrongQuestionIDs.count) ?? folder.wrongCount
        var count = wrongOnly ? "\(wrong) wrong of \(all)" : Wording.count(all, "question")
        if folder.source == .exam { count += " · exam bank" }
        // Said only when it is why the folder cannot be ticked.
        if isUnsaved(folder), poolSize(folder) > 0 { count += " · not all saved on this \(Device.noun) yet" }
        return count
    }

    /// The summary's first line: "11 questions", with its time beside it. Nil without a plan.
    var summaryCount: String? {
        plan.map { Wording.count($0.questionCount, "question") }
    }

    var summaryTime: String? {
        plan.map { "in \(Wording.minutes(seconds: $0.timeLimitSeconds))" }
    }

    /// "4 from Week 1 · 7 from Week 2 · Fewer than 40, so it’s all of them at 1.5 minutes each.",
    /// with the numbers of the server's plan and rules at the length chosen, or what to tick. With
    /// All: "All of them at 1.5 minutes each.", or the most All takes when the folders hold more.
    var summarySplit: String {
        if picked.isEmpty {
            if !wrongOnly { return "Tick at least one folder." }
            return folders.allSatisfy { $0.wrongCount == 0 }
                ? "No wrong questions in this \(words.container) right now."
                : "Tick at least one folder with wrong questions."
        }
        guard let plan, let rules else {
            return needsConnection ? "What the exam draws shows once you’re back online." : "Working out what the exam draws."
        }
        let split = plan.folders.map { "\($0.drawn) from \(name($0))" }.joined(separator: " · ")
        let each = Wording.minutes(seconds: rules.secondsPerQuestion)
        // The plan on screen may still be the one for the length chosen before, until the new one arrives.
        switch isPlanUpdating ? setupPick?.length ?? length : length {
        case .questions(let count):
            guard plan.questionCount < count else { return split }
            return "\(split) · Fewer than \(count), so it’s all of them at \(each) each."
        case .all:
            guard plan.folders.map(\.questionCount).reduce(0, +) > plan.questionCount else { return "\(split) · All of them at \(each) each." }
            return "\(split) · All takes at most \(Wording.count(rules.allMaxQuestions, "question")), at \(each) each."
        }
    }

    /// The planned folders without an exam bank, named only once the course has one, as the server does.
    var fallbackLine: String? {
        guard let plan, plan.practiceWeeks != nil else { return nil }
        let practice = plan.folders.filter { $0.source == .practice }.map(name)
        return practice.isEmpty ? nil : Wording.practiceFolders(practice, before: true)
    }

    var footer: String {
        wrongOnly
            ? "Questions are drawn only from the wrong ones in the folders you tick, in proportion to how many each folder has."
            : "Questions are drawn only from the folders you tick, in proportion to each folder’s size."
    }

    /// "Exam 2 · 5 folders ticked for you", when she came from an exam page's Start exam.
    var preselectedLine: String? {
        guard let name = route.examName, !route.folderIDs.isEmpty else { return nil }
        let known = Set(setup?.folders.map(\.id) ?? [])
        let count = route.folderIDs.filter(known.contains).count
        guard count > 0 else { return nil }
        return "\(name) · \(Wording.count(count, "folder")) ticked for you"
    }

    /// "Weeks 1-2 · Wrong questions only · 3 of 11 answered · 12 min left" at `date`. Once its
    /// time has run out, 0 min left.
    func runningLine(_ exam: ExamSummary, at date: Date) -> String {
        let secondsLeft = exam.status(at: date) == .running ? exam.endsAt.timeIntervalSince(date) : 0
        let minutesLeft = max(0, Int((secondsLeft / 60).rounded(.up)))
        var parts = [Wording.folders(exam.weeks)]
        if exam.pool == .wrong { parts.append("Wrong questions only") }
        parts.append("\(exam.answeredCount) of \(exam.questionCount) answered")
        parts.append("\(minutesLeft) min left")
        return parts.joined(separator: " · ")
    }

    // MARK: Loading and starting

    /// Loads the setup with the server's plan for the ticked folders, the course for its exam
    /// pages, and whether she may write exam twins. The first load asks for the plan over the
    /// folders an exam page ticked. A course that cannot be read leaves the folders ungrouped.
    func load() async {
        async let reading = courseDetail()
        async let twins: Void = loadTwins()
        if takesExamsOffline, needsConnection {
            await loadFromPhone(.noConnection)
        } else {
            await read(hasTicked ? pick : Pick(folderIDs: Set(route.folderIDs), pool: pick.pool, length: pick.length))
        }
        if let read = await reading {
            detail = read
        }
        await twins
    }

    /// Reads the setup again after she changed the folders or the pool, for the server's plan over
    /// them. Nothing to do when the setup on screen, or the read on its way, is already for them, or
    /// when the plan is worked out on the phone.
    func readPlan() async {
        guard hasTicked, !isOnPhone, pick != requested else { return }
        await read(pick)
    }

    /// Works from the copy saved on the phone: its setup, the course's exam pools and its saved
    /// sets. With nothing saved for the course's exams, no exam can start here. Returns whether it
    /// is still the newest read.
    @discardableResult
    private func loadFromPhone(_ reason: PhoneSetup.Reason) async -> Bool {
        reads += 1
        let read = reads
        let copy = await savedCopy(reason)
        guard read == reads else { return false }
        guard let copy else {
            onPhone = nil
            isNotSaved = true
            return true
        }
        setup = copy.setup
        setupPick = nil
        requested = nil
        isNotSaved = false
        problem = nil
        onPhone = copy.phone
        if !hasTicked {
            hasTicked = true
            let ids = Set(copy.setup.folders.map(\.id))
            ticked = Set(route.folderIDs.filter(ids.contains))
        }
        return true
    }

    /// The setup saved on the phone and what the phone draws from, or nil with nothing saved for
    /// the course's exams. Reading it changes nothing on screen.
    private func savedCopy(_ reason: PhoneSetup.Reason) async -> (setup: ExamSetup, phone: PhoneSetup)? {
        guard let offline = app.offline, let saved = await offline.saved(.examSetup(courseID: course.id))?.value,
            let pools = await offline.saved(.examPools(courseID: course.id))?.value
        else { return nil }
        var sets: [PracticeSet] = []
        if let detail = await offline.saved(.course(course.id))?.value {
            for folder in detail.folders {
                for id in folder.sets.map(\.id) + folder.examSets.map(\.id) {
                    if let set = await offline.saved(.practiceSet(id))?.value { sets.append(set) }
                }
            }
        }
        let phone = PhoneSetup(
            reason: reason, pools: pools, sets: sets, savedAll: PhoneExamDraw.savedFolders(pools, pool: .all, sets: sets),
            savedWrong: PhoneExamDraw.savedFolders(pools, pool: .wrong, sets: sets))
        return (saved, phone)
    }

    private func read(_ pick: Pick) async {
        reads += 1
        let read = reads
        requested = pick
        do {
            let loaded = try await app.client.examSetup(courseID: course.id, folderIDs: pick.folderIDs.sorted(), pool: pick.pool, length: pick.length)
            guard read == reads else { return }
            setup = loaded
            setupPick = pick
            serverRunning = RunningExam(loaded.inProgress)
            onPhone = nil
            isNotSaved = false
            problem = nil
            if !hasTicked {
                hasTicked = true
                let ids = Set(loaded.folders.map(\.id))
                ticked = Set(route.folderIDs.filter(ids.contains))
                // The server left out the folders it does not have, so its plan is for the rest.
                setupPick = Pick(folderIDs: pick.folderIDs.intersection(ids), pool: pick.pool, length: pick.length)
                requested = setupPick
            }
        } catch {
            guard read == reads else { return }
            // QBank cannot be reached: the exam can still run on the phone, from what is saved.
            if takesExamsOffline, OfflineStore.fallsBackToSaved(error) {
                // With nothing saved, the failure is said as it is.
                if await loadFromPhone(needsConnection ? .noConnection : .unreachable), !isOnPhone { report(error) }
                return
            }
            report(error)
        }
    }

    /// The Twin option and her twin jobs, for the one account that may make questions. Every other
    /// account hears no from the status and is never sent to the twin-job routes.
    private func loadTwins() async {
        guard isStudent, app.offersQuestionMaker, let status = try? await app.client.questionMakerStatus() else { return }
        maker = status
        guard Twins.listsJobs(status) else {
            twinJobs = nil
            return
        }
        if let jobs = try? await app.client.twinJobs() {
            twinJobs = Twins.jobs(jobs, courseID: course.id)
        }
    }

    private func courseDetail() async -> CourseDetail? {
        let id = course.id
        return try? await app.load(.course(id)) { () async throws(QBankError) in try await app.client.course(id: id) }.value
    }

    /// Start exam: the folders are ticked and whether it ends a running exam is known. Without a
    /// connection, only on the phone.
    var canStart: Bool {
        !picked.isEmpty && running.isKnown && !isStarting && !isTwinning && (isOnPhone || !needsConnection)
    }

    /// Start exam: asks first while an exam of hers is open, as the server does, otherwise starts
    /// it. One whose time is up since the setup was read has ended, so it is not asked about.
    /// Returns the new exam to open, or nil.
    func start() async -> Exam? {
        guard isStudent, canStart else { return nil }
        if running.exam(at: now()) != nil {
            asksToReplace = true
            return nil
        }
        return await start(replacing: nil)
    }

    /// Starts the exam once she agreed that her running exam ends. An open exam on the phone ends
    /// on the phone, as left, and joins what waits to be sent; then the start goes on as usual.
    func startReplacing() async -> Exam? {
        guard isStudent, canStart else { return nil }
        if isOnPhone { return await startOnPhone(replacing: true) }
        guard let exam = running.exam else { return nil }
        if exam.id == phoneRunning?.id {
            isStarting = true
            defer { isStarting = false }
            do {
                _ = try await app.offline?.finishExam(examID: exam.id, reason: .left)
            } catch {
                problem = Self.words(error)
                return nil
            }
            isStarting = false
            // The server's running exam she was not asked about yet, if any, is asked about now.
            return await start(replacing: nil)
        }
        return await start(replacing: exam.id)
    }

    /// After a start failed because QBank could not be reached, "Start on this iPhone?" offers the
    /// exam there over the ticked folders that are saved, naming those that are not. With none of
    /// them saved, it says so instead. The setup on screen stays the server's until she agrees.
    private func offerOnPhone() async {
        let reason: PhoneSetup.Reason = needsConnection ? .noConnection : .unreachable
        guard let copy = await savedCopy(reason) else {
            problem = notSavedOnPhone
            return
        }
        let savedIDs = Set(copy.setup.folders.map(\.id))
        let kept = picked.filter {
            savedIDs.contains($0.id) && copy.phone.isSaved($0.id, pool: pool) && copy.phone.pool($0.id)?.questions(pool).isEmpty == false
        }
        guard !kept.isEmpty else {
            problem = "None of the folders you ticked are saved on this \(Device.noun), so this exam cannot start here."
            return
        }
        leftOffPhone = Set(picked.map(\.id)).subtracting(kept.map(\.id))
        asksToStartOnPhone = true
    }

    /// "Start on this iPhone?"'s message, saying which ticked folders the exam there leaves out.
    var startOnPhoneMessage: String {
        let runs = "It runs here from what is saved, and sends when QBank can be reached."
        let left = picked.filter { leftOffPhone.contains($0.id) }.map(name)
        guard !left.isEmpty else { return "Start this exam on this \(Device.noun) instead? \(runs)" }
        let kept = picked.filter { !leftOffPhone.contains($0.id) }.map(name)
        return "\(Wording.folders(left)) \(left.count == 1 ? "is" : "are") not saved on this \(Device.noun), so this exam covers \(Wording.folders(kept)) only. Start it on this \(Device.noun) instead? \(runs)"
    }

    /// Once she agreed to "Start on this iPhone?": the setup works from the copy saved on the phone,
    /// and the exam starts there over the ticked folders that are saved.
    func startOnPhoneInstead() async -> Exam? {
        guard isStudent, takesExamsOffline, !isStarting else { return nil }
        guard await loadFromPhone(needsConnection ? .noConnection : .unreachable) else { return nil }
        guard isOnPhone else {
            problem = notSavedOnPhone
            return nil
        }
        return await start()
    }

    private var notSavedOnPhone: String {
        "This \(words.container)’s exams are not saved on this \(Device.noun) yet, so no exam can start here."
    }

    /// Draws the exam on the phone from the saved copy and starts it there. Returns the new exam to
    /// open, or nil after a refusal, said in her words.
    private func startOnPhone(replacing: Bool) async -> Exam? {
        guard let offline = app.offline, let onPhone else { return nil }
        isStarting = true
        defer { isStarting = false }
        problem = nil
        do {
            let exam = try await offline.startExam(
                courseCode: course.code, courseTitle: course.title, pools: onPhone.pools, folderIDs: picked.map(\.id), pool: pick.pool, length: length,
                sets: onPhone.sets, replaces: replacing)
            return try exam.exam(at: now())
        } catch let error as PhoneExamError {
            if case .refused(.examInProgress) = error {
                asksToReplace = true
            } else {
                problem = Self.words(error)
            }
            return nil
        } catch {
            problem = "Could not open the exam on this \(Device.noun)."
            return nil
        }
    }

    /// Why the phone did not start, answer or end an exam, in her words.
    static func words(_ error: PhoneExamError) -> String {
        switch error {
        case .refused(let refusal): refusal.message
        case .storage: "Could not save the exam on this \(Device.noun). Check that it has free space, and try again."
        case .notFound: "That exam is no longer on this \(Device.noun)."
        }
    }

    /// Starts the exam over the ticked folders, with the running exam she agreed to end. One
    /// running that she was not asked about, such as one started on another device since the last
    /// read, starts nothing and asks her now. Returns the new exam to open, or nil after a refusal,
    /// said in her words.
    private func start(replacing: String?) async -> Exam? {
        if isOnPhone { return await startOnPhone(replacing: false) }
        isStarting = true
        defer { isStarting = false }
        problem = nil
        do {
            switch try await app.client.startExam(courseID: course.id, folderIDs: picked.map(\.id), pool: pool, length: length, replaces: replacing) {
            case .started(let exam):
                // The new exam runs now; the setup is read again once its screen closes.
                serverRunning = .unknown
                return exam
            case .examInProgress(let other):
                serverRunning = .running(other)
                asksToReplace = true
                return nil
            }
        } catch {
            // QBank cannot be reached: she is offered the exam on the phone instead.
            if takesExamsOffline, isStudent, OfflineStore.fallsBackToSaved(error) {
                problem = nil
                await offerOnPhone()
                return nil
            }
            report(error)
            return nil
        }
    }

    /// While the screen is open with her exam that has not ended: once its time is up, the setup is
    /// read again, so it shows among her past exams with its score. A read that still finds it open,
    /// as when this phone's clock runs ahead of the server's, or that fails, is tried again.
    func followRunningExam() async {
        var retry = Duration.zero
        while let exam = running.exam, !Task.isCancelled {
            let untilTimeUp = ExamStatus.timeUp(endsAt: exam.endsAt).timeIntervalSince(now())
            do {
                try await sleep(max(.milliseconds(Int64(max(0, untilTimeUp) * 1000)), retry) + .seconds(1))
            } catch {
                return
            }
            guard !Task.isCancelled, running.exam?.id == exam.id else { return }
            if app.offline?.holds(examID: exam.id) == true {
                // On the phone: its end is recorded there, and it joins what waits to be sent.
                await app.offline?.examsChanged()
            } else {
                await read(requested ?? pick)
            }
            retry = .seconds(5)
        }
    }

    // MARK: Exam twins

    /// Write exam twins shows while the server says she may make questions now.
    var canTwin: Bool {
        isStudent && !isOnPhone && Twins.canTwin(maker)
    }

    /// Why the server would not twin the folders and pool ticked now, in its words. The length
    /// plays no part in twins.
    var twinProblem: String? {
        guard let twinRefusal, twinRefusal.pick.folderIDs == pick.folderIDs, twinRefusal.pick.pool == pick.pool else { return nil }
        return twinRefusal.message
    }

    /// Instead of an exam on the ticked folders' questions, QBank writes exam twins of them. Returns
    /// the job to follow, or nil after a refusal, said in her words until she changes the folders or
    /// the pool.
    func writeTwins() async -> TwinJob? {
        guard canTwin, !picked.isEmpty, !isStarting, !isTwinning, !needsConnection else { return nil }
        let pick = pick
        // Her questions do not go to Anthropic before she allows it, whatever screen got here.
        guard app.aiConsent.isAllowed else {
            twinRefusal = (pick, AIConsentWording.needed)
            return nil
        }
        let folderIDs = picked.map(\.id)
        isTwinning = true
        twinRefusal = nil
        defer { isTwinning = false }
        do {
            let job = try await app.client.startTwinJob(NewTwinJob(courseID: course.id, folderIDs: folderIDs, pool: pick.pool))
            twinJobs = [job] + (twinJobs ?? []).filter { $0.id != job.id }
            return job
        } catch {
            if app.handle(error) { return nil }
            twinRefusal = (pick, Wording.problem(error) ?? "Could not start the exam twins.")
            return nil
        }
    }

    private func report(_ error: QBankError) {
        guard !app.handle(error) else { return }
        // Without a connection the screen says exams need one; the transport error adds nothing.
        if case .transport = error, needsConnection {
            problem = nil
            return
        }
        problem = Wording.problem(error)
    }
}

extension ExamSummary {
    /// A past exam's second line: "52 min · Wrong questions only · Time ran out".
    nonisolated var pastLine: String {
        var line = "\(minutesUsed ?? 0) min"
        if pool == .wrong { line += " · Wrong questions only" }
        switch endReason {
        case .timeout: line += " · Time ran out"
        case .left: line += " · Ended early"
        case .finished, nil: break
        }
        return line
    }

    /// "Weeks 1-2 · Oct 9".
    nonisolated var pastTitle: String {
        "\(Wording.folders(weeks)) · \(Wording.when(finishedAt ?? startedAt))"
    }

    /// "31 of 40".
    nonisolated var scoreText: String {
        "\(fullyRight ?? 0) of \(questionCount)"
    }
}
