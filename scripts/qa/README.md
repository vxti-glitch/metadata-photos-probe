# Metadata Editor qualification

These checks exercise the Flutter editor, the Swift media package and an actual iOS Simulator app. Use synthetic inputs. Reports stay local. No step installs on a phone, activates an account or publishes a device build.

## Windows prerequisites

Start PowerShell 7.2+ at the repository root. Use Git, 64-bit CPython 3.12 and a clean Flutter 3.47.6 SDK at revision `5fc346839b5d0eef006ed8404392afb4dfae428d`. Set `FLUTTER_ROOT` if needed. The launcher also checks `.tools/flutter-3.47.6` and the home directory's `.codex/tools/flutter-3.47.6`. Set `EDITOR_QA_PYTHON` for an alternate Python executable. For visual and media checks, provide `ffprobe` and `exiftool` via PATH or set `EDITOR_QA_PROBE` and `EDITOR_QA_EXIFTOOL` to their executables. The tested QA readers and Windows wheel hashes are in [windows.txt](windows.txt).

The PowerShell entry points prepare a repository-local `.tools/qa-<requirements hash>` virtual environment. `-Offline` uses installed packages, cached Flutter dependencies and optional wheels under `.tools/qa-win-wheels`. The first setup with an empty cache needs network access. `-PlanOnly` still checks the Python environment. It prints stages and the source identity without running a suite or pushing.

Use an evidence directory outside source or inside the ignored `build` subtree. Keep enough disk space for rendered images and recordings. Do not run two controllers on one checkout.

```powershell
$logs = Join-Path (Split-Path -Parent (Get-Location).Path) 'evidence/qa'
./run-local-qa.ps1 -Mode Quick -Evidence $logs -PlanOnly
./run-local-qa.ps1 -Mode Quick -Evidence $logs
./run-local-qa.ps1 -Mode All -Evidence $logs
```

| Local mode | Work |
| --- | --- |
| Quick | Harness, packaging controls, SDK and wire checks, analysis, focused Flutter tests |
| Regression | Ordinary Flutter suite including the regressions |
| Media | Synthetic fixture generation and independent reader controls |
| Visual | Media controls, themed states, display matrix, contrast and detailed widget interactions |
| Stress | Seeded randomization, interrupted queues and bounded load |
| Full, All | All of the above with the ordinary suite in place of the quick subset |

Flutter uses one worker. On Windows the main controller places its process tree in a below-normal-priority job with a 15% CPU ceiling. It records cumulative CPU, peak committed memory, active processes and samples of available RAM. These figures include child tools. Peak commit and resident memory are different. A stage waits when free RAM is below 2,304 MiB for heavy work or 896 MiB for light work, or when commit headroom is low. When memory is low the controller waits up to two hours before a stage. The Windows report keeps completed stages and updates `memoryHold` at most once a minute while it waits. It clears that field before starting the next test. Test timeouts exclude these pauses. The controller does not stop unrelated applications. Use `windows/local.json` for individual stage results, memory, pauses and timeouts.

Each remote artifact downloads into a temporary file. The controller verifies the archive digest, checks its identity and reads members in 256 KiB blocks. It extracts one recording at a time with one decoder thread and one filter thread. Keep space for the evidence and temporary archive on the same volume.

## GitHub Actions

Remote work requires authenticated GitHub CLI and Git access to the existing public project. Only use the clean checkout on `codex/metadata-editor-v2-remote-qa`. The Git remote named `github` must resolve to `https://github.com/vxti-glitch/metadata-photos-probe.git` for both fetch and push. An open pull request from that branch, a different destination, divergent history or changes in the checked workflow boundaries block submission. Review the actual diff and any logs or fixtures in the commit before running remote checks.

```powershell
git status --short --branch
git log -1 --format="%H %s"
./run-qa.ps1 -Mode Everything -Evidence $logs -PlanOnly
```

**The next commands can create a commit and push to the public QA branch.** Run the one that matches the intended scope. The controller may commit the plan file or create an empty repeat-run commit. It never stages application changes for you. For a fixed source SHA, include the right mode in `.github/qa-mode.txt` in the reviewed unpushed commit. `-Revision` checks the starting SHA. Always report the actual tested SHA recorded in `campaign.json`.

```powershell
./run-remote-qa.ps1 -Mode Native -Evidence $logs
./run-remote-qa.ps1 -Mode Simulator -Evidence $logs
./run-qa.ps1 -Mode Everything -Evidence $logs
```

Everything runs Windows All first. Remote All starts only on local success for a new submission. [plan.py](plan.py) maps mode names to specific jobs and timeouts. The [workflow](../../.github/workflows/remote-qa.yml) uses hosted runners, read-only source checkout, bounded concurrency and a seven-day artifact retention period.

