#!/usr/bin/env bash
# Repository and pipeline rule checks.
#
# Credential-free by construction: these checks read repository files, and one
# drives functions of the upload script against fake tools in a temporary
# directory. They never touch Apple credentials, App Store Connect, or the
# network, and they run the same on a Linux CI machine and on a developer Mac.
# They need bash, git, grep, jq, and ruby (for YAML).
# shellcheck disable=SC2016 # the Ruby programs are single-quoted on purpose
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

require_grep() {
  local pattern="$1" file="$2" message="$3"
  if grep -qE -- "$pattern" "$file"; then
    pass "$message"
  else
    fail "$message ($file does not match: $pattern)"
  fi
}

forbid_grep() {
  local pattern="$1" file="$2" message="$3"
  if grep -qE -- "$pattern" "$file"; then
    fail "$message ($file matches forbidden pattern: $pattern)"
  else
    pass "$message"
  fi
}

# Runs a Ruby program over the YAML workflow named by $1 and reports its
# result. The program aborts with a reason on failure.
ruby_check() {
  local message="$1" file="$2" program="$3" out
  if out="$(ruby -ryaml -e "$program" "$file" 2>&1)"; then
    pass "$message"
  else
    fail "$message: $out"
  fi
}

CI=.github/workflows/ci.yml
XCODE=.github/workflows/xcode.yml
# xcode.yml's Mac build, the one job off GitHub's hosted Linux that a pull
# request may start. Its if: keeps a fork's pull request from being scheduled
# at all, and its runs-on sends a pull request only to the MacBook Pro 14's
# runner, never to the hosted macos-26 fallback. The scope job can only take a
# run off the Mac: its output is an extra condition in front of those guards.
export MAC_RUNS_ON="\${{ github.event_name == 'pull_request' && 'qbank-macbook-14' || vars.MAC_RUNNER || 'macos-26' }}"
export MAC_BUILD_IF="needs.scope.outputs.mac == 'true' && inputs.only_testing == '' && ( github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == 'D-e-e-g/qbank' && vars.MAC_RUNNER != '' || github.event_name != 'pull_request' && (github.event_name != 'push' || github.ref != 'refs/heads/main' || vars.MAC_RUNNER != '') )"
# The retry job: only a manual run with test names can start it, and never with
# no self-hosted runner set.
export MAC_NAMED_TESTS_IF="needs.scope.outputs.mac == 'true' && github.event_name == 'workflow_dispatch' && inputs.only_testing != '' && vars.MAC_RUNNER != ''"
export MAC_SKIP_IF="github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != 'D-e-e-g/qbank' || vars.MAC_RUNNER == '' && (github.event_name == 'pull_request' || github.event_name == 'push' && github.ref == 'refs/heads/main') || needs.scope.outputs.mac == 'false'"
export MAC_CONCURRENCY_GROUP="\${{ github.event_name == 'pull_request' && format('xcode-pr-{0}', github.event.pull_request.number) || 'xcode-mac' }}"
export MAC_CANCEL_IN_PROGRESS="\${{ github.event_name == 'pull_request' }}"
# The Linux job that cancels older main builds that have not started, and the
# one job with a write permission: only a push to main that builds may start it.
export CANCEL_STALE_IF="github.event_name == 'push' && github.ref == 'refs/heads/main' && needs.scope.outputs.mac == 'true' && vars.MAC_RUNNER != ''"

if ! command -v ruby >/dev/null 2>&1; then
  echo "FAIL: ruby is required to parse the workflows" >&2
  exit 1
fi

# --- Workflow syntax --------------------------------------------------------

for workflow in "$CI" "$XCODE"; do
  [ -f "$workflow" ] || fail "workflow exists: $workflow"
done

