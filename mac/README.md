# Jarvis for Mac

Start with [installation and a first check](../README.md#try-it-on-your-mac). Use the menu bar flame to change settings. Your personal files live outside the clone.

## Configure voice

Press **Option + Shift + J** and follow the prompts. Claude uses speech recognition on your Mac. The selected voice provider processes the request, which can include text and screenshots. If you switch to Gemini, review its audio settings before starting a call. Provider usage can cost money.

The setup flow may request Microphone, Speech Recognition, Accessibility and Screen Recording. Review the purpose of each prompt. You can change your choices in System Settings under Privacy & Security. If macOS asks you to reopen the app, quit and open Jarvis again. Setup does not place a call.

## Keyboard controls

Hold Option and Shift with the key below. Escape or moving the pointer can interrupt screen work. Confirm a task has stopped before resuming control. A task already handed to an outside agent may still be running.

| Key | Action |
| --- | --- |
| B | Show or close the board |
| T | Show or close tasks |
| J | Start or stop a call |
| Space | Type a request after setup |
| D | Dictate into a text field |
| M | Start or stop meeting mode |
| P | Toggle the side panel |
| H | Open the dashboard |

Do not put credentials into a request. Actions that use connected services are subject to their permissions and policies. In particular, meeting mode can transcribe both sides of a conversation. Obtain consent before starting.

## Settings

Edit `~/.config/open-jarvis/jarvis.env` and restart Jarvis. Use one `NAME="value"` per line. Keep it private. Do not run it as a shell script.

| Setting | Purpose |
| --- | --- |
| `ANTHROPIC_API_KEY` | Claude voice. You can also save a key in the app using Keychain. |
| `JARVIS_MODEL` | Optional Claude model for screen work. |
| `JARVIS_USER_NAME`, `JARVIS_ABOUT` | Context you want in requests. |
| `JARVIS_VOCABULARY` | Comma separated names for dictation. |
| `JARVIS_HOME` | Absolute path to the personal folder. Defaults to `~/jarvis-home`. |
| `JARVIS_BACKOFFICE` | Choose `claude` or `t3`. See [back office setup](../docs/back-office.md). |
| `ELEVENLABS_API_KEY`, `ELEVENLABS_VOICE_ID` | Optional speech output. Skip these to use the Mac voice with Claude. |
| `JARVIS_DASHBOARD_URL`, `JARVIS_DASHBOARD_TOKEN` | Optional [dashboard metrics](../docs/dashboard.md). |
| `JARVIS_RECALL_URL`, `JARVIS_RECALL_KEY` | Optional company search over HTTPS. |
| `JARVIS_APP_TOKEN` | Opt into the loopback task API. Review [access and storage](../docs/privacy.md) first. |

## Build without installing

Run these commands from this folder.

```sh
swift build
./scripts/test.sh
./scripts/bundle.sh
```

The app is in `.build/Jarvis.app`. For a universal build use `./scripts/bundle.sh --universal`. Run `./scripts/make-signing-cert.sh` only if you want a persistent local signing identity in your login keychain. Without it the build uses an ad hoc signature. macOS can ask again for permissions if the signing identity changes.

## Restore a saved copy

Quit Jarvis. Use the backup location printed by the last successful update. From this folder, replace the example path with that location.

```sh
swift scripts/install.swift "/path/to/backup/Jarvis.app" /Applications
open /Applications/Jarvis.app
```

The installer verifies the backup, restores it and saves the version it replaced. This exchanges app bundles only. Personal settings and saved data stay where they are.
