import Foundation
import QBankKit
@testable import QBank

/// An invented course saved on the phone as the background save leaves it, so an exam can be
/// drawn and taken there: Week 1 with a set of three single-answer questions, the first one wrong,
/// and Week 2 with a set of two, saved only when `savesWeekTwo`. Its exam pools, Exam setup and
/// course detail are saved beside them. With `sizes`, the two sets hold that many questions instead.
enum PhoneExamCourse {
    static let course = CourseRef(id: "c1", code: "NURS 101", title: "Invented Basics")

    /// The account's phone storage, the course saved into it, and the exams kept there.
    static func storage(savesWeekTwo: Bool = true, pastExams: [String] = [], sizes: Sizes = defaultSizes) async throws -> PhoneStorage {
        let storage = PhoneStorage.memory()
        let account = storage.open("a1")
        let at = Date()
        try await account.cache.store(try decode(CourseDetail.self, detail(sizes)), for: .course("c1"), savedAt: at)
        try await account.cache.store(try decode(ExamSetup.self, setup(pastExams: pastExams, sizes: sizes)), for: .examSetup(courseID: "c1"), savedAt: at)
        try await account.cache.store(pools(sizes), for: .examPools(courseID: "c1"), savedAt: at)
        try await account.cache.store(try set("set1", folder: "f1", name: "Week 1", count: sizes.weekOne), for: .practiceSet("set1"), savedAt: at)
        if savesWeekTwo {
            try await account.cache.store(try set("set2", folder: "f2", name: "Week 2", count: sizes.weekTwo), for: .practiceSet("set2"), savedAt: at)
        }
        return storage
    }

    /// How many questions Week 1's and Week 2's sets hold.
    typealias Sizes = (weekOne: Int, weekTwo: Int)
    static let defaultSizes: Sizes = (3, 2)

    /// The saved sets, as the setup reads them.
    static func sets() throws -> [PracticeSet] {
        [try set("set1", folder: "f1", name: "Week 1", count: 3), try set("set2", folder: "f2", name: "Week 2", count: 2)]
    }

    static let pools = pools(defaultSizes)

    /// The first question of Week 1 is wrong.
    static func pools(_ sizes: Sizes) -> CourseExamPools {
        CourseExamPools(
            courseID: "c1",
            folders: [
                .init(id: "f1", name: "Week 1", examPageID: nil, source: .practice, questionIDs: (0..<sizes.weekOne).map { "set1-q\($0)" }, wrongQuestionIDs: ["set1-q0"]),
                .init(id: "f2", name: "Week 2", examPageID: nil, source: .practice, questionIDs: (0..<sizes.weekTwo).map { "set2-q\($0)" }, wrongQuestionIDs: []),
            ],
            rules: ExamPlanner.rules)
    }

    static func setup(pastExams: [String] = [], sizes: Sizes = defaultSizes) -> String {
        StudyBodies.setup(folders: [("f1", "Week 1", nil, sizes.weekOne, 1, "practice"), ("f2", "Week 2", nil, sizes.weekTwo, 0, "practice")], exams: pastExams)
    }

    static let detail = detail(defaultSizes)

    static func detail(_ sizes: Sizes) -> String {
        let folders = [
            StudyBodies.folder("f1", "Week 1", order: 1, sets: [StudyBodies.set("set1", questions: sizes.weekOne)]),
            StudyBodies.folder("f2", "Week 2", order: 2, sets: [StudyBodies.set("set2", questions: sizes.weekTwo)]),
        ]
        let total = sizes.weekOne + sizes.weekTwo
        return #"{"id":"c1","code":"NURS 101","title":"Invented Basics","archivedAt":null,"semester":{"id":"s1","number":1,"name":"Semester 1"},"questionCount":\#(total),"examQuestionCount":\#(total),"weekCount":2,"termCount":0,"reviewCount":0,"answeredCount":0,"fullyRightCount":0,"points":0,"maxPoints":0,"weeks":[],"exams":[],"folders":[\#(folders.joined(separator: ","))]}"#
    }

    static func set(_ id: String, folder: String, name: String, count: Int, courseID: String = "c1") throws -> PracticeSet {
        let questions = (0..<count).map { StudyBodies.question("\(id)-q\($0)", position: $0 + 1) }.joined(separator: ",")
        return try decode(
            PracticeSet.self,
            #"{"id":"\#(id)","courseId":"\#(courseID)","title":"Invented \#(id)","weekLabel":"\#(name)","folderId":"\#(folder)","kind":"practice","questions":[\#(questions)]}"#)
    }

    /// Starts an exam over Week 1 straight in the phone's exam files, as if at `startedAt`, so a test
    /// can open one that started earlier, such as before a relaunch or one whose time ran out. With
    /// `courseID`, the same Week 1 as another course's; with `account`, in that account's files.
    @discardableResult
    static func startExam(
        in storage: PhoneStorage, at startedAt: Date, id: String = "e0000000-0000-4000-8000-000000000001", courseID: String = "c1", account: String = "a1"
    ) async throws -> PhoneExam {
        let exams = PhoneExams(store: storage.open(account).exams, now: { startedAt })
        return try await exams.start(
            courseCode: "NURS 101", courseTitle: "Invented Basics", pools: CourseExamPools(courseID: courseID, folders: pools.folders, rules: pools.rules),
            folderIDs: ["f1"], pool: .all, sets: [try set("set1", folder: "f1", name: "Week 1", count: 3, courseID: courseID)], replaces: false, id: id,
            random: { $0 - 1 })
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try QBankJSON.decoder.decode(type, from: Data(json.utf8))
    }
}
