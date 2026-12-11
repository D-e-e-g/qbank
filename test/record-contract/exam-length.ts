// The exam length chosen at the start: 20, 40 (the default), 60 or all of the ticked folders'
// questions, each at 90 seconds. Exam setup's preview at each length over one folder and over the
// folder holding fewer than the length, an exam of all of them over two folders, a start at a length
// the server refuses, an exam of 60 taken on the phone and sent once it was over, and last, exams of
// 20 and 60 drawn over the two folders in proportion. The server picks which questions a shorter
// exam draws at random, so those come last: a replay proves every step before them whole.

import { plain, source } from "./content";
import { STUDENT, World, expect, type Doc, type Json } from "./world";

export async function recordExamLength(): Promise<World[]> {
  const world = await World.boot("exam-length", 25);
  await world.account(STUDENT, "synthetic-session-token");
  const semester = await world.ok("/api/semesters", 201, { method: "POST", json: { number: 3 } });
  const course = await world.ok("/api/courses", 201, { method: "POST", json: { semesterId: semester.str("id"), code: "NURS 301", title: "Invented Exam Lengths" } });
  const courseId = course.str("id");
  const exams = `/api/courses/${courseId}/exams`;
  const file = async (folderName: string, prefix: string, count: number) => {
    const questions = Array.from({ length: count }, (_, index) => plain(`${prefix}${String(index + 1)}`, `Invented ${folderName} topic ${String(index + 1)}`));
    return world.ok("/api/imports", 201, { method: "POST", json: { source: source(`${folderName} - Set 1: Invented review`, questions), courseId, folderName, decision: "import" } });
  };
  // 30 and 45 questions: 75 in all, more than 60.
  const first = await file("Week 1", "A", 30);
  const second = await file("Week 2", "B", 45);
  const week1 = first.str("folderId");
  const week2 = second.str("folderId");
  // Read as the phone saves them, so the exam sent from the phone names questions in their set order.
  const ids = async (setId: string) => (await world.ok(`/api/practice-sets/${setId}`, 200)).list("questions").map((question) => question.str("id"));
  const firstIds = await ids(first.str("setId"));
  const secondIds = await ids(second.str("setId"));

  const plan = (doc: Doc, questions: number, seconds: number, what: string) => {
    const preview = doc.get("preview");
    expect(preview.num("questionCount") === questions && preview.num("timeLimitSeconds") === seconds, what, doc.value);
  };
  const setup = await world.record("exam-setup-lengths", exams, 200);
  const rules = setup.get("rules");
  expect(rules.list("lengths").map((length) => length.value).join() === "20,40,60,all" && rules.num("allMaxQuestions") === 1000, "the rules do not publish the lengths", rules.value);
  // Over Week 2's 45: 20 of them in 30 minutes, all 45 at 60 since it holds fewer, and all 45.
  plan(await world.record("exam-setup-length-20", exams, 200, { query: { folderIds: week2, pool: "all", length: "20" } }), 20, 1800, "length 20 is not 20 in 30 minutes");
  plan(await world.record("exam-setup-length-fewer", exams, 200, { query: { folderIds: week2, pool: "all", length: "60" } }), 45, 4050, "a folder of 45 at length 60 is not all 45");
  plan(await world.record("exam-setup-length-all", exams, 200, { query: { folderIds: week2, pool: "all", length: "all" } }), 45, 4050, "length all is not all 45");

  // Over both folders, in proportion to their sizes: all 75, then 8 + 12 of 20 and 24 + 36 of 60.
  const start = async (name: string, length: Json, questions: number) => {
    const exam = await world.record(name, exams, 201, { method: "POST", json: { folderIds: [week1, week2], pool: "all", length, replaces: null } });
    expect(exam.list("questions").length === questions && exam.num("timeLimitSeconds") === questions * 90, `${name} did not draw ${String(questions)} at 90 seconds each`, exam.value);
    await world.ok(`/api/exams/${exam.str("id")}/finish`, 200, { method: "POST", json: { reason: "left" } });
  };
  await start("exam-start-length-all", "all", 75);
  await world.record("exam-start-length-invalid", exams, 400, { method: "POST", json: { folderIds: [week1, week2], pool: "all", length: 30, replaces: null } });

  // An exam of 60 drawn on the phone, 24 + 36, finished after an hour: inside its 90 minutes.
  const startedAt = new Date(Date.now() - 70 * 60_000).toISOString();
  const finishedAt = new Date(Date.now() - 10 * 60_000).toISOString();
  const questionIds = [...firstIds.slice(0, 24), ...secondIds.slice(0, 36)];
  const recorded = await world.record("exam-record-length-60", "/api/exams/e1000000-0000-4000-8000-000000000251", 201, {
    method: "PUT",
    json: { courseId, folderIds: [week1, week2], weeks: ["Week 1", "Week 2"], pool: "all", practiceWeeks: null, questionIds, startedAt, finishedAt, endReason: "finished", answers: [] },
  });
  expect(recorded.num("timeLimitSeconds") === 5400 && recorded.str("endReason") === "finished", "an exam of 60 sent from the phone was not timed at 90 minutes", recorded.value);
  await world.record("exam-setup-after-lengths", exams, 200);

  await start("exam-start-length-20", 20, 20);
  await start("exam-start-length-60", 60, 60);

  world.name(semester.str("id"), "5e000000-0000-4000-8000-000000000a01");
  world.name(courseId, "c0000000-0000-4000-8000-000000000a01");
  world.name(week1, "f0000000-0000-4000-8000-000000000a01");
  world.name(week2, "f0000000-0000-4000-8000-000000000a02");
  world.name(first.str("setId"), "5e700000-0000-4000-8000-000000000a01");
  world.name(second.str("setId"), "5e700000-0000-4000-8000-000000000a02");
  await world.close();
  return [world];
}
