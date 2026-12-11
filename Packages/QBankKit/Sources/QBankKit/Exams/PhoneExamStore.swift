import Foundation
import Synchronization

/// Where exams taken on the phone live between launches, so a force-quit loses nothing. Each exam
/// is written whole, at Start and after every answer, and a write is atomic, so a crash never
/// leaves half an exam.
public protocol PhoneExamStore: Sendable {
    /// Every exam kept, oldest start first.
    func exams() throws(StorageError) -> [PhoneExam]
    /// Writes the exam whole, in place of the one with its id.
    func save(_ exam: PhoneExam) throws(StorageError)
    /// Removes the exam with this id; nothing happens when there is none.
    func remove(id: String) throws(StorageError)
}

/// Exams on the phone as one JSON file each in a directory. Kept in backups, like unsent answers:
/// they are hers until the server has them.
public struct FilePhoneExamStore: PhoneExamStore {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `Application Support/QBankKit/Exams`.
    public static func standard() throws(StorageError) -> FilePhoneExamStore {
        FilePhoneExamStore(directory: try FileLocations.applicationSupport().appendingPathComponent("Exams", isDirectory: true))
    }

    /// A file that cannot be read stops the read with an error rather than being skipped, so an
    /// exam is never dropped unseen.
    public func exams() throws(StorageError) -> [PhoneExam] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw StorageError(operation: "list exams on this iPhone", reason: error.localizedDescription)
        }
        var exams: [PhoneExam] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try FileLocations.read(file, operation: "read an exam on this iPhone") else { continue }
            do {
                exams.append(try QBankJSON.decoder.decode(PhoneExam.self, from: data))
            } catch {
                throw StorageError(operation: "read an exam on this iPhone", reason: "\(file.lastPathComponent) cannot be read: \(error)")
            }
        }
        return exams.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    public func save(_ exam: PhoneExam) throws(StorageError) {
        try FileLocations.ensureDirectory(directory, excludedFromBackup: false)
        let data: Data
        do {
            data = try QBankJSON.encoder.encode(exam)
        } catch {
            throw StorageError(operation: "save the exam", reason: "\(error)")
        }
        try FileLocations.write(data, to: fileURL(id: exam.id), operation: "save the exam")
    }

    public func remove(id: String) throws(StorageError) {
        do {
            try FileManager.default.removeItem(at: fileURL(id: id))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            throw StorageError(operation: "remove the exam", reason: error.localizedDescription)
        }
    }

    /// Ids are UUIDs the phone made; anything outside a safe file name is replaced all the same.
    private func fileURL(id: String) -> URL {
        let safe = String(id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" ? Character($0) : "_" })
        return directory.appendingPathComponent("exam-\(safe).json")
    }
}

/// Exams on the phone in memory, for tests and previews.
public final class InMemoryPhoneExamStore: PhoneExamStore {
    private let stored: Mutex<[String: PhoneExam]>

    public init(_ exams: [PhoneExam] = []) {
        stored = Mutex(Dictionary(exams.map { ($0.id, $0) }, uniquingKeysWith: { $1 }))
    }

    public func exams() throws(StorageError) -> [PhoneExam] {
        stored.withLock { $0.values.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) } }
    }

    public func save(_ exam: PhoneExam) throws(StorageError) {
        stored.withLock { $0[exam.id] = exam }
    }

    public func remove(id: String) throws(StorageError) {
        _ = stored.withLock { $0.removeValue(forKey: id) }
    }
}

