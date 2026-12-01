import Observation
import QBankDesign
import QBankKit
import SwiftUI

/// Saved for offline, opened from Settings, from "3 waiting to send" on Home, or from the runner.
struct SavedForOfflineRoute: Hashable {}

/// A finished exam waiting on the phone, as Saved for offline lists it: "1 exam", "NURS 310 ·
/// finished 8:42 PM".
nonisolated struct WaitingExamRow: Identifiable, Equatable {
    let id: String
    /// Its course's code, or its topic's name.
    let courseName: String
    let finishedAt: Date
}

/// What Saved for offline lists: the waiting exams and answers, and the courses saved on the phone.
@Observable
final class SavedForOfflineModel {
    private(set) var exams: [WaitingExamRow] = []
    private(set) var groups: [WaitingGroup] = []
    private(set) var courses: [SavedCourse]?

    let app: AppModel

    init(app: AppModel) {
        self.app = app
    }

    var offline: OfflineStore? { app.offline }

    func load() async {
        guard let offline else {
            exams = []
            groups = []
            courses = []
            return
        }
        exams = await rows(offline.waitingExams.map { ($0.id, $0.record.courseID, $0.record.finishedAt) })
        groups = await offline.waitingGroups()
        courses = await offline.savedCourses()
    }

    /// An exam's course by its saved copy, or "Exam" when the course is not saved.
    func rows(_ exams: [(id: String, courseID: String, finishedAt: Date)]) async -> [WaitingExamRow] {
        var rows: [WaitingExamRow] = []
        for exam in exams {
            let course = await offline?.saved(.course(exam.courseID))?.value
            rows.append(WaitingExamRow(id: exam.id, courseName: course.map(Wording.name) ?? "Exam", finishedAt: exam.finishedAt))
        }
        return rows
    }

    /// Sends the waiting answers and exams now rather than waiting for the next try.
    func sendNow() async {
        await offline?.send()
        await load()
    }
}

/// Where she sees what is on the phone and what has not reached QBank yet: the answers waiting to
/// be sent, with Send now, and the courses saved for practicing without signal.
struct SavedForOfflineView: View {
    @State private var model: SavedForOfflineModel

    init(app: AppModel) {
        _model = State(initialValue: SavedForOfflineModel(app: app))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: QBankSpacing.space7) {
                if let problem = model.offline?.problem {
                    ProblemText(text: problem)
                        .padding(.horizontal, QBankSpacing.space5)
                }
                waiting
                if let offline = model.offline, !offline.notSaved.isEmpty || !offline.notSavedExams.isEmpty {
                    refused(offline.notSaved, exams: offline.notSavedExams)
                }
                courses
            }
            .screenColumn()
            .padding(.top, QBankSpacing.space3)
            .padding(.bottom, QBankSpacing.space7)
        }
        .qbankScreenBackground()
        .navigationTitle("Saved for offline")
        .screenColumnTitle()
        .refreshable { await model.load() }
        .task(id: model.offline?.waiting) { await model.load() }
        .task(id: model.offline?.waitingExams) { await model.load() }
        .onChange(of: model.offline?.savedRevision) {
            Task { await model.load() }
        }
    }

    private var waiting: some View {
        let isSending = model.offline?.isSending ?? false
        let isEmpty = (model.offline?.waiting.isEmpty ?? true) && (model.offline?.waitingExams.isEmpty ?? true)
        return QBankListGroup(
            header: "Waiting to send",
            footer: isEmpty ? nil : "They also send by themselves as soon as the \(Device.noun) is online."
        ) {
            if isEmpty {
                QBankListRow("Nothing waiting", detail: "Every answer and exam you finished is saved on QBank.")
                    .accessibilityIdentifier("savedForOffline.nothingWaiting")
            } else {
                ForEach(model.exams) { exam in
                    QBankListRow("1 exam", detail: "\(exam.courseName) · finished \(Wording.time(exam.finishedAt))")
                        .accessibilityIdentifier("savedForOffline.exam.\(exam.courseName)")
                }
                ForEach(model.groups) { group in
                    QBankListRow(
                        Wording.count(group.count, "answer"),
                        detail: "\(group.title) · \(Wording.answered(from: group.firstAnsweredAt, to: group.lastAnsweredAt))"
                    )
                    .accessibilityIdentifier("savedForOffline.waiting.\(group.title)")
                }
                Button {
                    Task { await model.sendNow() }
                } label: {
                    QBankListRow("Send now", systemImage: "arrow.up.circle") {
                        if isSending {
                            ProgressView()
                        }
                    }
                }
                .buttonStyle(.qbankRow)
                .disabled(isSending)
                .accessibilityIdentifier("savedForOffline.sendNow")
            }
        }
    }

    private func refused(_ notSaved: [RefusedAttempt], exams: [RefusedExam]) -> some View {
        QBankListGroup(
            header: "Not saved",
            footer: exams.isEmpty
                ? "QBank refused these answers, so they were not saved. Answer the questions again to save them."
                : "QBank refused these, so they were not saved. An exam’s result stays on this \(Device.noun) until you dismiss it."
        ) {
            ForEach(exams, id: \.exam.id) { refused in
                QBankListRow("1 exam", detail: Wording.problem(refused.error) ?? "QBank refused it.")
                    .accessibilityIdentifier("savedForOffline.notSavedExam")
            }
            ForEach(notSaved, id: \.attempt.id) { refused in
                QBankListRow("1 answer", detail: Wording.problem(refused.error) ?? "QBank refused it.")
            }
            Button {
                Task { await model.offline?.dismissNotSaved() }
            } label: {
                QBankListRow("Dismiss")
            }
            .buttonStyle(.qbankRow)
            .accessibilityIdentifier("savedForOffline.dismissNotSaved")
        }
    }

    private var courses: some View {
        QBankListGroup(
            header: model.courses?.contains { $0.kind == .topic } == true ? "Courses and topics on this \(Device.noun)" : "Courses on this \(Device.noun)",
            footer: "Courses save by themselves while the app is online, so every set can be practiced without signal."
        ) {
            if let courses = model.courses {
                if courses.isEmpty {
                    QBankListRow("Nothing saved yet", detail: "Open Home with a connection to save your courses.")
                }
                ForEach(courses) { course in
                    // A topic is called by its name alone.
                    QBankListRow(course.kind == .topic ? course.title : "\(course.code) \(course.title)", detail: Wording.savedCourse(course))
                        .accessibilityIdentifier("savedForOffline.course.\(Wording.name(course))")
                }
            } else {
                QBankListRow("Reading what is saved") {
                    ProgressView()
                }
            }
        }
    }
}
