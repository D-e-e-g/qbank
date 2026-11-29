import XCTest

/// A set in the bank on this iPhone that holds a question of a format this version does not know, as
/// a bank brought back from QBank Cloud after a newer app or the web wrote one can. A unit test cannot
/// do this job: the bank's own tests show it sends that question as stored, and only the real runner
/// over the bank on the phone shows the set opens, that question shows the update note, and the
/// set's other questions are answered as usual. Invented data only.
final class UnknownFormatUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAPhoneSetWithAnUnknownFormatOpensAndAnswersTheOthers() throws {
        try skipOnIPad()
        let app = launch("free-unknown-format", online: false)
        let card = app.buttons["home.topic.Geography"]
        XCTAssertTrue(card.appears(timeout: 10))
        card.tap()
        XCTAssertTrue(app.navigationBars["Geography"].appears(timeout: 5))
        tapVisible(app.buttons["folder.Unsorted"], in: app)
        let set = app.buttons["course.set.Invented capitals"]
        XCTAssertTrue(set.appears(timeout: 5))
        tapVisible(set, in: app)

        // The first question is answered as usual.
        XCTAssertTrue(app.buttons["practice.close"].appears(timeout: 5), "the set opens")
        XCTAssertTrue(app.staticTexts["practice.count"].label.hasPrefix("1 of 3"))
        tapVisible(app.buttons["practice.option.0"], in: app)
        app.buttons["practice.check"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["practice.feedback"].appears(timeout: 5))
        attach(app, "unknown format, first question answered")
        app.buttons["practice.next"].tap()

        // The second shows the update note and only lets the person go on.
        XCTAssertTrue(app.staticTexts["practice.count"].label.hasPrefix("2 of 3"))
        let note = app.staticTexts[
            "This question is in a format this version of the app cannot show yet. Update QBank to answer it, or answer it on the web."]
        XCTAssertTrue(note.appears(timeout: 5))
        XCTAssertFalse(app.buttons["practice.check"].exists)
        attach(app, "unknown format, the update note")
        app.buttons["practice.next"].tap()

        // The third is answered as usual.
        XCTAssertTrue(app.staticTexts["practice.count"].label.hasPrefix("3 of 3"))
        tapVisible(app.buttons["practice.option.0"], in: app)
        app.buttons["practice.check"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["practice.feedback"].appears(timeout: 5))
        attach(app, "unknown format, third question answered")
        app.buttons["practice.close"].tap()
        waitForLabel(set, containing: "2 of 3 answered")
        attach(app, "unknown format, the set's progress")
    }
}
