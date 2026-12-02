import Foundation
import Synchronization

/// What a store account was waiting to send to QBank Cloud, kept in the bank that came back to this
/// phone (`BankHandBack`'s fifth step): its answers and its finished exams, in the order they happened,
/// as the waiting line would have sent them.
///
/// Each goes through `client`'s routing to the bank, so the bank on the phone records it by the server's
/// own rules: an answer once by its `clientAttemptId` (`POST /api/attempts`), and an exam taken on the
/// phone whole, under the id it got at its start (`PUT /api/exams/{id}`), as an ordinary past exam of
/// the bank with its answers scored again. Keeping one twice changes nothing, so the keeping can run
/// again after a failure or once more for what arrived while the bank came down.
public enum HandBackWaiting {
    /// Records each of `waiting` in the bank in `store`, oldest first. One the bank refuses for good, as
    /// QBank Cloud would have, is left out, as the waiting line leaves out one QBank refuses; any other
    /// failure throws, and the hand-back keeps QBank Cloud's bank.
    ///
    /// Each is dated when the bank records it, as the server dates what arrives, on `clock`, made to
    /// move on by at least a millisecond each time: so the one given last on this phone is the one the
    /// bank reads as last, even when two are recorded within the same millisecond.
    public static func keep(_ waiting: [WaitingItem], in store: LocalStore, through client: QBankClient, clock: @escaping LocalBank.Clock = { Date() }) async throws {
        guard !waiting.isEmpty else { return }
        let last = Mutex<Int?>(nil)
        let rising: LocalBank.Clock = {
            let now = ExamClock.milliseconds(clock())
            return last.withLock { last in
                let next = max(now, (last ?? now - 1) + 1)
                last = next
                return Date(timeIntervalSince1970: Double(next) / 1000)
            }
        }
        let bank = client.routingBank(to: LocalBank(store: store, clock: rising))
        for item in waiting {
            do {
                switch item {
                case .answer(let answer): _ = try await bank.recordAttempt(answer.submission)
                case .exam(let exam): _ = try await bank.recordExam(id: exam.id, exam.record)
                }
            } catch {
                if case .server(let refusal) = error, (400..<500).contains(refusal.status) { continue }
                throw error
            }
        }
    }
}
