# Open Jarvis

[![CI](https://github.com/eytanyariv-jpg/open-jarvis/actions/workflows/ci.yml/badge.svg)](https://github.com/eytanyariv-jpg/open-jarvis/actions/workflows/ci.yml)

A Mac menu bar assistant for meetings, notes and work across apps. Bring up a board with **Option + Shift + B**. When you want help with something on screen, press **Option + Shift + J** to set up voice.

| Ask for a mind map | Plan a week and study |
| --- | --- |
| ![The board with a mind map of photosynthesis, one branch highlighted](docs/images/board-map.png) | ![The board with a five step launch timeline above a flashcard](docs/images/board-study.png) |

Jarvis can use your keyboard and pointer. Stay at the Mac while it works. Voice and screen tasks can send content to a model provider. [See what leaves the Mac](docs/privacy.md) before connecting an account.

## Download

Get the disk image from [Releases](https://github.com/eytanyariv-jpg/open-jarvis/releases) if you'd rather not build it. It runs on Apple silicon and Intel with macOS 14 or later. Drag Jarvis to Applications.

The download is not notarized by Apple, so macOS blocks it the first time. Try to open it once. Then go to System Settings, **Privacy & Security**, scroll down to Security and choose **Open Anyway**. Only do this for a copy from this repository whose checksum matches the release. macOS can ask for the app's permissions again after you install a newer download.

The download is the app on its own. For the personal folder and the back office, use the setup below.

## Try it on your Mac

You need macOS 14 or later, Swift 6, Git and Python 3.8 or later. Install the Xcode command line tools with `xcode-select --install` if needed.

```sh
git clone https://github.com/eytanyariv-jpg/open-jarvis.git
cd open-jarvis
./setup.sh --check
./setup.sh
```

Run `./setup.sh --check` on its own to check the tools, app destination and profile. It does not ask for a key, run a connected agent, or change your Jarvis installation. Stop here if you only want to check compatibility.

Setup creates a personal folder at `~/jarvis-home`, saves settings in `~/.config/open-jarvis/jarvis.env` and installs `/Applications/Jarvis.app`. You can skip both API key prompts and the optional local signing identity. Setup stops if a different app already owns that path.

**Check your installation.** Look for the flame in the menu bar. Press **Option + Shift + B**. A new board says “Nothing on the board yet”. Press the same shortcut to close it. This check works without a provider account.

To inspect the build without installing, run `cd mac && ./scripts/bundle.sh` from the clone. The signed app stays in `mac/.build`. Local builds are not notarized.

## Choose how you want to work

| To do this | Start here |
| --- | --- |
| See your board or open your task list | Press **Option + Shift + B** for the board or **Option + Shift + T** for tasks. |
| Talk through a task | Press **Option + Shift + J**, add your key and review the requested permissions. Press the shortcut again when ready to start a call. |
| Type a request | Press **Option + Shift + Space** after voice setup. |
| Work with selected text | In an app that supports macOS Services, select text and choose **Ask Jarvis** from Services. |
| Prepare for a meeting | Get consent from everyone first. **Option + Shift + M** starts or ends meeting mode. [Read about meeting data](docs/privacy.md). |
| Hand a longer job to an agent | Configure the optional [back office](docs/back-office.md) and give it a folder and tools you trust. |

Claude voice needs an Anthropic API key. Claude Code uses its own sign-in for longer jobs. You can also select Gemini in the menu bar or configure an existing T3 Code server. Provider usage may incur charges. Review proposed messages, spending and changes yourself.

## Make it yours

Start with `brain/ME.md` and `brain/VOICE.md` in your personal folder. Keep real notes and credentials outside this checkout. The [settings guide](mac/README.md) covers voice, the dashboard and optional connections.

Open at login, activity recording, the wake word and the phone relay start off. Setup does not schedule jobs. You can review [example routines](home/routines.example.md) before enabling any of them.

## Update or restore

Quit Jarvis from the menu bar. In your clone, run `git pull --ff-only` and then `./setup.sh`. An update keeps the previous app and prints its location. [Restore a saved copy](mac/README.md#restore-a-saved-copy) if you need it.

## Build and contribute

```sh
cd mac
swift build
./scripts/test.sh
./scripts/test-install.sh
```

The default suite uses a temporary profile. Installer tests use signed fixtures in a temporary folder. See [Contributing](CONTRIBUTING.md) and [Security](SECURITY.md).

The Mac app builds on [Spacedive](https://github.com/abuzar0013/spacedive) by Abuzar Akhtar. Open Jarvis is an independent project. T3 Code and Claude Code are optional separate tools. [MIT license](LICENSE) · [Original Spacedive notice](docs/spacedive-LICENSE.txt)
