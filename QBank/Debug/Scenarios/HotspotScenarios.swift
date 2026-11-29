#if DEBUG
import Foundation

nonisolated extension DebugScenario {
    /// Signed in, with Weeks 1-3 holding two hot spot questions on a drawn face instead of the mixed
    /// set: one asks for one place, the other for two.
    static let hotspot = DebugScenario("hotspot") { context in
        context.model(
            server: FakeQBankServer(signedIn: true, hotspotSet: true, answersFile: context.answersFile),
            session: FakeQBankServer.storedStudentSession()
        )
    }
}
#endif
