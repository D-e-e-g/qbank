import Foundation
import QBankKit
import Testing
@testable import QBank

/// What the lists of questions call one written in the set editor, which has no topic and no stem: what it asks, never the id the
/// app gave it in the question file. Written, filed and answered on the on-phone bank. Invented sets only.
@MainActor
struct QuestionTitleTests {
    @Test func aWrittenQuestionIsCalledByItsOwnTextInEveryList() async throws {
        let app = TestApp.free(bank: try LocalBank(store: LocalStore.inMemory())).0
        let topic = try await app.client.createTopic(title: "Invented Notes")
        var draft = SetDraft(title: "Invented Sleep")
        draft.questions = [
            Self.question("Which habit helps sleep?"),
            Self.question("A person naps late in the evening.\n\nWhat should they   expect at bedtime?"),
        ]
        let asked = ["Which habit helps sleep?", "A person naps late in the evening. What should they expect at bedtime?"]
        let ids = draft.questions.compactMap(\.fileID)
        let request = ImportRequest(source: draft.file(), title: nil, course: .existing(id: topic.id), folder: .unsorted)
        guard case .imported(let imported) = try await app.client.importSet(request) else {
            Issue.record("the written set was not filed")
            return
        }
        let set = try await app.client.practiceSet(id: imported.setID)
        #expect(set.questions.map(\.publicID) == ids, "the bank keeps the ids, which no list shows")

        // The result of practicing the set, with each question missed.
        var attempts: [PracticeModel.Attempt] = []
        for question in set.questions {
            let saved = try await app.client.recordAttempt(AttemptSubmission(questionID: question.id, response: .single(choice: 1)))
            attempts.append(
                PracticeModel.Attempt(
                    layout: .plain, draft: .single(1), guessed: false, clientAttemptID: UUID().uuidString, feedback: Feedback(saved)))
        }
        let result = PracticeResult(title: set.title, questions: set.questions, attempts: attempts, elapsed: nil)
        #expect(result.rows.map(\.title) == asked)

        // The Review list, which the on-phone bank titles itself.
        let review = try await app.client.review(courseID: topic.id)
        #expect(Set(review.questions.map(\.topic)) == Set(asked))

        // An exam's result, which titles the exam's own questions.
        let folders = try await app.client.course(id: topic.id).folders.map(\.id)
        guard case .started(let exam) = try await app.client.startExam(courseID: topic.id, folderIDs: folders, replaces: nil) else {
            Issue.record("the exam did not start")
            return
        }
        let ended = try await app.client.finishExam(id: exam.id, reason: .finished)
        #expect(Set(ended.questions.map(\.title)) == Set(asked))
    }

    @Test(arguments: [
        ("Sleep", "A client has a finding.", "Sleep"),
        ("", "A client has a finding.", "A client has a finding."),
        (" ", " \n ", "Which comes first?"),
    ])
    func aQuestionIsCalledByItsTopicElseItsStemElseItsAsk(topic: String, stem: String, title: String) throws {
        let body: [String: Any] = [
            "id": "q1", "publicId": "W0a1b2c3d", "position": 1, "type": "single", "topic": topic, "cj": NSNull(), "stem": stem,
            "ask": "Which comes first?", "rationale": "", "takeaway": "", "terms": [Any](),
            "body": ["options": [["t": "A", "ok": true], ["t": "B"]]],
        ]
        let question = try QBankJSON.decoder.decode(Question.self, from: JSONSerialization.data(withJSONObject: body))
        #expect(question.title == title)
    }

    private static func question(_ ask: String) -> QuestionDraft {
        var question = QuestionDraft()
        question.ask = ask
        question.choices = [QuestionDraft.Choice(text: "A regular bedtime"), QuestionDraft.Choice(text: "An evening nap")]
        question.rightChoice = 0
        return question
    }
}
