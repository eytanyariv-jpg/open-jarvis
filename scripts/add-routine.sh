#!/bin/bash
# Explicitly install a local LaunchAgent. Setup never runs this command.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
exec python3 - "$@" <<'PY'
import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess

parser = argparse.ArgumentParser(prog="scripts/add-routine.sh")
parser.add_argument("--remove", action="store_true")
parser.add_argument("name")
parser.add_argument("schedule", nargs="?")
parser.add_argument("prompt", nargs="?")
args = parser.parse_args()
if not re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}", args.name):
    parser.error("Use a short routine name such as morning-brief.")

label = "local.jarvis.routine." + args.name
agent = Path.home() / "Library/LaunchAgents" / (label + ".plist")
domain = f"gui/{os.getuid()}"
if agent.is_symlink():
    parser.error("Refusing to modify a symbolic link.")
if args.remove:
    if args.schedule is not None or args.prompt is not None:
        parser.error("--remove takes one routine name.")
    if not agent.exists():
        parser.exit(message="No such routine.\n")
    with agent.open("rb") as source:
        if plistlib.load(source).get("Label") != label:
            parser.error("The file belongs to a different job.")
    if subprocess.run(["launchctl", "print", domain + "/" + label],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
        subprocess.run(["launchctl", "bootout", domain, agent], check=True)
    agent.unlink()
    parser.exit(message=f"Removed {args.name}.\n")

if not args.schedule or not args.prompt or not args.prompt.strip():
    parser.error('Supply a time like "30 7 * * 1-5" and a prompt.')
fields = args.schedule.split()
if len(fields) != 5 or fields[2:4] != ["*", "*"]:
    parser.error("Use minute, hour, *, *, weekdays.")
minute, hour, _, _, weekdays = fields
if not (re.fullmatch("[0-9]{1,2}", minute) and int(minute) < 60 and
        re.fullmatch("[0-9]{1,2}", hour) and int(hour) < 24):
    parser.error("Use a minute from 0 to 59 and an hour from 0 to 23.")
time = {"Minute": int(minute), "Hour": int(hour)}
days = set()
if weekdays != "*":
    for spec in weekdays.split(","):
        if not re.fullmatch("[0-7](-[0-7])?", spec) or spec[0] > spec[-1]:
            parser.error("Use * or weekdays such as 1-5 or 1,3,5. Sunday is 0 or 7.")
        days.update(day % 7 for day in range(int(spec[0]), int(spec[-1]) + 1))

document = plistlib.dumps({
    "Label": label,
    "ProgramArguments": ["/bin/bash", str(Path.cwd() / "routine.sh"), args.name, args.prompt],
    "StartCalendarInterval": [dict(time, Weekday=day) for day in sorted(days)] or [time],
})
agent.parent.mkdir(parents=True, exist_ok=True)
try:
    output = agent.open("xb")
except FileExistsError:
    parser.error("This routine already exists. Review and remove it before replacing it.")
try:
    with output:
        output.write(document)
    subprocess.run(["launchctl", "bootstrap", domain, agent], check=True)
except Exception:
    agent.unlink(missing_ok=True)
    raise
print(f"Installed {args.name} ({args.schedule}).")
print("Reports are saved under ~/Library/Application Support/Open Jarvis/routines/")
PY
