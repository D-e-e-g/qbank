import Foundation
import Testing
@testable import QBankKit

/// The hot spot question: how its body reads, which points are inside an area, and how marks score.
/// The pictures are drawn for the tests.
@Suite("Hot spot")
struct HotspotTests {
    static let face = #"<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 300 300\"><ellipse cx=\"150\" cy=\"150\" rx=\"90\" ry=\"120\" fill=\"white\" stroke=\"black\"/></svg>"#

    static func body(spots: String, picture: String? = nil) -> String {
        let drawn = picture ?? #"{"svg": "\#(face)", "alt": "A drawn face", "credit": " Drawn for this test "}"#
        return #"{"picture": \#(drawn), "spots": \#(spots)}"#
    }

    static let forehead = #"{"label": "Forehead", "areas": [{"shape": "ellipse", "x": 0.5, "y": 0.35, "rx": 0.14, "ry": 0.05}], "why": "Where it starts."}"#
    static let temples = #"{"label": "Temples", "areas": [{"shape": "rect", "x": 0.1, "y": 0.4, "w": 0.1, "h": 0.1}, {"shape": "polygon", "points": [[0.8, 0.4], [0.9, 0.4], [0.9, 0.5], [0.8, 0.5]]}]}"#

    static func hotspot(_ spots: String = "[\(forehead), \(temples)]") throws -> Hotspot {
        let question = try ModelTests.question(type: "hotspot", body: body(spots: spots))
        guard case .hotspot(let hotspot) = question.body else {
            Issue.record("Expected a hot spot body, got \(question.body)")
            throw CancellationError()
        }
        return hotspot
    }

    // MARK: Reading the body

