#!/usr/bin/env bash
# Checks for test/rerun-dropped-mac-jobs.sh, which reruns the failed jobs of an
# xcode.yml run when every one was dropped at the hand-off to the Mac.
# TEMPORARY, like the script: remove both together.
#
# Run by test/release-checks.sh. Credential-free and network-free: it reads the
# workflow file, then runs the script whole against a fake gh that serves a
# synthetic run, its jobs, their annotations and the run list from a temporary
# directory, and records every rerun it is asked for.
# shellcheck disable=SC2016 # the fake programs are single-quoted on purpose
set -u

cd "$(dirname "$0")/.." || exit 1

FAILURES=0
fail() {
  echo "FAIL: $1" >&2
  FAILURES=$((FAILURES + 1))
}
pass() {
  echo "ok: $1"
}

for tool in jq ruby; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "FAIL: $tool is required by test/rerun-dropped-mac-jobs-checks.sh" >&2
    exit 1
  fi
done

# A workflow_run job holds a token that can write, so it starts only for this
# repository's own Xcode runs that failed or were cancelled, stays on GitHub's
# Linux, checks out main and never the run's code, and takes only the run's id
# and attempt from the event.
export RERUN_IF="github.event.workflow_run.head_repository.full_name == github.repository && (github.event.workflow_run.conclusion == 'failure' || github.event.workflow_run.conclusion == 'cancelled')"
if out="$(ruby -ryaml -e '
  abort "xcode.yml is not named Xcode, the name this workflow listens for" unless YAML.load_file(ARGV[1])["name"] == "Xcode"
  wf = YAML.load_file(ARGV[0])
  on = wf[true] || wf["on"]
  expected_on = { "workflow_run" => { "workflows" => ["Xcode"], "types" => ["completed"] } }
  abort "on: is #{on.inspect}, expected #{expected_on.inspect}" unless on == expected_on
  abort "top-level permissions are #{wf["permissions"].inspect}, expected {}" unless wf["permissions"] == {}
  jobs = wf["jobs"] || {}
  abort "jobs are #{jobs.keys.inspect}, expected [\"rerun\"]" unless jobs.keys == ["rerun"]
  job = jobs["rerun"]
  abort "it runs on #{job["runs-on"].inspect}" unless job["runs-on"] == "ubuntu-latest"
  abort "if: is #{job["if"].inspect}, expected #{ENV["RERUN_IF"].inspect}" unless job["if"] == ENV["RERUN_IF"]
  expected = { "actions" => "write", "checks" => "read", "contents" => "read" }
  abort "permissions are #{job["permissions"].inspect}, expected #{expected.inspect}" unless job["permissions"] == expected
  abort "it sets no timeout-minutes" unless job["timeout-minutes"].is_a?(Integer)
  steps = job["steps"] || []
  abort "steps are #{steps.map { |s| s["name"] }.inspect}, expected a checkout and the script" unless steps.length == 2
  checkout, script = steps
  unless checkout["uses"].to_s.start_with?("actions/checkout@") && checkout["with"] == { "persist-credentials" => false }
    abort "the first step must check out main with no ref and no kept credentials (got #{checkout.inspect})"
  end
  abort "the second step runs #{script["run"].inspect}" unless script["run"] == "./test/rerun-dropped-mac-jobs.sh"
  env = { "GH_TOKEN" => "${{ github.token }}", "RUN_ID" => "${{ github.event.workflow_run.id }}", "RUN_ATTEMPT" => "${{ github.event.workflow_run.run_attempt }}" }
  abort "its env is #{script["env"].inspect}, expected only the token and the run id and attempt" unless script["env"] == env
' .github/workflows/rerun-dropped-mac-jobs.yml .github/workflows/xcode.yml 2>&1)"; then
  pass "rerun-dropped-mac-jobs.yml reruns only this repository's Xcode runs, from Linux, with the least it needs"
else
  fail "rerun-dropped-mac-jobs.yml reruns only this repository's Xcode runs, from Linux, with the least it needs: $out"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/qbank-rerun-dropped-check.XXXXXX")" || exit 1
