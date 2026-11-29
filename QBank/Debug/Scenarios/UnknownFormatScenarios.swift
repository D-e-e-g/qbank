#if DEBUG
import Foundation
import QBankKit

nonisolated extension DebugScenario {
    /// A free account whose bank on this iPhone holds the set "Invented capitals" in the topic
    /// "Geography", whose second question is stored in a format this version does not know, as a bank
    /// brought back from QBank Cloud after a newer app or the web wrote one can hold. Invented data only.
    static let freeUnknownFormat = DebugScenario("free-unknown-format") { context in
        let key = FakeQBankServer.applePerson.user
        do {
            let store = try context.banks.create(key, file: LocalStore.firstFile)
            DebugBanks.fill(LocalBank(store: store), sample: nil, with: [DebugBanks.capitals])
            _ = try store.run(
                "UPDATE question SET type = ?, body = ? WHERE ask = ?",
                [.text("bowtie"), .text(#"{"cues":[1,2]}"#), .text("Which river runs through Pellmar?")])
            store.close()
        } catch {
            fatalError("The scenario's bank could not be made: \(error)")
        }
        return DebugFreeMode.model(context: context)
    }
}
#endif