| Remote selection | Intended use |
| --- | --- |
| Native, Quick | Swift package tests and native coverage |
| Diagnostics | Independent address and thread instrumentation, media readers and tool availability checks |
| Media, ModernMedia | Native corpus and independent media inspection on the two host generations |
| Simulator, Keychain, Core | Simulator application or Keychain checks, or native plus simulator |
| Visual, Places, Series, Recovery | Size classes, maps, application journeys or interrupted work |
| AdmissionReplay | Real simulator Keychain, saved verification after connectivity loss, linked Settings pages, an overdue check, a locked workspace, missing originals, Files and the Photos information card on four disposable simulators |
| Reopen | Recheck the active license, the Photos video card and opening a 50-file interrupted batch via Local projects. No release or duplicate workflow runs. |
| RecoveryReplay | Keychain and startup, missing originals, Photos information on iOS 26, interrupted batch recovery and a live single-file retry. Leaves out the separate document and preset job. |
| Relaunch | Recheck custom camera and copy workflows, both Photos runtimes, relaunch, upgrade and compact rotation in six existing simulator jobs |
| Documents, Reconnect, Upgrade | Provider integration, original replacement or an in-place update |
| Presentation, Portrait | Inspect a generated asset in Photos on the two runtime families |
| Performance | Profile-mode workload and measurements |
| Release | Build and inspect an unsigned ARM64 archive on the runner |
| Regression, Full, All | Increasing breadth up to all selected device, performance, release and compatibility lanes |

Never put real account details, personal media, signing material or customer identifiers in QA code or fixtures. Only the selected JSON receipts and synthetic UI stills and movies belong in Actions artifacts. The archive, raw outputs, logs and test libraries stay off the public artifact list. The simulated licensing service is confined to test builds. A release structure check is independent of deployment or signing.

### Private QA handoff

Release jobs verify the package locally on the Mac. No app file is included in the QA report. An authorized owner can request one private test copy by adding a final commit trailer `QA-Return-To: <public recipient>` to the exact QA mode commit before starting verification. Use an age v1.4.0 hybrid public recipient, one line. Keep the private identity outside Git and Actions. Normal test runs, mode changes and repeat commits have no recipient.

After the package inspection succeeds, the optional handoff checks the repository, push, runner, SHA and the pinned age download. Only the encrypted envelope is eligible for a separate one-day artifact. The owner should check the GitHub artifact digest, revision, run attempt, recipient and ciphertext hashes, decrypt locally, then match the length and SHA-256 from `release.json` before using a test copy. Treat the archive as unsigned for installation. No deployment takes place.

The focused `Workspace` run adds serial Flutter host tests for save outcomes, pause boundaries, undo, update settings and the native channel contract before executing XCTest. The eight retry, undo and contrast captures are Flutter renders on macOS. They are separate from the UIKit map views and the recordings of the installed Simulator app. Only known cases are reported by ordinal. The local viewer maps them to source test names. The full Windows suite includes those tests independently.

## Reproduce, inspect and report

To collect an existing run without pushing, check out the exact clean QA commit with the original mode. Supply `-RunId` or use `-Resume` to find a run for HEAD. Choose the mode actually in that commit. The master command reruns Windows even when collecting a previous remote run. The remote-only command skips Windows.

```powershell
$mode = (Get-Content .github/qa-mode.txt -Raw).Trim()
$sha = git rev-parse HEAD
./run-remote-qa.ps1 -Mode $mode -Revision $sha -Resume -Evidence $logs
```

To reproduce a focused Flutter failure after dependency setup, change to `editor` and use the exact test and name in the local receipt. For example, on an otherwise idle PC with free memory for Flutter, run one worker.

```powershell
Push-Location editor
try {
    flutter test --no-pub --concurrency=1 test/batch_refresh_test.dart --reporter expanded
} finally {
    Pop-Location
}
```

The direct Flutter command is outside the controller's job. Prefer the controller for broad runs. [mutations.py](mutations.py) is a separate experiment using a disposable snapshot and an already primed offline package cache. Pass a new output directory outside the checkout. Review baseline success, a failure against each intentional change and the passing restored suite before drawing conclusions.

Read `campaign.json` first. It records the source, requested mode, completion, controller error and evidence seal. A new run gets its own folder. Missing jobs, mismatched revisions or incomplete receipts are failures. When GitHub cannot assign a job, the controller can retry a capacity-only failure. An assigned job with failed tests needs investigation. Use the exact run and attempt IDs in `run.json`. Remote raw logs can be short-lived. Retain the verified receipts locally.

Open `QA-DASHBOARD.html` directly from its evidence folder. It does not need a server. Keep the relative folder structure intact. Navigate to the per-test filters, stills, recordings and selected frame timelines. Use `QA-STATUS.json` for machine-readable evidence with full case names. Execution counts include repeated tests on different devices or instruments. Unique tests use case identifiers. A workflow job, processing transaction, UI checkpoint or frame is not another named test.

The generated reports distinguish completed automation from visual review and physical-device acceptance. Inspect the actual screen contents and playback. Use [contacts.ps1](contacts.ps1) for small labeled contact sheets. Revisit individual images or frame ranges to check detail. Record only reviewed items. Add `review.json` next to `campaign.json` with the same full `sha`. Each optional `visual` entry needs a distinct `name`, an `outcome`, exact `screens` and `clips` paths from the status file, and a `frames` object mapping each listed clip to the number of selected frames actually inspected. Use `links` for supporting documents named `QA-<UPPERCASE-NAME>.md`, `.csv`, `.json` or `.html` in the same folder. Regenerate with the repository's QA Python and [report.py](report.py), passing that campaign folder as its only argument. Do not edit the captured evidence. Corrections require new evidence on the corrected revision.

Read `QA-COVERAGE.md` alongside the stage receipts. Do not add percentages across OS versions, instruments, tests or overlapping files. Check whether the described source path was exercised directly or only by a simulated dependency. Follow up device-specific checks from `QA-PHYSICAL-IPHONE-CHECKLIST.md` after the automated and visual reviews.