# shellcheck disable=SC2317,SC2329 # invoked by the trap
cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# The fake answers only the calls the script may make, for run 500 attempt
# $ATTEMPT. A file that is not there is a failed request. The run list records
# the query it was asked for, refuse makes the rerun fail, and run-after.json is
# the run as read after a rerun was asked for.
mkdir "$work/bin"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'set -eu' \
  '[ "$1" = api ] || exit 90' \
  'shift' \
  'repo=repos/D-e-e-g/qbank' \
  'api=$repo/actions' \
  'if [ "$1" = -X ]; then' \
  '  [ "$2" = POST ] && [ "$3" = "$api/runs/500/rerun-failed-jobs" ] || exit 91' \
  '  echo 500 >>"$FIXTURES/reran"' \
  '  [ ! -e "$FIXTURES/refuse" ] || exit 1' \
  '  echo "{}"' \
  '  exit 0' \
  'fi' \
  'case "$1" in' \
  '  "$api/runs/500/attempts/$ATTEMPT") cat "$FIXTURES/attempt.json" ;;' \
  '  "$api/runs/500/attempts/$ATTEMPT/jobs?per_page=100") cat "$FIXTURES/jobs.json" ;;' \
  '  "$repo/check-runs/"*"/annotations?per_page=100")' \
  '    id="${1#"$repo/check-runs/"}"' \
  '    cat "$FIXTURES/annotations-${id%%/*}.json"' \
  '    ;;' \
  '  "$api/runs/500")' \
  '    if [ -s "$FIXTURES/reran" ] && [ -e "$FIXTURES/run-after.json" ]; then' \
  '      cat "$FIXTURES/run-after.json"' \
  '    else' \
  '      cat "$FIXTURES/run.json"' \
  '    fi' \
  '    ;;' \
  '  "$api/workflows/xcode.yml/runs?"*)' \
  '    echo "${1#*\?}" >"$FIXTURES/query"' \
  '    cat "$FIXTURES/runs.json"' \
  '    ;;' \
  '  *) exit 93 ;;' \
  'esac' >"$work/bin/gh"
chmod +x "$work/bin/gh"

dropped_note='{"message":"The job was not acquired by Runner of type self-hosted even after multiple attempts"}'
replaced_note='{"message":"Canceling since a higher priority waiting request for xcode-mac exists"}'
step='[{"name":"Set up job","status":"completed","conclusion":"success"}]'

# job <id> <name> <conclusion> <runner id> <runner name> <steps> [annotation]:
# one job, as the API lists it, and its annotations. The runner fields and the
# steps are JSON. A job with no annotation argument has none.
job() {
  if [ -n "${7:-}" ]; then
    printf '[%s]' "$7" >"$FIXTURES/annotations-$1.json"
  else
    printf '[]' >"$FIXTURES/annotations-$1.json"
  fi
  printf '{"id":%d,"name":"%s","conclusion":"%s","runner_id":%s,"runner_name":%s,"steps":%s}' \
    "$1" "$2" "$3" "$4" "$5" "$6"
}

# jobs <job>...: the attempt's job list, after a scope job that passed.
jobs() {
  local list item
  list="$(job 1 'Change scope' success 7 '"GitHub Actions 7"' "$step")"
  for item in "$@"; do
    list="$list,$item"
  done
  printf '{"jobs":[%s]}' "$list" >"$FIXTURES/jobs.json"
}

# attempt <conclusion> [head repository] [event] [branch] [path]: the attempt
# as the API shows it, as run number 40. The run is still on that attempt.
attempt() {
  printf '{"id":500,"run_number":40,"run_attempt":%d,"status":"completed","conclusion":"%s","event":"%s","head_branch":"%s","path":"%s","head_repository":{"full_name":"%s"}}' \
    "$ATTEMPT" "$1" "${3:-push}" "${4:-main}" "${5:-.github/workflows/xcode.yml}" "${2:-D-e-e-g/qbank}" >"$FIXTURES/attempt.json"
  cp "$FIXTURES/attempt.json" "$FIXTURES/run.json"
}

