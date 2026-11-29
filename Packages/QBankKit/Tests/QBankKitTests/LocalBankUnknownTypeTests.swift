import Foundation
import Testing

@testable import QBankKit

/// A bank on the phone holding a question of a format this version does not know, as a bank that
/// comes back from QBank Cloud after a newer app or the web wrote one. The set still opens, with that
/// one question for the update note, as a set from the server does. Invented data only.
@Suite struct LocalBankUnknownTypeTests {
    private static let unknown = "bowtie"

    /// A set of three single-answer questions whose second is stored as a format this version does not know.
    private func setWithAnUnknownQuestion() async throws -> StudySet {
        let study = try await StudySet.make()
        try study.harness.store.run(
            "UPDATE question SET type = ?, body = ? WHERE id = ?", [.text(Self.unknown), .text(#"{"cues":[1,2]}"#), .text(study.questions[1])])
        return study
    }

    @Test func aSetWithAnUnknownFormatOpensWithThatQuestionForTheUpdateNote() async throws {
        let study = try await setWithAnUnknownQuestion()
        let read = try await study.harness.send("GET", "/api/practice-sets/\(study.setID)")
        #expect(read.status == 200, "\(words(read))")
        let questions = try #require(read.body["questions"]?.arrayValue)
        #expect(questions.compactMap { $0["type"]?.stringValue } == ["single", Self.unknown, "single"])
        #expect(questions[1]["body"] == .object(["cues": .array([.number(1), .number(2)])]), "the body is sent as stored")

        let set = try QBankJSON.decoder.decode(PracticeSet.self, from: QBankJSON.encoder.encode(read.body))
        #expect(set.questions.map(\.body.type) == [.single, nil, .single])
        #expect(set.questions[1].body == .unsupported(typeName: Self.unknown))
    }

    @Test func theOtherQuestionsAreAnsweredAndTheUnknownOneIsNotScored() async throws {
        let study = try await setWithAnUnknownQuestion()
        #expect(try await study.answer(0, choice: 0, number: 1).status == 201)
        #expect(try await study.answer(2, choice: 2, number: 2).status == 201)
        let refused = try await study.answer(1, choice: 0, number: 3)
        #expect(words(refused) == "400 invalid_response That question can't be scored.")
        let read = try await study.read()
        #expect(read["sitting"]?["answeredQuestionIds"]?.arrayValue?.count == 2)
    }

    @Test func reviewPracticeOpensWithTheUnknownQuestionToo() async throws {
        let study = try await setWithAnUnknownQuestion()
        // Wrong answers put both known questions in Review; the unknown one is the set's, not Review's.
        try await study.answer(0, choice: 1, number: 1)
        try await study.answer(2, choice: 0, number: 2)
        try study.harness.store.run("UPDATE question SET type = ? WHERE id = ?", [.text(Self.unknown), .text(study.questions[2])])
        let review = try await study.harness.send("GET", "/api/courses/\(study.course)/review/practice")
        #expect(review.status == 200, "\(words(review))")
        let types = try #require(review.body["questions"]?.arrayValue).compactMap { $0["type"]?.stringValue }
        #expect(types.sorted() == [Self.unknown, "single"])
    }
}
