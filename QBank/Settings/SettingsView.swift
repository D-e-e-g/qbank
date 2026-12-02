import QBankDesign
import QBankKit
import SwiftUI

/// Where a Settings row leads.
enum SettingsRoute: Hashable {
    case changePassword
    case linkApple
    case connectAgent
    /// Which screen is fixed when the row is tapped, so it stays while signing out fades it away.
    case deleteAccount(withPassword: Bool)
    case semester(String)
    case savedForOffline
}

/// The Settings tab, as the web's Settings for a user account: her account, which she can sign out
/// of here or on every device, or delete, and link to Sign in with Apple when it has a password, with
/// her agent keys, her semesters by name and dates, and Look and Color, then what is saved on this
/// phone.
/// Home's + adds a semester, a course or a topic, and holding one on Home renames, moves or
/// archives it. Export my bank shares the whole bank as one file.
struct SettingsView: View {
    let app: AppModel
    @State private var catalog: CatalogModel
    @State private var path = NavigationPath()
    @State private var isSigningOut = false
    @State private var asksToSignOut = false
    @State private var isSigningOutEverywhere = false
    @State private var asksToSignOutEverywhere = false
    /// Said under Account when signing out everywhere did not work, so no device was signed out.
    @State private var signOutEverywhereProblem: String?
    @State private var savedCourses: [SavedCourse]?
    /// Whether the server lets this account make questions, which is what Anthropic's row is for.
    @State private var maker: QuestionMakerStatus?
    /// The policy or terms page open over Settings, if one is.
    @State private var openPage: URL?
    @State private var isExporting = false
    /// Said under Export my bank when the file could not be made, so nothing was shared.
    @State private var exportProblem: String?
    /// The bank's file, while the share sheet is open over Settings.
    @State private var exported: SharedFile?
    /// Sign in with Apple again, while QBank's server has not confirmed her sign-in.
    @State private var apple: AppleSignInModel

    init(app: AppModel) {
        self.app = app
        _catalog = State(initialValue: CatalogModel(app: app))
        _apple = State(initialValue: AppleSignInModel(app: app))
    }