# Attempt 1 of a push to main whose build was dropped, with no newer run.
fixtures() {
  FIXTURES="$work/$1"
  ATTEMPT="${2:-1}"
  mkdir "$FIXTURES"
  : >"$FIXTURES/reran"
  attempt failure
  jobs "$(job 2 'Build and test' cancelled 0 '""' '[]' "$dropped_note")" \
    "$(job 3 'Named tests' skipped null null '[]')"
  printf '{"workflow_runs":[%s]}' '{"id":499,"run_number":39}' >"$FIXTURES/runs.json"
}

# rerun [run id]: runs the script for the current fixtures, as run 500 unless
# another id is given.
rerun() {
  local attempt="$ATTEMPT" summary="$FIXTURES/summary"
  status=0
  out="$(PATH="$work/bin:$PATH" FIXTURES="$FIXTURES" ATTEMPT="$attempt" GITHUB_REPOSITORY=D-e-e-g/qbank \
    RUN_ID="${1:-500}" RUN_ATTEMPT="$attempt" GITHUB_STEP_SUMMARY="$summary" \
    ./test/rerun-dropped-mac-jobs.sh 2>&1)" || status=$?
  reran=no
  [ ! -s "$FIXTURES/reran" ] || reran=yes
}

# expect <ok|error> <yes|no> <message> [reason]: the result, whether it reran,
# and text its output must contain.
expect() {
  local result=ok
  [ "$status" -eq 0 ] || result=error
  if [ "$result" = "$1" ] && [ "$reran" = "$2" ] && { [ -z "${4:-}" ] || grep -qF -- "$4" <<<"$out"; }; then
    pass "rerun-dropped-mac-jobs.sh $3"
  else
    fail "rerun-dropped-mac-jobs.sh $3 (status $status, reran: $reran): $out"
  fi
}

fixtures dropped
rerun
expect ok yes "reruns a main build that was dropped at hand-off"
if grep -q 'Reran the failed jobs of run 500 attempt 1' "$FIXTURES/summary" &&
  grep -q "\"Build and test\" (job 2)" "$FIXTURES/summary"; then
  pass "rerun-dropped-mac-jobs.sh names the dropped job and the rerun in the run summary"
else
  fail "rerun-dropped-mac-jobs.sh names the dropped job and the rerun in the run summary"
fi
if [ "$(cat "$FIXTURES/query")" = 'branch=main&event=push&per_page=100' ]; then
  pass "rerun-dropped-mac-jobs.sh looks for newer runs of the same event and branch"
else
  fail "rerun-dropped-mac-jobs.sh looks for newer runs of the same event and branch: $(cat "$FIXTURES/query")"
fi

fixtures pull-request
attempt cancelled D-e-e-g/qbank pull_request 'fm/a b'
rerun
expect ok yes "reruns a cancelled pull request build from this repository that was dropped"
if [ "$(cat "$FIXTURES/query")" = 'branch=fm%2Fa%20b&event=pull_request&per_page=100' ]; then
  pass "rerun-dropped-mac-jobs.sh encodes the branch in the run list query"
else
  fail "rerun-dropped-mac-jobs.sh encodes the branch in the run list query: $(cat "$FIXTURES/query")"
fi

fixtures no-runner-fields
jobs "$(job 2 'Build and test' cancelled null null null "$dropped_note")"
rerun
expect ok yes "takes a missing runner and missing steps as none"

fixtures both-dropped
jobs "$(job 2 'Build and test' cancelled 0 '""' '[]' "$dropped_note")" \
  "$(job 3 'Named tests' failure 0 '""' '[]' "$dropped_note")"
rerun
expect ok yes "reruns when every failed job was dropped"

fixtures third 3
rerun
expect ok yes "reruns attempt 3"

fixtures fourth 4
rerun
expect ok no "never reruns attempt 4, so a run is rerun at most three times" "attempt is 3 or earlier"

fixtures fork
attempt failure someone/qbank pull_request main
rerun
expect ok no "never reruns a fork's run" "ran code from someone/qbank"

fixtures other-workflow
attempt failure D-e-e-g/qbank push main .github/workflows/ci.yml
rerun
expect ok no "never reruns a run of another workflow" "ran .github/workflows/ci.yml"