    @Test func readsThePictureAndEveryShape() throws {
        let question = try ModelTests.question(type: "hotspot", body: Self.body(spots: "[\(Self.forehead), \(Self.temples)]"))
        #expect(question.type == .hotspot)
        guard case .hotspot(let hotspot) = question.body else {
            Issue.record("Expected a hot spot body")
            return
        }
        #expect(hotspot.picture.alt == "A drawn face")
        #expect(hotspot.picture.credit == "Drawn for this test")
        #expect(hotspot.picture.file?.mediaType == "image/svg+xml")
        #expect(
            hotspot.spots == [
                HotspotSpot(label: "Forehead", areas: [.ellipse(x: 0.5, y: 0.35, rx: 0.14, ry: 0.05)], why: "Where it starts."),
                HotspotSpot(
                    label: "Temples",
                    areas: [
                        .rect(x: 0.1, y: 0.4, w: 0.1, h: 0.1),
                        .polygon([HotspotPoint(x: 0.8, y: 0.4), HotspotPoint(x: 0.9, y: 0.4), HotspotPoint(x: 0.9, y: 0.5), HotspotPoint(x: 0.8, y: 0.5)]),
                    ]),
            ])
        var generator = SeededGenerator(state: 1)
        #expect(Layout.make(for: question.body, using: &generator) == .plain)
        let again = try QBankJSON.decoder.decode(Question.self, from: QBankJSON.encoder.encode(question))
        #expect(again == question)
    }

    @Test func aPictureOrShapeThisVersionCannotDrawShowsTheUpdateNote() throws {
        let unsafe = #"{"svg": "<svg onload=\"x()\"></svg>", "alt": "A face"}"#
        let noAlt = #"{"svg": "\#(Self.face)"}"#
        let both = #"{"svg": "\#(Self.face)", "src": "data:image/png;base64,iVBORw0KGgo=", "alt": "A face"}"#
        for picture in [unsafe, noAlt, both] {
            let question = try ModelTests.question(type: "hotspot", body: Self.body(spots: "[\(Self.forehead)]", picture: picture))
            #expect(question.body == .unsupported(typeName: "hotspot"), "\(picture)")
            #expect(question.type == .hotspot)
        }
        let star = #"[{"label": "Nose", "areas": [{"shape": "star", "x": 0.5, "y": 0.5, "r": 0.1}]}]"#
        let question = try ModelTests.question(type: "hotspot", body: Self.body(spots: star))
        #expect(question.body == .unsupported(typeName: "hotspot"))
    }

    @Test func aBodyWithoutItsPlacesIsAnError() {
        let broken = [
            #"{"spots": []}"#,
            Self.body(spots: "[]"),
            Self.body(spots: #"[{"areas": [{"shape": "rect", "x": 0, "y": 0, "w": 1, "h": 1}]}]"#),
            Self.body(spots: #"[{"label": "No areas", "areas": []}]"#),
            Self.body(spots: #"[{"label": "No size", "areas": [{"shape": "rect", "x": 0, "y": 0}]}]"#),
            Self.body(spots: #"[{"label": "Bad corner", "areas": [{"shape": "polygon", "points": [[0, 0], [1], [1, 1]]}]}]"#),
        ]
        for body in broken {
            #expect(throws: DecodingError.self, "\(body)") { try ModelTests.question(type: "hotspot", body: body) }
        }
    }

    @Test func anAnswerIsItsMarksAsPairs() throws {
        let response = AnswerResponse.hotspot(marks: [HotspotPoint(x: 0.64, y: 0.59), HotspotPoint(x: 0.1, y: 0)])
        let json = String(decoding: try QBankJSON.encoder.encode(response), as: UTF8.self)
        #expect(json.contains(#""marks":[[0.64,0.59],[0.1,0]]"#), "\(json)")
        #expect(json.contains(#""type":"hotspot""#))
        #expect(try QBankJSON.decoder.decode(AnswerResponse.self, from: Data(json.utf8)) == response)
        #expect(throws: DecodingError.self) {
            try QBankJSON.decoder.decode(AnswerResponse.self, from: Data(#"{"type":"hotspot","marks":[[0.1,0.2,0.3]]}"#.utf8))
        }
    }

    // MARK: Inside an area

    @Test func anEllipseCountsItsLineAndNothingPastIt() {
        let area = HotspotArea.ellipse(x: 0.5, y: 0.5, rx: 0.25, ry: 0.125)
        #expect(area.contains(HotspotPoint(x: 0.5, y: 0.5)))
        #expect(area.contains(HotspotPoint(x: 0.75, y: 0.5)), "on the line, across")
        #expect(area.contains(HotspotPoint(x: 0.5, y: 0.375)), "on the line, down")
        #expect(!area.contains(HotspotPoint(x: 0.7501, y: 0.5)))
        #expect(!area.contains(HotspotPoint(x: 0.7, y: 0.6)), "inside the box around it, outside the oval")
        #expect(!HotspotArea.ellipse(x: 0.5, y: 0.5, rx: 0, ry: 0.1).contains(HotspotPoint(x: 0.5, y: 0.5)))
    }

    @Test func aBoxCountsItsEdges() {
        let area = HotspotArea.rect(x: 0.25, y: 0.5, w: 0.25, h: 0.25)
        #expect(area.contains(HotspotPoint(x: 0.25, y: 0.5)), "a corner")
        #expect(area.contains(HotspotPoint(x: 0.5, y: 0.75)), "the far corner")
        #expect(area.contains(HotspotPoint(x: 0.375, y: 0.625)))
        #expect(!area.contains(HotspotPoint(x: 0.2499, y: 0.6)))
        #expect(!area.contains(HotspotPoint(x: 0.375, y: 0.7501)))
    }

    @Test func aFreeOutlineCountsItsEdgesAndCorners() {
        // An L: the notch at the top right is outside.
        let corners = [(0.0, 0.0), (0.5, 0.0), (0.5, 0.5), (1.0, 0.5), (1.0, 1.0), (0.0, 1.0)].map { HotspotPoint(x: $0.0, y: $0.1) }
        let area = HotspotArea.polygon(corners)
        #expect(area.contains(HotspotPoint(x: 0.25, y: 0.25)))
        #expect(area.contains(HotspotPoint(x: 0.75, y: 0.75)))
        #expect(!area.contains(HotspotPoint(x: 0.75, y: 0.25)), "the notch")
        #expect(area.contains(HotspotPoint(x: 0.5, y: 0.25)), "on an inner edge")
        #expect(area.contains(HotspotPoint(x: 0.75, y: 0.5)), "on the notch's floor")
        #expect(area.contains(HotspotPoint(x: 1, y: 1)), "a corner")
        #expect(area.contains(HotspotPoint(x: 0, y: 0.5)), "the left edge")
        #expect(!area.contains(HotspotPoint(x: 1.0001, y: 0.75)))
        let diagonal = HotspotArea.polygon([HotspotPoint(x: 0, y: 0), HotspotPoint(x: 1, y: 0), HotspotPoint(x: 0, y: 1)])
        #expect(diagonal.contains(HotspotPoint(x: 0.5, y: 0.5)), "on the slanted edge")
        #expect(!diagonal.contains(HotspotPoint(x: 0.5, y: 0.5001)))
    }

    @Test func aPlaceIsFoundInAnyOfItsAreas() throws {
        let hotspot = try Self.hotspot()
        #expect(hotspot.spot(at: HotspotPoint(x: 0.5, y: 0.35)) == 0)
        #expect(hotspot.spot(at: HotspotPoint(x: 0.15, y: 0.45)) == 1)
        #expect(hotspot.spot(at: HotspotPoint(x: 0.85, y: 0.45)) == 1)
        #expect(hotspot.spot(at: HotspotPoint(x: 0.5, y: 0.8)) == nil)
    }

    // MARK: Scoring

    @Test func onePlaceIsRightOrWrongWithNoPointsLine() throws {
        let body = QuestionBody.hotspot(try Self.hotspot("[\(Self.forehead)]"))
        let right = try Scoring.score(body, response: .hotspot(marks: [HotspotPoint(x: 0.55, y: 0.36)]))
        #expect(right == Score(points: 1, maxPoints: 1, status: .correct, answered: true))
        let wrong = try Scoring.score(body, response: .hotspot(marks: [HotspotPoint(x: 0.64, y: 0.59)]))
        #expect(wrong == Score(points: 0, maxPoints: 1, status: .incorrect, answered: true))
        #expect(right.pointsText(for: .hotspot) == nil)
        #expect(right.ruleText(for: .hotspot) == nil)
        let feedback = Feedback(phone: wrong, type: .hotspot)
        #expect(feedback.label == "Not correct" && feedback.pointsText == nil && feedback.ruleText == nil)
    }

    @Test func severalPlacesEarnAPointEachWithNoMinusPoints() throws {
        let body = QuestionBody.hotspot(try Self.hotspot())
        let forehead = HotspotPoint(x: 0.5, y: 0.35)
        let temple = HotspotPoint(x: 0.85, y: 0.45)
        let cheek = HotspotPoint(x: 0.64, y: 0.59)
        #expect(try Scoring.score(body, response: nil) == Score(points: 0, maxPoints: 2, status: .incorrect, answered: false))
        #expect(try Scoring.score(body, response: .hotspot(marks: [temple, forehead])).status == .correct)
        let some = try Scoring.score(body, response: .hotspot(marks: [forehead, cheek]))
        #expect(some == Score(points: 1, maxPoints: 2, status: .partial, answered: true))
        #expect(some.pointsText(for: .hotspot) == "1 of 2 points")
        #expect(some.ruleText(for: .hotspot) == "+1 for each place found")
        #expect(try Scoring.score(body, response: .hotspot(marks: [cheek, cheek])).status == .incorrect)
        #expect(try Scoring.score(body, response: .hotspot(marks: [])).points == 0)
    }

    @Test func aPlaceCountsOnceAndOnlyAsManyMarksAsPlacesCount() throws {
        let body = QuestionBody.hotspot(try Self.hotspot())
        let left = HotspotPoint(x: 0.15, y: 0.45)
        let right = HotspotPoint(x: 0.85, y: 0.45)
        let forehead = HotspotPoint(x: 0.5, y: 0.35)
        #expect(try Scoring.score(body, response: .hotspot(marks: [left, right])).points == 1, "both temples are one place")
        #expect(try Scoring.score(body, response: .hotspot(marks: [left, right, forehead])).points == 1, "a third mark is not counted")
    }

    @Test func anAnswerOfAnotherFormatThrows() throws {
        let body = QuestionBody.hotspot(try Self.hotspot())
        #expect(throws: ScoringError.self) { try Scoring.score(body, response: .single(choice: 0)) }
        #expect(throws: ScoringError.self) {
            try Scoring.score(.single(options: ScoringTests.options([0], count: 2)), response: .hotspot(marks: []))
        }
    }
}
