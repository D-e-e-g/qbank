#!/usr/bin/env bash
# Checks for test/cancel-stale-main.sh, which cancels older main builds that
# have not started.
#
# Run by test/release-checks.sh. Credential-free and network-free: the script
# runs whole against a fake gh that serves synthetic runs and jobs from a
# temporary directory and records every cancel it is asked for.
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

if ! command -v jq >/dev/null 2>&1; then
  echo "FAIL: jq is required by test/cancel-stale-main.sh" >&2
  exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/qbank-stale-main-check.XXXXXX")" || exit 1
# shellcheck disable=SC2317,SC2329 # invoked by the trap
cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# The fake answers only the four calls the script may make. A file that is not
# there is a failed request. refuse-<id> makes that run's cancel fail.
mkdir "$work/bin"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'set -eu' \
  '[ "$1" = api ] || exit 90' \
  'shift' \
  'api=repos/D-e-e-g/qbank/actions' \
  'if [ "$1" = -X ]; then' \
  '  [ "$2" = POST ] || exit 91' \
  '  id="${3#"$api/runs/"}"' \
  '  id="${id%/cancel}"' \
  '  [ "$3" = "$api/runs/$id/cancel" ] || exit 92' \
  '  echo "$id" >>"$FIXTURES/cancelled"' \
  '  [ ! -e "$FIXTURES/refuse-$id" ] || exit 1' \
  '  echo "{}"' \
  '  exit 0' \
  'fi' \
  'case "$1" in' \
  '  "$api/workflows/xcode.yml/runs?branch=main&event=push&per_page=100") cat "$FIXTURES/runs.json" ;;' \
  '  "$api/runs/"*"/jobs?filter=latest&per_page=100")' \
  '    id="${1#"$api/runs/"}"' \
  '    cat "$FIXTURES/jobs-${id%%/*}.json"' \
  '    ;;' \
  '  "$api/runs/"*[0-9]) cat "$FIXTURES/run-${1##*/}.json" ;;' \
  '  *) exit 93 ;;' \
  'esac' >"$work/bin/gh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$work/bin/sleep"
chmod +x "$work/bin/gh" "$work/bin/sleep"

# run <number> <event> <head branch> <status>: one entry of the run list. The
# run's id is its number plus 1000.
run() {
  printf '{"id":%d,"run_number":%d,"event":"%s","head_branch":"%s","status":"%s"}' \
    $((1000 + $1)) "$1" "$2" "$3" "$4"
}

# job <status> <runner id> <runner name> <steps> [name]: one job, as the API
# lists it. The runner fields and the steps are JSON.
job() {
  printf '{"name":"%s","status":"%s","runner_id":%s,"runner_name":%s,"steps":%s}' \
    "${5:-Build and test}" "$1" "$2" "$3" "$4"
}
scope_job="$(job completed 7 '"hosted"' '[{"status":"completed"}]' 'Change scope')"
waiting="$(job queued null null '[]')"
step='[{"name":"Set up job","status":"in_progress"}]'

# jobs <number> <job>...: the job list of one run.
jobs() {
  local file="$FIXTURES/jobs-$((1000 + $1)).json" list="$scope_job" item
  shift
  for item in "$@"; do
    list="$list,$item"
  done
  printf '{"jobs":[%s]}' "$list" >"$file"
}