WORKFLOWS=()
for workflow in .github/workflows/*.yml .github/workflows/*.yaml; do
  [ -f "$workflow" ] && WORKFLOWS+=("$workflow")
done

for workflow in "${WORKFLOWS[@]}"; do
  if ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$workflow" >/dev/null 2>&1; then
    pass "workflow parses as YAML: $workflow"
  else
    fail "workflow parses as YAML: $workflow"
  fi
done

# --- Every workflow ---------------------------------------------------------

for workflow in "${WORKFLOWS[@]}"; do
  unpinned="$(grep -nE '^[[:space:]]*(- )?uses:' "$workflow" | grep -vE 'uses:[[:space:]]*[^[:space:]]+@[0-9a-f]{40}( |$)' || true)"
  if [ -n "$unpinned" ]; then
    fail "every action is pinned to a full commit SHA in $workflow: $unpinned"
  else
    pass "every action is pinned to a full commit SHA in $workflow"
  fi

  forbid_grep 'pull_request_target' "$workflow" "no pull_request_target trigger in $workflow"
  require_grep '^permissions:' "$workflow" "$workflow sets top-level permissions"

  # A job off GitHub's hosted Linux may run on the self-hosted Mac, so only
  # pushes and manual runs, which need write access here, may start one, and
  # pull requests only through the Mac build's exact if: and runs-on above.
  # Code from a fork's pull request, a comment, a review, or a workflow_run
  # must never reach it. A fork's own copy of a workflow file is kept off the
  # runner by the repository setting and the runner's hook (see docs/ci.md).
  ruby_check "$workflow runs Mac or self-hosted jobs only on pushes, manual runs, and guarded pull requests" "$workflow" '
    wf = YAML.load_file(ARGV[0])
    on = wf[true] || wf["on"]
    events = on.is_a?(Hash) ? on.keys.map(&:to_s) : Array(on).map(&:to_s)
    untrusted = events - %w[push workflow_dispatch]
    exit 0 if untrusted.empty?
    (wf["jobs"] || {}).each do |name, job|
      runs_on = job["runs-on"]
      next if runs_on.is_a?(String) && runs_on.start_with?("ubuntu-")
      next if untrusted == %w[pull_request] && runs_on == ENV["MAC_RUNS_ON"] && [ENV["MAC_BUILD_IF"], ENV["MAC_NAMED_TESTS_IF"]].include?(job["if"])
      abort "job #{name} runs on #{runs_on.inspect} and the workflow triggers on #{untrusted.inspect}; off Linux, a pull request may start only a job with runs-on: #{ENV["MAC_RUNS_ON"]} and if: #{ENV["MAC_BUILD_IF"]}"
    end
  '
done

# --- ci.yml: pull requests, Linux only, no secrets ---------------------------

forbid_grep 'secrets\.' "$CI" "ci.yml references no secrets"
require_grep '^  contents: read$' "$CI" "ci.yml permissions are contents: read"
forbid_grep ':[[:space:]]*write' "$CI" "ci.yml grants no write permission"
ruby_check "ci.yml triggers only on pull_request and pushes to main, and runs only on Linux" "$CI" '
  wf = YAML.load_file(ARGV[0])
  on = wf[true] || wf["on"]
  abort "on: must be a mapping" unless on.is_a?(Hash)
  keys = on.keys.map(&:to_s)
  abort "on: keys are #{keys.inspect}, expected [\"pull_request\", \"push\"]" unless keys == %w[pull_request push]
  push = on["push"]
  unless push.is_a?(Hash) && push.keys.map(&:to_s) == %w[branches] && push["branches"] == ["main"]
    abort "push must be exactly branches: [main] (got #{push.inspect})"
  end
  jobs = wf["jobs"] || {}
  abort "no jobs" if jobs.empty?
  jobs.each do |name, job|
    runs_on = job["runs-on"]
    abort "job #{name} runs on #{runs_on.inspect}" unless runs_on.is_a?(String) && runs_on.start_with?("ubuntu-")
  end
'
require_grep 'release-checks\.sh' "$CI" "ci.yml runs test/release-checks.sh"
# The "Secrets" job is a required check on main, so its name is part of the
# repository settings. It reads every commit and installs the one gitleaks
# release whose checksum it pins.
ruby_check "ci.yml has a Secrets job that runs test/leak-check.sh over the full history" "$CI" '
  jobs = YAML.load_file(ARGV[0])["jobs"] || {}
  job = jobs.values.find { |j| j["name"] == "Secrets" } or abort "no job is named Secrets"
  steps = job["steps"] || []
  checkout = steps.find { |s| s["uses"].to_s.start_with?("actions/checkout@") } or abort "the Secrets job checks nothing out"
  abort "the Secrets checkout needs fetch-depth: 0" unless (checkout["with"] || {})["fetch-depth"] == 0
  install = steps.map { |s| s["run"].to_s }.find { |r| r.include?("gitleaks") && r.include?("sha256sum --check") }
  abort "the Secrets job does not install gitleaks with a checksum check" unless install
  abort "the Secrets job does not pin a gitleaks version" unless install =~ /^version=\d+\.\d+\.\d+$/
  abort "the Secrets job does not pin a sha256" unless install =~ /^sha256=[0-9a-f]{64}$/
  abort "the Secrets job does not run test/leak-check.sh" unless steps.any? { |s| s["run"].to_s.include?("test/leak-check.sh") }
'
require_grep '^useDefault = true$' .gitleaks.toml ".gitleaks.toml keeps gitleaks' own rules"
# SwiftLint is a required tripwire on every pull request. The checks job
# downloads one pinned Linux release, and .swiftlint.yml turns on only the
# crash and leak rules. Test targets stay out of included.
ruby_check "ci.yml installs SwiftLint 0.65.1 with a checksum and lints" "$CI" '
  jobs = YAML.load_file(ARGV[0])["jobs"] || {}
  job = jobs.values.find { |j| j["name"] == "Linux checks" } or abort "no job is named Linux checks"
  steps = job["steps"] || []
  install = steps.map { |s| s["run"].to_s }.find { |r| r.include?("swiftlint_linux_amd64.zip") && r.include?("sha256sum --check") }
  abort "the checks job does not install SwiftLint with a checksum check" unless install
  abort "the checks job does not pin SwiftLint 0.65.1" unless install =~ /^version=0\.65\.1$/
  abort "the checks job does not pin the SwiftLint sha256" unless install =~ /^sha256=caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d$/
  abort "the checks job unpacks the static binary, which skips custom rules" if install.include?("swiftlint-static")
  abort "the checks job does not unpack the dynamic swiftlint binary" unless install.include?("unzip") && install.include?(" swiftlint ")
  abort "the checks job does not require libsourcekitdInProc.so" unless install.include?("libsourcekitdInProc.so")
  abort "the checks job does not run swiftlint lint" unless steps.any? { |s| s["run"].to_s.match?(/\/swiftlint" lint$/) }
  abort "the checks job runs swiftlint-static" if steps.any? { |s| s["run"].to_s.include?("swiftlint-static") }
'
ruby_check ".swiftlint.yml enables only the crash and leak rules" .swiftlint.yml '
  config = YAML.load_file(ARGV[0])
  abort "swiftlint_version is #{config["swiftlint_version"].inspect}" unless config["swiftlint_version"] == "0.65.1"
  abort "strict is not true" unless config["strict"] == true
  included = config["included"]
  abort "included is #{included.inspect}" unless included == ["QBank", "Packages/QBankKit/Sources", "Packages/QBankDesign/Sources"]
  rules = config["only_rules"]
  expected = %w[force_try force_cast discarded_notification_center_observer force_unwrapping custom_rules]
  abort "only_rules is #{rules.inspect}" unless rules == expected
  custom = config["custom_rules"] || {}
  abort "custom rules are #{custom.keys.inspect}" unless custom.keys == ["no_print"]
  rule = custom["no_print"] || {}
  abort "no_print regex is #{rule["regex"].inspect}" unless rule["regex"] == %q{^\s*(print|debugPrint|NSLog)\(}
  abort "no_print severity is #{rule["severity"].inspect}" unless rule["severity"] == "error"
  extra = config.keys - %w[swiftlint_version strict included only_rules custom_rules]
  abort "unexpected SwiftLint config keys #{extra.inspect}" unless extra.empty?
'
# swift-format is pinned to the Swift 6.4.3 Ubuntu 26.04 toolchain. The image
# Swift moves, and a different build can rewrite a file the reformat left
# alone. Every rule stays off: SwiftLint owns the rules.
ruby_check "ci.yml installs Swift 6.4.3 with a checksum and runs swift format lint" "$CI" '
  jobs = YAML.load_file(ARGV[0])["jobs"] || {}
  job = jobs.values.find { |j| j["name"] == "Linux checks" } or abort "no job is named Linux checks"
  steps = job["steps"] || []
  install = steps.map { |s| s["run"].to_s }.find { |r| r.include?("swift-6.4.3-RELEASE-ubuntu26.04.tar.gz") && r.include?("sha256sum --check") }
  abort "the checks job does not install Swift 6.4.3 with a checksum check" unless install
  abort "the checks job does not pin Swift 6.4.3" unless install =~ /^version=6\.4\.3$/
  abort "the checks job does not pin the Swift 6.4.3 sha256" unless install =~ /^sha256=0e408a922a6f00955cbc61ef7a1c40cee3bdbbecb7d50b98ad9aa3b943045613$/
  abort "the checks job does not run the pinned swift format lint" unless steps.any? { |s| s["run"].to_s.match?(/"\$SWIFT_BIN" format lint --strict -r -p \.$/) }
'
ruby_check ".swift-format is 4-space indentation with every rule off" .swift-format '
  require "json"
  config = JSON.parse(File.read(ARGV[0]))
  abort "version is #{config["version"].inspect}" unless config["version"] == 1
  abort "indentation is #{config["indentation"].inspect}" unless config["indentation"] == { "spaces" => 4 }
  abort "conditional compilation blocks are indented" unless config["indentConditionalCompilationBlocks"] == false
  abort "lineLength is #{config["lineLength"].inspect}" unless config["lineLength"] == 10000
  rules = config["rules"] or abort "rules are missing"
  abort "rules are empty" if rules.empty?
  on = rules.select { |_name, enabled| enabled }
  abort "swift-format rules are on: #{on.keys.inspect}" unless on.empty?
'

# --- xcode.yml: trusted code only, pull requests on the MacBook Pro 14 -------

ruby_check "xcode.yml grants one write permission, actions: write on cancel-stale-main alone" "$XCODE" '
  wf = YAML.load_file(ARGV[0])
  abort "top-level permissions are #{wf["permissions"].inspect}" unless wf["permissions"] == { "contents" => "read" }
  granted = wf["jobs"].select { |_, job| job.key?("permissions") }.map { |name, job| [name, job["permissions"]] }
  expected = [["cancel-stale-main", { "actions" => "write", "contents" => "read" }]]
  abort "job permissions are #{granted.inspect}, expected #{expected.inspect}" unless granted == expected
'
ruby_check "xcode.yml cancels older main builds from Linux, only for a push to main that builds" "$XCODE" '
  jobs = YAML.load_file(ARGV[0])["jobs"] || {}
  job = jobs["cancel-stale-main"] or abort "no cancel-stale-main job"
  abort "it runs on #{job["runs-on"].inspect}" unless job["runs-on"] == "ubuntu-latest"
  abort "if: is #{job["if"].inspect}, expected #{ENV["CANCEL_STALE_IF"].inspect}" unless job["if"] == ENV["CANCEL_STALE_IF"]
  abort "it must need the scope job alone, so it never waits for the Mac" unless job["needs"] == "scope"
  abort "a concurrency group could hold it back or drop it" if job.key?("concurrency")
  abort "it does not run test/cancel-stale-main.sh" unless job["steps"].any? { |s| s["run"] == "./test/cancel-stale-main.sh" }
  name = jobs["build-and-test"]["name"]
  abort "the script looks for Build and test, the build is named #{name.inspect}" unless name == "Build and test"
'
if ./test/cancel-stale-main-checks.sh; then
  pass "cancel-stale-main.sh cancels only what docs/ci.md says"
else
  fail "cancel-stale-main.sh cancels only what docs/ci.md says"
fi
ruby_check "xcode.yml triggers only on plain pull requests, pushes to main, qbank-v* tags, and manual runs" "$XCODE" '
  wf = YAML.load_file(ARGV[0])
  on = wf[true] || wf["on"]
  abort "on: must be a mapping" unless on.is_a?(Hash)
  keys = on.keys.map(&:to_s)
  abort "on: keys are #{keys.inspect}, expected [\"pull_request\", \"push\", \"workflow_dispatch\"]" unless keys == %w[pull_request push workflow_dispatch]
  abort "pull_request must be plain, with no filters (got #{on["pull_request"].inspect})" unless on["pull_request"].nil?
  push = on["push"]
  unless push.is_a?(Hash) && push.keys.map(&:to_s) == %w[branches tags] && push["branches"] == ["main"] && push["tags"] == ["qbank-v*"]
    abort "push must be exactly branches: [main] and tags: [qbank-v*] (got #{push.inspect})"
  end
'
# A fork's pull request never builds, and a pull request builds only on the
# MacBook Pro 14's runner. With no MAC_RUNNER, a pull request or a push to main
# must not fall back to a hosted Mac on every change: the Mac job skips and a
# Linux job says why, as it does for a fork. A pull request's new commit
# cancels its previous build; every other run shares one concurrency group
# that queues rather than cancels, so a burst of pushes to main builds once.
# Only the scope job decides what a run needs, and it can only say no to a pull
# request. The named-tests job has its own group, so it never replaces a waiting
# full build.
ruby_check "xcode.yml builds a pull request only from this repository, only on qbank-macbook-14, and skips without MAC_RUNNER" "$XCODE" '
  jobs = YAML.load_file(ARGV[0])["jobs"] || {}
  mac_jobs, other_jobs = jobs.partition { |_, job| job["runs-on"] == ENV["MAC_RUNS_ON"] }
  abort "no job runs on #{ENV["MAC_RUNS_ON"]}" if mac_jobs.empty?
  named = jobs["named-tests"] or abort "no named-tests job"
  abort "named-tests must run on #{ENV["MAC_RUNS_ON"]}" unless named["runs-on"] == ENV["MAC_RUNS_ON"]
  abort "named-tests if: is #{named["if"].inspect}, expected #{ENV["MAC_NAMED_TESTS_IF"].inspect}" unless named["if"] == ENV["MAC_NAMED_TESTS_IF"]
  abort "named-tests must need the scope job" unless named["needs"] == "scope"
  abort "named-tests must not share a concurrency group with a full build" if named["concurrency"]["group"] == ENV["MAC_CONCURRENCY_GROUP"]
  mac_jobs.reject { |name, _| name == "named-tests" }.each do |name, job|
    abort "job #{name} if: is #{job["if"].inspect}, expected #{ENV["MAC_BUILD_IF"].inspect}" unless job["if"] == ENV["MAC_BUILD_IF"]
    abort "job #{name} sets no timeout-minutes" unless job["timeout-minutes"].is_a?(Integer)
    concurrency = job["concurrency"]
    expected = { "group" => ENV["MAC_CONCURRENCY_GROUP"], "cancel-in-progress" => ENV["MAC_CANCEL_IN_PROGRESS"] }
    abort "job #{name} concurrency must be #{expected.inspect} (got #{concurrency.inspect})" unless concurrency == expected
    abort "job #{name} must need the scope job" unless job["needs"] == "scope"
  end
  other_jobs.each do |name, job|
    abort "job #{name} runs on #{job["runs-on"].inspect}" unless job["runs-on"].to_s.start_with?("ubuntu-")
    next if name == "scope" || name == "cancel-stale-main"
    abort "job #{name} if: is #{job["if"].inspect}, expected #{ENV["MAC_SKIP_IF"].inspect}" unless job["if"] == ENV["MAC_SKIP_IF"]
  end
  scope = jobs["scope"] or abort "no scope job"
  abort "the scope job must run for every event" if scope.key?("if")
'
# The test names are hostile input on a self-hosted Mac, so they reach a step only
# through env; a run: line takes no expression at all.
ruby_check "xcode.yml keeps the only_testing input out of shell lines" "$XCODE" '
  wf = YAML.load_file(ARGV[0])
  inputs = (wf[true] || wf["on"])["workflow_dispatch"]["inputs"]
  abort "only_testing must be a string input defaulting to empty" unless inputs["only_testing"]["type"] == "string" && inputs["only_testing"]["default"] == ""
  abort "device must be a choice of iphone and ipad" unless inputs["device"]["type"] == "choice" && inputs["device"]["options"] == %w[iphone ipad]
  abort "suite must be a choice of full and quick, defaulting to full" unless inputs["suite"]["type"] == "choice" && inputs["suite"]["options"] == %w[full quick] && inputs["suite"]["default"] == "full"
  wf["jobs"].each do |name, job|
    (job["steps"] || []).each do |step|
      abort "job #{name} step #{step["name"]} puts an expression in its run: line" if step["run"].to_s.include?("${{")
    end
  end
'
# A stalled upload outlives the action's own stall error, so only a step limit
# gives the Mac back. The job has already failed, so the step must not hide it.
ruby_check "xcode.yml bounds every upload step and never lets one hide a failure" "$XCODE" '
  uploads = YAML.load_file(ARGV[0])["jobs"].flat_map do |name, job|
    (job["steps"] || []).select { |step| step["uses"].to_s.start_with?("actions/upload-artifact@") }.map { |step| [name, step] }
  end
  abort "no upload step found" if uploads.empty?
  uploads.each do |name, step|
    abort "job #{name} step #{step["name"]} must run only after a failure" unless step["if"] == "failure()"
    limit = step["timeout-minutes"]
    abort "job #{name} step #{step["name"]} sets timeout-minutes to #{limit.inspect}, expected 1 to 10" unless limit.is_a?(Integer) && limit.between?(1, 10)
    abort "job #{name} step #{step["name"]} must not set continue-on-error" if step.key?("continue-on-error")
  end
'
# The real validator against names that must never reach xcodebuild.
for name in 'QBankUITests/StudyUITests/testCoursePage' 'QBankUITests/AddUITests' 'QBankTests/Suite/test()' 'QBankTests/Outer/Inner/test(a:b:)'; do
  if ./test/only-testing.sh --check -- "$name" >/dev/null 2>&1; then
    pass "only-testing.sh accepts $name"
  else
    fail "only-testing.sh accepts $name"
  fi
done
for name in '' 'QBankUITests' 'OtherTests/A/b' 'QBankUITests/$(id)' 'QBankUITests/`id`' 'QBankUITests/a;id' 'QBankUITests/a b' 'QBankUITests/../a' 'QBankUITests/*' '-resultBundlePath' 'QBankUITests/a/b/c/d' $'QBankUITests/a\nid' 'QBankUITests/é'; do
  if ONLY_TESTING='' ./test/only-testing.sh --check -- "$name" >/dev/null 2>&1; then
    fail "only-testing.sh refuses $name"
  else
    pass "only-testing.sh refuses $name"
  fi
done
if ONLY_TESTING='QBankUITests/A/b *' ./test/only-testing.sh --check >/dev/null 2>&1; then
  fail "only-testing.sh refuses a bad name among good ones in ONLY_TESTING"
else
  pass "only-testing.sh refuses a bad name among good ones in ONLY_TESTING"
fi
if [ "$(ONLY_TESTING='QBankUITests/A/b  QBankTests/C/d()' ./test/only-testing.sh --check | wc -l)" -eq 2 ]; then
  pass "only-testing.sh reads whitespace-separated names from ONLY_TESTING"
else
  fail "only-testing.sh reads whitespace-separated names from ONLY_TESTING"
fi
# docs-only.sh is the documentation allowlist. An unknown path is not
# documentation. test/pr-suite.sh decides which suite a pull request runs.
for paths in 'docs/ci.md' 'README.md' $'docs/a/b.png\nSECURITY.md'; do
  if printf '%s\n' "$paths" | ./test/docs-only.sh; then
    pass "docs-only.sh skips the Mac for: $paths"
  else
    fail "docs-only.sh skips the Mac for: $paths"
  fi
done
for paths in '' 'QBank/App.swift' '.github/workflows/xcode.yml' 'test/sim.sh' 'NEW-FILE' 'docs' 'docs/../QBank/App.swift' 'Docs/ci.md' 'QBank.xcodeproj/project.pbxproj' $'docs/ci.md\nQBank/App.swift'; do
  if printf '%s\n' "$paths" | ./test/docs-only.sh; then
    fail "docs-only.sh keeps the Mac for: $paths"
  else
    pass "docs-only.sh keeps the Mac for: $paths"
  fi
done
require_grep 'run: \./test/package-tests\.sh$' "$XCODE" "xcode.yml tests the Swift packages on the Mac"
forbid_grep '^[^#]*sudo[[:space:]]' "$XCODE" "xcode.yml needs no sudo (the self-hosted runner has none)"
require_grep 'chosen by hand' test/pr-suite.sh "the smoke walk is chosen by hand in one place"
# A changed UI test file selects that class and the smoke walk. Shared test
# machinery and an unknown path run the full suite. Documentation, public page,
# and CI-only changes skip the Mac. A page change mixed with app code runs the
# full suite. An app or fake-server change stays on the quick check.
expect_mode() {
  local want="$1" got
  shift
  got="$(printf '%s\n' "$@" | ./test/pr-suite.sh | head -n 1)"
  if [ "$got" = "mode=$want" ]; then
    pass "pr-suite.sh $want: $*"
  else
    fail "pr-suite.sh $want: $* (got ${got:-nothing})"
  fi
}
expect_mode quick QBankUITests/SataAllCorrectUITests.swift
expect_mode quick QBank/QBankApp.swift
expect_mode quick QBank/Debug/FakeQBankServer.swift
expect_mode quick QBank/Debug/DebugScenarioCatalog.swift
expect_mode quick QBank/Debug/Scenarios/StudentScenarios.swift
expect_mode quick docs/ci.md QBank/QBankApp.swift
expect_mode quick Packages/QBankKit/Package.swift
expect_mode full QBankUITests/UITestSupport.swift
expect_mode full QBank/DebugLaunchScenario.swift
expect_mode full QBank.xcodeproj/project.pbxproj
expect_mode full .github/workflows/xcode.yml
expect_mode full test/sim.sh
expect_mode full test/pr-suite.sh
expect_mode full test/docs-only.sh
expect_mode full NEW-FILE
expect_mode full QBank.xcodeproj/xcshareddata/xcschemes/QBank.xcscheme
expect_mode full docs/../QBank/App.swift
expect_mode full ""
expect_mode full docs/ci.md .github/workflows/xcode.yml
expect_mode skip docs/ci.md
expect_mode skip README.md
expect_mode skip .github/workflows/ci.yml
expect_mode skip scripts/testflight-upload.sh
expect_mode skip test/release-checks.sh
expect_mode skip test/only-testing.sh
expect_mode skip .gitleaks.toml
expect_mode skip docs/ci.md .github/workflows/ci.yml scripts/testflight-upload.sh
expect_mode skip site/index.html site/privacy/index.html site/support/index.html site/format/index.html
expect_mode skip site/404.html site/style.css
expect_mode skip site/support/index.html docs/ci.md
expect_mode skip site/privacy/index.html docs/privacy-policy.md scripts/render-privacy-page.rb
expect_mode full site/support/index.html QBank/QBankApp.swift
expect_mode full QBank/QBankApp.swift site/support/index.html
expect_mode full site/support/index.html Packages/QBankKit/Package.swift
expect_mode full site/support/index.html QBankUITests/SataAllCorrectUITests.swift
expect_mode full site/support/index.html test/sim.sh
expect_mode full site/support/index.html NEW-FILE
# A unit test reads the custom domain, so it is part of what the app is tested
# against and does not skip the Mac.
expect_mode full site/CNAME
expect_mode full site/index.html site/CNAME
expect_mode full site/../QBank/QBankApp.swift
site_reads="$(git grep -nE --untracked '"site(/[^"]*)?"' -- QBank QBankTests QBankUITests Packages | grep -vF '"site/CNAME"' || true)"
if [ -z "$site_reads" ]; then
  pass "no app code or test reads a page of site/, which pr-suite.sh counts on"
else
  fail "no app code or test reads a page of site/, which pr-suite.sh counts on: $site_reads"
fi
sata="$(printf '%s\n' QBankUITests/SataAllCorrectUITests.swift | ./test/pr-suite.sh)"
add="$(printf '%s\n' QBankUITests/AddUITests.swift | ./test/pr-suite.sh)"
here="$(printf '%s\n' QBankUITests/AddHereUITests.swift | ./test/pr-suite.sh)"
section_has() {
  local plan="$1" section="$2" id="$3" current="" line
  while IFS= read -r line; do
    case "$line" in
      iphone | ipad) current=$line ;;
      *) [ "$current" = "$section" ] && [ "$line" = "$id" ] && return 0 ;;
    esac
  done <<EOF
$plan
EOF
  return 1
}
if printf '%s\n' "$sata" | head -n 2 | grep -qx ipad=false &&
  section_has "$sata" iphone QBankTests &&
  section_has "$sata" iphone QBankUITests/SataAllCorrectUITests &&
  section_has "$sata" iphone QBankUITests/QBankUITests/testSignInLandsOnHerLastCourseAndSignsOut &&
  section_has "$sata" iphone QBankUITests/QBankUITests/testTilesOpenExamReviewAndTerms &&
  section_has "$sata" iphone QBankUITests/ExamLifecycleUITests/testStartingOverARunningExamAsksAndEndsThatOne &&
  section_has "$sata" iphone QBankUITests/AddUITests/testImportIntoUnsortedThenReplace &&
  section_has "$sata" iphone QBankUITests/AddHereUITests/testAFoldersPlusOpensImportAtOnceAndMoreHoldsTheRest &&
  ! section_has "$sata" iphone QBankUITests/SataAllCorrectUITests/testPickingEveryOptionIsFullyCorrect &&
  ! section_has "$sata" ipad QBankUITests/SataAllCorrectUITests; then
  pass "a changed UI test file selects its class and the smoke walk"
else
  fail "a changed UI test file selects its class and the smoke walk"
fi
if printf '%s\n' "$add" | head -n 2 | grep -qx ipad=true &&
  section_has "$add" ipad QBankUITests/AddUITests &&
  section_has "$here" iphone QBankUITests/AddHereUITests &&
  ! section_has "$here" ipad QBankUITests/AddHereUITests; then
  pass "the iPad simulator starts only for a changed class that runs there"
else
  fail "the iPad simulator starts only for a changed class that runs there"
fi
if [ "$(printf '%s\n' .github/workflows/xcode.yml test/pr-suite.sh | ./test/pr-suite.sh --as-quick | head -n 1)" = mode=quick ]; then
  pass "a manual quick run can time the check on a machinery change"
else
  fail "a manual quick run can time the check on a machinery change"
fi
app_flags="$(printf '%s\n' QBank/QBankApp.swift | ./test/pr-suite.sh | ./test/pr-suite.sh --flags iphone)"
case "$app_flags" in
  *"-only-testing:QBankTests"*"-only-testing:QBankUITests/AddHereUITests/testAFoldersPlusOpensImportAtOnceAndMoreHoldsTheRest"*)
    pass "quick flags name the unit tests and the smoke walk"
    ;;
  *) fail "quick flags name the unit tests and the smoke walk" ;;
esac
if printf '%s\n' QBank/QBankApp.swift | ./test/pr-suite.sh | ./test/pr-suite.sh --flags ipad | grep -qx none; then
  pass "a quick check with no iPad class asks for no iPad run"
else
  fail "a quick check with no iPad class asks for no iPad run"
fi
if printf '%s\n' 'mode=quick' 'ipad=false' 'iphone' 'QBankUITests/$(id)' 'ipad' | ./test/pr-suite.sh --flags iphone >/dev/null 2>&1; then
  fail "pr-suite.sh refuses a test name that is not a test name"
else
  pass "pr-suite.sh refuses a test name that is not a test name"
fi
ruby_check "a pull request cannot force the quick check, and a manual run can" "$XCODE" '
  jobs = YAML.load_file(ARGV[0])["jobs"] || {}
  step = (jobs["scope"]["steps"] || []).find { |s| s["name"] == "Decide whether the Mac is needed" }
  abort "no scope decision step" unless step
  parts = step["run"].to_s.split("elif", 2)
  abort "the pull request path must not pass --as-quick" if parts[0].include?("--as-quick")
  abort "only a manual quick run may pass --as-quick" unless parts[1].to_s.include?("workflow_dispatch") && parts[1].include?("--as-quick")
  runs = jobs["build-and-test"]["steps"].map { |s| s["run"].to_s }
  abort "the iPhone step does not ask pr-suite.sh for its flags" unless runs.any? { |r| r.include?("pr-suite.sh --flags iphone") }
  abort "the iPad step does not ask pr-suite.sh for its flags" unless runs.any? { |r| r.include?("pr-suite.sh --flags ipad") }
'

# --- rerun-dropped-mac-jobs.yml: TEMPORARY -----------------------------------
# Remove with the workflow and its script once the fix on the Mac is proven
# (see docs/ci.md). The checks script reads the workflow's trigger,
# permissions, runner and steps, and drives the script against a fake gh.

if ./test/rerun-dropped-mac-jobs-checks.sh; then
  pass "rerun-dropped-mac-jobs.yml and its script rerun only what docs/ci.md says"
else
  fail "rerun-dropped-mac-jobs.yml and its script rerun only what docs/ci.md says"
fi

# --- Simulators only through test/sim.sh -------------------------------------

for workflow in "${WORKFLOWS[@]}"; do
  forbid_grep 'simctl' "$workflow" "$workflow never drives simctl directly"
  bad_destination="$(grep -nE 'platform=iOS Simulator' "$workflow" | grep -vF 'platform=iOS Simulator,id={{UDID}}' || true)"
  if [ -n "$bad_destination" ]; then
    fail "$workflow targets simulators only through test/sim.sh's {{UDID}}: $bad_destination"
  else
    pass "$workflow targets simulators only through test/sim.sh's {{UDID}}"
  fi
done

# --- Simulator slot ------------------------------------------------------------
#
# test/sim.sh takes the shared simulator slot through test/sim-slot.sh before it
# creates a device. test/sim-slot-checks.sh drives both against a temporary lock
# file and a fake xcrun.

if ./test/sim-slot-checks.sh; then
  pass "the simulator slot makes a second run wait and CI skip it"
else
  fail "the simulator slot makes a second run wait and CI skip it"
fi

# --- Public site ------------------------------------------------------------------
#
# site/ holds the privacy, support, and question-file-format pages that GitHub
# Pages serves. test/site-checks.sh reads the pages and the Pages workflow.

if ./test/site-checks.sh; then
  pass "site/ and its Pages workflow follow the rules in docs/ci.md"
else
  fail "site/ and its Pages workflow follow the rules in docs/ci.md"
fi

# --- Xcode project ------------------------------------------------------------

PBXPROJ=QBank.xcodeproj/project.pbxproj
SCHEME=QBank.xcodeproj/xcshareddata/xcschemes/QBank.xcscheme

if [ -f "$SCHEME" ]; then
  pass "shared QBank scheme exists"
else
  fail "shared QBank scheme exists: $SCHEME"
fi

targets="$(grep -oE 'IPHONEOS_DEPLOYMENT_TARGET = [^;]+;' "$PBXPROJ" | sort -u)"
if [ "$targets" = "IPHONEOS_DEPLOYMENT_TARGET = 18.0;" ]; then
  pass "iOS deployment target is 18.0 everywhere"
else
  fail "iOS deployment target is 18.0 everywhere (found: ${targets:-none})"
fi

families="$(grep -oE 'TARGETED_DEVICE_FAMILY = [^;]+;' "$PBXPROJ" | sort -u)"
if [ "$families" = 'TARGETED_DEVICE_FAMILY = "1,2";' ]; then
  pass "every target is iPhone and iPad"
else
  fail "every target is iPhone and iPad (found: ${families:-none})"
fi
# An iPad app that shares the screen must support every orientation.
require_grep 'INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight";' "$PBXPROJ" "the iPad supports every orientation"
require_grep 'INFOPLIST_KEY_NSFaceIDUsageDescription = "[^"]+";' "$PBXPROJ" "the app says why it asks for Face ID"
# The app has two entitlements: Sign in with Apple, its first screen, and the web
# domain's webcredentials, so Password AutoFill offers the saved password of an
# existing account. Both need the paid team (a free Personal Team cannot sign
# them), and every capability needs its App ID step in docs/release.md, so no
# other one comes in unnoticed.
ENTITLEMENTS=QBank/QBank.entitlements
entitlement_files="$(git ls-files | grep -E '\.entitlements$' || true)"
if [ "$entitlement_files" = "$ENTITLEMENTS" ]; then
  pass "$ENTITLEMENTS is the only entitlements file"
else
  fail "$ENTITLEMENTS is the only entitlements file (found: ${entitlement_files:-none})"
fi
entitlement_settings="$(grep -oE 'CODE_SIGN_ENTITLEMENTS = [^;]+;' "$PBXPROJ" | sort | uniq -c | sed 's/^ *//')"
if [ "$entitlement_settings" = "2 CODE_SIGN_ENTITLEMENTS = $ENTITLEMENTS;" ]; then
  pass "the app's Debug and Release builds sign with $ENTITLEMENTS"
