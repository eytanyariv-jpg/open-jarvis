# Changes

## 0.5.0

The first version with a download. It runs on Apple silicon and Intel, with macOS 14 or later. The download is not notarized, so follow the [steps to open it](https://github.com/eytanyariv-jpg/open-jarvis#download).

**Safer**

* A 1Password login is picked once. The website that is checked and the password that is filled always belong to the same login, and Jarvis asks when several fit.
* AppleScript that tries to reach a shell, a terminal or system settings in more roundabout ways is refused.
* A task repeated by the phone relay runs once.
* Saved notes, tasks and flashcards are kept when a file can't be read or changed elsewhere.

**Fixed**

* Stopping a request no longer ends the call.
* Dictation puts back a picture or file you had copied.
* Starting dictation or a meeting without a microphone shows a message instead of crashing.
* Builds use the local signing identity, so macOS can keep the app's permissions after an update.
* Two meetings started in the same minute keep separate notes.
* Flashcards you already know don't come back in the same round.
* The evening recap counts to-dos finished today, whenever they were added.
* Spoken timers such as "an hour and a half", day counts across clock changes, and percentages such as "15% of 80" come out right.
* Running out of Claude credits no longer sends you to Google.

**Building**

* Compiles with Xcode 16 and Xcode 26. GitHub tests both for every change.
* `./setup.sh --check` checks your Mac without installing anything.
