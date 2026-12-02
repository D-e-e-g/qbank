/// When the bank received an exam taken on the phone and sent once it was over (`PUT /api/exams/{id}`),
/// as the server's `received_at`. Null for an exam the bank ran itself, and for every exam already in
/// the file.
enum ExamReceivedStep {
    static let step = SchemaStep(
        number: 3, name: "when an exam sent once it was over was received",
        statements: ["ALTER TABLE study_session ADD COLUMN \(Column.time("received_at", null: true))"])
}
