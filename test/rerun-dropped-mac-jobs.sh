#!/usr/bin/env bash
# Reruns the failed jobs of a completed xcode.yml run when every one of them is
# a Mac job that GitHub dropped at the hand-off to the self-hosted runner (see
# docs/ci.md). .github/workflows/rerun-dropped-mac-jobs.yml runs this on
# GitHub's Linux when an xcode.yml run completes.
#
# TEMPORARY: remove this script, test/rerun-dropped-mac-jobs-checks.sh, their
# block in test/release-checks.sh, the workflow and its section in docs/ci.md
# once the fix on the Mac has been proven by 24 runner hand-overs with a
# waiting job and no drop.
#
# The shared Mac sometimes stops the QBank runner for another app's turn in the
# same second GitHub hands it a job. Nothing picks the job up, and GitHub
# cancels it with "The job was not acquired by Runner of type self-hosted even
# after multiple attempts". Such a job has no runner and no step.
#
# The run's failed jobs are rerun, never the whole run, only when all of these
# are true:
# - the run ran xcode.yml for this repository's own branch, never a fork's
# - the attempt failed or was cancelled
# - the attempt is the third or earlier, so one run is rerun at most three
#   times and a Mac that keeps dropping jobs cannot loop
# - every job of the attempt that did not succeed or skip has no runner, no
#   step, and the "not acquired" annotation, so a run that failed a test, or
#   failed or was cancelled for any other reason, is left alone
# - nothing has rerun the run since that attempt
# - no newer xcode.yml run exists for the same event and branch: it covers a
#   newer commit, and a rerun here would cancel or replace its Mac build in
#   the concurrency group
#
# Reads GITHUB_REPOSITORY, which Actions sets, and RUN_ID and RUN_ATTEMPT, the
# completed run and its attempt, and calls gh with GH_TOKEN, which needs
# actions: write and checks: read.
#
# usage: test/rerun-dropped-mac-jobs.sh
set -euo pipefail

: "${GITHUB_REPOSITORY:?}" "${RUN_ID:?}" "${RUN_ATTEMPT:?}"
case "$RUN_ID" in '' | *[!0-9]*)
  echo "::error::RUN_ID is not a run id: $RUN_ID" >&2
  exit 1
  ;;
esac
case "$RUN_ATTEMPT" in '' | *[!0-9]*)
  echo "::error::RUN_ATTEMPT is not an attempt number: $RUN_ATTEMPT" >&2
  exit 1
  ;;
esac

workflow=xcode.yml
max_attempt=3
dropped="not acquired by Runner of type self-hosted"
api="repos/$GITHUB_REPOSITORY/actions"
run="run $RUN_ID attempt $RUN_ATTEMPT"

report() {
  echo "$1"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "$1" >>"$GITHUB_STEP_SUMMARY"
  fi
}

leave() {
  report "Left $run alone: $1"
  exit 0
}

attempt="$(gh api "$api/runs/$RUN_ID/attempts/$RUN_ATTEMPT")"
head_repo="$(jq -r '.head_repository.full_name // ""' <<<"$attempt")"
path="$(jq -r '.path // ""' <<<"$attempt")"
conclusion="$(jq -r '.conclusion // ""' <<<"$attempt")"
event="$(jq -r '.event // ""' <<<"$attempt")"
branch="$(jq -r '.head_branch // ""' <<<"$attempt")"
number="$(jq -r '.run_number' <<<"$attempt")"

[ "$head_repo" = "$GITHUB_REPOSITORY" ] || leave "it ran code from ${head_repo:-an unknown repository}, not from this repository."
[ "$path" = ".github/workflows/$workflow" ] || leave "it ran ${path:-an unknown workflow}, not $workflow."
case "$conclusion" in
  failure | cancelled) ;;
  *) leave "it ended ${conclusion:-without a conclusion}." ;;
esac
[ "$RUN_ATTEMPT" -le "$max_attempt" ] || leave "a run is rerun only while its attempt is $max_attempt or earlier."

# Every job that did not succeed or skip must be a dropped hand-off.
jobs="$(gh api "$api/runs/$RUN_ID/attempts/$RUN_ATTEMPT/jobs?per_page=100")"
failed="$(jq -c '[.jobs[] | select((.conclusion // "") | IN("success", "skipped", "neutral") | not)]' <<<"$jobs")"
[ "$failed" != "[]" ] || leave "none of its jobs failed or was cancelled."
for id in $(jq -r '.[].id' <<<"$failed"); do
  job="$(jq -c --argjson id "$id" '.[] | select(.id == $id)' <<<"$failed")"
  label="\"$(jq -r .name <<<"$job")\" (job $id, $(jq -r '.conclusion // "no conclusion"' <<<"$job"))"
  jq -e '(.runner_id // 0) == 0 and (.runner_name // "") == "" and (.steps // []) == []' <<<"$job" >/dev/null ||
    leave "$label had a runner or a step, so it was not dropped at hand-off."
  # A job's id is also its check run's id.
  annotations="$(gh api "repos/$GITHUB_REPOSITORY/check-runs/$id/annotations?per_page=100")"
  jq -e --arg text "$dropped" 'any(.[]; (.message // "") | contains($text))' <<<"$annotations" >/dev/null ||
    leave "$label has no \"$dropped\" annotation."
done
report "Every job of $run that did not succeed was dropped at hand-off: $(jq -r '[.[] | "\"\(.name)\" (job \(.id))"] | join(", ")' <<<"$failed")."

current="$(gh api "$api/runs/$RUN_ID")"
if [ "$(jq -r .run_attempt <<<"$current")" != "$RUN_ATTEMPT" ] || [ "$(jq -r .status <<<"$current")" != completed ]; then
  leave "it has been rerun since."
fi

[ -n "$branch" ] && [ -n "$event" ] || leave "it names no branch or event to look for a newer run with."
query="branch=$(jq -rn --arg v "$branch" '$v | @uri')&event=$(jq -rn --arg v "$event" '$v | @uri')&per_page=100"
newer="$(gh api "$api/workflows/$workflow/runs?$query" |
  jq -r --argjson number "$number" '[.workflow_runs[] | select(.run_number > $number) | .id] | first // ""')"
[ -z "$newer" ] || leave "run $newer is a newer $workflow run for a $event on $branch."

if gh api -X POST "$api/runs/$RUN_ID/rerun-failed-jobs" >/dev/null; then
  report "Reran the failed jobs of $run."
  echo "::notice title=Dropped Mac job rerun::Reran the failed jobs of $run, which the self-hosted runner never acquired."
elif [ "$(gh api "$api/runs/$RUN_ID" | jq -r .run_attempt)" != "$RUN_ATTEMPT" ]; then
  report "Something else reran $run first."
else
  echo "::error::Could not rerun the failed jobs of $run." >&2
  exit 1
fi
