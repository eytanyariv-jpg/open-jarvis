# Where your data goes

The app runs on your Mac. Connected features can send information to providers you choose. Review your settings before working with sensitive documents, client data or meetings.

## Local storage

| What | Where |
| --- | --- |
| Settings, profile, glossary and local encryption key | `~/.config/open-jarvis/` |
| API keys | The settings file or your login Keychain, depending on how you entered them |
| Encrypted notes, tasks, study cards, activity history and improvement logs | `~/Library/Application Support/Open Jarvis/` |
| Meeting notes, transcripts, preparation and routine reports | Readable files under the same support folder |
| Agent instructions, working files and memory | `~/jarvis-home` or your configured home |

Your home folder and the settings file are private to your account by default. A program with access to the account may be able to read both encrypted files and their key. Keep the matching `vault.key` with any secured backup. Never post a log export or real configuration as an issue attachment.

## If saved items will not open

Quit any other copies of Jarvis. Keep a private backup of both the settings folder and the support folder before changing anything. Check free space and file permissions. If you moved Macs or restored a backup, make sure the saved files and `vault.key` came from the same profile. Reopen Jarvis after restoring access.

A missing or damaged key can make saved data unreadable. Generating a different key will not recover it. Leave the original files in place. When a note, task or deck cannot be saved, Jarvis keeps the last loaded version visible. A warning about a change elsewhere means you should reopen the app to see the latest saved version before retrying your edit.

Older profiles may contain a readable `notes.json`. Jarvis keeps it if migration fails or two versions of a note conflict. Treat that file as private too.

## Connected features

* **Claude voice** uses speech recognition on the Mac. Requests can include your words, the current screen, application context, profile, relevant notes and tool results. Claude receives this content. Gemini Live can receive audio when you choose Gemini.
* **Speech output** uses your Mac by default with Claude. Configuring ElevenLabs sends text to that service for speech.
* **Remember my day** is off by default. If enabled, it records active app and window titles. Recent titles may accompany model requests. Turning it off stops new samples and automatic activity context. Use **Erase what Jarvis remembered** to clear activity. The improvement log is separate and may contain requests, corrections and tool outcomes. Activity and improvement logs have a 30 day retention policy.
* **Meetings** can capture both sides of a conversation and send text to Anthropic for follow up suggestions and summaries. Ask everyone before recording or transcribing. Meeting files remain readable by local tools you authorize.
* **Selected text** becomes part of a request when you use a Jarvis Service. Do not select passwords, payment details or private keys.
* **The back office** uses its own account, folder, tools and permissions. Check each connector. Optional company search sends the query and possible name matches to your configured HTTPS endpoint. Optional dashboard requests use the configured dashboard service.
* **Routines** run under your account and can use connected tools. Nothing is scheduled by setup. Reports are local and notifications show status only.

## Phone relay

The task listener is off unless you set `JARVIS_APP_TOKEN` in `jarvis.env`. A relay with that value can request actions on your Mac. Use a unique random token, keep it private and authenticate the relay separately. The listener binds to `127.0.0.1:8790`. Remove the entry and restart the app to turn it off.

## Previous installations

Open Jarvis keeps its settings and data apart from other apps named Jarvis. It does not import an older profile. Before moving any files, quit both apps and make a private backup. Move only your own Open Jarvis data and its matching key. Recreate the settings you need and review permissions if reusing a back office folder. Restoring the app bundle does not restore personal files.
