import Foundation
import SQLite3
import Testing

@testable import QBankKit

@Suite("The phone's store")
struct LocalStoreTests {
    typealias Fixtures = StoreFixtures

    static let tableNames = [
        "attempt", "course", "course_exam", "folder", "practice_set", "question", "question_progress",
        "review_clear", "semester", "study_place", "study_session", "term",
    ]

    /// A step after the real ones, as a later release would add it.
    static func laterStep(_ number: Int) -> SchemaStep {
        SchemaStep(number: number, name: "test step \(number)", statements: ["ALTER TABLE course ADD COLUMN note\(number) TEXT"])
    }

    // MARK: Opening

    @Test func opensANewFileWithTheBankTablesAtTheLatestStep() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore.open(directory: directory)
        #expect(store.fileURL == directory.appendingPathComponent("bank.sqlite"))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("bank.sqlite").path))
        #expect(try store.schemaVersion == SchemaSteps.all.count)

        let tables = try store.run("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").compactMap { $0.text("name") }
        #expect(tables == (Self.tableNames + ["bank_archive"]).sorted())
        #expect(try store.run("PRAGMA foreign_keys").first?.int("foreign_keys") == 1)
        #expect(try store.run("PRAGMA journal_mode").first?.text("journal_mode") == "delete")
    }

    @Test func reopeningKeepsTheRowsAndDoesNotRunTheStepsAgain() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try LocalStore.open(directory: directory)
        try first.transaction { try Fixtures.insertStudiedCourse($0) }
        first.close()

        let second = try LocalStore.open(directory: directory)
        #expect(try Fixtures.count(second, "course") == 1)
        #expect(try Fixtures.count(second, "attempt") == 1)
        #expect(try second.schemaVersion == SchemaSteps.all.count)
    }

    @Test func anInMemoryStoreIsPrivateAndFullyMade() throws {
        let one = try LocalStore.inMemory()
        let two = try LocalStore.inMemory()
        #expect(one.fileURL == nil)
        try one.transaction { try Fixtures.insertSemester($0) }
        #expect(try Fixtures.count(one, "semester") == 1)
        #expect(try Fixtures.count(two, "semester") == 0)
        #expect(try Fixtures.shape(one) == Fixtures.shape(LocalStore.open(directory: Fixtures.temporaryDirectory().appendingPathComponent("a"))))
    }

    @Test func aStoreOfAKeyLivesInItsOwnFolderUnderBanks() throws {
        let root = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStore.open(key: "000001.synthetic.0001", in: root)
        #expect(store.fileURL == root.appendingPathComponent("Banks/000001.synthetic.0001/bank.sqlite"))
        // Sign-out erases Accounts/<id>, never Banks.
        #expect(store.fileURL?.path.contains("/Accounts/") == false)
    }

    @Test(arguments: ["", ".", "..", ".hidden", "a/b", "a\\b", "a b", "../x", "é", String(repeating: "a", count: 129)])
    func refusesAKeyThatIsNotSafeAsAFolderName(key: String) {
        #expect(throws: StoreError.invalidKey(key)) { try LocalStore.open(key: key, in: Fixtures.temporaryDirectory()) }
    }

    @Test func closedStoreRefusesEveryCall() throws {
        let store = try LocalStore.inMemory()
        store.close()
        #expect(throws: StoreError.closed) { try store.run("SELECT 1") }
        #expect(throws: StoreError.closed) { try store.schemaVersion }
    }

    // MARK: Upgrading

    @Test func stepTwoPreservesEveryRowAndLeavesItsChangeTimeUnknown() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = try LocalStore.open(directory: directory, steps: [BankTablesStep.step])
        // Fill the real step 1 file from the recorded bank, including old versions, delete marks and answers.
        let recording = try BankArchiveCheck.check(ArchiveScanner.scan(ArchiveWorld.recording()))
        try old.transaction { tx in
            for (table, rows) in zip(BankArchiveTables.all, recording.rows) {
                let columns = try tx.rows("PRAGMA table_info(\(table.table))").compactMap { $0.text("name") }
                let indices = try columns.map { column in try #require(table.fields.firstIndex { $0.column == column }) }
                let insert = "INSERT INTO \(table.table) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))"
                for row in rows { try tx.execute(insert, indices.map { row[$0] }) }
            }
        }
        let before = try ArchiveWorld.dump(old)
        #expect(before.count == 12 && before.values.allSatisfy { !$0.isEmpty })
        old.close()

        // An earlier safety copy can be exported without upgrading it.
        let copy = try LocalStore.readOnly(directory: directory, file: LocalStore.firstFile)
        let archive = try BankArchive.write(from: copy, at: ArchiveWorld.date)
        #expect(try copy.schemaVersion == 1)
        copy.close()

        let upgraded = try LocalStore.open(directory: directory, steps: Array(SchemaSteps.all.prefix(2)))
        #expect(try upgraded.schemaVersion == 2)
        let after = try ArchiveWorld.dump(upgraded)
        let changed = ["semesters", "courses", "courseExams", "folders", "practiceSets", "studySessions"]
        for (key, rows) in before {
            #expect(after[key] == (changed.contains(key) ? rows.map { $0 + [.null] } : rows), "\(key) changed")
        }
        #expect(try BankArchive.write(from: upgraded, at: ArchiveWorld.date) == archive)
    }

    @Test func stepThreePreservesEveryRowAndLeavesEveryExamUnreceived() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // A step 2 file holding the recorded bank, with its exams, their answers and old versions.
        let old = try LocalStore.open(directory: directory, steps: Array(SchemaSteps.all.prefix(2)))
        _ = try BankArchive.read(ArchiveWorld.recording(), into: old)
        let before = try ArchiveWorld.dump(old)
        #expect(try #require(before["studySessions"]).contains { $0.count > 2 && $0[2] == .text("exam") }, "the recording holds an exam")
        let archive = try BankArchive.write(from: old, at: ArchiveWorld.date)
        old.close()

        let upgraded = try LocalStore.open(directory: directory)
        #expect(try upgraded.schemaVersion == 3)
        let after = try ArchiveWorld.dump(upgraded)
        for (key, rows) in before {
            #expect(after[key] == (key == "studySessions" ? rows.map { $0 + [.null] } : rows), "\(key) changed")
        }
        #expect(try BankArchive.write(from: upgraded, at: ArchiveWorld.date) == archive, "the archive has no place for it, as the server's has none")
    }

    @Test func upgradesFromEveryEarlierStepToTheLatest() throws {
        let later = [Self.laterStep(SchemaSteps.all.count + 1), Self.laterStep(SchemaSteps.all.count + 2)]
        let steps = SchemaSteps.all + later
        let fresh = try LocalStore.inMemory(steps: steps)
        let expectedShape = try Fixtures.shape(fresh)

        // From a file with no step, from the file each step leaves, up to the one before the latest.
        for earlier in 0..<steps.count {
            let directory = Fixtures.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let old = try LocalStore.open(directory: directory, steps: Array(steps.prefix(earlier)))
            #expect(try old.schemaVersion == earlier)
            if earlier >= 1 { try old.transaction { try Fixtures.insertStudiedCourse($0) } }
            old.close()

            let upgraded = try LocalStore.open(directory: directory, steps: steps)
            #expect(try upgraded.schemaVersion == steps.count, "from step \(earlier)")
            #expect(try Fixtures.shape(upgraded) == expectedShape, "from step \(earlier)")
            if earlier >= 1 {
                #expect(try Fixtures.count(upgraded, "course") == 1, "from step \(earlier)")
                #expect(try Fixtures.count(upgraded, "question") == 1, "from step \(earlier)")
                #expect(try Fixtures.count(upgraded, "attempt") == 1, "from step \(earlier)")
            }
        }
    }

    @Test func aStepThatFailsLeavesTheFileAtTheLastStepThatFinished() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let good = SchemaSteps.all
        let broken = SchemaStep(
            number: good.count + 1, name: "broken",
            statements: ["CREATE TABLE half_made (id TEXT)", "ALTER TABLE no_such_table ADD COLUMN x TEXT"])
        let before = try LocalStore.open(directory: directory, steps: good)
        try before.transaction { try Fixtures.insertStudiedCourse($0) }
        let shapeBefore = try Fixtures.shape(before)
        before.close()

        #expect(throws: StoreError.self) { try LocalStore.open(directory: directory, steps: good + [broken]) }

        let after = try LocalStore.open(directory: directory, steps: good)
        #expect(try after.schemaVersion == good.count)
        #expect(try Fixtures.shape(after) == shapeBefore)
        #expect(try Fixtures.count(after, "course") == 1)
    }

    /// The page and folder of `aStepCanRebuildAParentTableWithoutTouchingItsChildren`.
    static func insertFolderOnAPage(_ transaction: StoreTransaction) throws {
        try Fixtures.insertSemester(transaction)
        try Fixtures.insertCourse(transaction, 10, semester: 1)
        try transaction.execute("INSERT INTO course_exam (id, course_id, name, sort_order, created_at) VALUES (?, ?, 'Exam 1', 1, ?)", [Fixtures.id(50), Fixtures.id(10), .text(Fixtures.time)])
        try transaction.execute("INSERT INTO folder (id, course_id, name, course_exam_id, sort_order, created_at) VALUES (?, ?, 'Week 1', ?, 1, ?)", [Fixtures.id(60), Fixtures.id(10), Fixtures.id(50), .text(Fixtures.time)])
    }

    @Test func aStepCanRebuildAParentTableWithoutTouchingItsChildren() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = try LocalStore.open(directory: directory)
        try before.transaction { try Self.insertFolderOnAPage($0) }
        before.close()

        // SQLite's documented way to change a table: make the new one, copy, drop the old, rename.
        let columns = "id, course_id, name, sort_order, link_url, badge, created_at, deleted_at, deletion_id, updated_at"
        let rebuild = SchemaStep(
            number: SchemaSteps.all.count + 1, name: "rebuild course_exam",
            statements: [
                SchemaStep.table(
                    "course_exam_new",
                    [
                        Column.id("id", key: true), Column.id("course_id", references: "course (id)"), Column.text("name"), Column.int("sort_order"),
                        Column.text("link_url", null: true), Column.text("badge", null: true, oneOf: ["exam", "concept", "study"]), Column.time("created_at"), Column.text("note", null: true),
                        Column.time("updated_at", null: true),
                    ] + Column.deletion),
                "INSERT INTO course_exam_new (\(columns)) SELECT \(columns) FROM course_exam",
                "DROP TABLE course_exam",
                "ALTER TABLE course_exam_new RENAME TO course_exam",
            ])
        let after = try LocalStore.open(directory: directory, steps: SchemaSteps.all + [rebuild])
        #expect(try after.schemaVersion == SchemaSteps.all.count + 1)
        // The folder is still on its page: dropping the old table did not set its reference to null.
        #expect(try after.run("SELECT course_exam_id FROM folder").first?["course_exam_id"] == Fixtures.id(50))
        #expect(try Fixtures.count(after, "course_exam") == 1)
        // Foreign keys are on again, and they still name the rebuilt table.
        #expect(try after.run("PRAGMA foreign_keys").first?.int("foreign_keys") == 1)
        #expect(throws: StoreError.self) { try after.run("UPDATE folder SET course_exam_id = ?", [Fixtures.id(99)]) }
    }

    @Test func aStepThatLeavesABrokenReferenceIsUndone() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = try LocalStore.open(directory: directory)
        try before.transaction { try Self.insertFolderOnAPage($0) }
        before.close()

        let broken = SchemaStep(number: SchemaSteps.all.count + 1, name: "orphans a folder", statements: ["DELETE FROM course_exam"])
        #expect(throws: StoreError.foreignKeyCheckFailed(step: SchemaSteps.all.count + 1)) {
            try LocalStore.open(directory: directory, steps: SchemaSteps.all + [broken])
        }
        let after = try LocalStore.open(directory: directory)
        #expect(try after.schemaVersion == SchemaSteps.all.count)
        #expect(try Fixtures.count(after, "course_exam") == 1)
        #expect(try after.run("PRAGMA foreign_keys").first?.int("foreign_keys") == 1)
    }

    @Test func refusesAFileFromANewerStepAndLeavesItAlone() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let newer = SchemaSteps.all + [Self.laterStep(SchemaSteps.all.count + 1)]
        let made = try LocalStore.open(directory: directory, steps: newer)
        try made.transaction { try Fixtures.insertStudiedCourse($0) }
        made.close()

        #expect(throws: StoreError.newerSchema(found: newer.count, supported: SchemaSteps.all.count)) {
            try LocalStore.open(directory: directory)
        }
        let again = try LocalStore.open(directory: directory, steps: newer)
        #expect(try again.schemaVersion == newer.count)
        #expect(try Fixtures.count(again, "attempt") == 1)
    }

    @Test func stepsMustBeNumberedFromOneWithoutGaps() {
        let gap = [SchemaSteps.all[0], Self.laterStep(3)]
        #expect(throws: StoreError.invalidSteps) { try LocalStore.inMemory(steps: gap) }
        #expect(throws: StoreError.invalidSteps) { try LocalStore.inMemory(steps: [Self.laterStep(2)]) }
    }

    // MARK: Values

    /// Text holding a NUL character, as a question imported from a file can.
    static let textWithANUL = "Before\u{0}After"

    /// The bytes of `text` as SQLite's `hex` spells them.
    static func hex(_ text: String) -> String { text.utf8.map { String(format: "%02X", $0) }.joined() }

    @Test func boundTextIsStoredWholeWithANULInside() throws {
        let store = try LocalStore.inMemory()
        try store.transaction { transaction in
            for (number, name) in [(1, Self.textWithANUL), (2, "")] {
                try transaction.execute(
                    "INSERT INTO semester (id, number, name, created_at) VALUES (?, ?, ?, ?)",
                    [Fixtures.id(number), .integer(Int64(number)), .text(name), .text(Fixtures.time)])
            }
        }
        // Looked at in SQL, apart from how the store reads text back. Empty text stays text.
        let rows = try store.run("SELECT typeof(name) AS kind, hex(name) AS bytes FROM semester ORDER BY number")
        #expect(rows.map { $0.text("kind") } == ["text", "text"])
        #expect(rows.map { $0.text("bytes") } == [Self.hex(Self.textWithANUL), ""])
    }

    @Test func readTextComesBackWholeWithANULInside() throws {
        let store = try LocalStore.inMemory()
        // Made in SQL, apart from how the store binds text.
        let row = try #require(store.run("SELECT 'Before' || char(0) || 'After' AS ascii, 'é' || char(0) || '🙂' AS wide, '' AS empty").first)
        #expect(row.text("ascii") == Self.textWithANUL)
        #expect(row.text("wide") == "é\u{0}🙂")
        #expect(row.text("empty") == "")
    }

    @Test(arguments: ["Before\u{0}After", "\u{0}", "Ends in a NUL\u{0}", "\u{0}\u{0}", "é\u{0}🙂", "", "Plain text"])
    func textRoundTripsThroughTheStore(_ text: String) throws {
        let store = try LocalStore.inMemory()
        try store.transaction { transaction in
            try transaction.execute(
                "INSERT INTO semester (id, number, name, created_at) VALUES (?, 1, ?, ?)", [Fixtures.id(1), .text(text), .text(Fixtures.time)])
        }
        #expect(try store.run("SELECT name FROM semester").first?.text("name") == text)
        #expect(try store.run("SELECT count(*) AS n FROM semester WHERE name = ?", [.text(text)]).first?.int("n") == 1)
    }

    // MARK: Transactions

    struct Boom: Error {}

    @Test func aFailedTransactionChangesNothing() throws {
        let store = try LocalStore.inMemory()
        try store.transaction { try Fixtures.insertSemester($0) }

        #expect(throws: Boom.self) {
            try store.transaction { transaction in
                try Fixtures.insertCourse(transaction, 10, semester: 1)
                try transaction.execute("UPDATE semester SET name = 'Changed'")
                throw Boom()
            }
        }
        #expect(try Fixtures.count(store, "course") == 0)
        #expect(try store.run("SELECT name FROM semester").first?.text("name") == "Semester 1")
    }

    @Test func aRefusedRowRollsBackTheRowsBeforeItInTheSameTransaction() throws {
        let store = try LocalStore.inMemory()
        #expect(throws: StoreError.self) {
            try store.transaction { transaction in
                try Fixtures.insertSemester(transaction)
                try Fixtures.insertCourse(transaction, 10, semester: 1)
                // Names a semester that is not there: a foreign key refuses it.
                try Fixtures.insertCourse(transaction, 11, semester: 2)
            }
        }
        #expect(try Fixtures.count(store, "semester") == 0)
        #expect(try Fixtures.count(store, "course") == 0)
        // The store still works after a failure.
        try store.transaction { try Fixtures.insertSemester($0) }
        #expect(try Fixtures.count(store, "semester") == 1)
    }

    @Test func aFailedTransactionOnAFileChangesNothingAfterReopening() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore.open(directory: directory)
        try store.transaction { try Fixtures.insertStudiedCourse($0) }
        #expect(throws: Boom.self) {
            try store.transaction { transaction in
                try transaction.execute("DELETE FROM attempt")
                try transaction.execute("UPDATE course SET title = 'Gone'")
                throw Boom()
            }
        }
        store.close()
        let reopened = try LocalStore.open(directory: directory)
        #expect(try Fixtures.count(reopened, "attempt") == 1)
        #expect(try reopened.run("SELECT title FROM course").first?.text("title") == "Course 10")
    }

    /// A store whose file can grow by only two more pages, so a large row fills the disk.
    static func nearlyFullStore(_ directory: URL) throws -> LocalStore {
        let store = try LocalStore.open(directory: directory)
        let pages = try store.run("PRAGMA page_count").first?.int("page_count") ?? 0
        try store.run("PRAGMA max_page_count = \(pages + 2)")
        return store
    }

    static func insertLargeSemester(_ transaction: StoreTransaction) throws {
        try transaction.execute(
            "INSERT INTO semester (id, number, name, created_at) VALUES (?, 2, ?, ?)",
            [Fixtures.id(2), .text(String(repeating: "x", count: 200_000)), .text(Fixtures.time)])
    }

    @Test func aFullDiskOnAStampedInsertRollsBackTheConnection() throws {
        let connection = try SQLiteConnection(path: ":memory:")
        try SchemaSteps.upgrade(connection, steps: SchemaSteps.all)
        try BankWriteTime.install(on: connection)
        let pages = try #require(connection.run("PRAGMA page_count").first?.int("page_count"))
        try connection.run("PRAGMA max_page_count = \(pages + 2)")
        let insert = "INSERT INTO semester (id, number, name, created_at) VALUES (?, ?, ?, ?)"

        try connection.run("BEGIN IMMEDIATE")
        try connection.run("INSERT INTO bank_write_time VALUES (?)", [.text(Fixtures.time)])
        try connection.run(insert, [Fixtures.id(1), .integer(1), .text("First"), .text(Fixtures.time)])
        #expect(try connection.run("SELECT updated_at FROM semester").first?.text("updated_at") == Fixtures.time)
        do {
            try connection.run(insert, [Fixtures.id(2), .integer(2), .text(String(repeating: "x", count: 200_000)), .text(Fixtures.time)])
            Issue.record("The large insert succeeded despite the page limit")
        } catch {
            guard case .sqlite(_, let code, _) = error else { throw error }
            #expect(code == SQLITE_FULL)
        }
        #expect(!connection.inTransaction)
        #expect(try connection.run("SELECT id FROM semester").isEmpty)
    }

    @Test func anIOErrorOnAStampedInsertRollsBackTheConnection() throws {
        let directory = Fixtures.temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = FailingDisk()
        let connection = try SQLiteConnection(path: disk.uri(for: directory.appending(path: "bank.sqlite").path))
        try SchemaSteps.upgrade(connection, steps: SchemaSteps.all)
        try BankWriteTime.install(on: connection)
        let insertSemester = "INSERT INTO semester (id, number, name, created_at) VALUES (?, ?, ?, ?)"

        try connection.run("BEGIN IMMEDIATE")
        try connection.run("INSERT INTO bank_write_time VALUES (?)", [.text(Fixtures.time)])
        try connection.run(insertSemester, [Fixtures.id(1), .integer(1), .text("First"), .text(Fixtures.time)])
        #expect(try connection.run("SELECT updated_at FROM semester").first?.text("updated_at") == Fixtures.time)
        do {
            // The course table's pages are not in the journal yet, so the insert has to write there.
            try disk.failingNextWrite { () throws(StoreError) in
                try connection.run(
                    "INSERT INTO course (id, semester_id, kind, code, title, sort_order, created_at) VALUES (?, ?, 'course', 'N100', 'Course', 1, ?)",
                    [Fixtures.id(10), Fixtures.id(1), .text(Fixtures.time)])
            }
            Issue.record("The insert succeeded despite the failing disk")
        } catch {
            guard case .sqlite(_, let code, _) = error else { throw error }
            #expect(code == FailingDisk.writeError)
        }
        #expect(!connection.inTransaction)
        #expect(try connection.run("SELECT id FROM semester").isEmpty)
        // The connection goes on working once the disk does.
        try connection.run(insertSemester, [Fixtures.id(1), .integer(1), .text("First"), .text(Fixtures.time)])
        #expect(try connection.run("SELECT count(*) AS n FROM semester").first?.int("n") == 1)
    }

    /// SQLite ends the transaction itself on the I/O error above, so that test would pass without the
    /// connection's own rollback; this one holds every kind of I/O error to it.
    @Test func aFullDiskOrAnyIOErrorEndsTheTransactionButOtherErrorsDoNot() {
        let ioErrors = [SQLITE_IOERR, SQLITE_IOERR | (1 << 8), FailingDisk.writeError, SQLITE_IOERR | (4 << 8), SQLITE_IOERR | (10 << 8)]
        for code in [SQLITE_FULL] + ioErrors {
            #expect(SQLiteConnection.endsTransaction(after: code), "\(code)")
        }
        for code in [SQLITE_ERROR, SQLITE_CONSTRAINT, SQLITE_CONSTRAINT | (3 << 8), SQLITE_BUSY, SQLITE_INTERRUPT] {
            #expect(!SQLiteConnection.endsTransaction(after: code), "\(code)")
        }
    }

    @Test func aFullDiskInsideASavepointKeepsNothingOfTheTransaction() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Self.nearlyFullStore(directory)
        var afterFull: StoreError?
        #expect(throws: StoreError.rolledBack) {
            try store.transaction { transaction in
                try Fixtures.insertSemester(transaction, 1)
                // A caller may catch a failed savepoint and go on, as its contract allows.
                do { try transaction.savepoint { try Self.insertLargeSemester(transaction) } } catch {}
                do { try Fixtures.insertSemester(transaction, 3) } catch let error as StoreError { afterFull = error }
            }
        }
        // SQLite ended the transaction at the full disk; the next statement did not run on its own.
        #expect(afterFull == .rolledBack)
        store.close()
        #expect(try Fixtures.count(LocalStore.open(directory: directory), "semester") == 0)
    }

    @Test func aFullDiskCaughtByTheBodyStillFailsTheTransaction() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Self.nearlyFullStore(directory)
        #expect(throws: StoreError.rolledBack) {
            try store.transaction { transaction in
                try Fixtures.insertSemester(transaction, 1)
                do { try Self.insertLargeSemester(transaction) } catch {}
            }
        }
        #expect(try Fixtures.count(store, "semester") == 0)
        // The store goes on working once there is room again.
        try store.run("PRAGMA max_page_count = 1000000")
        try store.transaction { try Fixtures.insertSemester($0, 1) }
        #expect(try Fixtures.count(store, "semester") == 1)
    }

    @Test func aSavepointUndoesOnlyItsOwnChanges() throws {
        let store = try LocalStore.inMemory()
        try store.transaction { transaction in
            try Fixtures.insertSemester(transaction, 1)
            do {
                try transaction.savepoint {
                    try Fixtures.insertSemester(transaction, 2)
                    throw Boom()
                }
                Issue.record("the savepoint did not rethrow")
            } catch is Boom {}
            try transaction.savepoint { try Fixtures.insertSemester(transaction, 3) }
        }
        let numbers = try store.run("SELECT number FROM semester ORDER BY number").compactMap { $0.int("number") }
        #expect(numbers == [1, 3])
    }

    @Test func readSeesOneStateAndRefusesWrites() throws {
        let store = try LocalStore.inMemory()
        try store.transaction { try Fixtures.insertSemester($0) }
        #expect(try store.read { try $0.value("SELECT count(*) FROM semester") } == .integer(1))
        #expect(throws: StoreError.self) { try store.read { try $0.execute("DELETE FROM semester") } }
        #expect(try Fixtures.count(store, "semester") == 1)
        // Writes work again afterwards.
        try store.transaction { try $0.execute("DELETE FROM semester") }
        #expect(try Fixtures.count(store, "semester") == 0)
    }

    @Test func aTransactionHandleIsDeadOnceItsBodyEnds() throws {
        let store = try LocalStore.inMemory()
        nonisolated(unsafe) var escaped: StoreTransaction?
        try store.transaction { escaped = $0 }
        #expect(throws: StoreError.transactionEnded) { try escaped?.execute("SELECT 1") }
    }

    @Test func sharesAcrossTasksWithoutCorruptingRows() async throws {
        let store = try LocalStore.inMemory()
        try store.transaction { try Fixtures.insertSemester($0) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 0..<40 {
                group.addTask {
                    try store.transaction { transaction in
                        try Fixtures.insertCourse(transaction, 100 + number)
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(try Fixtures.count(store, "course") == 40)
    }

    // MARK: Files

    /// Read through a new URL: a URL keeps the resource values it has read, so one used to set a
    /// flag can report the old value.
    static func isExcludedFromBackup(_ item: URL) throws -> Bool? {
        try URL(fileURLWithPath: item.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    }

    @Test func theFileIsProtectedAndKeptInTheBackup() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore.open(directory: directory)
        try store.transaction { try Fixtures.insertStudiedCourse($0) }
        let file = try #require(store.fileURL)

        for item in [directory, file] {
            let attributes = try FileManager.default.attributesOfItem(atPath: item.path)
            #expect(attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication, "\(item.lastPathComponent)")
            #expect(try Self.isExcludedFromBackup(item) == false, "\(item.lastPathComponent)")
        }
    }

    @Test func openingPutsAFolderThatWasLeftOutOfTheBackupBack() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try LocalStore.open(directory: directory)
        let file = try #require(first.fileURL)
        first.close()
        for item in [directory, file] {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = item
            try url.setResourceValues(values)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.none], ofItemAtPath: item.path)
            // macOS can land the flag a moment after the call returns, which would undo the store's
            // write that follows; wait until it has, so the store really meets a left-out folder.
            for _ in 0..<500 where try Self.isExcludedFromBackup(item) != true { Thread.sleep(forTimeInterval: 0.002) }
            try #require(try Self.isExcludedFromBackup(item) == true)
        }

        let store = try LocalStore.open(directory: directory)
        for item in [directory, try #require(store.fileURL)] {
            #expect(try Self.isExcludedFromBackup(item) == false)
            let protection = try FileManager.default.attributesOfItem(atPath: item.path)[.protectionKey] as? FileProtectionType
            #expect(protection == .completeUntilFirstUserAuthentication)
        }
    }

    @Test func theBankIsOneFileWithNoSideFilesLeftBehind() throws {
        let directory = Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalStore.open(directory: directory)
        try store.transaction { try Fixtures.insertStudiedCourse($0) }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names == ["bank.sqlite"])
    }
}
