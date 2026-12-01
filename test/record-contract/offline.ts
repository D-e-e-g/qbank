// What a phone reads to take an exam with no connection, and the exam it sends afterwards: a
// course with an exam bank and a folder without one, each folder's exam pool by question id, an
// exam set read as the phone saves it, and an exam taken on the phone, sent once and again.

import { plain, source } from "./content";
import { STUDENT, World, expect, type Json } from "./world";

export async function recordOffline(): Promise<World[]> {
  const world = await World.boot("offline", 23);
  await world.account(STUDENT, "synthetic-session-token");
  const semester = await world.ok("/api/semesters", 201, { method: "POST", json: { number: 2 } });
  const course = await world.ok("/api/courses", 201, { method: "POST", json: { semesterId: semester.str("id"), code: "NURS 201", title: "Invented Offline Nursing" } });
  const courseId = course.str("id");
  const coursePath = `/api/courses/${courseId}`;
  const file = async (text: string, folderName: string) =>
    world.ok("/api/imports", 201, { method: "POST", json: { source: text, courseId, folderName, decision: "import" } });
  const basics = await file(source("Week 1 - Set 1: Invented basics", [plain("Q1", "Invented topic 1"), plain("Q2", "Invented topic 2")]), "Week 1");
  // Week 1's exam bank: an exam twin of each of its practice questions.
  const bank = await file(
    source("Week 1 exam bank", [plain("E1", "Invented exam topic 1", "exam", "Q1"), plain("E2", "Invented exam topic 2", "exam", "Q2")], { kind: "exam", desc: "Invented exam questions." }),
    "Week 1",
  );
  const followUp = await file(source("Week 2 - Set 1: Invented follow-up", [plain("R1", "Invented week 2 topic 1"), plain("R2", "Invented week 2 topic 2")]), "Week 2");
  const week1 = basics.str("folderId");
  const week2 = followUp.str("folderId");
  const setId = basics.str("setId");
  const bankId = bank.str("setId");
  const followUpId = followUp.str("setId");

  const first = await world.ok(`/api/practice-sets/${setId}`, 200);
  const second = await world.ok(`/api/practice-sets/${followUpId}`, 200);
  const examSet = await world.record("practice-set-exam", `/api/practice-sets/${bankId}`, 200);
  expect(examSet.str("kind") === "exam", "the exam set did not read as one", examSet.value);
  const practiceId = (publicId: string) => first.find("questions", "publicId", publicId).str("id");
  const followUpQuestion = (publicId: string) => second.find("questions", "publicId", publicId).str("id");
  const bankQuestion = (publicId: string) => examSet.find("questions", "publicId", publicId).str("id");

  // She misses one practice question of each week, so each folder has something wrong: in Week 1
  // the exam twin of the one she missed.
  for (const questionId of [practiceId("Q1"), followUpQuestion("R1")]) {
    await world.ok("/api/attempts", 201, { method: "POST", json: { clientAttemptId: world.clientId(), questionId, response: { type: "single", choice: 1 }, guessed: false } });
  }
  await world.ok(`${coursePath}/review`, 200);
  await world.ok(`${coursePath}/exams`, 200);

  const pools = await world.record("exam-pools", `${coursePath}/exam-pools`, 200);
  const bankPool = pools.find("folders", "id", week1);
  expect(bankPool.str("source") === "exam" && bankPool.list("questionIds").length === 2, "Week 1 does not draw its exam bank", pools.value);
  expect(bankPool.list("wrongQuestionIds").map((id) => id.str()).join() === bankQuestion("E1"), "the twin of her miss is not Week 1's wrong pool", pools.value);

  // An exam over both folders, taken on the phone ten minutes ago: one answer right, one wrong, one
  // the scorer refuses, and one question not answered.
  const examId = world.clientId();
  const minutesAgo = (minutes: number) => new Date(Date.now() - minutes * 60_000).toISOString();
  const answer = (questionId: string, response: Json): Json => ({
    clientAttemptId: world.clientId(),
    questionId,
    response,
    guessed: false,
    shuffle: { kind: "options", order: [2, 0, 1] },
  });
  const taken: Json = {
    courseId,
    folderIds: [week1, week2],
    weeks: ["Week 1", "Week 2"],
    pool: "all",
    practiceWeeks: ["Week 2"],
    questionIds: [followUpQuestion("R1"), bankQuestion("E1"), followUpQuestion("R2"), bankQuestion("E2")],
    startedAt: minutesAgo(10),
    finishedAt: minutesAgo(6),
    endReason: "finished",
    answers: [
      answer(followUpQuestion("R1"), { type: "single", choice: 0 }),
      answer(bankQuestion("E1"), { type: "single", choice: 1 }),
      answer(followUpQuestion("R2"), { type: "sata", picks: [0] }),
    ],
  };
  const examPath = `/api/exams/${examId}`;
  const recorded = await world.record("exam-record", examPath, 201, { method: "PUT", json: taken });
  expect(recorded.list("leftOutAnswers").length === 1 && !recorded.isNull("receivedAt"), "the exam was not recorded with one answer left out", recorded.value);
  const again = await world.record("exam-record-again", examPath, 200, { method: "PUT", json: taken });
  expect(again.str("receivedAt") === recorded.str("receivedAt"), "sending it again recorded it again", again.value);
  await world.record("exam-recorded", examPath, 200);
  await world.record("exam-setup-recorded", `${coursePath}/exams`, 200);

  world.name(semester.str("id"), "5e000000-0000-4000-8000-000000000801");
  world.name(courseId, "c0000000-0000-4000-8000-000000000801");
  world.name(week1, "f0000000-0000-4000-8000-000000000801");
  world.name(week2, "f0000000-0000-4000-8000-000000000802");
  world.name(setId, "5e700000-0000-4000-8000-000000000801");
  world.name(bankId, "5e700000-0000-4000-8000-000000000802");
  world.name(followUpId, "5e700000-0000-4000-8000-000000000803");
  await world.close();
  return [world];
}
