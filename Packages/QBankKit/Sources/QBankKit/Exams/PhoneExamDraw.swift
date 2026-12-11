import Foundation

/// Draws an exam on the phone from the saved copy, by the server's own rules
/// (`POST /api/courses/{id}/exams`): the ticked folders in the course's order, the plan in
/// proportion to each folder's pool at the length chosen, then a shuffle within each folder and of the whole, with the
/// server's shuffle. A folder with an exam bank gives its exam-bank questions, and the `wrong` pool
/// refuses a folder that has none, as the server does. The pools are the server's
/// (`CourseExamPools`), so the exam is one the server could have started.
public enum PhoneExamDraw {
    /// A new running exam, started at `now`.
    ///
    /// - Parameters:
    ///   - id: the exam's id, a new lowercase UUID; it becomes its id on the server.
    ///   - sets: the saved sets of the course, practice and exam banks. Every question in the pool of
    ///     a ticked folder must be among them, so the draw is over the whole pool.
    ///   - length: how many questions it draws, as the server would at that length; nil for the
    ///     default length.
    ///   - random: the shuffle's source, a whole number below the one given; a test sets it.
    public static func start(
        id: String = UUID().uuidString.lowercased(), courseCode: String, courseTitle: String, pools: CourseExamPools, folderIDs: [String], pool: ExamPool,
        length: ExamLength? = nil, sets: [PracticeSet], now: Date, random: (Int) -> Int = { Int.random(in: 0..<$0) }
    ) throws(PhoneExamRefusal) -> PhoneExam {
        var wanted: [String] = []
        for folderID in folderIDs where !wanted.contains(folderID) { wanted.append(folderID) }
        if wanted.isEmpty { throw .noFolders }
        for folderID in wanted where !pools.folders.contains(where: { $0.id == folderID }) { throw .folderNotFound }
        let ticked = pools.folders.filter { wanted.contains($0.id) }

        var empty: [String] = []
        for folder in ticked where folder.questions(pool).isEmpty && !empty.contains(folder.name) { empty.append(folder.name) }
        if !empty.isEmpty { throw .noWrongQuestions(empty) }

        var saved: [String: (question: Question, set: PracticeSet)] = [:]
        for set in sets where set.courseID == pools.courseID {
            for question in set.questions { saved[question.id] = (question, set) }
        }
        var missing: [String] = []
        for folder in ticked where folder.questions(pool).contains(where: { saved[$0] == nil }) && !missing.contains(folder.name) { missing.append(folder.name) }
        if !missing.isEmpty { throw .notSaved(missing) }

        let plan = ExamPlanner.plan(ticked.map { ExamPlanner.Pool(label: $0.id, questionCount: $0.questions(pool).count) }, length: length, rules: pools.rules)
        let drawn = ServerShuffle.shuffled(
            zip(plan.draws, ticked).flatMap { draw, folder in ServerShuffle.shuffled(folder.questions(pool), random: random).prefix(draw.drawn) }, random: random)
        let items = drawn.compactMap { questionID -> PhoneExam.Item? in
            guard let (question, set) = saved[questionID] else { return nil }
            return PhoneExam.Item(question: question, weekLabel: question.weekLabel ?? set.weekLabel, fromExamBank: set.kind == .exam, folderID: set.folderID)
        }

        var names: [String] = []
        for folder in ticked where !names.contains(folder.name) { names.append(folder.name) }
        // Named only once the course has an exam bank; before that, every exam is practice questions.
        let banked = pools.folders.contains { $0.source == .exam }
        var practiceWeeks: [String] = []
        for folder in ticked where folder.source == .practice && !practiceWeeks.contains(folder.name) { practiceWeeks.append(folder.name) }
        return PhoneExam(
            id: id, courseID: pools.courseID, courseCode: courseCode, courseTitle: courseTitle, weeks: names, folderIDs: ticked.map(\.id), pool: pool,
            practiceWeeks: banked ? practiceWeeks : nil, timeLimitSeconds: plan.timeLimitSeconds, startedAt: now, items: items,
            folders: pools.folders.map { PhoneExam.Folder(id: $0.id, name: $0.name) })
    }
}

extension PhoneExamDraw {
    /// The folders whose `pool` questions are all among the saved sets, so an exam drawn on the phone
    /// can tick them (`start` refuses the others as not saved). A folder with no question in the pool
    /// is complete.
    public static func savedFolders(_ pools: CourseExamPools, pool: ExamPool, sets: [PracticeSet]) -> Set<String> {
        var saved: Set<String> = []
        for set in sets where set.courseID == pools.courseID {
            for question in set.questions { saved.insert(question.id) }
        }
        return Set(pools.folders.filter { $0.questions(pool).allSatisfy(saved.contains) }.map(\.id))
    }

    /// What starting over these folders at `length` would give, as the server's preview plans it:
    /// the ticked folders in the course's order, one with nothing in the pool left out, and the
    /// plan's numbers. The same plan `start` draws by, so Exam setup shows what Start gives.
    public static func preview(_ pools: CourseExamPools, folderIDs: [String], pool: ExamPool, length: ExamLength? = nil) -> ExamPreview {
        let drawing = pools.folders.filter { folderIDs.contains($0.id) && !$0.questions(pool).isEmpty }
        let plan = ExamPlanner.plan(drawing.map { ExamPlanner.Pool(label: $0.id, questionCount: $0.questions(pool).count) }, length: length, rules: pools.rules)
        let banked = pools.folders.contains { $0.source == .exam }
        var practiceWeeks: [String] = []
        for folder in drawing where folder.source == .practice && !practiceWeeks.contains(folder.name) { practiceWeeks.append(folder.name) }
        return ExamPreview(
            folders: zip(drawing, plan.draws).map { folder, draw in
                ExamPreview.Folder(id: folder.id, name: folder.name, questionCount: draw.questionCount, drawn: draw.drawn, source: folder.source)
            },
            questionCount: plan.questionCount, timeLimitSeconds: plan.timeLimitSeconds, practiceWeeks: banked ? practiceWeeks : nil)
    }
}

/// The server's shuffle: from the last place to the second, each item swapped with one at or before
/// it, `random(n)` giving a whole number below `n`. The on-phone bank and the phone's exam draw both use it.
enum ServerShuffle {
    static func shuffled<Item>(_ items: some Collection<Item>, random: (Int) -> Int) -> [Item] {
        var list = Array(items)
        for index in stride(from: list.count - 1, to: 0, by: -1) { list.swapAt(index, random(index + 1)) }
        return list
    }
}
