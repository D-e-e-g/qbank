# QBank for iPhone and iPad

QBank is a question bank for anything you study: courses and study topics, practice sets in folders, a review list of missed questions, and timed exams. Anyone can sign in with Apple, and QBank is free and complete on one device; QBank Cloud is an optional paid subscription. This repository is its iPhone and iPad app, written in SwiftUI.

The app is a client of a private QBank server. The server, the web app, and their deployment live in a separate private repository; nothing here runs or configures them.

**Status:** version 0.2.0 is being prepared for the App Store; there is no App Store release yet. The app signs you in with Apple, which gives someone new a question bank of their own on the phone, free, working with no network and starting with a sample set, or with the email and password of an account the owner set up, which iOS Password AutoFill can fill with Face ID, shows each course, and each study topic you make for questions that are not a course, as its pages and folders, where a page can carry one badge, Exam, Concept or Study, set in its editor, and a topic's page a primer link, and folders you can rename, put in your order, and move sets between, deletes a set, a folder with its sets, a page (its folders stay, with their sets), or a past exam after a warning that says what goes, with Undo and a Recently deleted list that brings things back for 30 days, practices a set in all ten question formats with the rationale after each answer and the set result at the end, opens a set you left midway at the first question you have not answered, on any device when your bank is on QBank's server, with Start over to begin it again, says so above question 1 when a set you finished starts a new practice run, lets you strike out the choices you rule out while you answer a practice or exam question and restore one with the same tap, lets you highlight a question's words in yellow, blue or pink while you answer it, by swiping along the words with a finger, or in any direction with Apple Pencil or a mouse, while a swipe up or down, or one that starts beside the words, scrolls, and in a table, where a sideways swipe scrolls the table, by touching and holding a word then dragging, with a tap on a mark to erase it and the pen above the question to pick the color, take the eraser, which cleans the words you swipe over, or clear the marks, which stay on this device until you close the set or exam, has Review, Terms, and timed exams over the folders you pick or only the questions you last got wrong, keeps your courses on the device so you can practice sets and your Review list without signal, takes a question you answer fully right there off the list at once, and sends those answers when you are back online, and, for an account the owner set up, takes a timed exam without signal too, resuming it after the app is closed, and sends it whole when you are back online, carries on an exam started online when the connection drops, keeping your answers on the phone, even if the app is closed, and sending them when it comes back, imports a question file into the course or topic and folder you pick from the Add tab, or the + on a course, page or folder, lets you write a set by hand in the Add tab, with single-answer, select-all and true-or-false questions, the right answers and an optional explanation, kept as a draft on the phone until you save it through Import, and open a saved practice set in that editor when you touch and hold it in its folder, where saving makes a new version that Restore in the folder takes back and questions you leave alone keep their answers, adds a semester, a course or a study topic from the + on Home, renames, moves, archives or deletes a course or topic, or puts a topic in your order, when you touch and hold it on Home, with Delete asking once and Home's own Recently deleted bringing a deleted course or topic back for 30 days, and Settings has your account, Change password for an account the owner set up, Sign in with Apple, which an account with a password links once so a new phone signs in to it with Apple and no password, QBank Cloud for an account made with Sign in with Apple, a monthly or yearly subscription bought, restored and managed through the App Store from its plans sheet, with QBank's server deciding whether Cloud is on, and, once Cloud is on, moves the whole bank on the phone to QBank Cloud, switching to the server's copy only when it holds the same counts as the phone in every table and keeping the phone's copy, unchanged, as a safety copy, brings the whole bank back to the phone into a fresh file when Cloud ends, switching only once the counts match and deleting nothing on either side, on a second device with no bank of its own uses the bank QBank Cloud already holds, and, where this phone and QBank Cloud each hold a bank, combines the two item by item, keeping the newer change where both changed something, removing nothing, keeping every earlier copy on the phone and switching only once the checks pass, Connect an agent, also only for an account the owner set up, where you type or paste the short code your own AI agent shows, see what it asks to do, approve or deny it, and see or revoke your agent keys (a set your agent imported says so in its folder), Sign out everywhere, which ends your sign-in on every device, Delete account, which deletes your user account and everything in it for good, Export my bank, which shares your whole bank of questions and progress as one bank archive file through the share sheet, an optional Face ID lock, each semester's name and dates, light or dark Look, and Color, Dusk or Slate, saved to your account, and opens the privacy policy, help and Apple's standard terms of use. Making questions from your notes, photos, or a PDF is built in the Add tab, and Exam setup can write exam twins of the questions in the folders you tick and start the exam on the twins; both show once the QBank server offers making questions to your account, and ask once per device before sending anything to Anthropic, with a switch for it in Settings. On iPad your courses stay in a sidebar beside the one you open, and every screen keeps a readable width. TestFlight build 0.1 is out to the internal testers.

## Getting started

You need Xcode 26 or later. The app runs on iPhone and iPad with iOS 18 or later.

Open `QBank.xcodeproj` in Xcode and run the `QBank` scheme, or build and test from the command line:

```sh
test/sim.sh -- xcodebuild test \
  -project QBank.xcodeproj -scheme QBank \
  -destination 'platform=iOS Simulator,id={{UDID}}'
```

`test/sim.sh` creates a fresh simulator for the run and deletes it afterwards. It picks an iPhone; pass `--device "iPad Pro 13-inch (M5)"` to run on an iPad, where the iPad layout's UI tests run and the iPhone layout's skip. `test/release-checks.sh` checks the repository rules, including the 1,000 code-line limit in `test/max-lines.conf`, and needs no Xcode. `swiftlint lint` checks shipping Swift for crash and leak shapes. `swift format format -i -r -p .` writes this repository's Swift formatting; the Linux checks job rejects a drift. [docs/ci.md](docs/ci.md) says how to read and update these.

## Layout

- `QBank/` - the app
- `QBankTests/` - unit tests (Swift Testing)
- `QBankUITests/` - UI tests (XCTest)
- `Packages/QBankDesign/` - the design system: colors, type, spacing and base SwiftUI components shared with the web app
- `Packages/QBankKit/` - the API client, session store, and offline core, as a Swift package with no UI
- `test/` - simulator wrapper, package tests, and repository checks
- `scripts/` - the TestFlight build-and-upload script, run on the owner's Mac, and the privacy page renderer
- `site/` - the public privacy, support and question-file-format pages, served by GitHub Pages
- `docs/ci.md` - how CI runs
- `docs/release.md` - how a build reaches TestFlight
- `docs/on-phone-bank.md` and `docs/cloud.md` - the design record for the bank on the phone, accounts and Cloud, each saying which parts are built

## Security and support

Report security issues privately as described in [SECURITY.md](SECURITY.md). For build and code questions, see [SUPPORT.md](SUPPORT.md).

## License

No license for now.