else
  fail "the app's Debug and Release builds sign with $ENTITLEMENTS (found: ${entitlement_settings:-none})"
fi
if command -v plutil >/dev/null 2>&1; then
  if plutil -lint "$ENTITLEMENTS" >/dev/null; then
    pass "plutil -lint accepts $ENTITLEMENTS"
  else
    fail "plutil -lint accepts $ENTITLEMENTS"
  fi
fi
ruby_check "the app's only entitlements are Sign in with Apple and webcredentials:qbank.dimitrygallego.com" "$ENTITLEMENTS" '
  require "rexml/document"
  doc = REXML::Document.new(File.read(ARGV[0]))
  dict = doc.root&.elements&.[]("dict") or abort "#{ARGV[0]} has no dict"
  keys = dict.get_elements("key").map(&:text)
  abort "the entitlements are #{keys.inspect}" unless keys == ["com.apple.developer.applesignin", "com.apple.developer.associated-domains"]
  values = dict.get_elements("array")
  abort "each entitlement has one array" unless values.length == keys.length
  apple, domains = values.map { |array| array.elements.to_a.map { |element| [element.name, element.text] } }
  abort "Sign in with Apple is #{apple.inspect}" unless apple == [["string", "Default"]]
  abort "the associated domains are #{domains.inspect}" unless domains == [["string", "webcredentials:qbank.dimitrygallego.com"]]
