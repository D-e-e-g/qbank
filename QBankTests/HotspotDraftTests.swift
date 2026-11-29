import QBankKit
import Testing
@testable import QBank

/// Her marks on a hot spot picture before Check answer, and what the reveal says of them after.
/// Invented questions only.
struct HotspotDraftTests {
    private static let picture = HotspotPicture(source: .svg(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>"#), alt: "A square")

    /// Two places: a left box and a right oval.
    private static let two = Hotspot(
        picture: picture,
        spots: [
            HotspotSpot(label: "Left", areas: [.rect(x: 0.1, y: 0.1, w: 0.2, h: 0.2)], why: "Left why"),
            HotspotSpot(label: "Right", areas: [.ellipse(x: 0.7, y: 0.5, rx: 0.1, ry: 0.1)]),
        ]
    )
    private static let one = Hotspot(picture: picture, spots: [HotspotSpot(label: "Middle", areas: [.rect(x: 0.4, y: 0.4, w: 0.2, h: 0.2)], why: "Middle why")])

    private static let left = HotspotPoint(x: 0.2, y: 0.2)
    private static let right = HotspotPoint(x: 0.7, y: 0.5)
    private static let nowhere = HotspotPoint(x: 0.9, y: 0.9)

    @Test func startsWithOneEmptySlotForEachPlaceAndChecksOnlyWhenEveryOneHasAMark() {
        let draft = AnswerDraft(body: .hotspot(Self.two), layout: .plain)
        #expect(draft == .hotspot([nil, nil]))
        #expect(draft.response == nil)
        #expect(AnswerDraft.hotspot([Self.left, nil]).response == nil)
        #expect(AnswerDraft.hotspot([Self.left, Self.right]).response == .hotspot(marks: [Self.left, Self.right]))
    }

    @Test func aSavedAnswerFillsTheSlotsInOrderAndNeverMoreThanThePlaces() {
        let body = QuestionBody.hotspot(Self.two)
        #expect(AnswerDraft(response: .hotspot(marks: [Self.right, Self.left]), body: body) == .hotspot([Self.right, Self.left]))
        #expect(AnswerDraft(response: .hotspot(marks: [Self.right]), body: body) == .hotspot([Self.right, nil]))
        #expect(AnswerDraft(response: .hotspot(marks: [Self.right, Self.left, Self.nowhere]), body: body) == .hotspot([Self.right, Self.left]))
    }

    @Test func withOnePlaceEveryTapMovesTheMark() {
        var draft = AnswerDraft.hotspot([nil])
        draft = draft.tapping(HotspotPoint(x: 0.25, y: 0.75), onMark: nil)
        #expect(draft == .hotspot([HotspotPoint(x: 0.25, y: 0.75)]))
        draft = draft.tapping(HotspotPoint(x: 0.5, y: 0.5), onMark: 0)
        #expect(draft == .hotspot([HotspotPoint(x: 0.5, y: 0.5)]), "a tap on the mark itself moves it too")
    }

    @Test func withSeveralPlacesATapFillsTheNextSlotAndATapOnAMarkPicksItUp() {
        var draft = AnswerDraft.hotspot([nil, nil])
        draft = draft.tapping(Self.left, onMark: nil)
        draft = draft.tapping(Self.right, onMark: nil)
        #expect(draft == .hotspot([Self.left, Self.right]))
        #expect(draft.tapping(Self.nowhere, onMark: nil) == draft, "with every place marked, a tap elsewhere does nothing")
        draft = draft.tapping(Self.left, onMark: 0)
        #expect(draft == .hotspot([nil, Self.right]))
        draft = draft.tapping(Self.nowhere, onMark: nil)
        #expect(draft == .hotspot([Self.nowhere, Self.right]), "the next tap fills the slot picked up, keeping the numbers")
        #expect(draft.clearingMarks() == .hotspot([nil, nil]))
    }

    @Test func aMarkStaysOnThePictureRoundedAsItIsSent() {
        let draft = AnswerDraft.hotspot([nil]).tapping(HotspotPoint(x: -0.2, y: 0.123_456), onMark: nil)
        #expect(draft == .hotspot([HotspotPoint(x: 0, y: 0.1235)]))
        #expect(draft.movingMark(0, dx: -0.02, dy: 2) == .hotspot([HotspotPoint(x: 0, y: 1)]))
        #expect(AnswerDraft.hotspot([nil]).movingMark(0, dx: 0.02, dy: 0) == .hotspot([nil]), "an empty slot has nothing to move")
        #expect(HotspotPoint(x: 0.6449, y: 0.585).spoken == "64% across, 59% down")
    }

    @Test func voiceOverPlacesTheNextMarkInTheMiddle() {
        #expect(AnswerDraft.hotspot([Self.left, nil]).placingMarkInTheMiddle() == .hotspot([Self.left, HotspotPoint(x: 0.5, y: 0.5)]))
        #expect(AnswerDraft.hotspot([Self.left]).placingMarkInTheMiddle() == .hotspot([Self.left]))
    }

    @Test func theLineUnderThePictureSaysWhatATapDoesNow() {
        #expect(HotspotAnswer.status([nil]) == "Tap the picture to place your mark.")
        #expect(HotspotAnswer.status([Self.left]) == "Mark placed. Tap to move it.")
        #expect(HotspotAnswer.status([nil, nil, nil]) == "Tap the picture to place 3 marks.")
        #expect(HotspotAnswer.status([Self.left, nil, nil]) == "1 of 3 marks placed")
        #expect(HotspotAnswer.status([Self.left, Self.right]) == "2 of 2 marks placed. Tap a mark to pick it up.")
    }

    // MARK: The reveal

    @Test func aPlaceCountsOnceForTheFirstMarkInIt() {
        let findings = HotspotReveal.findings(Self.two, [Self.left, Self.left, Self.nowhere, nil])
        #expect(findings == [.found(0), .sameAs(0), .nothing, nil])
        #expect(HotspotReveal.foundPlaces(Self.two, [Self.left, Self.left]) == [0])
    }

    @Test func theNotesNameEachMarkInOrderThenEachPlaceMissed() {
        let notes = HotspotReveal.notes(Self.two, [Self.nowhere, Self.left])
        #expect(
            notes == [
                .init(state: .wrong, title: "Mark 1", tag: "Not on a right place", why: nil),
                .init(state: .correct, title: "Left", tag: "Mark 2 - Correct", why: "Left why"),
                .init(state: .missed, title: "Right", tag: "Missed", why: nil),
            ])
        let twice = HotspotReveal.notes(Self.two, [Self.right, Self.right])
        #expect(twice.map(\.tag) == ["Mark 1 - Correct", "Same place as mark 1, no extra point", "Missed"])
    }

    @Test func withOnePlaceAMissNeedsNoNoteOfItsOwn() {
        #expect(HotspotReveal.notes(Self.one, [Self.nowhere]) == [.init(state: .missed, title: "Middle", tag: "Missed", why: "Middle why")])
        #expect(HotspotReveal.notes(Self.one, [HotspotPoint(x: 0.5, y: 0.5)]).map(\.tag) == ["Your mark - Correct"])
    }

    @Test func voiceOverNamesEachMarkAndOnceCheckedWhatItFound() {
        #expect(HotspotReveal.markLabel(0, count: 1, finding: nil, hotspot: Self.one) == "Your mark")
        #expect(HotspotReveal.markLabel(0, count: 1, finding: .found(0), hotspot: Self.one) == "Your mark, right: Middle")
        #expect(HotspotReveal.markLabel(1, count: 2, finding: nil, hotspot: Self.two) == "Mark 2")
        #expect(HotspotReveal.markLabel(1, count: 2, finding: .sameAs(0), hotspot: Self.two) == "Mark 2, same place as mark 1, no extra point")
        #expect(HotspotReveal.markLabel(0, count: 2, finding: .nothing, hotspot: Self.two) == "Mark 1, not on a right place")
    }
}
