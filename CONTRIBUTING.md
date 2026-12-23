# Contributing to Open Jarvis

Start with one reproducible problem. Say what you expected, what happened and which macOS and Swift versions you used. Use fictional projects and sample data. Never attach a real transcript, settings file or credential.

## Local checks

Run these commands from the repository root on a Mac with Swift 6 and the Xcode command line tools.

```sh
./scripts/test-setup.sh
./scripts/test-routines.sh  # Uses a temporary home and a fake scheduler.
cd mac
swift build
./scripts/test.sh
./scripts/test-install.sh
./scripts/test-bundle.sh
```

Setup tests use a disposable home and stand in for system installation commands. The Swift suite uses an isolated profile and a disposable vault key. By default it skips the real screen, frontmost app and provider checks. The installer tests use signed fixtures in a temporary directory. `test-signing.sh` changes the keychain search list for a moment, so it only runs on GitHub. The packaging test compiles two tiny executables into a shared output path to check that the final app retains both architectures. None needs an API account.

To exercise screen capture and Accessibility on an unlocked Mac with a display, close private windows and run `JARVIS_MACHINE_TESTS=1 ./scripts/test.sh --filter LiveMachineTests` from `mac`. The checks need the corresponding system permissions and can read the current screen and frontmost app. Check the test log for skips. This switch leaves network tests off.

To include the optional Gemini check with a deliberately invalid key, run `JARVIS_LIVE_TESTS=1 ./scripts/test.sh` from `mac` with network access. To package a release build without installing it, run `./scripts/bundle.sh`. Keep `./setup.sh` and `./scripts/build.sh` out of test runs. They install the app.

GitHub runs these checks on macOS 15 and macOS 26 for every pull request, plus a universal disk image. If you use an API from a newer SDK, guard it with `#if compiler` as well as `#available` so that Xcode 16 can still build the app.

## Releases

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `mac/scripts/Info.plist` and add the version to `CHANGELOG.md`.
2. After the merge, push a tag such as `v0.5.0` on `main`. It must match the version.
3. GitHub builds and checks the disk image, then saves a draft release. Read it over and publish it by hand.

## Pull requests

* Keep the change focused. Include the original failure and the checks you ran.
* Explain new access to personal data or external services. Leave optional connections off until the owner enables them.
* Put reusable agent instructions in `home/.claude/skills/<name>/SKILL.md`. Keep credentials and actual company details out of the template.
* Use the [security reporting process](SECURITY.md) for sensitive findings.