    /// Who the account rows say is signed in: the account's email, or her Apple Account when Apple
    /// shared none, or the server named it `<Apple's id>@apple.invalid`, which reaches no one.
    static func signedInName(_ account: Account?) -> String {
        guard let email = account?.email, !email.isEmpty, !email.hasSuffix("@apple.invalid") else { return "Your Apple Account" }
        return email
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: QBankSpacing.space7) {
                    account
                    if CloudModel.isOffered(to: app) {
                        CloudSection(app: app)
                    }
                    lock
                    if app.offersQuestionMaker, app.aiConsent.isAllowed || Twins.listsJobs(maker) {
                        anthropic
                    }
                    if catalog.isEditable {
                        semesters
                    }
                    look
                    onThisPhone
                    if BankExport.isOffered(to: app.account) {
                        yourBank
                    }
                    about
                    Text(Self.version)
                        .qbankFont(.footnote)
                        .foregroundStyle(.qbank(.text3))
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("settings.version")
                }
                .screenColumn()
                .padding(.top, QBankSpacing.space3)
                .padding(.bottom, QBankSpacing.space7)
            }
            .qbankScreenBackground()
            .navigationTitle("Settings")
            .screenColumnTitle()
            .refreshable {
                await catalog.load()
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .changePassword:
                    ChangePasswordView(app: app)
                case .linkApple:
                    LinkAppleView(app: app)
                case .connectAgent:
                    ConnectAgentView(app: app)
                case .deleteAccount(let withPassword):
                    // An invited account confirms with its password, as before; a store account,
                    // which has none, with a fresh Sign in with Apple.
                    if withPassword {
                        DeleteAccountView(app: app)
                    } else {
                        AppleDeleteAccountView(app: app)
                    }
                case .semester(let id):
                    SemesterView(catalog: catalog, id: id)
                case .savedForOffline:
                    SavedForOfflineView(app: app)
                }
            }
        }
        .webPageSheet($openPage)
        .sheet(item: $exported) { file in
            ShareSheet(file: file.url).ignoresSafeArea()
        }
        .task {
            guard catalog.isEditable else { return }
            await catalog.load()
        }
        .task {
            guard app.offersQuestionMaker, app.connection.isOnline else { return }
            maker = try? await app.client.questionMakerStatus()
        }
        .task(id: app.offline?.savedRevision) {
            savedCourses = await app.offline?.savedCourses()
        }
    }

    private var account: some View {
        VStack(alignment: .leading, spacing: QBankSpacing.space3) {
            accountRows
            if let problem = signOutEverywhereProblem {
                ProblemText(text: problem)
                    .padding(.horizontal, QBankSpacing.space5)
            }
        }
    }

    private var accountRows: some View {
        QBankListGroup(header: "Account") {
            VStack(alignment: .leading, spacing: 2) {
                Text("Signed in as")
                    .qbankFont(.footnote)
                    .foregroundStyle(.qbank(.text3))
                Text(Self.signedInName(app.account))
                    .qbankFont(.body)
                    .foregroundStyle(.qbank(.text1))
            }
            .frame(maxWidth: .infinity, minHeight: QBankSpacing.rowMin, alignment: .leading)
            .padding(.horizontal, QBankSpacing.rowPaddingHorizontal)
            .padding(.vertical, 11)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.account")
            if app.awaitsServer {
                awaitingServer
            }
            if app.kind.hasPassword {
                NavigationLink(value: SettingsRoute.changePassword) {
                    QBankListRow("Change password", showsChevron: true)
                }
                .buttonStyle(.qbankRow)
                .accessibilityIdentifier("settings.changePassword")
            }
            if LinkAppleModel.isOffered(to: app.account, kind: app.kind) {
                NavigationLink(value: SettingsRoute.linkApple) {
                    QBankListRow(
                        "Sign in with Apple",
                        detail: app.account?.signsInWithApple == true ? nil : "No password needed on a new \(Device.model)",
                        value: app.account?.signsInWithApple == true ? "Linked" : nil,
                        showsChevron: true
                    )
                }
                .buttonStyle(.qbankRow)
                .accessibilityIdentifier("settings.linkApple")
            }
            if app.kind.connectsAgents {
                NavigationLink(value: SettingsRoute.connectAgent) {
                    QBankListRow("Connect an agent", detail: AgentWording.settingsDetail, showsChevron: true)
                }
                .buttonStyle(.qbankRow)
                .accessibilityIdentifier("settings.connectAgent")
            }
            Button {
                if hasUnsent {
                    asksToSignOut = true
                } else {
                    signOut()
                }
            } label: {
                QBankListRow("Sign out", isDestructive: true) {
                    if isSigningOut {
                        ProgressView()
                    }
                }
            }
            .buttonStyle(.qbankRow)
            .disabled(isLeaving)
            .accessibilityIdentifier("settings.signOut")
            .confirmationDialog(
                "Sign out with answers still on this \(Device.noun)?",
                isPresented: $asksToSignOut,
                titleVisibility: .visible
            ) {
                Button("Sign out and delete", role: .destructive, action: signOut)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(waitingWarning)
            }
            // With no session on the server yet, there is nowhere else to sign out of.
            if !app.awaitsServer {
                signOutEverywhereRow
            }
            if DeleteAccountModel.isOffered(to: app.account, kind: app.kind) || AppleDeleteAccountModel.isOffered(to: app.account, kind: app.kind) {
                NavigationLink(value: SettingsRoute.deleteAccount(withPassword: app.kind.deletesWithPassword)) {
                    QBankListRow("Delete account", showsChevron: true, isDestructive: true)
                }
                .buttonStyle(.qbankRow)
                .disabled(isLeaving)
                .accessibilityIdentifier("settings.deleteAccount")
            }
        }
    }

    // Always asked, as on the web: it signs her out of every device, this one included.
    private var signOutEverywhereRow: some View {
        Button {
            asksToSignOutEverywhere = true
        } label: {
            QBankListRow("Sign out everywhere", isDestructive: true) {
                if isSigningOutEverywhere {
                    ProgressView()
                }
            }
        }
        .buttonStyle(.qbankRow)
        .disabled(isLeaving)
        .accessibilityIdentifier("settings.signOutEverywhere")
        .confirmationDialog(
            "Sign out of QBank on every device, including this one?",
            isPresented: $asksToSignOutEverywhere,
            titleVisibility: .visible
        ) {
            Button(hasUnsent ? "Sign out everywhere and delete" : "Sign out everywhere", role: .destructive, action: signOutEverywhere)
            Button("Cancel", role: .cancel) {}
        } message: {
            if hasUnsent {
                Text(waitingWarning)
            }
        }
    }

    /// QBank's server has not confirmed her Sign in with Apple: what that means, what it last said,
    /// and Sign in with Apple again to finish now.
    private var awaitingServer: some View {
        VStack(alignment: .leading, spacing: QBankSpacing.space3) {
            Text(Self.serverStatusLine(app))
                .qbankFont(.footnote)
                .foregroundStyle(.qbank(.text2))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.awaitsServer")
            if let problem = apple.problem ?? app.serverSignInProblem {
                ProblemText(text: problem)
            }
            AppleSignInButton(type: .continue, isWorking: apple.isSigningIn, identifier: "settings.continueWithApple") { window in
                Task { await apple.signIn(over: window) }
            }
            .disabled(isLeaving)
        }
        .padding(.horizontal, QBankSpacing.rowPaddingHorizontal)
        .padding(.vertical, 11)
    }

    /// What Settings says while QBank's server has not confirmed her Sign in with Apple: that QBank
    /// tries again on its own while a kept sign-in waits, or that only a new one connects this phone.
    static func serverStatusLine(_ app: AppModel) -> String {
        app.needsAppleSignInAgain ? AppleSignInWording.needsAppleSignInAgain : AppleSignInWording.awaitsServer
    }

    /// While she signs out here or everywhere, nothing else on her account can start.
    private var isLeaving: Bool {
        isSigningOut || isSigningOutEverywhere
    }

    /// Answers or exams on this phone that QBank does not have yet, which a sign-out deletes. An exam
    /// counts from its start, before it waits to be sent.
    private var hasUnsent: Bool {
        guard let offline = app.offline else { return false }
        return !offline.waiting.isEmpty || !offline.phoneExams.isEmpty
    }

    /// What a sign-out, here or everywhere, deletes from this phone: her answers and exams not yet sent.
    private var waitingWarning: String {
        Wording.signOutDeletes(answers: app.offline?.waiting.count ?? 0, exams: app.offline?.phoneExams.count ?? 0)
    }

    private func signOut() {
        isSigningOut = true
        Task { await app.signOut() }
    }

    /// Signs her out on every device, then goes to sign-in as a sign-out does. When QBank does not
    /// answer, she stays signed in here and the problem says why.
    private func signOutEverywhere() {
        isSigningOutEverywhere = true
        signOutEverywhereProblem = nil
        Task { await endEverySession() }
    }

    private func endEverySession() async {
        do {
            try await app.signOutEverywhere()
        } catch {
            signOutEverywhereProblem = Wording.problem(error)
        }
        isSigningOutEverywhere = false
    }

    /// The Face ID lock: on asks for Face ID first, so she sees it work; off needs nothing. A
    /// device with no passcode cannot lock, and says how to change that.
    private var lock: some View {
        let lock = app.lock
        let method = lock.method
        let isOn = Binding {
            lock.isEnabled || lock.isChecking
        } set: { on in
            if on {
                Task { await lock.turnOn() }
            } else {
                lock.turnOff()
            }
        }
        let footer =
            if let method {
                method == .passcode
                    ? "QBank asks for your passcode when it opens and each time you come back to it."
                    : "QBank asks for \(method.name) when it opens and each time you come back to it. Your passcode works too."
            } else {
                "Set a passcode for this \(Device.model) in the Settings app to lock QBank."
            }
        return QBankListGroup(header: "Lock", footer: footer) {
            Toggle(isOn: isOn) {
                Text("Lock with \(method?.name ?? "Face ID")")
                    .qbankFont(.body)
                    .foregroundStyle(.qbank(.text1))
            }
            .disabled(lock.isChecking || (method == nil && !lock.isEnabled))
            .padding(.horizontal, QBankSpacing.rowPaddingHorizontal)
            .padding(.vertical, 11)
            .frame(minHeight: QBankSpacing.rowMin)
            .accessibilityIdentifier("settings.lock")
        }
        .onAppear { lock.refresh() }
    }

    /// Whether her material may go to Anthropic, which Make questions and exam twins ask for the
    /// first time she uses either. Kept on this phone; off, they ask again.
    private var anthropic: some View {
        @Bindable var consent = app.aiConsent
        return QBankListGroup(header: AIConsentWording.settingsHeader, footer: AIConsentWording.settingsFooter) {
            Toggle(isOn: $consent.isAllowed) {
                Text(AIConsentWording.settingsTitle)
                    .qbankFont(.body)
                    .foregroundStyle(.qbank(.text1))
            }
            .padding(.horizontal, QBankSpacing.rowPaddingHorizontal)
            .padding(.vertical, 11)
            .frame(minHeight: QBankSpacing.rowMin)
            .accessibilityIdentifier("settings.anthropic")
        }
    }

    private var semesters: some View {
        QBankListGroup(
            header: "Semesters and courses",
            footer: "Open a semester for its name and dates. Add from Home's +; rename, move or archive a course by holding it on Home."
        ) {
            if let semesters = catalog.semesters {
                if semesters.isEmpty {
                    Text("No semesters yet. Add one from Home's +.")
                        .qbankFont(.body)
                        .foregroundStyle(.qbank(.text3))
                        .frame(maxWidth: .infinity, minHeight: QBankSpacing.rowMin, alignment: .leading)
                        .padding(.horizontal, QBankSpacing.rowPaddingHorizontal)
                        .padding(.vertical, 11)
                }
                ForEach(semesters) { semester in
                    NavigationLink(value: SettingsRoute.semester(semester.id)) {
                        QBankListRow(semester.name, detail: CatalogModel.summary(of: semester), showsChevron: true)
                    }
                    .buttonStyle(.qbankRow)
                    .accessibilityIdentifier("settings.semester.\(semester.number)")
                }
            } else if let problem = catalog.loadProblem {
                QBankListRow(problem, accessibilityChildren: .contain) {
                    Button("Try again") {
                        Task { await catalog.load() }
                    }
                    .buttonStyle(.qbank(.secondary, size: .small))
                    .accessibilityIdentifier("settings.semesters.retry")
                }
            } else {
                QBankListRow("Loading your semesters") {
                    ProgressView()
                }
            }
        }
    }

    /// Look, kept on this phone, and Color, which goes with her account to every device, as on the web.
    private var look: some View {
        @Bindable var store = app.look
        let palette = Binding {
            app.palette
        } set: { palette in
            Task { await app.pickPalette(palette) }
        }
        return VStack(alignment: .leading, spacing: QBankSpacing.space3) {
            QBankListGroup(
                header: "Look",
                footer: "Match device follows this device's light or dark setting. Color goes with your account to every device."
            ) {
                field("Look") {
                    QBankSegmentedControl("Look", selection: $store.look, options: Look.allCases.map { .init($0, $0.label) })
                        .accessibilityIdentifier("settings.look")
                }
                field("Color") {
                    QBankSegmentedControl("Color", selection: palette, options: Account.Palette.allCases.map { .init($0, $0.label) })
                        .accessibilityIdentifier("settings.color")
                }
            }
            if let problem = app.paletteProblem {
                ProblemText(text: problem)
                    .padding(.horizontal, QBankSpacing.space5)
            }
        }
    }

    /// A control with its name above it, as the web's labeled fields.
    private func field(_ label: String, @ViewBuilder control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: QBankSpacing.space2) {
            Text(label)
                .qbankFont(.footnote)
                .foregroundStyle(.qbank(.text3))
                // In line with the rows' text, 16pt in from the card.
                .padding(.horizontal, QBankSpacing.rowPaddingHorizontal - QBankSpacing.space3)
                .accessibilityHidden(true)
            control()
        }
        .padding(QBankSpacing.space3)
    }

    @ViewBuilder private var onThisPhone: some View {
        if app.kind.savesForOffline {
            savedForOffline
        }
    }

    private var savedForOffline: some View {
        let waiting = (app.offline?.waiting.count ?? 0) + (app.offline?.waitingExams.count ?? 0)
        return QBankListGroup(header: "On this \(Device.noun)") {
            NavigationLink(value: SettingsRoute.savedForOffline) {
                QBankListRow(
                    "Saved for offline",
                    detail: savedCourses.map { Wording.savedCourses($0) },
                    value: waiting > 0 ? "\(waiting) waiting" : nil,
                    showsChevron: true
                )
            }
            .buttonStyle(.qbankRow)
            .accessibilityIdentifier("settings.savedForOffline")
        }
    }

    /// Export my bank: the whole bank as one file in the share sheet, whichever side holds it. It
    /// only reads, so the bank is as it was after.
    private var yourBank: some View {
        VStack(alignment: .leading, spacing: QBankSpacing.space3) {
            QBankListGroup(
                header: "Your bank",
                footer: "Shares every question and all your progress as one file, to keep or to move."
            ) {
                Button(action: exportBank) {
                    QBankListRow("Export my bank", systemImage: "square.and.arrow.up", showsChevron: false) {
                        if isExporting {
                            ProgressView()
                        }
                    }
                }
                .buttonStyle(.qbankRow)
                .disabled(isExporting)
                .accessibilityIdentifier("settings.exportBank")
            }
            if let problem = exportProblem {
                ProblemText(text: problem)
                    .padding(.horizontal, QBankSpacing.space5)
                    .accessibilityIdentifier("settings.exportBank.problem")
            }
        }
    }

    private func exportBank() {
        isExporting = true
        exportProblem = nil
        Task {
            do {
                exported = SharedFile(url: try await app.exportBank())
            } catch let error as QBankError {
                if !app.handle(error) {
                    exportProblem = Wording.problem(error) ?? "The bank could not be exported. Try again."
                }
            } catch {
                exportProblem = "The bank could not be exported. Try again."
            }
            isExporting = false
        }
    }

    /// Where the policies are: the privacy policy and help on QBank's site, and Apple's standard
    /// terms of use, each in the system browser view.
    private var about: some View {
        QBankListGroup(header: "About") {
            aboutRow("Privacy policy", LegalLinks.privacyPolicy, id: "settings.privacy")
            aboutRow("Help", LegalLinks.help, id: "settings.help")
            aboutRow("Terms of use", LegalLinks.termsOfUse, id: "settings.terms")
        }
    }

    private func aboutRow(_ title: String, _ url: URL, id: String) -> some View {
        Button {
            openPage = url
        } label: {
            QBankListRow(title, systemImage: "arrow.up.right", showsChevron: false)
        }
        .buttonStyle(.qbankRow)
        .accessibilityIdentifier(id)
    }

    /// "QBank 0.1.0 (1)": the version and build, as Settings shows it.
    static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "QBank \(version) (\(build))"
    }
}
