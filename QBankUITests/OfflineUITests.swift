import XCTest

/// Slice 1e end to end: the app loses its connection, keeps working from what it saved, keeps the
/// answers on the phone through a relaunch, and sends them when the connection is back. An exam
/// runs on the phone the same way and is sent whole. The fake server of the Debug launch seam
/// stands in for QBank, and the test turns its network off and on. Invented courses and accounts only.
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

        // An exam can start on the phone, from what is saved.
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 5))
        tapVisible(app.buttons["course.tile.exam"], in: app)
        XCTAssertTrue(app.descendants(matching: .any)["exam.onPhone"].appears(timeout: 5))
        XCTAssertTrue(app.staticTexts["No connection"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["exam.needsConnection"].exists)
        attach(app, "1e-3 exam setup, on this phone")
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

    /// Without signal, an exam starts on the phone from the saved copy, keeps her answer through a
    /// force-quit, resumes with the time that is left, and ends with its result waiting to send.
    /// Back online it goes by itself, and the result is then QBank's.
    @MainActor
    func testAnExamWithoutSignalRunsOnThePhoneThroughARelaunchAndSendsWhenBackOnline() throws {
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
        // Week 1 draws from its exam bank, which the phone saved too.
        let week1 = app.buttons["exam.folder.Week 1"]
        tapVisible(week1, in: app)
        let count = app.descendants(matching: .any)["exam.summary.count"]
        XCTAssertTrue(count.appears(timeout: 5))
        XCTAssertTrue(count.label.hasPrefix("17 questions"), count.label)
        attach(app, "exam setup without signal, the plan worked out on the phone")
        let start = app.buttons["exam.start"]
        reveal(start, in: app)
        XCTAssertTrue(start.isEnabled)
        start.tap()

        XCTAssertTrue(app.buttons["exam.end"].appears(timeout: 10), "the exam runs on the phone")
        XCTAssertTrue(app.descendants(matching: .any)["exam.timer"].exists)
        answerOne(app)
        XCTAssertFalse(app.descendants(matching: .any)["exam.held"].exists, "nothing is held for QBank: the exam is on the phone")
        attach(app, "exam on the phone, one answered")

        // Force-quit and opened again, still without signal: Exam setup offers Resume.
        app.terminate()
        let again = launch("signed-in", keepPhoneData: true, online: false)
        let card = again.buttons["home.course.NURS 310"]
        if card.waitForExistence(timeout: 10) { card.tap() }
        XCTAssertTrue(again.navigationBars["NURS 310"].appears(timeout: 10))
        tapVisible(again.buttons["course.tile.exam"], in: again)
        let resume = again.buttons["exam.resume"]
        XCTAssertTrue(resume.appears(timeout: 10))
        XCTAssertTrue(resume.label.contains("1 of 17 answered"), resume.label)
        attach(again, "exam setup after a relaunch, resume")
        resume.tap()
        let end = again.buttons["exam.end"]
        XCTAssertTrue(end.appears(timeout: 10))
        end.tap()
        let sure = again.buttons["exam.endSheet.confirm"]
        XCTAssertTrue(sure.appears(timeout: 5))
        sure.tap()

        // The result is the phone's, waiting to send.
        XCTAssertTrue(again.staticTexts["examResult.title"].appears(timeout: 10))
        XCTAssertTrue(again.descendants(matching: .any)["examResult.waiting"].exists)
        XCTAssertTrue(again.staticTexts["Waiting to send"].exists)
        XCTAssertTrue(again.staticTexts["examResult.points"].label.contains("Ended early"))
        attach(again, "exam result, waiting to send")
        again.buttons["examResult.done"].tap()
        let waitingRow = again.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'exam.past.' AND label CONTAINS 'Waiting to send'")).firstMatch
        XCTAssertTrue(waitingRow.appears(timeout: 5))
        XCTAssertFalse(resume.exists)
        reveal(waitingRow, in: again)
        attach(again, "past exams, waiting to send first")

        // Home and Saved for offline count it.
        goBack(again, from: "Exam")
        again.navigationBars["NURS 310"].buttons["Home"].tap()
        let pill = again.buttons["home.waiting"]
        XCTAssertTrue(pill.appears(timeout: 5))
        XCTAssertEqual(pill.label, "1 exam waiting to send")
        pill.tap()
        let examRow = again.descendants(matching: .any)["savedForOffline.exam.NURS 310"]
        XCTAssertTrue(examRow.appears(timeout: 5))
        XCTAssertTrue(examRow.label.hasPrefix("1 exam, NURS 310 · finished "), examRow.label)
        attach(again, "saved for offline, an exam waiting to send")

        // Back online, it goes by itself.
        setNetwork(online: true)
        XCTAssertTrue(again.descendants(matching: .any)["savedForOffline.nothingWaiting"].appears(timeout: 15))
        attach(again, "saved for offline, the exam sent")
        again.navigationBars.buttons["Home"].tap()
        XCTAssertTrue(pill.disappears(timeout: 10))

        // QBank has it: the fake server, started afresh at the relaunch, lists it and gives its result.
        again.buttons["home.course.NURS 310"].tap()
        tapVisible(again.buttons["course.tile.exam"], in: again)
        let sent = again.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'exam.past.' AND label CONTAINS 'Week 1 · ' AND label CONTAINS 'Ended early'")).firstMatch
        XCTAssertTrue(sent.appears(timeout: 10))
        XCTAssertFalse(sent.label.contains("Waiting to send"), sent.label)
        reveal(sent, in: again)
        sent.tap()
        XCTAssertTrue(again.staticTexts["examResult.title"].appears(timeout: 10))
        XCTAssertFalse(again.descendants(matching: .any)["examResult.waiting"].exists, "the result is QBank's")
        attach(again, "exam result from QBank")
    }

    /// An exam QBank runs carries on when the connection drops midway: her answers are held on the
    /// phone, she keeps going, and they send by themselves once the connection is back, so QBank's
    /// result counts them.
    @MainActor
    func testAnExamStartedOnlineCarriesOnThroughADroppedConnection() throws {
        let app = launch("signed-in")
        XCTAssertTrue(app.navigationBars["NURS 310"].appears(timeout: 10))
        tapVisible(app.buttons["course.tile.exam"], in: app)
        XCTAssertTrue(app.navigationBars["Exam"].appears(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["exam.onPhone"].exists, "online, QBank runs the exam")
        tapVisible(app.buttons["exam.folder.Week 1"], in: app)
        let start = app.buttons["exam.start"]
        reveal(start, in: app)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: start)], timeout: 10), .completed)
        start.tap()
        XCTAssertTrue(app.buttons["exam.end"].appears(timeout: 10))
        answerOne(app)
        let held = app.descendants(matching: .any)["exam.held"]
        XCTAssertFalse(held.exists, "sent at once while online")

        // The connection drops: no waiting under No connection, the next questions come straight away.
        setNetwork(online: false)
        answerOne(app)
        XCTAssertTrue(held.appears(timeout: 5))
        XCTAssertEqual(held.label, "No connection. Keep going: your answers are kept on this phone and send when you are back online.")
        XCTAssertTrue(app.buttons["exam.submit"].exists, "she is on the next question")
        answerOne(app)
        XCTAssertTrue(held.exists)
        attach(app, "exam carrying on without a connection, two answers held")

        // She ends it still without a connection: the end waits for her held answers.
        app.buttons["exam.end"].tap()
        let sheet = app.staticTexts["The 3 questions you answered will be scored. Skipped and unreached questions score 0 and stay out of Review."]
        XCTAssertTrue(sheet.appears(timeout: 5))
        app.buttons["exam.endSheet.confirm"].tap()
        let problem = app.descendants(matching: .any)["problem"]
        XCTAssertTrue(problem.appears(timeout: 10))
        XCTAssertEqual(problem.label, "No connection. Your answers are kept on this phone, and the exam finishes once they are sent. QBank keeps trying.")
        XCTAssertEqual(app.buttons["exam.finishPending"].label, "End exam")
        attach(app, "exam ended without a connection, waiting for the held answers")

        // Back online, the held answers go first, then the end.
        setNetwork(online: true)
        XCTAssertTrue(app.staticTexts["examResult.title"].appears(timeout: 20))
        XCTAssertFalse(app.descendants(matching: .any)["examResult.held"].exists)
        let summary = app.descendants(matching: .any)["Score summary"]
        XCTAssertTrue(summary.staticTexts["14"].exists, "QBank scored the 3 answers of 17, the held ones too")
        attach(app, "exam result from QBank with the held answers")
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

    /// Answers the first question it can with its first choice, skipping the formats without one.
    @MainActor
    private func answerOne(_ app: XCUIApplication) {
        let submit = app.buttons["exam.submit"]
        for _ in 0..<8 {
            XCTAssertTrue(submit.appears(timeout: 5))
            let option = app.buttons["practice.option.0"]
            if option.exists {
                tapVisible(option, in: app)
                if submit.isEnabled {
                    submit.tap()
                    let strip = app.staticTexts["practice.count"]
                    XCTAssertTrue(strip.appears(timeout: 5))
                    return
                }
            }
            app.buttons["exam.skip"].tap()
        }
        XCTFail("no question with a first choice")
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
