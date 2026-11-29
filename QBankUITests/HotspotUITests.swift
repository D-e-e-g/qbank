import XCTest

/// A hot spot question, where she marks places on a picture: one place and then two, the zoomed
/// picture, the reveal, Review, an exam and its result. Invented questions on a face drawn for the
/// tests, through the Debug launch seam. A unit test cannot do this job: it is the real screen that
/// turns a tap at a point on the drawn picture into the mark she sees and the answer that is graded,
/// inline and zoomed, and draws the graded areas over that same picture.
final class HotspotUITests: XCTestCase {
    private static let set = "Head and Neck"
    private static let forehead = CGVector(dx: 0.5, dy: 0.35)
    private static let cheek = CGVector(dx: 0.64, dy: 0.62)
    private static let leftTemple = CGVector(dx: 0.32, dy: 0.44)
    private static let rightTemple = CGVector(dx: 0.675, dy: 0.43)

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
    }

    @MainActor
    func testMarkingOneAndTwoPlacesThenReviewAndExam() throws {
        try skipOnIPad()
        let app = launch("hotspot")
        practice(app, wide: false)
        review(app)
        exam(app, wide: false)
    }

    @MainActor
    func testThePictureKeepsItsOwnSizeOnIPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the picture's own size in the reading column is the iPad layout")
        let app = launch("hotspot")
        practice(app, wide: true)
        exam(app, wide: true)
    }

    /// A free account's bank is on the phone: with no network it checks a hot spot file as the server
    /// does, refusing a place past the picture's edge, imports a good one, and grades the marks itself:
    /// two marks in one place find it once, and the second shows as not right, so the marks, the notes
    /// and the points agree.
    @MainActor
    func testThePhonesOwnBankChecksAndGradesAHotSpotWithNoNetwork() throws {
        try skipOnIPad()
        let app = launch("free-new-bank", online: false)
        XCTAssertTrue(app.buttons["home.add"].appears(timeout: 10))
        app.buttons["home.add"].tap()
        chooseFromMenu(menuItem(app, "home.add.topic", "New study topic"))
        let name = app.textFields["newTopic.name"]
        XCTAssertTrue(name.appears(timeout: 5))
        name.typeText(Self.topic)
        tapWhenStill(app.buttons["newTopic.save"])
        XCTAssertTrue(app.navigationBars[Self.topic].appears(timeout: 10))

        openImport(app)
        paste(Self.boxes(darkBoxX: 0.95), in: app)
        tapVisible(app.buttons["import.check"], in: app)
        XCTAssertTrue(app.descendants(matching: .any)["import.errors"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["Question 1 (H1): spot 2 area 1 must lie inside the picture, from 0 to 1 across and down"].exists)
        XCTAssertFalse(app.buttons["import.commit"].exists, "a place past the picture's edge cannot be imported")
        attach(app, "hotspot free bank, import refused")
        goBack(app, from: "Import")

        openImport(app)
        paste(Self.boxes(darkBoxX: 0.6), in: app)
        tapVisible(app.buttons["import.check"], in: app)
        let ready = app.descendants(matching: .any)["import.ready"]
        XCTAssertTrue(ready.appears(timeout: 5))
        XCTAssertTrue(ready.label.hasPrefix("Ready: 1 question"), ready.label)
        tapVisible(app.buttons["import.commit"], in: app)
        XCTAssertTrue(app.staticTexts["import.done.title"].appears(timeout: 5))
        app.buttons["import.done.open"].tap()
        XCTAssertTrue(app.navigationBars["Unsorted"].appears(timeout: 5))

        let set = app.buttons["course.set.Invented Two Boxes"]
        tapVisible(set, in: app)
        XCTAssertTrue(app.buttons["practice.close"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["practice.meta"].label.hasPrefix("Hot spot"))
        let picture = app.descendants(matching: .any)["practice.hotspot.picture"]
        revealDrawn(picture, in: app)
        XCTAssertEqual(picture.frame.width, 200, accuracy: 1, "the drawing keeps its own width")
        XCTAssertEqual(picture.frame.height, 100, accuracy: 1, "and its own shape")
        // Both marks in the light box, 40 points apart: out of reach of each other.
        tap(picture, at: CGVector(dx: 0.15, dy: 0.5))
        tap(picture, at: CGVector(dx: 0.35, dy: 0.5))
        app.buttons["practice.check"].tap()
        let feedback = app.descendants(matching: .any)["practice.feedback"]
        XCTAssertTrue(feedback.appears(timeout: 5))
        XCTAssertTrue(feedback.label.contains("Partly correct"), feedback.label)
        XCTAssertTrue(feedback.label.contains("1 of 2 points"), feedback.label)
        XCTAssertTrue(feedback.label.contains("+1 for each place found"), feedback.label)
        let notes = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'practice.hotspot.note.'"))
        for (title, tag) in [("The light box", "Mark 1 - Correct"), ("Mark 2", "Same place as mark 1, no extra point"), ("The dark box", "Missed")] {
            let note = notes.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, tag)).firstMatch
            XCTAssertTrue(note.appears(timeout: 5), "\(title): \(tag)")
        }
        XCTAssertEqual(app.descendants(matching: .any)["practice.hotspot.mark.0"].label, "Mark 1, right: The light box")
        XCTAssertEqual(app.descendants(matching: .any)["practice.hotspot.mark.1"].label, "Mark 2, same place as mark 1, no extra point")
        attach(app, "hotspot free bank, graded on the phone")
        app.buttons["practice.next"].tap()
        XCTAssertTrue(app.staticTexts["result.title"].appears(timeout: 5))
        app.buttons["result.done"].tap()
        XCTAssertTrue(app.navigationBars["Unsorted"].appears(timeout: 5))
        // Partly right is answered but not fully right.
        waitForLabel(set, containing: "Done today · 0 of 1 fully right")
    }

    // MARK: Practice

    @MainActor
    private func practice(_ app: XCUIApplication, wide: Bool) {
        openSet(app)
        let counter = app.staticTexts["practice.count"]
        XCTAssertTrue(counter.label.hasPrefix("1 of 2"), counter.label)
        XCTAssertTrue(app.staticTexts["practice.meta"].label.hasPrefix("Hot spot"))
        let check = app.buttons["practice.check"]
        let status = app.staticTexts["practice.hotspot.status"]
        let picture = app.descendants(matching: .any)["practice.hotspot.picture"]
        revealDrawn(picture, in: app)
        XCTAssertEqual(status.label, "Tap the picture to place your mark.")
        XCTAssertFalse(check.isEnabled, "no mark yet")
        XCTAssertEqual(app.staticTexts["practice.hotspot.credit"].label, "Drawn for this set")
        if wide {
            // The drawing is 300 points wide and keeps that size in the 720-point column.
            XCTAssertEqual(picture.frame.width, 300, accuracy: 1)
            XCTAssertEqual(picture.frame.height, 300, accuracy: 1)
        } else {
            XCTAssertEqual(picture.frame.width, picture.frame.height, accuracy: 1, "the square drawing stays square")
        }

        // One place: a tap places the mark, another moves it.
        tap(picture, at: Self.cheek)
        XCTAssertEqual(status.label, "Mark placed. Tap to move it.")
        XCTAssertTrue(check.isEnabled)
        let mark = app.descendants(matching: .any)["practice.hotspot.mark.0"]
        XCTAssertTrue(mark.exists)
        XCTAssertEqual(mark.label, "Your mark")
        XCTAssertEqual(mark.value as? String, "64% across, 62% down")
        expectMark(mark, on: picture, at: Self.cheek)
        attach(app, wide ? "hotspot iPad, one mark" : "hotspot iPhone, one mark")
        tap(picture, at: Self.forehead)
        XCTAssertEqual(mark.value as? String, "50% across, 35% down")
        expectMark(mark, on: picture, at: Self.forehead)

        // Zoom in: the same picture full screen, where a tap moves the mark too.
        app.buttons["practice.hotspot.zoom"].tap()
        let zoomed = app.descendants(matching: .any)["hotspotZoom.picture"]
        XCTAssertTrue(zoomed.appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["Place your mark"].exists)
        tap(zoomed, at: CGVector(dx: 0.5, dy: 0.5))
        attach(app, wide ? "hotspot iPad, zoomed" : "hotspot iPhone, zoomed")
        app.buttons["hotspotZoom.done"].tap()
        XCTAssertTrue(zoomed.disappears(timeout: 5))
        XCTAssertNotEqual(mark.value as? String, "50% across, 35% down", "the zoomed tap moved the mark")
        tap(picture, at: Self.forehead)
        XCTAssertEqual(mark.value as? String, "50% across, 35% down")

        check.tap()
        let feedback = app.descendants(matching: .any)["practice.feedback"]
        XCTAssertTrue(feedback.appears(timeout: 5))
        XCTAssertTrue(feedback.label.contains("Correct"), feedback.label)
        XCTAssertFalse(feedback.label.contains("points"), "one place is right or wrong, with no points line: \(feedback.label)")
        XCTAssertEqual(mark.label, "Your mark, right: Center of the forehead")
        let note = app.descendants(matching: .any)["practice.hotspot.note.0"]
        reveal(note, in: app)
        XCTAssertTrue(note.label.contains("Center of the forehead"), note.label)
        XCTAssertTrue(note.label.contains("Your mark - Correct"), note.label)
        XCTAssertTrue(note.label.contains("slid toward the hairline"), note.label)
        XCTAssertTrue(app.descendants(matching: .any)["practice.hotspot.legend"].exists)
        attach(app, wide ? "hotspot iPad, one place revealed" : "hotspot iPhone, one place revealed")
        app.buttons["practice.next"].tap()

        // Two places: each tap places the next numbered mark, a tap on a mark picks it up.
        XCTAssertTrue(counter.label.hasPrefix("2 of 2"), counter.label)
        revealDrawn(picture, in: app)
        XCTAssertEqual(status.label, "Tap the picture to place 2 marks.")
        tap(picture, at: Self.leftTemple)
        XCTAssertEqual(status.label, "1 of 2 marks placed")
        XCTAssertFalse(check.isEnabled, "one place still has no mark")
        tap(picture, at: Self.rightTemple)
        XCTAssertEqual(status.label, "2 of 2 marks placed. Tap a mark to pick it up.")
        XCTAssertTrue(check.isEnabled)
        let second = app.descendants(matching: .any)["practice.hotspot.mark.1"]
        XCTAssertEqual(second.label, "Mark 2")
        tap(picture, at: Self.cheek)
        XCTAssertEqual(second.value as? String, "68% across, 43% down", "with every mark placed, a tap elsewhere does nothing")
        tap(picture, at: Self.rightTemple)
        XCTAssertEqual(status.label, "1 of 2 marks placed", "a tap on a mark picks it up")
        XCTAssertFalse(second.exists)
        tap(picture, at: Self.cheek)
        XCTAssertEqual(second.value as? String, "64% across, 62% down", "the next tap gives the mark its number back")
        attach(app, wide ? "hotspot iPad, two marks" : "hotspot iPhone, two marks")
        app.buttons["practice.hotspot.clear"].tap()
        XCTAssertEqual(status.label, "Tap the picture to place 2 marks.")
        markLeftTempleAndCheek(app)

        check.tap()
        XCTAssertTrue(feedback.appears(timeout: 5))
        XCTAssertTrue(feedback.label.contains("Partly correct"), feedback.label)
        XCTAssertTrue(feedback.label.contains("1 of 2 points"), feedback.label)
        XCTAssertTrue(feedback.label.contains("+1 for each place found"), feedback.label)
        expectTwoPlaceNotes(app)
        let first = app.descendants(matching: .any)["practice.hotspot.mark.0"]
        XCTAssertTrue(first.label.hasSuffix("right: Temple, left of the picture"), first.label)
        XCTAssertEqual(second.label, "Mark 2, not on a right place")
        if wide {
            // The legend fits on one line in the wide column, level with Zoom in.
            let legend = app.descendants(matching: .any)["practice.hotspot.legend"]
            XCTAssertLessThan(legend.frame.height, 30, "one line")
            XCTAssertEqual(legend.frame.midY, app.buttons["practice.hotspot.zoom"].frame.midY, accuracy: 2)
        }
        attach(app, wide ? "hotspot iPad, two places revealed" : "hotspot iPhone, two places revealed")
        app.buttons["practice.hotspot.zoom"].tap()
        XCTAssertTrue(app.staticTexts["Your marks and the right places"].appears(timeout: 5))
        attach(app, wide ? "hotspot iPad, revealed zoomed" : "hotspot iPhone, revealed zoomed")
        app.buttons["hotspotZoom.done"].tap()
        app.buttons["practice.next"].tap()
        XCTAssertTrue(app.staticTexts["result.title"].appears(timeout: 5))
        app.buttons["result.done"].tap()
        XCTAssertTrue(app.navigationBars["Weeks 1-3"].appears(timeout: 5))
        goBack(app, from: "Weeks 1-3")
    }

    // MARK: Review

    @MainActor
    private func review(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 5))
        app.buttons["course.tile.review"].tap()
        XCTAssertTrue(app.navigationBars["Review"].appears(timeout: 5))
        let row = app.buttons["review.question.\(FakeHotspot.setID)-q1"]
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains("Hot spot"), row.label)
        tapVisible(row, in: app)
        XCTAssertTrue(app.buttons["practice.close"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["practice.meta"].label.hasPrefix("Hot spot"))
        XCTAssertFalse(app.buttons["practice.check"].isEnabled, "Review opens the question to answer again")
        let picture = app.descendants(matching: .any)["practice.hotspot.picture"]
        revealDrawn(picture, in: app)
        tap(picture, at: Self.leftTemple)
        tap(picture, at: Self.rightTemple)
        app.buttons["practice.check"].tap()
        let feedback = app.descendants(matching: .any)["practice.feedback"]
        XCTAssertTrue(feedback.appears(timeout: 5))
        XCTAssertTrue(feedback.label.contains("Correct"), feedback.label)
        XCTAssertTrue(feedback.label.contains("2 of 2 points"), feedback.label)
        attach(app, "hotspot iPhone, review")
        app.buttons["practice.next"].tap()
        XCTAssertTrue(app.staticTexts["result.title"].appears(timeout: 5))
        app.buttons["result.done"].tap()
        XCTAssertTrue(app.navigationBars["Review"].appears(timeout: 5))
        goBack(app, from: "Review")
    }

    // MARK: Exam

    @MainActor
    private func exam(_ app: XCUIApplication, wide: Bool) {
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 5))
        app.buttons["course.tile.exam"].tap()
        XCTAssertTrue(app.navigationBars["Exam"].appears(timeout: 5))
        tapVisible(app.buttons["exam.folder.Weeks 1-3"], in: app)
        let start = app.buttons["exam.start"]
        reveal(start, in: app)
        let enabled = NSPredicate(format: "isEnabled == true")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: enabled, evaluatedWith: start)], timeout: 10), .completed)
        start.tap()
        XCTAssertTrue(app.buttons["exam.end"].appears(timeout: 10))
        let submit = app.buttons["exam.submit"]
        let picture = app.descendants(matching: .any)["practice.hotspot.picture"]
        for _ in 0..<2 {
            XCTAssertTrue(app.staticTexts["practice.meta"].label.hasPrefix("Hot spot"))
            XCTAssertFalse(submit.isEnabled, "no mark yet")
            revealDrawn(picture, in: app)
            XCTAssertFalse(app.descendants(matching: .any)["practice.feedback"].exists, "no verdict until the end")
            if app.staticTexts["practice.hotspot.status"].label == "Tap the picture to place your mark." {
                tap(picture, at: Self.cheek)
            } else {
                markLeftTempleAndCheek(app)
            }
            attach(app, wide ? "hotspot iPad, exam" : "hotspot iPhone, exam")
            XCTAssertTrue(submit.isEnabled)
            submit.tap()
        }
        XCTAssertTrue(app.staticTexts["examResult.title"].appears(timeout: 10))
        for number in 1...2 {
            let question = app.buttons["examResult.question.\(number)"]
            reveal(question, in: app)
            XCTAssertTrue(question.label.contains("Hot spot"), question.label)
            tapVisible(question, in: app)
            XCTAssertEqual(question.value as? String, "Expanded")
        }
        let marks = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'practice.hotspot.mark.'"))
        XCTAssertEqual(marks.count, 3, "the result shows her three marks")
        expectTwoPlaceNotes(app)
        attach(app, wide ? "hotspot iPad, exam result" : "hotspot iPhone, exam result")
    }

    // MARK: Helpers

    private static let topic = "Invented Picture Notes"

    /// A one-question file whose picture is two boxes drawn for the test, the dark one's area at `darkBoxX`.
    private static func boxes(darkBoxX: Double) -> String {
        let svg =
            #"<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 200 100\"><rect width=\"200\" height=\"100\" fill=\"white\"/>"#
            + #"<rect x=\"20\" y=\"20\" width=\"60\" height=\"60\" fill=\"silver\"/><rect x=\"120\" y=\"20\" width=\"60\" height=\"60\" fill=\"gray\"/></svg>"#
        let spots =
            #"[{"label":"The light box","areas":[{"shape":"rect","x":0.1,"y":0.2,"w":0.3,"h":0.6}],"why":"Invented."},"#
            + #"{"label":"The dark box","areas":[{"shape":"rect","x":\#(darkBoxX),"y":0.2,"w":0.3,"h":0.6}],"why":"Invented too."}]"#
        return #"{"title":"Invented Two Boxes","questions":[{"id":"H1","type":"hotspot","topic":"Invented drawing","stem":"An invented drawing of two boxes.","#
            + #""ask":"Tap the two boxes.","picture":{"svg":"\#(svg)","alt":"An invented drawing of a light box and a dark box"},"spots":\#(spots),"#
            + #""rationale":"Invented.","takeaway":"Invented."}]}"#
    }

    @MainActor
    private func openImport(_ app: XCUIApplication) {
        openTab(app, "Add")
        XCTAssertTrue(app.navigationBars["Add questions"].appears(timeout: 5))
        app.buttons["add.import"].tap()
        XCTAssertTrue(app.navigationBars["Import"].appears(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["import.offline"].exists, "import does not wait for a connection")
        waitForLabel(app.buttons["import.course"], containing: Self.topic)
    }

    @MainActor
    private func markLeftTempleAndCheek(_ app: XCUIApplication) {
        let picture = app.descendants(matching: .any)["practice.hotspot.picture"]
        revealDrawn(picture, in: app)
        tap(picture, at: Self.leftTemple)
        tap(picture, at: Self.cheek)
        XCTAssertEqual(app.staticTexts["practice.hotspot.status"].label, "2 of 2 marks placed. Tap a mark to pick it up.")
    }

    /// Mark 1 found the left temple, mark 2 is on the cheek, and the right temple was missed.
    @MainActor
    private func expectTwoPlaceNotes(_ app: XCUIApplication) {
        let expected = [
            ("Temple, left of the picture", "Mark 1 - Correct"),
            ("Mark 2", "Not on a right place"),
            ("Temple, right of the picture", "Missed"),
        ]
        let notes = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'practice.hotspot.note.'"))
        for (title, tag) in expected {
            let note = notes.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, tag)).firstMatch
            XCTAssertTrue(note.appears(timeout: 5), "\(title): \(tag)")
        }
    }

    @MainActor
    private func openSet(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))
        openFolder(app, "Weeks 1-3")
        let set = app.buttons["course.set.\(Self.set)"]
        XCTAssertTrue(set.appears(timeout: 5))
        tapVisible(set, in: app)
        XCTAssertTrue(app.buttons["practice.close"].appears(timeout: 5))
    }

    /// Scrolls the picture into view and waits until it is drawn: a mark is placed only on the
    /// picture she sees.
    @MainActor
    private func revealDrawn(_ picture: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        reveal(picture, in: app)
        let drawing = app.descendants(matching: .any)["practice.hotspot.drawing"]
        XCTAssertTrue(drawing.disappears(timeout: 15), "the picture is drawn", file: file, line: line)
    }

    /// A tap at a point of the picture, in fractions of its width and height.
    @MainActor
    private func tap(_ picture: XCUIElement, at point: CGVector) {
        picture.coordinate(withNormalizedOffset: point).tap()
    }

    /// The mark's ring is centered on the point she tapped.
    @MainActor
    private func expectMark(_ mark: XCUIElement, on picture: XCUIElement, at point: CGVector, file: StaticString = #filePath, line: UInt = #line) {
        let frame = picture.frame
        XCTAssertEqual(mark.frame.midX, frame.minX + point.dx * frame.width, accuracy: 1.5, file: file, line: line)
        XCTAssertEqual(mark.frame.midY, frame.minY + point.dy * frame.height, accuracy: 1.5, file: file, line: line)
    }
}

/// The ids of the invented hot spot set, as the Debug fakes name it.
private enum FakeHotspot {
    static let setID = "face-v1"
}