/// The exams taken on this phone: started, answered and ended with each change written to the
/// store before it counts. A change the store could not write is undone and its error thrown, so
/// what the screen shows is always what a relaunch reads back. The one exception is a start that
/// `replaces` an open exam: when the new exam cannot be written, the open one stays ended as left.
public actor PhoneExams {
    private let store: any PhoneExamStore
    private let now: @Sendable () -> Date

    public init(store: any PhoneExamStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
    }

    /// Every exam kept, oldest first, each one whose time ran out while nothing ended it (the app
    /// was closed) recorded as a timeout at its end first.
    public func exams() throws(StorageError) -> [PhoneExam] {
        let at = now()
        var exams = try store.exams()
        for index in exams.indices {
            var exam = exams[index]
            guard exam.settle(at: at) else { continue }
            exams[index] = exam
            // The end recorded is always its time-up moment, so if this write fails the next read
            // records the same end: the exam already reads as ended either way.
            try? store.save(exam)
        }
        return exams
    }

    /// The one with this id, settled as `exams()` settles it, or nil.
    public func exam(id: String) throws(StorageError) -> PhoneExam? {
        try exams().first { $0.id == id }
    }

    /// Draws an exam (`PhoneExamDraw.start`) and writes it before it starts.
    ///
    /// At most one exam on the phone is open (running, or in its grace), as on the server: one open
    /// ends first, as if it had been left, only when `replaces` is true, the end written before the
    /// new exam is. Otherwise the start is refused with the open exam named, and nothing changes. An
    /// exam whose time is up is not open: it ends as a timeout whatever `replaces` says.
    public func start(
        courseCode: String, courseTitle: String, pools: CourseExamPools, folderIDs: [String], pool: ExamPool, length: ExamLength? = nil, sets: [PracticeSet],
        replaces: Bool, id: String = UUID().uuidString.lowercased(), random: @Sendable (Int) -> Int = { Int.random(in: 0..<$0) }
    ) throws(PhoneExamError) -> PhoneExam {
        let at = now()
        let exam: PhoneExam
        do {
            exam = try PhoneExamDraw.start(
                id: id, courseCode: courseCode, courseTitle: courseTitle, pools: pools, folderIDs: folderIDs, pool: pool, length: length, sets: sets, now: at,
                random: random)
        } catch {
            throw .refused(error)
        }
        let open: [PhoneExam]
        do {
            open = try exams().filter { $0.status(at: at) != .ended }
        } catch {
            throw .storage(error)
        }
        if !replaces, let first = open.first { throw .refused(.examInProgress(first)) }
        for var left in open {
            left.finish(.left, at: at)
            try write(left)
        }
        try write(exam)
        return exam
    }

    /// Scores her answer (`PhoneExam.answer`) and writes the exam with it before it is taken.
    @discardableResult
    public func answer(
        examID: String, questionID: String, response: AnswerResponse, shuffle: Layout?, guessed: Bool, clientAttemptID: String = UUID().uuidString.lowercased()
    ) throws(PhoneExamError) -> Score {
        var exam = try kept(examID)
        let score: Score
        do {
            score = try exam.answer(questionID, response: response, shuffle: shuffle, guessed: guessed, at: now(), clientAttemptID: clientAttemptID)
        } catch {
            throw .refused(error)
        }
        try write(exam)
        return score
    }

    /// Ends the exam (`PhoneExam.finish`) and writes its end. Ending one that has ended returns it unchanged.
    public func finish(examID: String, reason: ExamEndReason) throws(PhoneExamError) -> PhoneExam {
        var exam = try kept(examID)
        let before = exam
        exam.finish(reason, at: now())
        if exam != before { try write(exam) }
        return exam
    }

    /// Forgets the exam, once the server has it or she dismissed it.
    public func remove(examID: String) throws(StorageError) {
        try store.remove(id: examID)
    }

    private func kept(_ id: String) throws(PhoneExamError) -> PhoneExam {
        let found: PhoneExam?
        do {
            found = try exam(id: id)
        } catch {
            throw .storage(error)
        }
        guard let found else { throw .notFound }
        return found
    }

    private func write(_ exam: PhoneExam) throws(PhoneExamError) {
        do {
            try store.save(exam)
        } catch {
            throw .storage(error)
        }
    }
}

/// Why `PhoneExams` did not make a change. Nothing was written, except that a start which
/// `replaces` an open exam and fails to write the new one leaves the open one ended as left.
public enum PhoneExamError: Error, Sendable, Equatable {
    /// The rules refused it.
    case refused(PhoneExamRefusal)
    /// The file could not be read or written.
    case storage(StorageError)
    /// No exam with that id is kept on this phone.
    case notFound
}
