# Choose a routine

Setup leaves routines off. These examples use your Mac’s local time. Review the skill, connected accounts and permissions before enabling any job. Check for an existing schedule first so you do not run a job twice.

| Example | Local time | Skill |
| --- | --- | --- |
| Morning brief | Weekdays at 07:30 | `morning-brief` |
| Inbox sweep | Weekdays at 13:00 | `inbox-sweep` |
| End of day | Weekdays at 18:00 | `end-of-day` |
| Weekly review | Fridays at 16:00 | `weekly-review` |

## Check a schedule without enabling it

Run these commands from the root of the clone. They neither register a job nor call Claude Code.

```sh
scripts/add-routine.sh --list
scripts/add-routine.sh --preview morning-brief "30 7 * * 1-5" "Use the morning-brief skill."
```

The preview checks the same schedule and prompt format used during installation. It shows weekdays, the next matching local clock time and any existing file with that name. The example matches Monday through Friday at 07:30. Midnight is hour 0 and Sunday is 0 or 7.

The list reads local routine files. It omits prompts and does not check whether macOS loaded the jobs. A clock match does not guarantee execution. Sleep, a time change or a signed out account can affect when a job runs. Check any separate schedules on your server.

## Use Claude Code on this Mac

Run a skill manually in your personal folder first. Make sure you want it to run with your account and check the result. Using Claude Code can incur charges.

To enable **one** example, run its line from the root of your Open Jarvis clone. Each command registers a job with macOS immediately.

```sh
scripts/add-routine.sh morning-brief "30 7 * * 1-5" "Use the morning-brief skill."
scripts/add-routine.sh inbox-sweep "0 13 * * 1-5" "Use the inbox-sweep skill."
```

The Mac uses `launchd`. Keep the clone in place because each job points to its `scripts/routine.sh`. The script runs `claude -p` in your personal folder, set by `JARVIS_HOME` in your settings. The default is `~/jarvis-home`. Reports are readable files under `~/Library/Application Support/Open Jarvis/routines/`. The notification shows only the status. Keep secrets out of prompts and reports.

To stop a job, run the matching command from the clone.

```sh
scripts/add-routine.sh --remove morning-brief
scripts/add-routine.sh --remove inbox-sweep
```

## Use a T3 Code server

If your server supports scheduled tasks, ask Jarvis to prepare a disabled task in the project you choose. Check the project, local time, prompt, permissions and existing schedules on the server. Enable the task only after you review it. Use one scheduler per job.
