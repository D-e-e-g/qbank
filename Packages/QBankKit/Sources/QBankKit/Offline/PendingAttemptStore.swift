import Foundation
import Synchronization

/// An answer saved on the phone, waiting to be sent.
public struct PendingAttempt: Codable, Sendable, Equatable, Identifiable {
    public let submission: AttemptSubmission
    /// The course the question belongs to, so screens can say "3 waiting to send" per course.
    public let courseID: String?
    public let queuedAt: Date

    public var id: String { submission.clientAttemptID }

    public init(submission: AttemptSubmission, courseID: String?, queuedAt: Date) {
        self.submission = submission
        self.courseID = courseID
        self.queuedAt = queuedAt
    }
}

/// A finished exam taken on the phone, saved to be sent whole (`PUT /api/exams/{id}`).
public struct PendingExam: Codable, Sendable, Equatable, Identifiable {
    /// The id the phone chose at its start, which becomes its id on the server.
    public let id: String
    public let record: ExamRecord
    public let queuedAt: Date

    public var courseID: String { record.courseID }

    public init(id: String, record: ExamRecord, queuedAt: Date) {
        self.id = id
        self.record = record
        self.queuedAt = queuedAt
    }

    enum CodingKeys: String, CodingKey {
        case queuedAt
        case id = "examId"
        case record = "exam"
    }
}

/// One thing waiting to be sent: an answer, or a finished exam with all its answers.
///
/// In the file an answer is written exactly as builds from before exams wrote it, and an exam is
/// told apart by its `exam` key, so a file those builds wrote reads as it is, and one with no exam
/// in it still reads in them.
public enum WaitingItem: Codable, Sendable, Equatable {
    case answer(PendingAttempt)
    case exam(PendingExam)

    public var queuedAt: Date {
        switch self {
        case .answer(let answer): answer.queuedAt
        case .exam(let exam): exam.queuedAt
        }
    }

    public var courseID: String? {
        switch self {
        case .answer(let answer): answer.courseID
        case .exam(let exam): exam.courseID
        }
    }

    public var answer: PendingAttempt? {
        if case .answer(let answer) = self { answer } else { nil }
    }

    public var exam: PendingExam? {
        if case .exam(let exam) = self { exam } else { nil }
    }

    private enum Kind: String, CodingKey {
        case submission, exam
    }

    public init(from decoder: any Decoder) throws {
        let keys = try decoder.container(keyedBy: Kind.self)
        if keys.contains(.exam) {
            self = .exam(try PendingExam(from: decoder))
        } else if keys.contains(.submission) {
            self = .answer(try PendingAttempt(from: decoder))
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Neither an answer nor an exam"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .answer(let answer): try answer.encode(to: encoder)
        case .exam(let exam): try exam.encode(to: encoder)
        }
    }
}

/// Where unsent answers and exams live between launches, oldest first. The whole list is read and
/// written at once: it is small, and a write is atomic, so a crash never leaves half a list.
public protocol PendingAttemptStore: Sendable {
    func load() throws(StorageError) -> [WaitingItem]
    func save(_ items: [WaitingItem]) throws(StorageError)
}

/// Unsent answers and exams in one JSON file. Kept in backups: they are hers until the server has them.
public struct FilePendingAttemptStore: PendingAttemptStore {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `Application Support/QBankKit/pending-attempts.json`.
    public static func standard() throws(StorageError) -> FilePendingAttemptStore {
        FilePendingAttemptStore(fileURL: try FileLocations.applicationSupport().appendingPathComponent("pending-attempts.json"))
    }

    public func load() throws(StorageError) -> [WaitingItem] {
        guard let data = try FileLocations.read(fileURL, operation: "read unsent answers") else { return [] }
        do {
            return try QBankJSON.decoder.decode([WaitingItem].self, from: data)
        } catch {
            throw StorageError(operation: "read unsent answers", reason: "the file cannot be read: \(error)")
        }
    }

    public func save(_ items: [WaitingItem]) throws(StorageError) {
        try FileLocations.ensureDirectory(fileURL.deletingLastPathComponent(), excludedFromBackup: false)
        let data: Data
        do {
            data = try QBankJSON.encoder.encode(items)
        } catch {
            throw StorageError(operation: "save unsent answers", reason: "\(error)")
        }
        try FileLocations.write(data, to: fileURL, operation: "save unsent answers")
    }
}

/// Unsent answers and exams in memory, for tests and previews.
public final class InMemoryPendingAttemptStore: PendingAttemptStore {
    private let items: Mutex<[WaitingItem]>

    public init(_ items: [WaitingItem] = []) {
        self.items = Mutex(items)
    }

    public func load() throws(StorageError) -> [WaitingItem] {
        items.withLock { $0 }
    }

    public func save(_ items: [WaitingItem]) throws(StorageError) {
        self.items.withLock { $0 = items }
    }
}
