# Hand longer tasks to an agent

The Mac app handles short interactive requests. Its back office can run a longer task using Claude Code or an existing T3 Code server. Check the connected account's access and usage terms before handing off work.

## Claude Code

Setup writes `JARVIS_BACKOFFICE=claude`. Install Claude Code separately, open a terminal in your personal folder and run `claude` to sign in. Your default folder is `~/jarvis-home`. This sign-in is separate from the voice API key.

Jarvis calls `claude -p` in that folder and reads the result. Review `AGENTS.md`, `CLAUDE.md`, `brain/` and the permissions in `.claude/settings.json` there. Keep personal files outside the public repository. An existing home folder is never overwritten by setup, so review template changes yourself when updating.

Start with a small read only task, such as summarizing a sample note in your memory folder. If you add tools, grant only what that task needs. The sample MCP configuration is inactive. Review the tool and its permissions before connecting it.

## T3 Code

Set `JARVIS_BACKOFFICE=t3` and install [T3 Code](https://github.com/pingdotgg/t3code) separately. Make sure its `t3` command is available from your login shell. Create a project using the personal folder, then a home thread. From the project directory, run `t3 thread list`. Paste the intended thread ID under **Back office** in the menu bar panel. Test with a harmless request.

## Optional company search

Each local lookup reads a fresh copy of visible Markdown and text files. It skips links inside a folder and limits a search to 600 files per folder, 2 MiB per file and 32 MiB of file content overall. If a limit is reached, Jarvis marks the result as incomplete. Split large transcripts into smaller files and keep your search folders focused.

Local lookup can also send a query and possible name matches to a service you run. Configure `JARVIS_RECALL_URL` with a trusted HTTPS address and `JARVIS_RECALL_KEY` with a dedicated credential. The service accepts a POST body such as `{"q":"blue pools","k":6}` and returns `{"context":"..."}`. Credentials travel in the Authorization header. Leave these settings empty for local search only.

## Optional phone relay

The [phone relay](privacy.md#phone-relay) is for people who operate their own authenticated bridge. There is no mobile app in this release. When enabled, the Mac accepts tasks on the loopback interface. Keep the bridge and its credentials private. Anyone able to submit an authorized task can request real actions on the Mac.
