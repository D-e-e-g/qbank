import XCTest

/// Slice 1e end to end: the app loses its connection, keeps working from what it saved, keeps the
/// answers on the phone through a relaunch, and sends them when the connection is back. The fake
/// server of the Debug launch seam stands in for QBank, and the test turns its network off and on.
/// Invented courses and accounts only.
final class OfflineUITests: XCTestCase {
    private static let set = "Anxiety, Panic, and Anxiolytics"

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        try skipOnIPad()
    }

    @MainActor
    func testPracticeWithoutSignalThenSendWhenBackOnline() throws {
        let app = launch("signed-in")
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))

        // Online, the app saves both courses with every set, so any set can be practiced offline.
        app.tabBars.buttons["Settings"].tap()
        let savedRow = app.buttons["settings.savedForOffline"]
        reveal(savedRow, in: app)
        waitForLabel(savedRow, containing: "2 courses · updated ")
        attach(app, "1e settings, on this phone")
        savedRow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["savedForOffline.nothingWaiting"].appears(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["savedForOffline.course.NURS 310"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["savedForOffline.course.NURS 220"].exists)
        attach(app, "1e-5 saved for offline, nothing waiting")
        app.tabBars.buttons["Home"].tap()

        // Signal lost: the course shows what is saved on the phone.
        setNetwork(online: false)
        XCTAssertTrue(app.descendants(matching: .any)["course.offline"].appears(timeout: 10))
        XCTAssertTrue(app.staticTexts["No connection"].exists)
        attach(app, "1e course, no connection")

        // A set never opened before opens from the phone and is answered there.
        openFolder(app, "Week 3", on: "Exam 2")
        let set = app.buttons["course.set.\(Self.set)"]
        tapVisible(set, in: app)
        XCTAssertTrue(app.buttons["practice.close"].appears(timeout: 5))
        expectCount(app, "1 of 13")
        tapVisible(app.buttons["practice.option.0"], in: app)
        check(app)
        XCTAssertTrue(feedback(app).label.hasPrefix("Correct"), feedback(app).label)
        XCTAssertTrue(app.descendants(matching: .any)["practice.savedOnPhone"].exists)
        XCTAssertEqual(app.buttons["practice.waiting"].label, "1 waiting to send")
        attach(app, "1e-2 answer saved on the phone")
        next(app)

        expectCount(app, "2 of 13")
        tapVisible(app.buttons["practice.option.1"], in: app)
        check(app)
        XCTAssertTrue(feedback(app).label.hasPrefix("Not correct"), feedback(app).label)
        attach(app, "1e-2 answer saved on the phone, not correct")
        next(app)

        expectCount(app, "3 of 13")
        for option in [0, 1, 3] {
            tapVisible(app.buttons["practice.option.\(option)"], in: app)
        }
        check(app)
        XCTAssertTrue(feedback(app).label.contains("1 of 3 points"), feedback(app).label)
        XCTAssertEqual(app.buttons["practice.waiting"].label, "3 waiting to send")

        // The count opens the list of what waits.
        app.buttons["practice.waiting"].tap()
        let waiting = app.descendants(matching: .any)["savedForOffline.waiting.\(Self.set)"]
        XCTAssertTrue(waiting.appears(timeout: 5))
        XCTAssertTrue(waiting.label.hasPrefix("3 answers, \(Self.set) · answered "), waiting.label)
        attach(app, "1e-5 saved for offline, from the runner")
        app.buttons["savedForOffline.done"].tap()
        XCTAssertTrue(waiting.disappears(timeout: 5))

        // Back in its folder, the set counts her waiting answers, and so does its exam page.
        app.buttons["practice.close"].tap()
        let line = app.buttons["course.set.\(Self.set)"]
        XCTAssertTrue(line.appears(timeout: 5))
        waitForLabel(line, containing: "3 of 13 answered")
        reveal(line, in: app)
        attach(app, "1e folder, waiting answers counted")
        goBack(app, from: "Week 3")
        let week3 = app.buttons["folder.Week 3"]
        XCTAssertTrue(week3.appears(timeout: 5))
        waitForLabel(week3, containing: "3 of 31 answered")
        goBack(app, from: "Exam 2")

        // Exams start and end on the server.
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 5))
        tapVisible(app.buttons["course.tile.exam"], in: app)
        XCTAssertTrue(app.descendants(matching: .any)["exam.needsConnection"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["Exams need a connection"].exists)
        attach(app, "1e-3 exams need a connection")
        goBack(app, from: "Exam")

        // Home says what it shows and what waits.
        app.navigationBars["NURS 310"].buttons["Home"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["home.offline"].appears(timeout: 5))
        let pill = app.buttons["home.waiting"]
        XCTAssertTrue(pill.appears(timeout: 5))
        XCTAssertEqual(pill.label, "3 waiting to send")
        let card = app.buttons["home.course.NURS 310"]
        XCTAssertTrue(card.label.contains("Saved "), card.label)
        XCTAssertTrue(app.buttons["home.course.NURS 220"].label.contains("Saved "))
        attach(app, "1e-1 home, no connection")

        // The app is closed and opened again, still without signal: the answers are still waiting.
        app.terminate()
        let again = launch("signed-in", keepPhoneData: true, online: false)
        let pillAgain = again.buttons["home.waiting"]
        XCTAssertTrue(pillAgain.appears(timeout: 10))
        XCTAssertEqual(pillAgain.label, "3 waiting to send")
        XCTAssertTrue(again.descendants(matching: .any)["home.offline"].exists)
        attach(again, "1e-1 home after a relaunch without signal")
        pillAgain.tap()
        XCTAssertTrue(again.descendants(matching: .any)["savedForOffline.waiting.\(Self.set)"].appears(timeout: 5))
        XCTAssertTrue(again.buttons["savedForOffline.sendNow"].exists)
        attach(again, "1e-5 saved for offline, waiting to send")

        // Signal is back: the answers go by themselves.
        setNetwork(online: true)
        XCTAssertTrue(again.descendants(matching: .any)["savedForOffline.nothingWaiting"].appears(timeout: 10))
        attach(again, "1e-5 saved for offline, sent")
        again.navigationBars.buttons["Home"].tap()
        XCTAssertTrue(pillAgain.disappears(timeout: 10))
        XCTAssertTrue(again.descendants(matching: .any)["home.offline"].disappears(timeout: 10))
        XCTAssertFalse(again.buttons["home.course.NURS 310"].label.contains("Saved "))
        attach(again, "1e home, back online")

        // QBank has them: the fake server, started afresh at the relaunch, counts the three.
        again.buttons["home.course.NURS 310"].tap()
        openFolder(again, "Week 3", on: "Exam 2")
        let sent = again.buttons["course.set.\(Self.set)"]
        XCTAssertTrue(sent.appears(timeout: 10))
        waitForLabel(sent, containing: "3 of 13 answered")
        XCTAssertFalse(again.descendants(matching: .any)["course.offline"].exists)
    }

    @MainActor
    func testAnOfflineAnswerSendsWhileTheRunnerIsOpen() throws {
        let app = launch("signed-in")
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))
        openFolder(app, "Weeks 1-3")
        tapVisible(app.buttons["course.set.Mixed Clinical Judgment"], in: app)
        XCTAssertTrue(app.buttons["practice.close"].appears(timeout: 5))
        expectCount(app, "1 of 8")

        setNetwork(online: false)
        tapVisible(app.buttons["practice.option.0"], in: app)
        check(app)
        let banner = app.descendants(matching: .any)["practice.savedOnPhone"]
        XCTAssertTrue(banner.appears(timeout: 5))
        XCTAssertTrue(app.buttons["practice.waiting"].exists)

        setNetwork(online: true)
        XCTAssertTrue(banner.disappears(timeout: 10), "sent: it no longer waits on the phone")
        XCTAssertFalse(app.buttons["practice.waiting"].exists)
        XCTAssertTrue(feedback(app).label.hasPrefix("Correct"))
        attach(app, "1e-2 answer sent once back online")
    }

    /// Review practice without a connection: the list and its questions come from the phone, a
    /// question answered right leaves the list at once, still gone after a relaunch, and once the
    /// answer is sent QBank's list agrees. A unit test cannot do this job: only the running app
    /// shows the row leaving the screen, staying gone after a relaunch, and the list coming back from
    /// QBank once the signal does.
    @MainActor
    func testReviewPracticeWithoutSignalThenQBanksListAgrees() throws {
        let app = launch("signed-in")
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))
        // Online, the app saves both courses, each with its Review list and the sets it asks from.
        app.tabBars.buttons["Settings"].tap()
        let savedRow = app.buttons["settings.savedForOffline"]
        reveal(savedRow, in: app)
        waitForLabel(savedRow, containing: "2 courses · updated ")
        app.tabBars.buttons["Home"].tap()

        setNetwork(online: false)
        XCTAssertTrue(app.descendants(matching: .any)["course.offline"].appears(timeout: 10))
        openReview(app)
        XCTAssertTrue(app.descendants(matching: .any)["review.offline"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["All 12"].appears(timeout: 5))
        XCTAssertFalse(app.staticTexts["review.leftOut"].exists, "every question of the list is saved")
        attach(app, "offline review, from the saved list")

        // The whole list runs from the saved questions.
        tapVisible(app.buttons["Practice these 12 (shuffled)"], in: app)
        expectCount(app, "1 of 12")
        attach(app, "offline review, the runner")
        app.buttons["practice.close"].tap()

        // One question, answered fully right without guessing, leaves the list at once.
        let row = "review.question.rights-v1-q0"
        tapVisible(app.buttons[row], in: app)
        expectCount(app, "1 of 1")
        tapVisible(app.buttons["practice.option.0"], in: app)
        check(app)
        XCTAssertTrue(feedback(app).label.hasPrefix("Correct"), feedback(app).label)
        XCTAssertTrue(app.descendants(matching: .any)["practice.savedOnPhone"].exists)
        attach(app, "offline review, answer saved on the phone")
        next(app)
        XCTAssertTrue(app.staticTexts["result.title"].appears(timeout: 5))
        app.buttons["result.done"].tap()
        XCTAssertTrue(app.buttons["All 11"].appears(timeout: 5))
        XCTAssertTrue(app.buttons["Practice these 11 (shuffled)"].exists)
        XCTAssertFalse(app.buttons[row].exists)
        attach(app, "offline review, the row has left")
        goBack(app, from: "Review")
        waitForLabel(app.buttons["course.tile.review"], containing: "11")

        // The app is closed and opened again, still without signal.
        app.terminate()
        let again = launch("signed-in", keepPhoneData: true, online: false)
        let pill = again.buttons["home.waiting"]
        XCTAssertTrue(pill.appears(timeout: 10))
        XCTAssertEqual(pill.label, "1 waiting to send")
        again.buttons["home.course.NURS 310"].tap()
        waitForLabel(again.buttons["course.tile.review"], containing: "11")
        attach(again, "offline review, the course after a relaunch")
        openReview(again)
        XCTAssertTrue(again.buttons["All 11"].appears(timeout: 5))
        XCTAssertFalse(again.buttons[row].exists)

        // Signal is back: the answer goes by itself. The fake server, started afresh at the
        // relaunch with the question still on its list, takes it off too.
        setNetwork(online: true)
        XCTAssertTrue(again.descendants(matching: .any)["review.offline"].disappears(timeout: 10))
        goBack(again, from: "Review")
        again.navigationBars["NURS 310"].buttons["Home"].tap()
        XCTAssertTrue(pill.disappears(timeout: 10))
        again.buttons["home.course.NURS 310"].tap()
        openReview(again)
        XCTAssertTrue(again.buttons["All 11"].appears(timeout: 10))
        XCTAssertFalse(again.descendants(matching: .any)["review.offline"].exists, "this list is QBank's")
        XCTAssertFalse(again.buttons[row].exists)
        attach(again, "offline review, QBank's list agrees")

        // And the phone's copy agrees, without signal again.
        setNetwork(online: false)
        XCTAssertTrue(again.descendants(matching: .any)["review.offline"].appears(timeout: 10))
        XCTAssertTrue(again.buttons["All 11"].exists)
        XCTAssertFalse(again.buttons[row].exists)
    }

    // MARK: Helpers

    /// From the course screen to its Review list.
    @MainActor
    private func openReview(_ app: XCUIApplication) {
        let tile = app.buttons["course.tile.review"]
        XCTAssertTrue(tile.appears(timeout: 10))
        tile.tap()
        XCTAssertTrue(app.navigationBars["Review"].appears(timeout: 5))
    }

    @MainActor
    private func expectCount(_ app: XCUIApplication, _ count: String) {
        let counter = app.staticTexts["practice.count"]
        XCTAssertTrue(counter.appears(timeout: 5))
        waitForLabel(counter, containing: "\(count),", timeout: 5)
    }

    @MainActor
    private func check(_ app: XCUIApplication) {
        let button = app.buttons["practice.check"]
        XCTAssertTrue(button.isEnabled)
        button.tap()
        XCTAssertTrue(feedback(app).appears(timeout: 5))
    }

    @MainActor
    private func feedback(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["practice.feedback"]
    }

    @MainActor
    private func next(_ app: XCUIApplication) {
        app.buttons["practice.next"].tap()
    }
}
