# CI

Four workflows run; two of them have a trust boundary between them, the third only publishes static pages, and the fourth, a temporary one, reruns Mac jobs that were dropped at hand-off (see [Mac jobs dropped at hand-off](#mac-jobs-dropped-at-hand-off-temporary)). `test/release-checks.sh` enforces every rule on this page that a file can show.

## Pull requests and `main`: `ci.yml`

Every pull request and every push to `main` runs two Linux jobs on GitHub-hosted Ubuntu machines.

`Linux checks`:

- `shellcheck` over `test/*.sh` and `scripts/*.sh`
- `test/release-checks.sh`: workflow pins and triggers, the time limit on every test-result upload, project settings, the privacy manifest (it exists, lints, matches [privacy-manifest.md](privacy-manifest.md), and the app target's synchronized `QBank` group includes it), the Debug-only launch seam, the frontend-only rule, the TestFlight upload script's rules (the key read only in its upload step, its cleanup traps, the export options, and no key or team ID in Git), the public site and its Pages workflow (`test/site-checks.sh`, see [Public pages](#public-pages-pagesyml)), and the 1,000 code-line limit (`test/max-lines.conf`)
- SwiftLint 0.65.1 over shipping code. A hit fails the job. See [SwiftLint](#swiftlint).
- `swift format lint` over the whole tree, using the pinned Swift 6.4.3 toolchain. A hit fails the job. See [Swift format](#swift-format).

`Secrets`: `test/leak-check.sh` runs [gitleaks](https://github.com/gitleaks/gitleaks), a pinned release whose checksum the job checks, over the commits the change adds and over every tracked file at HEAD, and fails on any finding. It uses gitleaks' own rules with no exceptions (`.gitleaks.toml` only extends the defaults). Findings print redacted. To run it on a Mac with gitleaks installed: `test/leak-check.sh origin/main HEAD`.

The workflow references no secrets, reads the repository with a `contents: read` token, and never runs on a Mac. There is no `pull_request_target` workflow.

### Code-line limit

`ruby test/max-lines.rb`, which `test/release-checks.sh` runs, fails when a hand-written source file has more than 1,000 code lines. A code line is a line that is not blank and not only a comment. The check counts Swift and shell, tests included. `test/max-lines.conf` names each exclusion with a one-line reason: the pinned OpenAPI document, recorded fixtures and snapshots, build output, and non-code assets. A tracked file that matches neither an inclusion nor an exclusion fails until it is named there.

Files already over 1,000 are listed in that config with their code-line count, kept for reference. A listed file is exempt until it is split. The check warns, and does not fail, if a listed file grows past its recorded count, if the file is gone, or if it now has 1,000 code lines or fewer, so an in-flight change is not blocked. A file that is not listed fails when it has more than 1,000 code lines. The no-growth rule for a listed file switches on when that file is split: remove its entry in the split, and from then on it fails if it goes over 1,000. `ruby test/max-lines.rb --dump` prints every counted file's code-line count, highest first.

### SwiftLint

`.swiftlint.yml` pins SwiftLint 0.65.1. The job downloads that Linux release, checks its checksum, and runs the zip's dynamic `swiftlint` binary. `strict: true`, so any hit fails `swiftlint lint`. The rules are `force_try`, `force_cast`, `discarded_notification_center_observer`, `force_unwrapping`, and the custom `no_print` rule (`print`, `debugPrint`, and `NSLog` at the start of a line). The check covers `QBank`, `Packages/QBankKit/Sources`, and `Packages/QBankDesign/Sources`. Test targets are left out.

The custom rule reads SwiftLint's SourceKit syntax map. The zip also contains `swiftlint-static`, built with SourceKit turned off, and that binary skips `no_print`. Setting `execution_mode: swiftsyntax` does not avoid it in 0.65.1: the rule still asks SourceKit for the syntax map, and the static binary then aborts. The dynamic binary loads `libsourcekitdInProc.so` from the Swift toolchain already on the Ubuntu 26.04 runner. The install step fails if that library is missing, so a missing toolchain cannot look like a clean run.

To add or drop a rule, add or delete one line under `only_rules:` and make the same change in the rule list `test/release-checks.sh` checks, then fix or disable the new hits in the same pull request. A disable is one line, names its reason, and is only for a fixed invariant:

```swift
let row = table[key]! // swiftlint:disable:this force_unwrapping - fixed table
```

Prefer a real fix: `guard` or `if let`, a non-optional value, or `preconditionFailure` with a message. Do not add line length, trailing comma, identifier names, size and complexity, magic numbers, self style, optional data string conversion, the remaining SwiftLint defaults, or Swift 7 upcoming features.

`Packages/QBankKit` and `Packages/QBankDesign` treat every warning as an error, as the app target already does.

On a Mac with SwiftLint 0.65.1 installed, run `swiftlint lint` from the repository root.

### Swift format

`.swift-format` is the formatter configuration. Indentation is 4 spaces, and the body of `#if` is not indented, which is how the source is already written. `lineLength` is 10000, so the formatter does not wrap lines. A limit of 120 reformats 221 files (+6,628 / -2,853). Leaving wrapping off reformats 94 files (+1,556 / -1,135), and any limit at or above the longest line in the tree (1,221) matches that smaller result. Every swift-format rule is off. SwiftLint owns the rules.

The checks job downloads the Swift 6.4.3 release toolchain for Ubuntu 26.04, checks its checksum, and runs that copy's `swift format lint --strict -r -p .`. The Ubuntu image's preinstalled Swift is a moving build and is not used for this check: a different swift-format can rewrite the same file. The Mac job does not run the check. Its Xcode is not the pinned formatter, and a GitHub-hosted Mac never runs it.

The pinned toolchain's formatter is the one that matches the reformat. Replacing the pin means formatting the tree again with the new toolchain and checking that the bytes still match.

From the repository root, before pushing:

```sh
swift format format -i -r -p .
```

## Trusted code: `xcode.yml`

Pull requests from this repository's own branches, pushes to `main`, `qbank-v*` tags, and manual runs (Actions > Xcode > Run workflow, or `gh workflow run xcode.yml -R D-e-e-g/qbank --ref <branch>`) run one Mac job, shortest steps first so that a failure stops early:

1. `test/package-tests.sh`: `swift test` in every package under `Packages/` on the Mac host
2. a Release build for `generic/platform=iOS` without signing, which proves Debug-only code stays out of Release
3. `xcodebuild test` of the `QBank` scheme on a run-scoped iPhone simulator through `test/sim.sh`, then on a run-scoped iPad simulator when that device has something to run. Tests run one after another

A `Change scope` job on GitHub's Linux runs first and `test/pr-suite.sh` reads the changed paths. When that script is unsure, it runs more, never less. A pull request from a fork never runs the Mac job; its `Mac build skipped` job says why (see below).

A push to `main`, a `qbank-v*` tag, or a manual run runs the full suite: every unit test and every UI test, on iPhone and again on iPad, where the iPad layout's UI tests run and the iPhone layout's skip themselves. A build of `main` that has started is never cancelled, and a newer merge replaces an older one that has not started (see [Older `main` builds](#older-main-builds)), so the newest `main` commit still runs the complete suite ahead of any TestFlight build. The full suite on `main` is meant to take about 80 minutes of work on mb14, about the length of a run today, watched as a weekly median, not as a limit that fails the job. The step limits further down stop a hung run; they are not that budget. A manual run is how to ask for the full suite on a branch. `suite` defaults to `full`:

```sh
gh workflow run xcode.yml -R D-e-e-g/qbank --ref <branch>
```

Pass `-f suite=quick` to run the pull request's check on that branch instead, including when the branch changes shared test machinery, so the quick check can be timed. Do not combine it with `only_testing`: that input runs the named-tests job and nothing else. [testing.md](testing.md) has both.

A pull request runs the quick check: the package tests, the Release compile, every unit test, the UI tests in any UI test file the pull request added or changed, and a smoke walk of seven tests. The seven are chosen by hand in `test/pr-suite.sh`: Sign in with Apple to the bank on the phone, sign in with a password and Home, the course screen, one practice question, starting an exam, an import, and a folder. The iPad simulator starts only when a changed UI test class runs on iPad. The quick check is meant to take about 10 minutes of work on mb14, watched as a weekly median, not as a limit that fails the job. A pull request that changes several UI test files runs all of them and may take longer.

A pull request that changes shared test machinery runs the full suite instead. That machinery is the shared UI test helpers (`QBankUITests/UITestSupport.swift`), the Debug launch seam (`QBank/DebugLaunchScenario.swift`), the Xcode project file (`QBank.xcodeproj/project.pbxproj`), this workflow, `test/sim.sh`, `test/pr-suite.sh` itself, and `test/docs-only.sh`. The built-in fake server, the launch scenarios and the other fakes under `QBank/Debug/` are app code, so a pull request that changes them runs the quick check, and `main` runs the full suite.

A pull request that changes only documentation, public pages, or CI files and scripts, in any mix, skips the Mac job. Documentation is the allowlist in `test/docs-only.sh` (`docs/` and the top-level Markdown files). Public pages are `site/` other than `site/CNAME`: they are not part of the app, `ci.yml` still checks them on Linux (see [Public pages](#public-pages-pagesyml)), and `test/release-checks.sh` fails if app code or a test names any path in `site/` but `site/CNAME`. CI files and scripts are `.github/` other than this workflow, `.gitleaks.toml`, `scripts/`, and `test/` other than `test/sim.sh`, `test/pr-suite.sh` and `test/docs-only.sh`. `Build and test` then reports skipped, which never blocks a merge, and `Mac build skipped` says why. Merging still runs the full suite on `main`.

A public page changed along with app or test code runs the full suite. So does `site/CNAME`, the custom domain, because a unit test compares it with the address the app opens. A path the script does not know runs the full suite, including when it is mixed with documentation, public pages, or CI files.

UI tests stay serial. Parallel testing was measured on the MacBook Pro 14: serial took 6 runs with 0 failures, two workers 4 runs with 1 failure, three workers 1 run with 1 failure, every failure on `StudyUITests.testDayOneCourseMakesAndRemovesAnExamPage`. The cause is unproven, and a flake costs more than the minutes parallel workers save, so do not add `-parallel-testing-enabled` back without a cause found and fixed.

Build results are not reused between runs: compiling takes about 2 minutes of the job, which is not worth the risk of a stale result hiding a failure.

### Test results of a failed run

A failed run uploads the result bundle of the device that failed, as the `test-results` artifact, and keeps it for 14 days. The upload has a limit of 6 minutes, because it holds the runner: the Mac uploads at about 1 MB/s, so the 110 to 230 MB of a full run's bundle usually takes 2.5 to 5 minutes. When an upload stalls, the pinned `actions/upload-artifact` reports `Upload progress stalled` after 5 minutes, but its process keeps sending until the last byte and never saves the artifact, which once held the runner for 16 minutes with nothing to show. The limit ends that process. Hitting it costs only the artifact: the job has already failed, and `gh run view <run id> -R D-e-e-g/qbank --log-failed` still names the failed tests.

### Retrying one test

The `only_testing` input of a manual run runs only the tests it names, under a check named `Named tests`, so that a failed test can be retried in minutes. [testing.md](testing.md) has the retry rule, which workers and fix rounds follow, and how to use it. Its names reach the Mac only through `env`, and `test/only-testing.sh` refuses anything but a test name, on Linux before a Mac is asked for and again on the Mac. That job has a concurrency group per branch, so it never replaces a waiting full build, and it runs only on `MAC_RUNNER`.

A pull request's new commit cancels the build of its previous one. Every other run shares the `xcode-mac` concurrency group, because a self-hosted Mac also serves other CI: a new run waits for the running one, and GitHub keeps only one waiting run, replacing it with a newer one, so a burst of pushes to `main` builds the newest commit. A replaced tag or manual run can be run again from its page. The self-hosted Mac has one QBank runner, so it runs one QBank job at a time. The job stops after 150 minutes. The iPhone test step stops after 90 minutes (it took 55 to 57 minutes before the highlight tests and about 4 minutes more with them) and the iPad test step after 45 minutes (it takes 16 to 29 minutes).

### Older `main` builds

The `xcode-mac` group replaces only a run that is waiting for the group. A build that holds the group while it waits for the runner would still take its turn, even after a newer commit of `main` had queued a suite that runs every one of its tests on a tree that contains it. So each push to `main` that builds also starts `Cancel stale main builds`, on GitHub's Linux, as its own `Build and test` job is queued. That job runs `test/cancel-stale-main.sh`, which cancels a run only when both of these are true:

- it is a push to `main` that ran `xcode.yml`, older than the run doing the cancelling
- its `Build and test` job is waiting, with no runner assigned and no step started

Everything else is kept: a build that has a runner or a step, a tag build, a manual full-suite run, a named-tests run, a pull request, and a run that has not queued its `Build and test` job yet. Nothing is cancelled once the newer run's own build has completed, for example because another run replaced it in the group. A cancelled commit gets no result of its own: its tests run on the newer commit.

GitHub has no call that cancels a run only while a job has not started, so the script reads each job right before it cancels that run. This job alone has `actions: write`, which cancelling a run needs; the rest of the workflow only reads the repository. A failed listing or a refused cancel fails this job, and so marks that run failed, while its `Build and test` result stands on its own. `test/cancel-stale-main-checks.sh`, run by `test/release-checks.sh`, drives the script against synthetic runs and a fake `gh`.

### Mac jobs dropped at hand-off (temporary)

The MacBook Pro 14 is shared with other apps' CI, and a turn-taking script stops the QBank runner for another app's turn. When GitHub hands a waiting job to the runner in the same second the runner stops, nothing picks the job up, and GitHub cancels it with the annotation "The job was not acquired by Runner of type self-hosted even after multiple attempts". That job has runner id 0, no runner name and no step, and its pull request or `main` commit gets no Mac result.

Until the fix on the Mac is proven, `rerun-dropped-mac-jobs.yml` puts such a job back. When an `Xcode` run of a branch of this repository fails or is cancelled, the workflow starts on GitHub's Linux and runs `test/rerun-dropped-mac-jobs.sh`. The script reruns the run's failed jobs, never the whole run, only when all of these are true:

- the run ran `xcode.yml` for a branch of this repository, never a fork's
- every job of that attempt that did not succeed or skip has no runner, no step, and that annotation. A run that failed a test, a build cancelled after it started, a build the concurrency group replaced, or any other failure is left alone
- the attempt is the third or earlier, so one run is rerun at most three times and a Mac that keeps dropping jobs cannot loop
- nothing has rerun the run since, and no newer `xcode.yml` run exists for the same event and branch: that run covers a newer commit, and a rerun of the older one would cancel or replace its build in the concurrency group

A `workflow_run` job runs `main`'s copy of the workflow with a token that can write. So the workflow grants nothing at the top, and its one job has `actions: write` to read the run and rerun its jobs, `checks: read` to read the annotations, and `contents: read` to check out `main`. It never checks out the run's code, and it takes only the run's id and attempt from the event. The run's summary says what the script reran or why it left the run alone. `test/rerun-dropped-mac-jobs-checks.sh`, run by `test/release-checks.sh`, checks the workflow's trigger, permissions, runner and steps, and drives the script against synthetic runs and a fake `gh`.

Remove the workflow, `test/rerun-dropped-mac-jobs.sh`, its checks, their block in `test/release-checks.sh` and this section once the fix on the Mac is proven: 24 runner hand-overs with a waiting job and no drop.

### Which Mac

The job runs on `${{ github.event_name == 'pull_request' && 'qbank-macbook-14' || vars.MAC_RUNNER || 'macos-26' }}`.

- A pull request runs only on the MacBook Pro 14's runner, `qbank-macbook-14`, the one runner whose job-started hook checks pull requests, and never on a GitHub-hosted Mac.
- With no `MAC_RUNNER` repository variable, tags and manual runs use GitHub's hosted `macos-26` image, free on a public repository, with that image's default Xcode at `/Applications/Xcode.app`. A pull request or a push to `main` skips the Mac job instead, so changes do not each start a hosted Mac; the run's `Mac build skipped` job says why.
- With `MAC_RUNNER` set, pushes to `main`, tags, and manual runs use the self-hosted runner with that label, and pull requests build on `qbank-macbook-14`.

To move the job to the MacBook Pro 14 once its runner is registered to this repository with the label `qbank-macbook-14` and Xcode at `/Applications/Xcode.app`:

```sh
gh variable set MAC_RUNNER --repo D-e-e-g/qbank --body qbank-macbook-14
```

Delete the variable to go back to the hosted Mac for tags and manual runs; pull requests and pushes to `main` then skip the Mac build. The job uses `DEVELOPER_DIR` rather than `sudo`, so the runner user needs no administrator rights.

### Keeping forks off the self-hosted Mac

A pull request from a branch of this repository builds on the self-hosted Mac: only a collaborator with write access, today only the owner, can push such a branch, so its code is as trusted as a manual run. A pull request from a fork must never reach the Mac, and four things keep it off:

- **The job's guard.** `xcode.yml`'s Mac job runs for a pull request only when `github.event.pull_request.head.repo.full_name` is `D-e-e-g/qbank`, so GitHub never even schedules a fork's pull request on the Mac. `test/release-checks.sh` refuses any other Mac or self-hosted job in a workflow that a pull request, comment, review or `workflow_run` can start, apart from `Named tests`, whose guard needs a manual run, and any `pull_request_target` trigger.
- **Approval for forks.** A fork's pull request runs its own copy of the workflow files, which can drop the guard and name the runner's label, so the guard alone is not enough. Workflows from fork pull requests wait for approval for all outside collaborators, and the owner is the only collaborator. Approve a fork's run only after reading its diff, and never one that changes `.github/`.
- **The runner's job-started hook.** It refuses any job that is not `xcode.yml` running for a push to `main`, a `qbank-v*` tag, a manual run, or a pull request whose event payload, written by the runner itself, shows both its head and base repository as `D-e-e-g/qbank`. So even an approved fork run fails before it checks anything out. The hook lives on the Mac, not in this repository.
- **The runner's scope.** It is registered to this repository only, under its own label and none of the default ones (`self-hosted`, `macOS`, `ARM64`), so no other repository's jobs land on it and it takes no job that asks for a generic Mac.

These, not an absence of secrets, keep fork code off the Mac: `xcode.yml` references no secret today, and a check for same-repository pull requests that needs one may be given it.

### Package hosts

Every package declares a `.macOS` platform next to `.iOS(.v18)` so `swift test` can run on the Mac host.

## Public pages: `pages.yml`

`site/` holds the plain static pages the App Store listing and the app link to: `/privacy`, `/support`, and `/format` at https://qbank-app.dimitrygallego.com. No framework, no script, no third-party font or tracker. `pages.yml` publishes `site/` with GitHub Pages on a push to `main` that changes `site/` or the workflow, and on a manual run. It runs on a hosted Linux machine, never a Mac, with actions pinned by commit SHA, `pages: write` and `id-token: write` as its only permissions, and no secret.

`test/site-checks.sh`, run by `test/release-checks.sh`, enforces: the three pages, the 404 page and the style sheet exist; `site/CNAME` is `qbank-app.dimitrygallego.com`; the contact address is on `/support`, `/privacy` and `/format`; the pages load no script and nothing from another host; no secret is in `site/`; `/privacy` is the policy rendered; `/format` is the pinned contract's question file format rendered, and its example is JSON whose questions each have every field that format requires of a question; the workflow's permissions, triggers, runner and upload path, and that it uses no secret.

How the pages stay in step:

- `/privacy` is `docs/privacy-policy.md` rendered by `scripts/render-privacy-page.rb`. Change the policy, run the script, commit both; the check fails when the page and the policy differ.
- `/format` is the question file format the QBank API publishes: `scripts/render-format-page.rb` renders the Markdown under `x-question-format` in the pinned OpenAPI fixture (`Packages/QBankKit/Tests/QBankKitTests/Fixtures/openapi.json`), which the server generates from the table its import check reads. The page holds no rule of its own. After re-pinning the contract (`test/record-contract.sh`), run the script and commit both; the check fails when the page and the contract differ. A wording change belongs in the server repository.

Turning Pages on and the DNS record are owner steps; no workflow or script here changes repository settings or DNS:

1. Settings > Pages > Build and deployment > Source: **GitHub Actions**. Do this before the first run on `main`, or that run fails at its Configure Pages step; re-run it afterwards.
2. In the DNS zone of `dimitrygallego.com`, add `qbank-app` as a CNAME record pointing to `d-e-e-g.github.io`.
3. Settings > Pages > Custom domain: `qbank-app.dimitrygallego.com`, Save. When the DNS check passes and the certificate is issued, tick **Enforce HTTPS**.
4. Check that `https://qbank-app.dimitrygallego.com/privacy`, `/support` and `/format` answer 200.

## Repository settings that back this

- Secret scanning and push protection are on.
- A ruleset on `main` requires a pull request and the `Linux checks` and `Secrets` checks, and forbids force pushes and deletion.
- Private vulnerability reporting is on (see `SECURITY.md`).
- Workflows from forks wait for approval for all outside collaborators.

## TestFlight is not in CI

No workflow signs or uploads a build, and none holds an Apple credential. The owner's MacBook builds, signs, and uploads with `scripts/testflight-upload.sh`, which reads the App Store Connect key from Automic Vault for the upload step alone; see [release.md](release.md).
