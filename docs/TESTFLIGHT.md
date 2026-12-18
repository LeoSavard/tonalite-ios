# TestFlight builds

*Tonalité for iPhone. Proposed 2026-12-18, when the owner joined the Apple Developer Program. Which service makes the
signed build is the owner's choice and still open: this page describes Xcode Cloud, the recommended one; CLAUDE.md's
rule names GitHub Actions until the owner says otherwise ("The other way", below).*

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
| The app's icon: Tonalité's web icon (`web/static/icon.svg`) at 1024, square and opaque | `App/Tonalite/Assets.xcassets` |
| The privacy manifest: nothing collected, nobody tracked, and the reason for each system call Apple asks about | `App/Tonalite/PrivacyInfo.xcprivacy` |
| "No encryption beyond the system's": the app hashes files (SHA-1, SHA-256) and speaks HTTPS, nothing else, so no export paperwork is asked at each build | the project's `ITSAppUsesNonExemptEncryption = NO` |
| The cloud's stand-in for `Signing.local.xcconfig`, and the version taken from the tag (`v0.2.0` is 0.2.0) | `App/ci_scripts/ci_post_clone.sh` |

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

## When a build fails

Xcode Cloud's result is in Xcode's Cloud tab and on App Store Connect, not in GitHub: Claude cannot read it unless
the owner pastes the error, or keeps an App Store Connect API key on the Mac for reading (outside the repository).

- **The entitlement is refused** (`com.apple.developer.background-tasks.continued-processing.gpu`, the GPU in the
  background for the develop after a take): enable the capability for the identifier on developer.apple.com, or set
  the workflow's environment variable `TONALITE_NO_BACKGROUND_GPU` to `1` to build without it (the develop then waits
  for the app to come back where iOS gives the background no GPU).
- **The Metal compiler is missing**: the script downloads it; its log says so.

## The other way: GitHub Actions

Free without a monthly limit, since the repository is public, and Claude can read its logs and fix a failure alone.
But the signing then needs an App Store Connect API key with administrator rights kept in the repository's secrets,
and signing from a machine with no Apple Account signed in is the path Apple's own forums report trouble with. If the
owner prefers it, the archive and upload steps join `.github/workflows/release.yml` instead, and `ci_scripts` goes.
