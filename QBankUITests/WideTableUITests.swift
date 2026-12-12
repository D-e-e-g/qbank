import XCTest

/// A table of five columns of words, wider than the reading column on iPhone and on iPad, through
/// the Debug launch seam's `wide-table` scenario. Invented questions only.
final class WideTableUITests: XCTestCase {
    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    /// A finger's quick sideways swipe across a cell's words scrolls the table and marks nothing.
    @MainActor
    func testASidewaysSwipeOnWordsScrollsTheTable() throws {
        let app = launch("wide-table")
        openSet(app)
        let cell = app.staticTexts["Opioid pain reliever"]
        reveal(cell, in: app)
        waitUntilStill(cell)
        let last = app.staticTexts["What the nurse watches"]
        XCTAssertGreaterThan(last.frame.maxX, app.staticTexts["practice.stem"].frame.maxX, "the table runs past the reading column")
        attach(app, "wide table, before the swipe")
        let left = cell.frame.minX

        swipe(from: point(cell, cell.frame.width - 8, line: cell.frame.height / 2), to: point(cell, -200, line: cell.frame.height / 2))
        waitUntilStill(cell)
        attach(app, "wide table, after a sideways swipe on words")
        XCTAssertLessThan(cell.frame.minX, left - 60, "the table did not scroll sideways")
        expectNoMarks(cell)
    }

    /// A finger marks a cell's words by touch and hold, then along them, and the table stays.
    @MainActor
    func testTouchAndHoldMarksACellsWords() throws {
        let app = launch("wide-table")
        openSet(app)
        let cell = app.staticTexts["Opioid pain reliever"]
        reveal(cell, in: app)
        waitUntilStill(cell)
        let left = cell.frame.minX
        let top = cell.frame.minY

        let line = cell.frame.height / 2
        point(cell, 4, line: line)
            .press(forDuration: 0.8, thenDragTo: point(cell, cell.frame.width - 4, line: line), withVelocity: 300, thenHoldForDuration: 0.1)
        waitForLabel(cell, valueContaining: "Yellow highlight: Opioid pain reliever")
        waitUntilStill(cell)
        XCTAssertEqual(cell.frame.minX, left, accuracy: 1, "marking does not scroll the table")
        XCTAssertEqual(cell.frame.minY, top, accuracy: 1, "marking does not scroll the page")
        attach(app, "wide table, cell marked by touch and hold")
    }

    // MARK: Helpers

    @MainActor
    private func openSet(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))
        openFolder(app, "Weeks 1-3")
        let set = app.buttons["course.set.Pain Medicines Compared"]
        XCTAssertTrue(set.appears(timeout: 5))
        tapVisible(set, in: app)
        XCTAssertTrue(app.buttons["practice.close"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["practice.stem"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["practice.pen"].appears(timeout: 5))
    }

    /// A point so far in from the element's leading edge and down from its top.
    @MainActor
    private func point(_ element: XCUIElement, _ x: CGFloat, line y: CGFloat) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// A finger's swipe with no hold: down, straight across, and up.
    @MainActor
    private func swipe(from start: XCUICoordinate, to end: XCUICoordinate) {
        start.press(forDuration: 0.02, thenDragTo: end, withVelocity: 500, thenHoldForDuration: 0.1)
    }

    @MainActor
    private func expectNoMarks(_ element: XCUIElement) {
        let clean = NSPredicate(format: "NOT (value CONTAINS %@)", "highlight")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: clean, evaluatedWith: element)], timeout: 5), .completed, "marked: \(element.value ?? "")")
    }
}
