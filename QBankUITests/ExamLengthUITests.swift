import XCTest

/// The exam's length on Exam setup: 20, 40, 60 or All, at 1.5 minutes a question. The summary under
/// the control follows the length chosen, the exam starts at it, and without a connection the phone
/// draws it the same way. NURS 310's Weeks 1-3 hold 17, 26 and 31 questions: 74 in all.
final class ExamLengthUITests: XCTestCase {
    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
    }

    @MainActor
    private func openExamSetup(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))
        tapVisible(app.buttons["course.tile.exam"], in: app)
        XCTAssertTrue(app.navigationBars["Exam"].appears(timeout: 5))
    }

    @MainActor
    private func segment(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any)["exam.length"].buttons[label]
    }

    /// Chooses a length and waits for the summary to read `count` in `minutes`.
    @MainActor
    private func choose(_ label: String, in app: XCUIApplication, expecting count: String, in minutes: String) {
        let button = segment(app, label)
        reveal(button, in: app)
        button.tap()
        waitForSelected(button)
        let summary = app.descendants(matching: .any)["exam.summary.count"]
        waitForLabel(summary, containing: count)
        XCTAssertTrue(summary.label.contains(minutes), summary.label)
    }

    @MainActor
    func testEachLengthSetsTheSummaryAndTheExamStartsAtIt() throws {
        let app = launch("signed-in")
        openExamSetup(app)
        let control = app.descendants(matching: .any)["exam.length"]
        XCTAssertTrue(control.appears(timeout: 10))
        XCTAssertEqual(control.buttons.allElementsBoundByIndex.map(\.label), ["20", "40", "60", "All"], "in the order the rules offer them")
        XCTAssertTrue(segment(app, "40").isSelected, "40 until she chooses")

        // Week 1 alone holds 17: fewer than 20, so all of them.
        tapVisible(app.buttons["exam.folder.Week 1"], in: app)
        choose("20", in: app, expecting: "17 questions", in: "25.5 minutes")
        let split = app.descendants(matching: .any)["exam.summary.split"]
        XCTAssertTrue(split.label.contains("Fewer than 20, so it’s all of them at 1.5 minutes each."), split.label)

        tapVisible(app.buttons["exam.folder.Week 2"], in: app)
        tapVisible(app.buttons["exam.folder.Week 3"], in: app)
        let summary = app.descendants(matching: .any)["exam.summary.count"]
        waitForLabel(summary, containing: "20 questions")
        XCTAssertTrue(summary.label.contains("30 minutes"), summary.label)
        attachLooks(app, "exam setup, 20 questions")
        choose("40", in: app, expecting: "40 questions", in: "60 minutes")
        choose("60", in: app, expecting: "60 questions", in: "90 minutes")
        attachLooks(app, "exam setup, 60 questions")
        choose("All", in: app, expecting: "74 questions", in: "111 minutes")
        waitForLabel(split, containing: "All of them at 1.5 minutes each.")
        attachLooks(app, "exam setup, all questions")

        choose("60", in: app, expecting: "60 questions", in: "90 minutes")
        let start = app.buttons["exam.start"]
        reveal(start, in: app)
        start.tap()
        XCTAssertTrue(app.buttons["exam.end"].appears(timeout: 10), "the exam opens")
        let count = app.staticTexts["practice.count"]
        XCTAssertTrue(count.label.contains("of 60"), count.label)
        attach(app, "an exam of 60")
    }

    /// Without signal the plan and the draw are the phone's, by the rules saved with the course.
    @MainActor
    func testWithoutSignalThePhoneDrawsTheLengthChosen() throws {
        try skipOnIPad()
        let app = launch("signed-in")
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))
        app.tabBars.buttons["Settings"].tap()
        let savedRow = app.buttons["settings.savedForOffline"]
        reveal(savedRow, in: app)
        waitForLabel(savedRow, containing: "2 courses · updated ")
        app.tabBars.buttons["Home"].tap()

        setNetwork(online: false)
        XCTAssertTrue(app.descendants(matching: .any)["course.offline"].appears(timeout: 10))
        tapVisible(app.buttons["course.tile.exam"], in: app)
        XCTAssertTrue(app.descendants(matching: .any)["exam.onPhone"].appears(timeout: 5))
        for week in ["Week 1", "Week 2", "Week 3"] {
            tapVisible(app.buttons["exam.folder.\(week)"], in: app)
        }
        let summary = app.descendants(matching: .any)["exam.summary.count"]
        waitForLabel(summary, containing: "40 questions")
        choose("20", in: app, expecting: "20 questions", in: "30 minutes")
        choose("All", in: app, expecting: "74 questions", in: "111 minutes")
        attachLooks(app, "exam setup without signal, all questions")

        let start = app.buttons["exam.start"]
        reveal(start, in: app)
        start.tap()
        XCTAssertTrue(app.buttons["exam.end"].appears(timeout: 10), "the exam runs on the phone")
        let count = app.staticTexts["practice.count"]
        XCTAssertTrue(count.label.contains("of 74"), count.label)
    }

    /// At the largest text the four lengths stay on one row, each one a tap target of its own.
    @MainActor
    func testTheLengthsStayReadableAtTheLargestText() throws {
        let app = launch("signed-in", largestText: true)
        openExamSetup(app)
        tapVisible(app.buttons["exam.folder.Week 3"], in: app)
        let all = segment(app, "All")
        reveal(all, in: app)
        all.tap()
        waitForSelected(all)
        waitForLabel(app.descendants(matching: .any)["exam.summary.count"], containing: "31 questions")
        let frames = ["20", "40", "60", "All"].map { segment(app, $0).frame }
        XCTAssertEqual(Set(frames.map { Int($0.midY) }).count, 1, "one row")
        XCTAssertTrue(frames.allSatisfy { $0.height >= 44 && $0.width >= 44 }, "\(frames)")
        attachLooks(app, "exam length at the largest text")
    }
}
