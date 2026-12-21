# Xcode Cloud Setup

This documents how to configure SiteCycle's Xcode Cloud workflows — the **active CI** for this repo. Workflow creation happens in Xcode / App Store Connect, not in this repo, so this doc is the source of truth for how each one is configured — treat it the way [`testflight-setup.md`](testflight-setup.md) documented GitHub Actions signing (now deprecated).

`ci.yml`, `ui-tests.yml`, and `testflight.yml` are **disabled** (`gh workflow disable` — kept in the repo, not removed, in case a rollback is ever needed). `stale-branch-cleanup.yml` is unrelated to build/test/publish and stays enabled. `lint.yml` (SwiftLint) also stays enabled permanently, by design — Xcode Cloud has no built-in lint step, so this is the one piece of CI that isn't migrating.

There are two Xcode Cloud workflows: **"CI"** (unit tests, the UI smoke test, watch build, and a signing-verification archive, as four parallel actions in one workflow) and **"TestFlight"** (archive + upload, plus the UI smoke test). They were originally set up as five separate workflows (one per action); see "Why one combined CI workflow" below for why that changed.

| Workflow | Replaces | Trigger |
|---|---|---|
| CI | `ci.yml` (build-and-test, build-watch, archive jobs), `ui-tests.yml` | Every PR to `main` |
| TestFlight | `testflight.yml` | Manual (any branch/PR) + automatic on `main` changes |

## Claude PR reviews

Claude runs in GitHub Actions alongside Codex review. Both can comment on the same PR.