fixtures succeeded
attempt success
rerun
expect ok no "leaves a run that succeeded alone" "it ended success"

fixtures nothing-failed
jobs "$(job 2 'Build and test' success 21 '"mb14-qbank"' "$step")"
rerun
expect ok no "leaves alone a run with no failed job" "none of its jobs failed"

fixtures test-failed
jobs "$(job 2 'Build and test' failure 21 '"mb14-qbank"' "$step")"
rerun
expect ok no "leaves alone a build that failed a test" "had a runner or a step"

fixtures started-then-cancelled
jobs "$(job 2 'Build and test' cancelled 21 '"mb14-qbank"' "$step")"
rerun
expect ok no "leaves alone a build cancelled after it started" "had a runner or a step"

fixtures step-no-runner
jobs "$(job 2 'Build and test' cancelled 0 '""' "$step" "$dropped_note")"
rerun
expect ok no "leaves alone a job with a step" "had a runner or a step"

fixtures runner-no-step
jobs "$(job 2 'Build and test' cancelled 21 '""' '[]' "$dropped_note")"
rerun
expect ok no "leaves alone a job with a runner id" "had a runner or a step"

fixtures runner-name
jobs "$(job 2 'Build and test' cancelled 0 '"mb14-qbank"' '[]' "$dropped_note")"
rerun
expect ok no "leaves alone a job with a runner name" "had a runner or a step"

fixtures replaced
jobs "$(job 2 'Build and test' cancelled 0 '""' '[]' "$replaced_note")"
rerun
expect ok no "leaves alone a build the concurrency group replaced" "has no \"not acquired by Runner of type self-hosted\" annotation"

fixtures no-note
jobs "$(job 2 'Build and test' cancelled 0 '""' '[]')"
rerun
expect ok no "leaves alone a job with no annotation" "has no \"not acquired by Runner of type self-hosted\" annotation"

fixtures mixed
jobs "$(job 2 'Build and test' cancelled 0 '""' '[]' "$dropped_note")" \
  "$(job 3 'Cancel stale main builds' failure 7 '"GitHub Actions 7"' "$step")"
rerun
expect ok no "leaves alone a dropped build when another job failed for another reason" "\"Cancel stale main builds\" (job 3, failure) had a runner or a step"

fixtures timed-out
jobs "$(job 2 'Build and test' cancelled 0 '""' '[]' "$dropped_note")" \
  "$(job 3 'Named tests' timed_out 21 '"mb14-qbank"' "$step")"
rerun
expect ok no "counts a timed-out job as failed" "(job 3, timed_out) had a runner or a step"

fixtures rerun-since
printf '{"run_attempt":2,"status":"queued"}' >"$FIXTURES/run.json"
rerun
expect ok no "leaves alone a run that was rerun since" "it has been rerun since"

fixtures newer
printf '{"workflow_runs":[%s]}' '{"id":501,"run_number":41},{"id":499,"run_number":39}' >"$FIXTURES/runs.json"
rerun
expect ok no "leaves alone a run that a newer run for the same branch covers" "run 501 is a newer xcode.yml run for a push on main"

fixtures rerun-elsewhere
touch "$FIXTURES/refuse"
printf '{"run_attempt":2,"status":"queued"}' >"$FIXTURES/run-after.json"
rerun
expect ok yes "accepts a run that something else reran first" "Something else reran run 500 attempt 1 first"

fixtures refused
touch "$FIXTURES/refuse"
rerun
expect error yes "fails when a rerun is refused" "Could not rerun"

fixtures no-jobs
rm "$FIXTURES/jobs.json"
rerun
expect error no "fails, and reruns nothing, when the jobs cannot be listed"

fixtures no-annotations
rm "$FIXTURES/annotations-2.json"
rerun
expect error no "fails, and reruns nothing, when the annotations cannot be read"

fixtures no-run-list
rm "$FIXTURES/runs.json"
rerun
expect error no "fails, and reruns nothing, when the newer runs cannot be listed"

fixtures bad-id
rerun '500;x'
expect error no "refuses a run id that is not a number" "RUN_ID is not a run id"

[ "$FAILURES" -eq 0 ]
