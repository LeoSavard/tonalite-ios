# TestFlight builds

*Tonalité for iPhone. Decided by the owner, 2026-12-18, on joining the Apple Developer Program: Xcode Cloud, started
by tags only.*

A TestFlight build is how the owner tries the app away from the Mac: a tag is pushed, Apple's servers build and sign
it, and it appears in the TestFlight app on the phone some minutes later. The same build is the one that later goes to
the App Store.

## What starts a build, and what it costs

- **Only a tag `vX.Y.Z`** (or a build started by hand in Xcode or on App Store Connect). A push to a branch builds
  nothing.
- The membership includes 25 hours of Xcode Cloud a month. A build is one archive, no tests: count 10 to 20 minutes,
  so the allowance is some 75 to 150 builds a month. Tests stay where they are (docs/CI.md): the Mac and the Beelink
  every day, GitHub Actions on the same tag (free, the repository being public).
- A tag is pushed at the owner's word, never as a side effect of other work.

## What the repository holds for it

| What | Where |
|---|---|
| The app's icon: the owner's Munsell solid in Display P3 (tonality-editor `docs/icon/munsell_solid_p3.png`, the owner's choice of 2026-12-19), at 1024, square and opaque | `App/Tonalite/Assets.xcassets` |
| The privacy manifest: nothing collected, nobody tracked, and the reason for each system call Apple asks about | `App/Tonalite/PrivacyInfo.xcprivacy` |
| "No encryption beyond the system's": the app hashes files (SHA-1, SHA-256) and speaks HTTPS, nothing else, so no export paperwork is asked at each build | the project's `ITSAppUsesNonExemptEncryption = NO` |
| The cloud's stand-in for `Signing.local.xcconfig`, and the version taken from the tag (`v0.2.0` is 0.2.0) | `App/ci_scripts/ci_post_clone.sh` |
| Which build is on the phone, at the top of Settings: version, build number, commit, and what built it (`TONALITE_COMMIT`, `TONALITE_BUILT_BY` in the git-ignored `App/Build.local.xcconfig`, written by the cloud's script, or by `dev/stamp` before a build on a Mac) | `SettingsView.build` |

Apple's list of the system calls that need a reason: "Describing use of required reason API" in its documentation. A
new call of one of those kinds gets its reason in the manifest.

The team's identifier is still in no file of the repository: Xcode Cloud knows the team and hands it to the script.

## What only the owner can do (once)

1. **Xcode, Settings, Accounts**: sign in with the Apple Account of the membership if it is not there.
2. **Open `App/Tonalite.xcodeproj`**, on the branch to build. Report navigator (⌘9), the **Cloud** tab, **Get
   Started**. Choose the product **Tonalite**.
3. Xcode asks to **grant Xcode Cloud access to the GitHub repository**, and, if App Store Connect has no app with the
   identifier `com.leosavard.tonalite` yet, to **create the app** there. The App Store's name must be unused by any
   other app: if "Tonalité" is taken, any name will do for now (the name under the icon stays Tonalité).
4. **Edit the workflow** before the first build:
   - *Start Conditions*: delete "Branch Changes"; add **Tag Changes**, custom tags, beginning with `v`.
   - *Environment*: the latest released Xcode and macOS.
   - *Actions*: one **Archive**, platform iOS, scheme Tonalite, deployment preparation "TestFlight and App Store".
     No Build, Test or Analyze action.
   - *Post-Actions*: **TestFlight Internal Testing**, with a group that has the owner in it (App Store Connect,
     TestFlight, Internal Testing, "+").
5. On the phone: install **TestFlight** from the App Store and sign in with the same account.

After that a build is `git tag v0.2.0 && git push origin v0.2.0`, by Claude at the owner's word or by the owner.

## The full suite in Xcode Cloud

*The owner, 2026-12-19: "we'll let Xcode cloud run the full suite at least once to see how that goes".* A second
workflow, separate from the TestFlight one, runs what a release tag waits for (docs/TESTING.md): `dev/regress`, then
`dev/crawl` with every test of the screens on a simulator and one photo of `TestSets`. `App/ci_scripts/ci_post_xcodebuild.sh`
does it in a workflow whose name holds "Full suite", and nothing in any other. It takes hours on the Intel Mac; on
Xcode Cloud's machines, count one to two hours of the 25 a month for each run.

What only the owner can do, once, in Xcode's Cloud tab (Manage Workflows, "+"):
- Name: **Full suite** (the script looks for these words).
- Start Conditions: delete Branch Changes; add **Tag Changes**, custom tags beginning with `suite-`. It then runs on a
  tag `suite-1`, `suite-2`…, pushed at the owner's word, or by Start Build in Xcode.
- Environment: the latest released Xcode and macOS, as the TestFlight workflow.
- Actions: one **Build**, scheme Tonalite, platform iOS. Nothing to TestFlight; no post-actions.

The results are in the build's log, under the post-xcodebuild script: each test's line, the walk's report, and "Full
suite: PASSED" or "FAILED" at the end.

## When a build fails

Xcode Cloud's result is in Xcode's Cloud tab and on App Store Connect, not in GitHub: Claude cannot read it unless
the owner pastes the error, or keeps an App Store Connect API key on the Mac for reading (outside the repository).

- **The entitlement is refused** (`com.apple.developer.background-tasks.continued-processing.gpu`, the GPU in the
  background for the develop after a take): enable the capability for the identifier on developer.apple.com, or set
  the workflow's environment variable `TONALITE_NO_BACKGROUND_GPU` to `1` to build without it (the develop then waits
  for the app to come back where iOS gives the background no GPU).
- **The Metal compiler is missing**: the script downloads it; its log says so.

## Why not GitHub Actions

It would be free without a monthly limit, the repository being public, and Claude could read its logs. But the signing
would need an App Store Connect API key with administrator rights kept in the repository's secrets, and signing from a
machine with no Apple Account signed in is the path Apple's own forums report trouble with. Xcode Cloud keeps no key
anywhere.
