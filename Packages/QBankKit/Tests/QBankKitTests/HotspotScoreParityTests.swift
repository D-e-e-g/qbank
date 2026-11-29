import Foundation
import Testing

@testable import QBankKit

/// Hot spot grading against the server's own cases. `Fixtures/hotspot-score-cases.json` is the grading corpus the server generates
/// (`packages/questions/conformance/hotspot-score-cases.json`), copied byte for byte: each case is a question's places, the marks on
/// its picture, and the score the server gave them, with marks on and just past every shape's line. The phone grades offline, so it
/// repeats the server's geometry step for step and must reach the same answer to the last bit. `Fixtures/hotspot-score-cases.pin.json`
/// names the server commit and the copy's hash, and `test/record-contract.sh` writes both with the rest of the pinned contract.
@Suite struct HotspotScoreParityTests {
    struct Case {
        let name: String
        let question: JSONValue
        let response: JSONValue
        let score: JSONValue
    }

    private struct CorpusPin: Decodable {
        let repository: String
        let commit: String
        let path: String
        let sha256: String
    }

    private static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private static func cases() throws -> [Case] {
        let list = try #require(try JSONDecoder().decode(JSONValue.self, from: data("hotspot-score-cases")).arrayValue)
        return try list.map { item in
            Case(
                name: try #require(item["name"]?.stringValue), question: try #require(item["question"]), response: try #require(item["response"]),
                score: try #require(item["score"]))
        }
    }

    @Test func theCorpusIsTheOneAtTheContractsCommit() throws {
        let contract = try JSONDecoder().decode(ContractSchemaTests.Pin.self, from: Self.data("pin"))
        let corpus = try JSONDecoder().decode(CorpusPin.self, from: Self.data("hotspot-score-cases.pin"))
        #expect(corpus.commit == contract.commit, "re-pin both with test/record-contract.sh")
        #expect(corpus.repository == contract.repository)
        #expect(corpus.path == "packages/questions/conformance/hotspot-score-cases.json")
        #expect(corpus.sha256 == SHA256.hex(Array(try Self.data("hotspot-score-cases"))), "the corpus is a copy of the server's file and is not edited here")
        let cases = try Self.cases()
        #expect(!cases.isEmpty)
        #expect(Set(cases.map(\.name)).count == cases.count, "every case has its own name")
    }

    /// The points, the maximum, the status and whether it counts as answered, for every case.
    @Test func everyCaseGetsTheServersScore() throws {
        var wrong: [String] = []
        for item in try Self.cases() {
            let hotspot = try #require(try Hotspot(json: item.question), "\(item.name): the phone cannot read the question")
            let response = try QBankJSON.decoder.decode(AnswerResponse.self, from: QBankJSON.encoder.encode(item.response))
            let score = try Scoring.score(.hotspot(hotspot), response: response)
            let phone: JSONValue = .object([
                "points": .int(score.points), "maxPoints": .int(score.maxPoints), "status": .string(score.status.rawValue), "answered": .bool(score.answered),
            ])
            if phone != item.score { wrong.append("\(item.name)\n  server: \(item.score)\n  phone:  \(phone)") }
        }
        #expect(wrong.isEmpty, "\(wrong.count) differ:\n\(wrong.prefix(5).joined(separator: "\n"))")
    }
}