'

require_grep 'PRODUCT_BUNDLE_IDENTIFIER = com\.dimitrygallego\.qbank;' "$PBXPROJ" "app bundle id is com.dimitrygallego.qbank"
require_grep 'INFOPLIST_KEY_CFBundleDisplayName = QBank;' "$PBXPROJ" "app display name is QBank"
# App Store Connect refuses an upload whose bundle has no app icon (90022,
# 90023, 90713), so every slot of the icon set must name an image that exists.
require_grep 'ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;' "$PBXPROJ" "app icon set is AppIcon"
ruby_check "every AppIcon slot names a 1024x1024 PNG that exists, the default one opaque" QBank/Assets.xcassets/AppIcon.appiconset/Contents.json '
  require "json"
  dir = File.dirname(ARGV[0])
  images = JSON.parse(File.read(ARGV[0]))["images"]
  abort "the icon set has no images" if images.empty?
  images.each do |image|
    name = image["filename"] or abort "the #{image.dig("appearances", 0, "value") || "default"} slot has no image"
    png = File.binread(File.join(dir, name)) rescue abort("#{name} is missing")
    abort "#{name} is not a PNG" unless png.start_with?("\x89PNG\r\n\x1A\n".b)
    width, height = png[16, 8].unpack("NN")
    abort "#{name} is #{width}x#{height}, not 1024x1024" unless [width, height] == [1024, 1024]
    # The App Store icon (the slot with no appearance) must be opaque (90717):
    # an RGB or gray PNG with no transparency chunk.
    next if image["appearances"]
    abort "#{name} has an alpha channel" unless [0, 2].include?(png.getbyte(25)) && !png.include?("tRNS")
  end
