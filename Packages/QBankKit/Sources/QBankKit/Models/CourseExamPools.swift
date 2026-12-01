import Foundation

/// `GET /api/courses/{id}/exam-pools`: what an exam over each folder draws from, by question id,
/// read the way the server reads them when it starts an exam, exam banks and the twin rule
/// included. With it and the saved sets, the phone draws an exam as the server would (`PhoneExamDraw`).
public struct CourseExamPools: Codable, Sendable, Equatable {
    /// One folder Exam setup lists, with the questions in each pool.
    public struct Folder: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        /// The exam page it is on, or nil.
        public let examPageID: String?
        /// `exam` when the folder has an exam bank, which its exams draw instead of its practice questions.
        public let source: ExamSetup.Week.Source
        /// Every question an exam over the folder can draw with pool `all`, in no set order.
        public let questionIDs: [String]
        /// Of those, the ones an exam with pool `wrong` draws.
        public let wrongQuestionIDs: [String]

        public init(id: String, name: String, examPageID: String?, source: ExamSetup.Week.Source, questionIDs: [String], wrongQuestionIDs: [String]) {
            self.id = id
            self.name = name
            self.examPageID = examPageID
            self.source = source
            self.questionIDs = questionIDs
            self.wrongQuestionIDs = wrongQuestionIDs
        }

        /// The questions an exam with `pool` draws from this folder.
        public func questions(_ pool: ExamPool) -> [String] { pool == .wrong ? wrongQuestionIDs : questionIDs }

        enum CodingKeys: String, CodingKey {
            case id, name, source
            case examPageID = "examPageId"
            case questionIDs = "questionIds"
            case wrongQuestionIDs = "wrongQuestionIds"
        }
    }

    public let courseID: String
    /// The folders Exam setup lists, in the course's order: every folder with a current question.
    public let folders: [Folder]
    public let rules: ExamRules

    public init(courseID: String, folders: [Folder], rules: ExamRules) {
        self.courseID = courseID
        self.folders = folders
        self.rules = rules
    }

    enum CodingKeys: String, CodingKey {
        case folders, rules
        case courseID = "courseId"
    }
}