1. Install the [Claude GitHub App](https://github.com/apps/claude) on SiteCycle. The workflows use GitHub OIDC to obtain an App token.
2. Set an Actions secret named `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN` (from `claude setup-token`). The API key takes precedence. With neither credential, the workflow logs a warning and skips Claude.

[`claude-code-review.yml`](../.github/workflows/claude-code-review.yml) reviews same-repository PRs on opening (including drafts) and when marked ready. It updates a summary and can leave inline findings. Pushes alone do not trigger paid reviews.

[`claude.yml`](../.github/workflows/claude.yml) handles new PR conversation comments, inline comments and submitted reviews. Use `@claude` for a fresh review or ask a specific question such as `@claude does this handle cancellation?`. Claude skips fork PRs and retains the action's default write-access check for callers.

## Prerequisites

- The signed-in Apple ID must have the **Admin**, **App Manager**, or **Account Holder** role on the SiteCycle team (`G58SM6WLX7`) in App Store Connect.
- The person connecting the repo needs **Admin** access on the `SiteCycle` GitHub repo (or be an org owner, if it moves into an org) to authorize the Xcode Cloud GitHub App.

## One-time: connect the repo

This flow starts in the Xcode app, hands off to a browser partway through for the GitHub authorization step, then comes back to Xcode:

1. In Xcode, open `SiteCycle.xcodeproj`, open the **Report Navigator** (`⌘9`), and click the **Cloud** tab in the left sidebar. Click **Create Workflow**.
   - The **Product > Xcode Cloud > Create Workflow** menu item does the same thing, but it isn't always present — it depends on Xcode version and whether an Apple Developer account with Xcode Cloud access is already signed in under Xcode > Settings > Accounts. The Report Navigator route is the reliable one; use the Product menu as a shortcut only if you see it.
2. Select the `SiteCycle` product and continue. When prompted to connect a source repository, click **Grant Access** — this opens **App Store Connect in your web browser**, not the Xcode app, for the actual GitHub authorization:
   - Link your Apple ID to GitHub and click **Authorize Xcode Cloud**.
   - Install the Xcode Cloud GitHub App on the repo (or your GitHub account/org) — a one-time OAuth-style consent, not a secret you manage.
   - GitHub redirects back to App Store Connect showing a green checkmark, then click **Continue in Xcode** to return to the Xcode app and finish setup there.
3. Xcode Cloud will offer to auto-create default workflows (typically a Build workflow and an Archive-on-release-branch workflow). **Decline these** and create the two workflows below instead.

## Workflow: "CI"

One workflow, four actions — Xcode Cloud only ever runs actions within a workflow in parallel (there's no sequential option), so all four run concurrently on every PR.

| Action | Scheme | Type | Test Plan / Config |
|---|---|---|---|
| Unit Tests | `SiteCycle` | Test | `SiteCycleUnitTests` (repo root — `SiteCycleTests` target only) |
| UI Tests | `SiteCycle` | Test | `SiteCycleUITests` (the single smoke test) |
| Watch Build | `SiteCycleWatch` | Build | — (no test target exists for the watch app) |
| Archive Check | `SiteCycle` | Archive | Release configuration, no post-action (signing/export verification only, never distributed) |

- **Environment**: Xcode 26.x (closest available managed image — this project reports `objectVersion 60` / `LastUpgradeCheck 2600`), latest iOS/watchOS Simulator runtimes.
- **Start Condition**: Pull Request changes → target branch `main`. No path filter.
- **Post-actions**: None.

### Why one combined CI workflow

This was originally four separate workflows (Unit Tests, UI Tests, Watch Build, Archive Check), each with its own start condition — `ui-tests.yml`'s path filter (skip docs-only PRs) was mirrored onto the standalone UI Tests workflow, for instance. It's since been consolidated into one "CI" workflow with parallel actions instead, deliberately:

- **Build numbers are a single counter shared across the whole app in Xcode Cloud**, not per-workflow (see "Build numbering" below). Four separate workflows all triggering on the same PR meant four separate builds consuming four slots in that shared counter per PR. One combined workflow with four actions is one build, consuming far fewer numbers over time.
- **The UI smoke test runs in both workflows.** It runs on every PR as a CI action, and post-merge alongside the TestFlight archive. The UI suite is a single smoke test (see [`ui-testing.md`](ui-testing.md)), so it adds one action, not a separate build.

### Known gaps carried over from the original per-workflow setup

- The onboarding crash bug found while writing UI tests (see [`ui-testing.md`](ui-testing.md)) doesn't affect the remaining smoke test, which skips onboarding.
- `ui-tests.yml` disabled parallel testing (`-parallel-testing-enabled NO`, `-disable-concurrent-destination-testing`) to work around a GitHub Actions/macos-15-specific simulator-clone cleanup flake. Xcode Cloud provisions simulators differently, so this flake may simply not reproduce — leave parallel testing at its default and only disable it if the same failure mode shows up.
- Unlike `ci.yml`'s archive job, there's no need to skip fork PRs for secret-exposure reasons on the Archive Check action — Xcode Cloud's Automatic signing never exposes credentials to the build environment.

## Workflow: "TestFlight"

This is the workflow that actually removes the manual certificate/provisioning-profile dance in `testflight-setup.md`. `CODE_SIGN_STYLE = Automatic` and `DEVELOPMENT_TEAM = G58SM6WLX7` are already set project-wide, which is exactly what Xcode Cloud needs — no `ExportOptions.plist`, no certs, no profiles, no API key file.

| Setting | Value |
|---|---|
| Scheme | `SiteCycle` |
| Environment | Same as CI |
| Actions | Archive (Release configuration) **and** a UI Tests action (Test, scheme `SiteCycle`, test plan `SiteCycleUITests`), which run in parallel. A UI test failure doesn't block the upload, but it shows the build red before you install it from TestFlight. |
| Post-actions | None — a plain Archive already matches `testflight.yml`'s current behavior (upload only; distributing to a tester group is still done manually in App Store Connect) |

**Start conditions (both configured):**
1. **Manual** — startable on demand against any branch or PR (see "Triggering it manually" below).
2. **Automatic** — Branch Changes on `main`. Every merge to `main` triggers an archive + upload automatically, replacing `testflight.yml`'s monthly cron with continuous delivery to TestFlight on every merge.

### Triggering it manually

For ad-hoc builds off any branch or open PR, not just `main`:
1. **In Xcode**: Report Navigator (`⌘9`) → **Cloud** tab → right-click the "TestFlight" workflow → **Start Build** → pick the branch/PR → **Start Build**.
2. **In App Store Connect** (no Xcode required): SiteCycle app → **Xcode Cloud** tab → select the workflow → **Start Build**.

## Build numbering

Read this before triggering the first Xcode Cloud archive if you haven't already.

Xcode Cloud assigns **CFBundleVersion (build number)** as a single incrementing integer counter scoped to the whole app in Xcode Cloud — not per-branch or per-workflow. It starts at `1` for the first Xcode Cloud build ever, then `2`, `3`, ... for every subsequent Xcode Cloud build regardless of which workflow or action triggered it (this is why consolidating into one "CI" workflow matters — see above). It does **not** touch `MARKETING_VERSION` (currently hardcoded `1.0` in `project.pbxproj`) — that stays exactly as manual as it is today.

`testflight.yml` has already been uploading real builds using `github.run_number` as the build number (via `agvtool new-version -all`). If Xcode Cloud's counter starts at `1` and a build number ≥ 1 already exists in App Store Connect for version `1.0`, the first Xcode Cloud archive will be rejected as a duplicate/lower build number.

**Fix once, before the first Xcode Cloud archive:**
1. Check the highest existing build number for version `1.0` under App Store Connect → SiteCycle → TestFlight → Builds.
2. Go to App Store Connect → SiteCycle → **Xcode Cloud tab → Settings → Build Number tab → Edit "Next Build Number"**, and set it to that value + 1. Requires Admin or App Manager role.

After that, every future Xcode Cloud archive (from either the CI workflow's Archive Check action or the TestFlight workflow) increments automatically — no more `agvtool`, no more `github.run_number`.

**Heads up**: the CI workflow's Archive Check action still delivers to App Store Connect's TestFlight → Builds list on every PR (even with no distribution post-action) and consumes a number from the same shared counter as real TestFlight releases. PR archive checks and release builds interleave in one non-contiguous sequence, and the Builds list accumulates a never-distributed entry per PR. Harmless — Apple only requires monotonically increasing numbers — and TestFlight builds auto-expire after 90 days, but worth knowing.

## Build provenance (branch and commit)

Settings → About shows when a build was made, and the branch and short commit SHA it came from. Xcode Cloud runs `ci_scripts/ci_post_clone.sh` after cloning, before every action. The script writes the gitignored `SiteCycleBuildInfo.xcconfig` at the repo root, and `SiteCycleConfig.xcconfig` includes it with `#include?`.

- **Where the values come from:** the branch is `CI_BRANCH` for branch builds, `CI_PULL_REQUEST_SOURCE_BRANCH` for PR builds, or `CI_TAG` for tag builds. The commit is `CI_COMMIT`. The build time is when the script ran, as an ISO 8601 UTC timestamp, and the app shows it in the device's time zone. Xcode Cloud checks out a detached HEAD, so git can't name the branch there. Outside Xcode Cloud, the script falls back to `git`.
- **How they reach the app:** the settings `SITECYCLE_GIT_BRANCH`, `SITECYCLE_GIT_COMMIT` and `SITECYCLE_BUILD_DATE` are expanded into the `SiteCycleGitBranch`, `SiteCycleGitCommit` and `SiteCycleBuildDate` keys of `SiteCycle/Info.plist`, which Xcode merges with the generated Info.plist. `BuildInfo` reads them.
- **Local builds** show "Unknown" unless you run `sh ci_scripts/ci_post_clone.sh` first. Re-run it when you switch branches, because the file isn't refreshed automatically, so its branch and build time go stale.
- **Sanitising:** in an xcconfig, `//` starts a comment and `$(` expands a setting, so the script replaces characters outside `A-Za-z0-9._/ -` with `_` and collapses repeated slashes.
- The script must stay executable (`git update-index --chmod=+x`), or Xcode Cloud can't run it.

## Validating parity

Run the same tests locally against each test plan to confirm scope, e.g.:

```bash
xcodebuild test -scheme SiteCycle -project SiteCycle.xcodeproj \
  -testPlan SiteCycleUnitTests \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

(swap `-testPlan SiteCycleUITests` to check the UI-tests scope instead)

Parity is confirmed and `ci.yml`, `ui-tests.yml`, and `testflight.yml` are disabled (not removed — see the note at the top of this doc; `AGENTS.md`'s "Layout" section tells agents to ignore them).

## Not done yet

- No Xcode Cloud check is marked as a required status check in branch protection (`main` currently has none configured either way).
- `testflight-setup.md`'s GitHub Secrets haven't been removed, and the disabled GitHub Actions workflow files are still in the repo — full removal (secrets + files) is a separate, not-yet-requested step. Disabling is reversible via `gh workflow enable <name>` if anything needs to roll back.