'
# The Apple team id comes from the uploader's shell, never from Git.
forbid_grep 'DEVELOPMENT_TEAM = [^";]' "$PBXPROJ" "no Apple team id is committed in the project"

# --- StoreKit configuration -----------------------------------------------------
#
# StoreKit/QBankCloud.storekit sells the two Cloud plans to a run from Xcode and
# never ships: it sits outside the folder-synchronized groups, the project names
# it nowhere, and only the scheme's Run action uses it. The UI tests use the fake
# store of the Debug launch seam instead. QBankTests/StoreKitConfigurationTests
# pins its plans and proves the built app carries no .storekit file.

STOREKIT=StoreKit/QBankCloud.storekit
storekit_files="$(git ls-files --cached --others --exclude-standard | grep -E '\.storekit$' || true)"
if [ "$storekit_files" = "$STOREKIT" ]; then
  pass "$STOREKIT is the only StoreKit configuration file"
else
  fail "$STOREKIT is the only StoreKit configuration file (found: ${storekit_files:-none})"
fi
forbid_grep '\.storekit' "$PBXPROJ" "project.pbxproj names no StoreKit configuration file, so no target copies one"
storekit_references="$(grep -c 'StoreKitConfigurationFileReference$' "$SCHEME" || true)"
if [ "$storekit_references" = "1" ] && awk '/<LaunchAction/,/<\/LaunchAction>/' "$SCHEME" | grep -q 'identifier = "\.\./\.\./StoreKit/QBankCloud\.storekit"'; then
  pass "only the scheme's Run action uses $STOREKIT"
else
  fail "only the scheme's Run action uses $STOREKIT"
fi

# --- Privacy manifest -----------------------------------------------------------
#
# The app target's folder-synchronized QBank group is the file's membership.
# A file under QBank/ joins that target and no other, so project.pbxproj does
# not name PrivacyInfo.xcprivacy. plutil is the lint on a Mac; Linux CI has no
# plutil, and the ruby check below is the lint there.

MANIFEST=QBank/PrivacyInfo.xcprivacy
if [ -f "$MANIFEST" ]; then
  pass "privacy manifest exists at $MANIFEST"
else
  fail "privacy manifest exists at $MANIFEST"
fi

if command -v plutil >/dev/null 2>&1; then
  if plutil -lint "$MANIFEST" >/dev/null; then
    pass "plutil -lint accepts the privacy manifest"
  else
    fail "plutil -lint accepts the privacy manifest"
  fi
fi

