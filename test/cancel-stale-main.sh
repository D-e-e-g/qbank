#!/usr/bin/env bash
# Cancels the older push-to-main runs of xcode.yml that have not started their
# Mac build, so the Mac spends no turn on a commit a newer main build covers
# (see docs/ci.md). xcode.yml runs this on GitHub's Linux, in the newer run,
# when that run queues its own "Build and test" job.
#
# A run is cancelled only when it is a push to main, older than this one, not
# completed, and its "Build and test" job is waiting with no runner and no step.
# Everything else is kept: a job that has a runner or a step, a tag build, a
# manual run, a pull request, and a run that lists no "Build and test" job yet.
# Nothing is cancelled once this run's own "Build and test" job has completed,
# so a run that lost its build never takes an older one with it.
#
# Reads GITHUB_REPOSITORY, GITHUB_RUN_ID and GITHUB_RUN_NUMBER, which Actions
# sets, and calls gh with GH_TOKEN, which needs actions: write.
#
# usage: test/cancel-stale-main.sh
#
# Compatible with the bash 3.2 that ships with macOS.
set -euo pipefail

: "${GITHUB_REPOSITORY:?}" "${GITHUB_RUN_ID:?}" "${GITHUB_RUN_NUMBER:?}"

workflow=xcode.yml
job_name="Build and test"
api="repos/$GITHUB_REPOSITORY/actions"

# True for a run's "Build and test" jobs when none has been given to a runner.
not_started='length > 0 and all(.[];
  (.status | IN("queued", "waiting", "pending", "requested"))
  and (.runner_id // 0) == 0
  and (.runner_name // "") == ""
  and (.steps // []) == [])'

report() {
  echo "$1"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "$1" >>"$GITHUB_STEP_SUMMARY"
  fi
}

# The "Build and test" jobs of run $1's latest attempt, as a JSON array.
mac_jobs() {
  gh api "$api/runs/$1/jobs?filter=latest&per_page=100" |
    jq -c --arg name "$job_name" '[.jobs[] | select(.name == $name)]'
}

# This run's build is queued at the same moment as this job, so it is listed
# at once or within a few seconds.
tries=0
while :; do
  own="$(mac_jobs "$GITHUB_RUN_ID")"
  [ "$own" = "[]" ] || break
  tries=$((tries + 1))
  if [ "$tries" -ge 6 ]; then
    echo "::error::This run lists no \"$job_name\" job, so nothing is cancelled." >&2
    exit 1
  fi
  sleep 5
done
if jq -e 'all(.[]; .status == "completed")' <<<"$own" >/dev/null; then
  report "This run's \"$job_name\" job has already completed, so nothing is cancelled."
  exit 0
fi

# The newest 100 pushes to main reach far past GitHub's 24-hour queue limit.
# Newest first, so a waiting run goes before the one holding the Mac's turn.
runs="$(gh api "$api/workflows/$workflow/runs?branch=main&event=push&per_page=100")"
older="$(jq -r --argjson current "$GITHUB_RUN_NUMBER" '
  [.workflow_runs[] | select(
    .event == "push" and .head_branch == "main"
    and .status != "completed" and .run_number < $current)]
  | sort_by(-.run_number) | .[].id' <<<"$runs")"

failed=0
for id in $older; do
  # Read each job right before its cancel: the runner can take it at any time.
  jobs="$(mac_jobs "$id")"
  if ! jq -e "$not_started" <<<"$jobs" >/dev/null; then
    report "Kept run $id: its \"$job_name\" job is not waiting without a runner."
    continue
  fi
  if gh api -X POST "$api/runs/$id/cancel" >/dev/null; then
    report "Cancelled run $id: its \"$job_name\" job had not started, and this run builds a newer main."
  elif [ "$(gh api "$api/runs/$id" | jq -r .status)" = completed ]; then
    report "Run $id completed before it could be cancelled."
  else
    echo "::error::Could not cancel run $id." >&2
    failed=1
  fi
done
if [ -z "$older" ]; then
  report "No older push to main is waiting or running."
fi
exit "$failed"