# This run is number 20. Runs 10 and 11 are the only ones that may be
# cancelled: 10 waits for a runner and 11 for the concurrency group.
fixtures() {
  FIXTURES="$work/$1"
  mkdir "$FIXTURES"
  : >"$FIXTURES/cancelled"
  {
    printf '{"workflow_runs":['
    run 21 push main queued && printf ,
    run 20 push main queued && printf ,
    run 19 pull_request fm/branch queued && printf ,
    run 18 workflow_dispatch main queued && printf ,
    run 17 workflow_dispatch main queued && printf ,
    run 16 push qbank-v1.0.0 queued && printf ,
    run 15 push main queued && printf ,
    run 14 push main queued && printf ,
    run 13 push main in_progress && printf ,
    run 12 push main in_progress && printf ,
    run 11 push main pending && printf ,
    run 10 push main queued && printf ,
    run 9 push main completed && printf ,
    run 8 push main queued && printf ,
    run 7 push main in_progress && printf ,
    run 6 push main queued
    printf ']}'
  } >"$FIXTURES/runs.json"
  jobs 21 "$waiting"
  jobs 20 "$(job pending 0 '""' '[]')"
  jobs 19 "$waiting"
  jobs 18 "$waiting"
  jobs 17 "$(job completed null null '[]')" "$(job queued null null '[]' 'Named tests')"
  jobs 16 "$waiting"
  # A step with no runner, a runner id with no step, a running job with no
  # step listed yet, and a running job with both. Run 6 has only a runner name.
  jobs 15 "$(job queued null null "$step")"
  jobs 14 "$(job queued 21 '""' '[]')"
  jobs 13 "$(job in_progress 21 '"mb14-qbank"' '[]')"
  jobs 12 "$(job in_progress 21 '"mb14-qbank"' "$step")"
  jobs 11 "$(job pending null null '[]')"
  jobs 10 "$(job queued 0 '""' '[]')"
  jobs 9 "$waiting"
  # Its Mac job is not queued yet.
  jobs 8
  jobs 7 "$(job completed null null '[]')"
  jobs 6 "$(job queued 0 '"mb14-qbank"' '[]')"
}

# dedupe: runs the script as run 20 against the current fixtures.
dedupe() {
  local summary="$FIXTURES/summary"
  status=0
  out="$(PATH="$work/bin:$PATH" FIXTURES="$FIXTURES" GITHUB_REPOSITORY=D-e-e-g/qbank \
    GITHUB_RUN_ID=1020 GITHUB_RUN_NUMBER=20 GITHUB_STEP_SUMMARY="$summary" \
    ./test/cancel-stale-main.sh 2>&1)" || status=$?
  cancelled="$(tr '\n' ' ' <"$FIXTURES/cancelled")"
}

# expect <ok|error> <cancelled ids> <message>
expect() {
  local result=ok
  [ "$status" -eq 0 ] || result=error
  if [ "$result" = "$1" ] && [ "$cancelled" = "$2" ]; then
    pass "cancel-stale-main.sh $3"
  else
    fail "cancel-stale-main.sh $3 (status $status, cancelled: ${cancelled:-none}): $out"
  fi
}

fixtures all
dedupe
expect ok '1011 1010 ' "cancels only older main builds that have not started, and keeps started, tag, manual, named-tests, pull request, and newer runs"
if grep -q 'Cancelled run 1010' "$FIXTURES/summary" && grep -q 'Kept run 1012' "$FIXTURES/summary"; then
  pass "cancel-stale-main.sh says in the run summary what it cancelled and kept"
else
  fail "cancel-stale-main.sh says in the run summary what it cancelled and kept"
fi

fixtures own-running
jobs 20 "$(job in_progress 21 '"mb14-qbank"' "$step")"
dedupe
expect ok '1011 1010 ' "still cancels when this run's build has already started"

fixtures own-replaced
jobs 20 "$(job completed null null '[]')"
dedupe
expect ok '' "cancels nothing once this run's build has completed without it"

fixtures own-missing
jobs 20
dedupe
expect error '' "cancels nothing and fails when this run lists no build"

fixtures finished-first
touch "$FIXTURES/refuse-1011"
printf '{"status":"completed"}' >"$FIXTURES/run-1011.json"
dedupe
expect ok '1011 1010 ' "accepts a run that completed before its cancel"

fixtures refused
touch "$FIXTURES/refuse-1011"
printf '{"status":"queued"}' >"$FIXTURES/run-1011.json"
dedupe
expect error '1011 1010 ' "fails when a cancel is refused, and still cancels the rest"

fixtures no-list
rm "$FIXTURES/runs.json"
dedupe
expect error '' "fails when the runs cannot be listed"

fixtures no-jobs
rm "$FIXTURES/jobs-1011.json"
dedupe
expect error '' "fails, and cancels nothing it could not read, when a run's jobs cannot be listed"

[ "$FAILURES" -eq 0 ]
