// Records every QBankKit contract fixture live against the server this directory is copied into.
//
// test/record-contract.sh copies this directory to apps/api/scripts in a scratch checkout and
// runs it with that package's tsx. The imports are the server's own source; they do not resolve
// from the iPhone repository. Each scenario boots its own throwaway server over an in-memory
// database, signs in with invented accounts, drives the real routes (Make questions and exam
// twins with the server's fake model), and keeps the exchanges it names. Every fixture is written
// stamped with the commit, openapi.json is copied, and pin.json names the commit. The server's
// conformance corpora, its import cases and its hot spot grading cases, are copied byte for byte,
// and each one's .pin.json names the same commit and the copy's hash. Each world is also written as a transcript in transcripts/: all its
// calls in order, named or not, so a replay of the requests meets the same state the recording did.
// It does not fetch or modify the checkout, and it fails when a fixture or a transcript in the
// directory has no scenario.

import { createHash } from "node:crypto";
import { copyFileSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { recordAccountDeletion } from "./account";
import { recordAdmin } from "./admin";
import { recordAgents } from "./agents";
import { recordDeletion } from "./deletion";
import { recordExamLength } from "./exam-length";
import { recordSentExams } from "./exams-sent";
import { recordMakeQuestions } from "./make-questions";
import { recordOffline } from "./offline";
import { recordOrganizing } from "./organize";
import { recordPractice } from "./practice";
import { recordSessions } from "./session";
import { recordTopics } from "./topics";
import { recordTwins } from "./twins";
import type { Json, World } from "./world";

// The API image published for a commit, the same digest the web app's pin records.
// A newer checkout has no digest here; set QBANK_API_IMAGE for that re-pin.
const IMAGES: Record<string, string> = {
  d0db2444f2c236c3591aab3d9a0532631385ff85: "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:1b96e033f30450ce38b951cd77704a7b9afe0f216b8e50a554720b56ba4513bf",
  "6b807f891e952f9dc3483c0f8b10ca032cd22983": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:dce87fedb83d25371c9aad8d2f3ae2dd72159cb230ea2c2b0e5b13f17a872060",
  c033890813f6a2c76a23688d2cf457fdd0ae7d62: "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:5604fbb1ea804c87de595cd556a01ec224ad34a0557d99c34c64c741e7c44961",
  f4b1bb4033ad15b09619ad1c885e9eeb071a1c4f: "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:69f9859a78e7473d5b082e70005024bd9c9cb1dd049e4082979163cb34eeb5ee",
  "9d2e5a265972afbc9495ebc682250b3418e8e9e7": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:8f67dec72ed330427d62e7c8b236cad88791b65a0173ca9e77212c229b0927bb",
  "30c52a4151b457b9134814352dc171c1200c4aef": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:8bf01f7ba14408bc5d8b22f39b63e8ba46416c437eede0dfe0c3952193dad87b",
  c76c09b863392d22575f230cad18cfeca8a4da52: "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:4097b7801a1925966126834785c5b75e22ddd55d4e68a8b240da50e671a2d5ea",
  "8e7eef46a434e1de1bb679021e51b6c40543455c": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:bf1aeedcb4a4082006ef0554f0977515e24d030b3a25ccfc39349915bf9ec39e",
  "6acfbcfcd662769400ce1cd99512bfa6ae4b0c50": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:6a50b3571d305bbd6696e1e26dbb7d07101d27b84c307f0f8d21e5df90654a5c",
  f7c237391ee5d956070660c5f09577f75873ca63: "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:2618da990fad47672234586c261354b7c4ec82e6c3b17af37956654f2c108878",
  cfb52a360d6b8be5b602eb3431e2fab893bb672e: "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:4d54c9bbc2337d3ba4312933e360707724dd5b1bd89cc83ce1b794fc3f00b53e",
  "3501671a3e21bd48bf69f6b6f0b831b5d90506c6": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:faa743d8dc0c5300c15743e231c608369fab64fc5f2162b5663e6e6127a3dd02",
  d86a61f20f1cc4436c3ad09f655881297bfda187: "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:2c1d5fdcae64001a1c43868c1ee685ceda40cd4807dd8471d1da38ecd89c6bd7",
  "0c1df0051099818db12920f7b1d22a035a495dc5": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:bc8a254986352974a0ed686175d9cc5ef04656724a74165c16e8106726e3a097",
  "9a3e5efeb2f8418db88080cfcf77051e0e94fe23": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:07efe69adbc878619705a0ad4f0f6eee363944f608d022811e7d46421b2696af",
  "01462dc0615fa742318dc1aab9c8e4e5cb3341dc": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:6c5af77d1c2d8fc2690fde29d8db1265a0baf2212d10947bbec30ede281a320e",
  "9d37f3a36bbfc0600704feb321e7edb929785af9": "ghcr.io/d-e-e-g/nclex-qbank-api@sha256:4deaf66f41dac0e68370fdde73786a4908d361c90998afdf7e5986965dc55430",
};

const SCENARIOS: (() => Promise<World[]>)[] = [recordAdmin, recordSessions, recordAccountDeletion, recordAgents, recordPractice, recordOrganizing, recordDeletion, recordTopics, recordMakeQuestions, recordTwins, recordOffline, recordSentExams, recordExamLength];

const [commit, fixturesDir, openapiPath] = process.argv.slice(2);
if (commit === undefined || fixturesDir === undefined || openapiPath === undefined || !/^[0-9a-f]{40}$/.test(commit)) {
  throw new Error("usage: main.ts <full-commit> <Fixtures-dir> <openapi.json>");
}
const image = process.env.QBANK_API_IMAGE ?? IMAGES[commit];
if (image === undefined || image === "") throw new Error(`No API image for ${commit}. Set QBANK_API_IMAGE to the image built from it.`);

const recorded = new Map<string, Json>();
const transcripts = new Map<string, Json>();
for (const scenario of SCENARIOS) {
  for (const world of await scenario()) {
    for (const [name, fixture] of world.fixtures(commit)) {
      if (recorded.has(name)) throw new Error(`${name} is recorded by two scenarios`);
      recorded.set(name, fixture);
    }
    if (transcripts.has(world.label)) throw new Error(`${world.label} is the name of two worlds`);
    transcripts.set(world.label, world.transcript(commit));
  }
}

/** The names of the .json files in `dir` that `kept` does not hold. */
function unkept(dir: string, kept: Map<string, Json>): string[] {
  return readdirSync(dir)
    .filter((file) => file.endsWith(".json"))
    .map((file) => file.slice(0, -".json".length))
    .filter((name) => !kept.has(name));
}

const contractDir = join(fixturesDir, "contract");
const transcriptDir = join(fixturesDir, "transcripts");
mkdirSync(transcriptDir, { recursive: true });
const unrecorded = unkept(contractDir, recorded);
const untranscribed = unkept(transcriptDir, transcripts);
for (const [name, fixture] of recorded) {
  writeFileSync(join(contractDir, `${name}.json`), `${JSON.stringify(fixture, null, 2)}\n`);
}
for (const [name, transcript] of transcripts) {
  writeFileSync(join(transcriptDir, `${name}.json`), `${JSON.stringify(transcript, null, 2)}\n`);
}
const repository = "D-e-e-g/qbank-server";
copyFileSync(openapiPath, join(fixturesDir, "openapi.json"));
writeFileSync(join(fixturesDir, "pin.json"), `${JSON.stringify({ repository, commit, path: "apps/api/openapi.json", image }, null, 2)}\n`);

// openapi.json is at apps/api/ of the checkout, so the checkout is two directories up.
for (const name of ["import-cases", "hotspot-score-cases"]) {
  const corpusPath = `packages/questions/conformance/${name}.json`;
  const corpus = readFileSync(join(dirname(openapiPath), "../..", corpusPath));
  writeFileSync(join(fixturesDir, `${name}.json`), corpus);
  const sha256 = createHash("sha256").update(corpus).digest("hex");
  writeFileSync(join(fixturesDir, `${name}.pin.json`), `${JSON.stringify({ repository, commit, path: corpusPath, sha256 }, null, 2)}\n`);
}
console.log(`recorded ${String(recorded.size)} fixtures and ${String(transcripts.size)} transcripts live at ${commit}`);
if (unrecorded.length > 0) {
  throw new Error(`No scenario records these fixtures: ${unrecorded.join(", ")}`);
}
if (untranscribed.length > 0) {
  throw new Error(`No world records these transcripts: ${untranscribed.join(", ")}`);
}
