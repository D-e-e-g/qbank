import Foundation
import Observation
import QBankDesign
import QBankKit

/// The course's Review list: what she missed, got partly right, or guessed, filtered as the web's
/// Review screen filters it (`apps/web/src/screens/ReviewScreen.tsx`). A question leaves when she
/// answers it fully right without guessing, or when she clears the list. The whole list is read
/// once and filtered on the phone with the server's rule, so the filters work without a connection
/// on the copy saved last. Answers still waiting on the phone are counted into it, so a question
/// she answered right without a connection leaves at once.
@Observable
final class ReviewModel {
    let course: CourseRef
    private(set) var filter: ReviewFilter = .all
    /// The whole list, every filter's counts with it.
    private(set) var list: ReviewList?
    /// When the list on screen was saved on the phone, or nil when it came from QBank just now.
    private(set) var savedAt: Date?
    private(set) var problem: String?
    private(set) var isClearing = false
    /// The questions of a list from the phone's copy that are not saved there, which practice
    /// leaves out. Empty for a list that came from QBank just now.
    private(set) var unsaved: Set<String> = []

    private let app: AppModel
    @ObservationIgnored private var loads = 0

    init(app: AppModel, course: CourseRef) {
        self.app = app
        self.course = course
    }

    /// The questions under the chosen filter.
    var questions: [ReviewQuestion] {
        (list?.questions ?? []).filter { $0.matches(filter) }
    }

    /// How many questions the chosen filter holds.
    var selectedCount: Int {
        list.map { Self.count(of: filter, in: $0.counts) } ?? 0
    }

    /// How many of them practice asks now.
    var practiceCount: Int {
        selectedCount - leftOutCount
    }

    /// The button that practices the chosen filter's questions.
    var practiceTitle: String {
        practiceCount == 1 ? "Practice this question (shuffled)" : "Practice these \(practiceCount) (shuffled)"
    }

    /// Why practice asks fewer questions than the chosen filter holds, or nil when it asks them all.
    var leftOutNote: String? {
        switch leftOutCount {
        case 0: nil
        case 1: "1 question is not saved on this \(Device.noun) yet, so practice leaves it out."
        default: "\(leftOutCount) questions are not saved on this \(Device.noun) yet, so practice leaves them out."
        }
    }

    private var leftOutCount: Int {
        questions.count { unsaved.contains($0.questionID) }
    }

    var allCount: Int {
        list?.counts.all ?? 0
    }

    /// Loads the whole list, or without a connection the copy saved last. A failed reload keeps
    /// what is on screen.
    func load() async {
        loads += 1
        let load = loads
        do {
            let loaded = try await app.reviewList(courseID: course.id)
            var unsaved: Set<String> = []
            if loaded.savedAt != nil, let offline = app.offline {
                unsaved = await offline.unsavedQuestionIDs(in: loaded.value, courseID: course.id)
            }
            // A later load's list stands.
            guard load == loads else { return }
            list = loaded.value
            savedAt = loaded.savedAt
            self.unsaved = unsaved
            problem = nil
        } catch {
            if load == loads { report(error) }
        }
    }

    func choose(_ filter: ReviewFilter) {
        self.filter = filter
    }

    /// Empties the list after she confirmed. Her answers and scores stay.
    func clear() async {
        guard !app.frozen.refuses() else { return }
        isClearing = true
        defer { isClearing = false }
        do {
            try await app.client.clearReview(courseID: course.id)
            problem = nil
        } catch {
            report(error)
            return
        }
        await load()
    }

    /// The runner over the filtered list, shuffled, or over one question of it.
    func practice(_ question: ReviewQuestion? = nil) -> PracticeRoute {
        PracticeRoute(source: .review(filter: filter, questionID: question?.questionID), courseID: course.id, title: "Review", kind: course.kind)
    }

    /// The confirmation she answers before the list is emptied, in the web's words.
    var clearTitle: String {
        "Clear all \(Wording.count(allCount, "question")) from this \(Wording.words(course.kind).container)'s Review list?"
    }

    static func count(of filter: ReviewFilter, in counts: ReviewList.Counts) -> Int {
        switch filter {
        case .all: counts.all
        case .missed: counts.missed
        case .partial: counts.partial
        case .guessed: counts.guessed
        }
    }

    private func report(_ error: QBankError) {
        guard !app.handle(error), let words = Wording.problem(error) else { return }
        problem = words
    }
}

extension ReviewQuestion {
    /// The mark a Review row carries, as the web marks it: partly right, a right guess, or missed,
    /// each saying when it was a guess.
    nonisolated var mark: (status: QBankAnswerStatus, label: String) {
        switch status {
        case .partial: (.partial, guessed ? "Partly right, guessed" : "Partly right")
        case .correct: (.guessed, "Guessed")
        case .incorrect: (.wrong, guessed ? "Missed, guessed" : "Missed")
        }
    }
}