ruby_check "privacy manifest lints and matches docs/privacy-manifest.md" "$MANIFEST" '
  require "rexml/document"
  raw = File.read(ARGV[0])
  abort "#{ARGV[0]} is empty" if raw.empty?
  begin
    doc = REXML::Document.new(raw)
  rescue REXML::ParseException => e
    abort "privacy manifest is not well-formed XML: #{e.message.lines.first}"
  end
  plist = doc.root
  abort "root element is #{plist&.name.inspect}, expected plist" unless plist&.name == "plist"
  abort "plist version is #{plist.attributes["version"].inspect}" unless plist.attributes["version"] == "1.0"

  def elements_of(node)
    node.elements.to_a
  end

  def expect_dict(node, where)
    abort "#{where} is #{node&.name.inspect}, expected dict" unless node&.name == "dict"
    list = elements_of(node)
    abort "#{where} has an odd number of children" unless list.size.even?
    pairs = {}
    list.each_slice(2) do |key, value|
      abort "#{where} key is #{key.name.inspect}" unless key.name == "key" && key.text && !key.text.empty?
      abort "#{where} repeats #{key.text}" if pairs.key?(key.text)
      pairs[key.text] = value
    end
    pairs
  end

  root_dict = elements_of(plist)
  abort "plist has #{root_dict.size} elements, expected one dict" unless root_dict.size == 1
  root = expect_dict(root_dict[0], "plist")
  abort "NSPrivacyTracking is not false" unless root["NSPrivacyTracking"]&.name == "false"
  domains = root["NSPrivacyTrackingDomains"]
  abort "NSPrivacyTrackingDomains is not an empty array" unless domains&.name == "array" && elements_of(domains).empty?

  collected = root["NSPrivacyCollectedDataTypes"]
  abort "NSPrivacyCollectedDataTypes is missing" unless collected&.name == "array"
  expected_types = %w[
    NSPrivacyCollectedDataTypeEmailAddress
    NSPrivacyCollectedDataTypeUserID
    NSPrivacyCollectedDataTypePhotosorVideos
    NSPrivacyCollectedDataTypeOtherUserContent
    NSPrivacyCollectedDataTypeProductInteraction
    NSPrivacyCollectedDataTypePurchaseHistory
  ]
  types = elements_of(collected)
  names = types.map { |entry| expect_dict(entry, "collected type")["NSPrivacyCollectedDataType"]&.text }
  abort "collected types are #{names.inspect}" unless names == expected_types
  types.each do |entry|
    item = expect_dict(entry, "collected type")
    abort "#{item["NSPrivacyCollectedDataType"]&.text} is not linked" unless item["NSPrivacyCollectedDataTypeLinked"]&.name == "true"
    abort "#{item["NSPrivacyCollectedDataType"]&.text} is marked for tracking" unless item["NSPrivacyCollectedDataTypeTracking"]&.name == "false"
    purposes = elements_of(item["NSPrivacyCollectedDataTypePurposes"] || REXML::Element.new("array"))
    abort "#{item["NSPrivacyCollectedDataType"]&.text} purposes are #{purposes.map(&:text).inspect}" unless purposes.map(&:text) == ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]
  end

  accessed = root["NSPrivacyAccessedAPITypes"]
  abort "NSPrivacyAccessedAPITypes is missing" unless accessed&.name == "array"
  apis = elements_of(accessed)
  abort "accessed API count is #{apis.size}, expected 1" unless apis.size == 1
  api = expect_dict(apis[0], "accessed API")
  abort "accessed API is #{api["NSPrivacyAccessedAPIType"]&.text.inspect}" unless api["NSPrivacyAccessedAPIType"]&.text == "NSPrivacyAccessedAPICategoryUserDefaults"
  reasons = elements_of(api["NSPrivacyAccessedAPITypeReasons"] || REXML::Element.new("array")).map(&:text)
  abort "UserDefaults reasons are #{reasons.inspect}" unless reasons == ["CA92.1"]

  fence = File.read("docs/privacy-manifest.md")[/```xml\n(.*?)```/m, 1]
  abort "docs/privacy-manifest.md has no ```xml fence" unless fence
  abort "QBank/PrivacyInfo.xcprivacy differs from the plist in docs/privacy-manifest.md" unless raw == fence
'

ruby_check "privacy manifest belongs only to the QBank app target" "$PBXPROJ" '
  def each_object(text)
    lines = text.lines
    index = 0
    while index < lines.size
      unless lines[index] =~ /^\t\t([0-9A-F]{24}) \/\* (.*) \*\/ = \{$/
        index += 1
        next
      end
      id = Regexp.last_match(1)
      depth = 1
      body = +""
      index += 1
      while index < lines.size && depth.positive?
        depth += lines[index].count("{")
        depth -= lines[index].count("}")
        body << lines[index] if depth.positive?
        index += 1
      end
      yield id, body
    end
  end

  groups = {}
  targets = {}
  each_object(File.read(ARGV[0])) do |id, body|
    if body.include?("isa = PBXFileSystemSynchronizedRootGroup;")
      groups[id] = body[/^\t\t\tpath = ([^;]+);$/, 1]
    elsif body.include?("isa = PBXNativeTarget;")
      name = body[/^\t\t\tname = ([^;]+);$/, 1]
      sync = body[/fileSystemSynchronizedGroups = \((.*?)\);/m, 1].to_s
      targets[name] = {
        groups: sync.scan(/[0-9A-F]{24}/),
        product: body[/productType = "([^"]+)";/, 1],
        body: body,
      }
    end
  end

  qbank = groups.select { |_, path| path == "QBank" }
  abort "expected one synchronized root named QBank, found #{qbank.size}" unless qbank.size == 1
  group_id, = qbank.first
  app = targets["QBank"] or abort "no QBank target"
  abort "QBank is not an application target" unless app[:product] == "com.apple.product-type.application"
  abort "the QBank target does not synchronize the QBank group" unless app[:groups] == [group_id]
  %w[QBankTests QBankUITests].each do |name|
    target = targets[name] or abort "no #{name} target"
    abort "#{name} synchronizes the app group" if target[:groups].include?(group_id)
  end

  text = File.read(ARGV[0])
  if text.include?("PrivacyInfo.xcprivacy")
    abort "project.pbxproj names PrivacyInfo.xcprivacy; the synchronized QBank group already includes it"
  end
  # The files Git would commit, so a build under the ignored build/ or DerivedData/ is not counted.
  files = `git ls-files --cached --others --exclude-standard`.split("\n")
  extras = files.select { |path| path.end_with?("PrivacyInfo.xcprivacy") }.reject { |path| path == "QBank/PrivacyInfo.xcprivacy" }
  abort "privacy manifest is outside the app target: #{extras.join(", ")}" unless extras.empty?
'

# --- TestFlight upload script ---------------------------------------------------
#
# scripts/testflight-upload.sh runs on the owner's Mac and is the only thing
# that reads the App Store Connect key. These checks read its text and never
# run it whole; the log stream check runs its functions against fake tools.

UPLOAD=scripts/testflight-upload.sh
EXPORT_OPTIONS=scripts/ExportOptions.plist

if [ -x "$UPLOAD" ] && bash -n "$UPLOAD" 2>/dev/null; then
  pass "$UPLOAD is executable and parses (bash -n)"
else
  fail "$UPLOAD is executable and parses (bash -n)"
fi
require_grep 'shellcheck test/\*\.sh scripts/\*\.sh' "$CI" "ci.yml runs shellcheck over test/ and scripts/"

# Joins backslash-continued lines, drops comment-only lines, and finds function
# bodies, so the checks below see each command whole.
SCRIPT_RUBY='
  lines = File.read(ARGV[0]).lines.map(&:chomp)
  logical = []
  buf = nil
  first = nil
  lines.each_with_index do |line, i|
    next if buf.nil? && line =~ /^\s*#/
    if buf then buf << " " << line.strip else buf = line.strip.dup; first = i end
    if buf.end_with?("\\") then buf.chop!.rstrip! else logical << [first, buf]; buf = nil end
  end
  body = lambda do |name|
    s = lines.index("#{name}() {") or abort "no #{name}() function"
    e = (s + 1...lines.size).find { |i| lines[i] == "}" } or abort "#{name}() never closes"
    (s + 1...e)
  end
  line_in = lambda { |range, text| range.find { |i| lines[i].strip == text } }
'

ruby_check "$UPLOAD uploads only inside upload_inside_vault(), through API_PRIVATE_KEYS_DIR" "$UPLOAD" "$SCRIPT_RUBY"'
  hits = logical.select { |_, t| t =~ /\baltool\b/ }
  abort "altool runs #{hits.size} times, expected once" unless hits.size == 1
  i, t = hits[0]
  abort "altool runs outside upload_inside_vault()" unless body.call("upload_inside_vault").cover?(i)
  abort "not xcrun altool --upload-app with --apiKey and --apiIssuer: #{t}" unless t.include?("xcrun altool --upload-app") && t.include?("--apiKey") && t.include?("--apiIssuer")
  abort "altool does not find the key through API_PRIVATE_KEYS_DIR" unless t.start_with?(%q{API_PRIVATE_KEYS_DIR="$key_dir" })
