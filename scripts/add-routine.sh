#!/bin/bash
# Explicitly install a local LaunchAgent. Setup never runs this command.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
exec python3 -IB - "$@" <<'PY'
import argparse
from datetime import datetime, timedelta
import os
from pathlib import Path
import plistlib
import re
import subprocess
from xml.parsers.expat import ExpatError

parser = argparse.ArgumentParser(prog="scripts/add-routine.sh", allow_abbrev=False)
actions = parser.add_mutually_exclusive_group()
actions.add_argument("--list", action="store_true", help="Read saved definitions without running launchctl.")
actions.add_argument("--preview", "--dry-run", action="store_true", help="Check a schedule without saving it.")
actions.add_argument("--remove", action="store_true", help="Remove one saved routine.")
parser.add_argument("name", nargs="?")
parser.add_argument("schedule", nargs="?")
parser.add_argument("prompt", nargs="?")
args = parser.parse_args()
prefix = "local.jarvis.routine."
directory = Path.home() / "Library/LaunchAgents"
name_pattern = re.compile("[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}")
week = ("Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat")


def describe(intervals):
    """Read the same calendar intervals that launchd receives."""
    if not isinstance(intervals, list) or not intervals:
        raise ValueError
    weekdays = set()
    times = set()
    for item in intervals:
        if not isinstance(item, dict) or set(item) - {"Weekday", "Hour", "Minute"}:
            raise ValueError
        h, m = item.get("Hour"), item.get("Minute")
        if type(h) is not int or type(m) is not int or not (0 <= h < 24 and 0 <= m < 60):
            raise ValueError
        times.add((h, m))
        if "Weekday" not in item:
            weekdays.update(range(7))
        else:
            day = item["Weekday"]
            if type(day) is not int or not 0 <= day <= 7:
                raise ValueError
            weekdays.add(day % 7)
    if len(times) != 1:
        raise ValueError
    h, m = times.pop()
    names = "Daily" if len(weekdays) == 7 else ", ".join(week[d] for d in sorted(weekdays))
    now = datetime.now()
    for offset in range(8):
        candidate = (now + timedelta(days=offset)).replace(hour=h, minute=m, second=0, microsecond=0)
        if candidate > now and candidate.isoweekday() % 7 in weekdays:
            return f"{names} at {h:02d}:{m:02d} local. Next match {candidate:%Y-%m-%d %H:%M}."


def read_saved(file, name):
    # Do not read links or assume every similarly named job was created here.
    if file.is_symlink() or not file.is_file() or file.stat().st_size > 1024 * 1024:
        raise ValueError
    with file.open("rb") as source:
        doc = plistlib.load(source)
    if not isinstance(doc, dict) or doc.get("Label") != prefix + name:
        raise ValueError
    argv = doc.get("ProgramArguments")
    if (not isinstance(argv, list) or len(argv) != 4 or argv[0] != "/bin/bash"
            or not isinstance(argv[1], str) or not Path(argv[1]).is_absolute()
            or Path(argv[1]).name != "routine.sh" or argv[2] != name or not isinstance(argv[3], str)):
        raise ValueError
    return describe(doc.get("StartCalendarInterval"))


if args.list:
    if args.name is not None:
        parser.error("--list takes no other arguments.")
    print("Local routine files. This does not check whether macOS has loaded each job.")
    found = False
    for file in sorted(directory.glob(prefix + "*.plist")):
        name = file.stem[len(prefix):]
        if not name_pattern.fullmatch(name):
            continue
        found = True
        try:
            summary = read_saved(file, name)
        except (ValueError, OSError, ExpatError, plistlib.InvalidFileException):
            summary = "Unrecognized or unreadable. Review the file before making changes."
        print(f"{name}  {summary}")
    if not found:
        print("No saved routines.")
    parser.exit()

if not args.name or not name_pattern.fullmatch(args.name):
    parser.error("Use a short routine name such as morning-brief.")

label = prefix + args.name
agent = directory / (label + ".plist")
domain = f"gui/{os.getuid()}"
if agent.is_symlink():
    parser.error("Refusing to modify a symbolic link.")
if args.remove:
    if args.schedule is not None or args.prompt is not None:
        parser.error("--remove takes one routine name.")
    if not agent.exists():
        parser.exit(message="No such routine.\n")
    try:
        read_saved(agent, args.name)
    except (ValueError, OSError, ExpatError, plistlib.InvalidFileException):
        parser.error("Unrecognized or unreadable job. Left in place.")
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

job = {
    "Label": label,
    "ProgramArguments": ["/bin/bash", str(Path.cwd() / "routine.sh"), args.name, args.prompt],
    "StartCalendarInterval": [dict(time, Weekday=day) for day in sorted(days)] or [time],
}
try:
    document = plistlib.dumps(job)
except (ValueError, OverflowError):
    parser.error("The prompt contains characters that cannot be stored in a routine.")
if len(document) > 1024 * 1024:
    parser.error("Routine too large. Shorten the prompt.")
if args.preview:
    print(f"{args.name}  {describe(job['StartCalendarInterval'])}")
    print("Runs Claude Code in your configured personal folder.")
    if agent.exists():
        print("A file with this name already exists. Installation would stop.")
    print("Preview only. Nothing was saved or started.")
    parser.exit()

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
