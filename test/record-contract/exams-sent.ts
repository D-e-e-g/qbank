// Exams taken on the phone without a connection and sent once they are over (PUT /api/exams/{id}):
// one recorded, the same one sent again, one with an answer the server's scorer refuses, and the
// refusals the phone's waiting queue tells apart: an id another exam has, an exam that is not well
// formed, and a send without a session.

import { plain, source } from "./content";
import { STUDENT, World, expect, type CallInit, type Json } from "./world";

export async function recordSentExams(): Promise<World[]> {
  return [await sending()];
}

async function sending(): Promise<World> {
  const world = await World.boot("exams-sent", 24);
  await world.account(STUDENT, "synthetic-session-token");
  const semester = await world.ok("/api/semesters", 201, { method: "POST", json: { number: 1 } });
  const course = await world.ok("/api/courses", 201, { method: "POST", json: { semesterId: semester.str("id"), code: "NURS 101", title: "Invented Nursing Basics" } });
  const courseId = course.str("id");
  const imported = await world.ok("/api/imports", 201, {
    method: "POST",
    json: {
      source: source("Week 1 - Set 1: Invented basics", [plain("P1", "Invented topic 1"), plain("P2", "Invented topic 2"), plain("P3", "Invented topic 3")]),
      courseId,
      folderName: "Week 1",
      decision: "import",
    },
  });
  const detail = await world.ok(`/api/courses/${courseId}`, 200);
  const week1 = detail.find("folders", "name", "Week 1").str("id");
  const set = await world.ok(`/api/practice-sets/${imported.str("setId")}`, 200);
  const id = (publicId: string) => set.find("questions", "publicId", publicId).str("id");

  // Taken on the phone ten minutes ago, over two minutes: inside the server's limit, 90 seconds a question.
  const startedAt = new Date(Date.now() - 10 * 60_000).toISOString();
  const finishedAt = new Date(Date.now() - 8 * 60_000).toISOString();
  const sent = (questionIds: string[], answers: Json[]): Record<string, Json> => ({
    courseId,
    folderIds: [week1],
    weeks: ["Week 1"],
    pool: "all",
    practiceWeeks: null,
    questionIds,
    startedAt,
    finishedAt,
    endReason: "finished",
    answers,
  });
  const put = (json: Json, token?: string | null): CallInit => ({ method: "PUT", json, ...(token === undefined ? {} : { token }) });

  // Right on P2 in the order she saw, a guess and wrong on P1, and P3 not answered.
  const examId = "e1000000-0000-4000-8000-000000000241";
  const exam = sent(
    [id("P2"), id("P1"), id("P3")],
    [
      { clientAttemptId: world.clientId(), questionId: id("P2"), response: { type: "single", choice: 0 }, guessed: false, shuffle: { kind: "options", order: [2, 0, 1] } },
      { clientAttemptId: world.clientId(), questionId: id("P1"), response: { type: "single", choice: 1 }, guessed: true },
    ],
  );
  const recorded = await world.record("exam-record-practice", `/api/exams/${examId}`, 201, put(exam));
  expect(recorded.str("id") === examId && recorded.str("endReason") === "finished", "the exam was not recorded as finished under its own id", recorded.value);
  expect(recorded.list("leftOutAnswers").length === 0, "an answer was left out", recorded.value);
  const again = await world.record("exam-record-practice-again", `/api/exams/${examId}`, 200, put(exam));
  expect(again.str("receivedAt") === recorded.str("receivedAt"), "sending it again recorded it again", again.value);

  // An answer in another format than its question: left out, and the exam recorded without it. One
  // question has 90 seconds, so the two minutes it took are recorded as a timeout at its end.
  const leftOut = await world.record(
    "exam-record-left-out",
    "/api/exams/e1000000-0000-4000-8000-000000000242",
    201,
    put(sent([id("P1")], [{ clientAttemptId: world.clientId(), questionId: id("P1"), response: { type: "sata", picks: [0] }, guessed: false }])),
  );
  expect(leftOut.list("leftOutAnswers").length === 1, "the answer the scorer refuses was not left out", leftOut.value);
  expect(leftOut.str("endReason") === "timeout", "a finish past the limit was not recorded as a timeout", leftOut.value);

  // An exam the server ran has this id.
  const started = await world.ok(`/api/courses/${courseId}/exams`, 201, { method: "POST", json: { folderIds: [week1], pool: "all", replaces: null } });
  const serverExamId = started.str("id");
  await world.record("exam-record-id-taken", `/api/exams/${serverExamId}`, 409, put(sent([id("P1")], [])));
  await world.record("exam-record-repeated-question", "/api/exams/e1000000-0000-4000-8000-000000000243", 400, put(sent([id("P1"), id("P1")], [])));
  await world.record("exam-record-signed-out", "/api/exams/e1000000-0000-4000-8000-000000000244", 401, put(sent([id("P1")], []), null));

  world.name(semester.str("id"), "5e000000-0000-4000-8000-000000000241");
  world.name(courseId, "c0000000-0000-4000-8000-000000000241");
  world.name(week1, "f0000000-0000-4000-8000-000000000241");
  world.name(imported.str("setId"), "5e700000-0000-4000-8000-000000000241");
  world.name(serverExamId, "e0000000-0000-4000-8000-000000000241");
  await world.close();
  return world;
}