'
ruby_check "$UPLOAD reads the vault only in upload_with_vault(), through av inject --mode=fd" "$UPLOAD" "$SCRIPT_RUBY"'
  avs = logical.select { |_, t| t =~ /\bav inject\b/ }
  abort "av inject runs #{avs.size} times, expected once" unless avs.size == 1
  i, t = avs[0]
  vault = body.call("upload_with_vault")
  abort "av inject runs outside upload_with_vault()" unless vault.cover?(i)
  want = "av inject --mode=fd +APP_STORE_CONNECT_KEY_ID:3 +APP_STORE_CONNECT_ISSUER_ID:4 +APP_STORE_CONNECT_API_KEY_P8:5 -- \"$SELF\" --inside-vault "
  abort "av inject is not: #{want}..." unless t.include?(want)
  [3, 4, 5].each do |fd|
    closed = line_in.call(vault, "exec #{fd}<&-") or abort "upload_with_vault() does not close inherited fd #{fd}"
    abort "upload_with_vault() closes fd #{fd} after av inject" unless closed < i
  end
  selfs = logical.select { |_, l| l.include?(%q{"$SELF" --inside-vault}) }
  abort "the script runs its --inside-vault step outside av inject" unless selfs.size == 1
  dispatch = logical.index { |_, l| l == %q{if [ "${1:-}" = "--inside-vault" ]; then} } or abort "no --inside-vault dispatch"
  calls = logical.each_index.select { |k| logical[k][1] =~ /^upload_inside_vault\b/ && logical[k][1] !~ /\(\) \{$/ }
  abort "upload_inside_vault() runs other than from the --inside-vault dispatch" unless calls == [dispatch + 2]
'
ruby_check "$UPLOAD checks the export, then stops for --no-upload, before the vault step" "$UPLOAD" "$SCRIPT_RUBY"'
  main = body.call("main")
  gate = line_in.call(main, %q{if [ "$upload" = no ]; then}) or abort "main() has no --no-upload gate"
  gate_end = (gate + 1...main.end).find { |i| lines[i].strip == "fi" }
  abort "the --no-upload gate does not exit 0" unless (gate + 1...gate_end).any? { |i| lines[i].strip == "exit 0" }
  check = main.find { |i| lines[i] =~ /^\s*check_export "/ } or abort "main() never runs check_export"
  abort "check_export runs after the --no-upload gate" unless check < gate
  uploads = logical.select { |_, t| t =~ /^upload_with_vault "/ }
  abort "upload_with_vault runs #{uploads.size} times, expected once" unless uploads.size == 1
  abort "upload_with_vault runs before the --no-upload gate" unless uploads[0][0] > gate_end && main.cover?(uploads[0][0])
'
ruby_check "$UPLOAD removes its temporary directory and the key on every exit path" "$UPLOAD" "$SCRIPT_RUBY"'
  traps = ["trap '"'"'exit 130'"'"' INT", "trap '"'"'exit 143'"'"' TERM", "trap '"'"'exit 129'"'"' HUP"]
  main = body.call("main")
  made = main.find { |i| lines[i].include?(%q{work="$(mktemp -d }) } or abort "main() makes no temporary directory"
  (["trap cleanup EXIT"] + traps).each do |t|
    i = line_in.call(main, t) or abort "main() does not set #{t}"
    abort "main() sets #{t} after making the temporary directory" unless i < made
  end
  cleanup = body.call("cleanup")
  [%q{rm -rf "$work/asc-key"}, %q{rm -rf "$work"}].each do |rm|
    abort "cleanup() does not run #{rm}" unless cleanup.any? { |i| lines[i].include?(rm) }
  end
  inside = body.call("upload_inside_vault")
  key_dir = inside.find { |i| lines[i].include?(%q{mkdir -m 700 "$2"}) } or abort "upload_inside_vault() makes no mode-700 key directory"
  (["trap remove_key EXIT"] + traps).each do |t|
    i = line_in.call(inside, t) or abort "upload_inside_vault() does not set #{t}"
    abort "upload_inside_vault() sets #{t} after making the key directory" unless i < key_dir
  end
  abort "remove_key() does not remove the key directory" unless body.call("remove_key").any? { |i| lines[i].include?(%q{rm -rf "$key_dir"}) }
  [%q{key_file="$key_dir/AuthKey_$key_id.p8"}, %q{(umask 077 && printf '"'"'%s\n'"'"' "$p8" >"$key_file")}, %q{chmod 600 "$key_file"}].each do |l|
    abort "upload_inside_vault() does not have: #{l}" unless line_in.call(inside, l)
  end
'
ruby_check "$UPLOAD never prints a vault value" "$UPLOAD" "$SCRIPT_RUBY"'
  secret = /\$\{?(p8|key_id|issuer_id)\b/
  key_write = %q{(umask 077 && printf '"'"'%s\n'"'"' "$p8" >"$key_file")}
  logical.each do |i, t|
    next if t == key_write
    t.scan(/(?:^|[;&|(]\s*|\s)(?:echo|printf|log|die)\s(.*)$/) do |(rest)|
      abort "line #{i + 1} may print a vault value: #{t}" if rest =~ secret
    end
  end
'
ruby_check "$UPLOAD starts watching for Apple's log stream before xcodebuild runs" "$UPLOAD" "$SCRIPT_RUBY"'
  main = body.call("main")
  in_main = logical.select { |i, _| main.cover?(i) }
  start = in_main.find { |_, t| t == "start_log_stream_watcher" } or abort "main() never starts the log stream watcher"
  build = in_main.find { |_, t| t =~ /(?:^|[\s(!])xcodebuild\s/ && t !~ /^for / } or abort "main() runs no xcodebuild"
  abort "main() runs xcodebuild before it starts the watcher" unless start[0] < build[0]
'

# Runs the upload script's own functions, in a shell set up as its main() is,
# against a fake xcodebuild, XPC service, altool, launchctl, and /usr/bin/log.
# exec -a makes each fake read as the real command does in ps. Another client's
# identical stream and an orphaned one run throughout and have to survive.
fake_stream_is_running() {
  [ -n "$1" ] && ps -ww -o command= -p "$1" 2>/dev/null | grep -q '^/usr/bin/log stream --predicate'
}

fake_wait_until() {
  local tries=0
  while ! "$@"; do
    tries=$((tries + 1))
    [ "$tries" -le 50 ] || return 1
    sleep 0.1
  done
}

fake_stream_has_ended() {
  ! fake_stream_is_running "$1"
}

log_stream_check() {
  local message="$UPLOAD ends its own log stream on every exit path, keeps the exit code, and leaves others' alone"
  local failures="" name want stay got run_pid stream
  local CHECK_TMP
  CHECK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/qbank-log-stream-check.XXXXXX")" || {
    fail "$message: no temporary directory"
    return
  }
  export CHECK_TMP
  mkdir -p "$CHECK_TMP/state" "$CHECK_TMP/bin" "$CHECK_TMP/broken-ps" "$CHECK_TMP/log"
  sed '/^if \[ "${1:-}" = "--inside-vault" \]; then$/,$d' "$UPLOAD" >"$CHECK_TMP/functions.sh"

  # Bash runs this file, named stream, with the real tool's arguments.
  cat >"$CHECK_TMP/log/stream" <<'FAKE'
while :; do sleep 1; done
FAKE
  # Starts a fake stream in the background and writes its PID to the file $1.
  cat >"$CHECK_TMP/start-stream" <<'FAKE'
( cd "$CHECK_TMP/log" && exec -a /usr/bin/log bash stream --predicate 'process contains "Xcode" and subsystem == "com.apple.network"' --debug --info --style compact ) </dev/null >/dev/null 2>&1 &
echo "$!" >"$1.new"
mv "$1.new" "$1"
FAKE
  # An XPC service: launchd's, so outside the caller's process tree. It holds a
  # stream until its client is done, which orphans the stream.
  cat >"$CHECK_TMP/xpc-service" <<'FAKE'
echo "$$" >"$CHECK_TMP/state/service.$1"
source "$CHECK_TMP/start-stream" "$CHECK_TMP/state/stream.$1"
while [ -d "$CHECK_TMP/state" ] && [ ! -e "$CHECK_TMP/state/done.$1" ]; do sleep 0.1; done
FAKE
  # xcodebuild: launchctl names its XPC service for as long as it runs. Takes a
  # label and how many tenths of a second to run.
  cat >"$CHECK_TMP/xcodebuild" <<'FAKE'
( ( bash "$CHECK_TMP/xpc-service" "$1" </dev/null >/dev/null 2>&1 & ) )
while [ ! -e "$CHECK_TMP/state/stream.$1" ]; do sleep 0.1; done
printf '\tservices = {\n\t\t   %s      - \tcom.apple.dt.Xcode.ITunesSoftwareService\n\t}\n\tservice stubs = {\n\t\tcom.apple.example\n\t}\n' \
  "$(cat "$CHECK_TMP/state/service.$1")" >"$CHECK_TMP/state/domain.$$"
tenths=0
while [ "$tenths" -lt "$2" ] && [ -d "$CHECK_TMP/state" ] && [ ! -e "$CHECK_TMP/state/done.$1" ]; do
  sleep 0.1
  tenths=$((tenths + 1))
done
touch "$CHECK_TMP/state/done.$1" 2>/dev/null
FAKE
  cat >"$CHECK_TMP/bin/launchctl" <<'FAKE'
#!/usr/bin/env bash
cat "$CHECK_TMP/state/domain.${2#pid/}"
FAKE
  printf '#!/usr/bin/env bash\nexit 1\n' >"$CHECK_TMP/broken-ps/ps"
  chmod +x "$CHECK_TMP/bin/launchctl" "$CHECK_TMP/broken-ps/ps"

  # One run. Takes a label, an exit code, and how many seconds to stay up after
  # its tools finish. A tool under it leaves a stream too, as altool would. Each
  # parent lives long enough for the watcher to look at least twice.
  cat >"$CHECK_TMP/run.sh" <<'RUN'
source "$CHECK_TMP/functions.sh"
PATH="${CHECK_PATH:-}$CHECK_TMP/bin:$PATH"
work="$CHECK_TMP/work.$1"
mkdir "$work"
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
start_log_stream_watcher
( source "$CHECK_TMP/start-stream" "$CHECK_TMP/state/tool-stream.$1"; sleep 1.5 ) &
tool=$!
( exec -a xcodebuild bash "$CHECK_TMP/xcodebuild" "$1" 15 )
wait "$tool"
sleep "$3"
exit "$2"
RUN

  ( ( exec -a xcodebuild bash "$CHECK_TMP/xcodebuild" other 6000 ) </dev/null >/dev/null 2>&1 & )
  bash "$CHECK_TMP/start-stream" "$CHECK_TMP/state/stream.orphan"
  fake_wait_until test -e "$CHECK_TMP/state/stream.other"

  for name in success failure term; do
    want=0
    [ "$name" = failure ] && want=31
    [ "$name" = term ] && want=143
    stay=0
    [ "$name" = term ] && stay=1
    bash "$CHECK_TMP/run.sh" "$name" "$want" "$stay" </dev/null >"$CHECK_TMP/$name.out" 2>&1 &
    run_pid=$!
    if [ "$name" = term ]; then
      fake_wait_until test -e "$CHECK_TMP/state/done.$name"
      kill -TERM "$run_pid" 2>/dev/null
    fi
    wait "$run_pid"
    got=$?
    [ "$got" = "$want" ] || failures="$failures; $name exited $got, not $want: $(tail -n 3 "$CHECK_TMP/$name.out")"
    for stream in stream tool-stream; do
      stream="$(cat "$CHECK_TMP/state/$stream.$name" 2>/dev/null)"
      [ -n "$stream" ] || failures="$failures; $name started no fake stream"
      fake_stream_is_running "$stream" && failures="$failures; $name left stream $stream running"
    done
    [ ! -e "$CHECK_TMP/work.$name" ] || failures="$failures; $name left its temporary directory"
    grep -q 'Terminated' "$CHECK_TMP/$name.out" && failures="$failures; $name printed a shell job message"
  done

  # A run killed outright runs no trap: the watcher still ends its streams.
  bash "$CHECK_TMP/run.sh" killed 0 3 </dev/null >"$CHECK_TMP/killed.out" 2>&1 &
  run_pid=$!
  fake_wait_until test -e "$CHECK_TMP/state/done.killed"
  kill -KILL "$run_pid" 2>/dev/null
  wait "$run_pid" 2>/dev/null
  for stream in stream tool-stream; do
    stream="$(cat "$CHECK_TMP/state/$stream.killed" 2>/dev/null)"
    [ -n "$stream" ] || failures="$failures; killed started no fake stream"
    fake_wait_until fake_stream_has_ended "$stream" || failures="$failures; a killed run left stream $stream running"
  done

  # A cleanup that cannot see any process leaves the exit code alone.
  CHECK_PATH="$CHECK_TMP/broken-ps:" bash "$CHECK_TMP/run.sh" broken 31 0 </dev/null >"$CHECK_TMP/broken.out" 2>&1
  got=$?
  [ "$got" = 31 ] || failures="$failures; a cleanup that cannot run ps changed the exit code to $got: $(tail -n 3 "$CHECK_TMP/broken.out")"

  for name in other orphan; do
    fake_stream_is_running "$(cat "$CHECK_TMP/state/stream.$name" 2>/dev/null)" || failures="$failures; the $name stream did not survive"
  done

  touch "$CHECK_TMP/state/done.other"
  for stream in "$CHECK_TMP"/state/stream.* "$CHECK_TMP"/state/tool-stream.*; do
    kill "$(cat "$stream")" 2>/dev/null
  done
  rm -rf "$CHECK_TMP"

  if [ -z "$failures" ]; then
    pass "$message"
  else
    fail "$message$failures"
  fi
}
log_stream_check

forbid_grep '(^|[;&|[:space:]])set[[:space:]]+-[[:alnum:]]*x|xtrace' "$UPLOAD" "$UPLOAD never turns on xtrace"
require_grep 'CODE_SIGN_STYLE=Automatic' "$UPLOAD" "$UPLOAD archives with automatic signing"
require_grep '-allowProvisioningUpdates' "$UPLOAD" "$UPLOAD lets the Xcode account provision the archive"
require_grep '^ASSOCIATED_DOMAIN="webcredentials:qbank\.dimitrygallego\.com"$' "$UPLOAD" "$UPLOAD checks the IPA is signed for Password AutoFill"
forbid_grep '-authenticationKey(Path|ID|IssuerID)' "$UPLOAD" "$UPLOAD signs through the Xcode account, never an API key"
require_grep 'DEVELOPMENT_TEAM="\$team_id"' "$UPLOAD" "$UPLOAD takes the team id from --team-id or APPLE_TEAM_ID"
require_grep 'die "no Apple team ID' "$UPLOAD" "$UPLOAD fails when the team id is missing"
require_grep '^  out="\$repo_root/build/testflight/\$build_number"$' "$UPLOAD" "$UPLOAD logs to build/testflight/"
require_grep '^build/$' .gitignore "build/ is ignored, so upload logs stay out of Git"

ruby_check "$EXPORT_OPTIONS exports for App Store Connect with automatic signing and no team id" "$EXPORT_OPTIONS" '
  plist = File.read(ARGV[0])
  {
    "method" => "<string>app-store-connect</string>",
    "destination" => "<string>export</string>",
    "signingStyle" => "<string>automatic</string>",
    "manageAppVersionAndBuildNumber" => "<false/>",
  }.each do |key, value|
    abort "#{key} is not #{value}" unless plist =~ /<key>#{key}<\/key>\s*#{Regexp.escape(value)}/
  end
  abort "teamID is committed; the script adds it to a temporary copy" if plist.include?("<key>teamID</key>")
'

# --- No key material or team id in Git -------------------------------------------

ruby_check "no private key is committed" "$UPLOAD" '
  files = `git ls-files -z`.split("\0")
  abort "git ls-files failed" unless $?.success?
  files.each do |path|
    next unless File.file?(path)
    text = File.binread(path)
    next if text.include?("\0")
    if text =~ /-----BEGIN [A-Z ]*PRIVATE KEY-----\r?\n[A-Za-z0-9+\/=]{16,}/
      abort "#{path} holds a PEM private key"
    end
  end
'
team_ids="$(git grep -nE '(DEVELOPMENT_TEAM|APPLE_TEAM_ID|teamID)[[:space:]]*[=:][[:space:]]*"?[A-Z0-9]{10}([^A-Za-z0-9_]|$)' || true)"
if [ -n "$team_ids" ]; then
  fail "no Apple team id is committed: $team_ids"
else
  pass "no Apple team id is committed"
fi

# --- Debug-only launch seam -----------------------------------------------------

SEAM=QBank/DebugLaunchScenario.swift
if [ -f "$SEAM" ] && [ "$(head -n 1 "$SEAM")" = "#if DEBUG" ] && [ "$(tail -n 1 "$SEAM")" = "#endif" ]; then
  pass "the launch seam is wrapped in #if DEBUG"
else
  fail "the launch seam is wrapped in #if DEBUG ($SEAM must start with #if DEBUG and end with #endif)"
fi

# The scenarios, the scripted Sign in with Apple and the fake store are files under QBank/Debug/,
# and none of them may reach a Release build.
unwrapped=""
while IFS= read -r file; do
  if [ "$(head -n 1 "$file")" != "#if DEBUG" ] || [ "$(tail -n 1 "$file")" != "#endif" ]; then
    unwrapped="$unwrapped $file"
  fi
done < <(find QBank/Debug -name '*.swift' | sort)
if [ -n "$unwrapped" ]; then
  fail "every file under QBank/Debug/ is wrapped in #if DEBUG:$unwrapped"
else
  pass "every file under QBank/Debug/ is wrapped in #if DEBUG"
fi

# --- Frontend only ----------------------------------------------------------------

require_grep 'Keep this repository frontend-only: do not add backend source, migrations, credentials, deployment assets, or infrastructure configuration here\.' AGENTS.md "AGENTS.md carries the frontend-only rule"

forbidden_files="$(git ls-files | grep -iE '(^|/)(migrations?|deploy|infra|terraform)/|(^|/)(Dockerfile|docker-compose[^/]*|Caddyfile)$|\.(sql|tf|tfvars|p8|p12|pem|key|cer|mobileprovision)$|(^|/)\.env($|\.)' || true)"
if [ -n "$forbidden_files" ]; then
  fail "no backend, deployment, infrastructure, or credential files are tracked: $forbidden_files"
else
  pass "no backend, deployment, infrastructure, or credential files are tracked"
fi

# --- Words the app shows --------------------------------------------------------

# Her own AI agent is "agent" or "your agent" in the app, never a product's name.
named="$(git grep -il --untracked 'firstmate' -- QBank Packages || true)"
if [ -n "$named" ]; then
  fail "the app and its packages say agent, never Firstmate: $named"
else
  pass "the app and its packages say agent, never Firstmate"
fi

# --- Code-line limit --------------------------------------------------------------
#
# test/max-lines.rb counts Swift and shell the way docs/ci.md describes.
# Files already over the limit are listed in test/max-lines.conf and exempt
# until they are split. It needs no simulator.

if ruby test/max-lines.rb; then
  pass "hand-written source stays within the code-line limit"
else
  fail "hand-written source stays within the code-line limit"
fi

echo
if [ "$FAILURES" -gt 0 ]; then
  echo "$FAILURES check(s) failed." >&2
  exit 1
fi
echo "All checks passed."
