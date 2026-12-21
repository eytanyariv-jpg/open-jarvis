# Choose a routine

Setup leaves routines off. These examples use your Mac’s local time. Review the skill, connected accounts and permissions before enabling any job. Check for an existing schedule first so you do not run a job twice.

| Example | Local time | Skill |
| --- | --- | --- |
| Morning brief | Weekdays at 07:30 | `morning-brief` |
| Inbox sweep | Weekdays at 13:00 | `inbox-sweep` |
| End of day | Weekdays at 18:00 | `end-of-day` |
| Weekly review | Fridays at 16:00 | `weekly-review` |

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
