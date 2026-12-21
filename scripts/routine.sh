#!/bin/bash
# Run only on behalf of an explicitly installed routine.
set -euo pipefail
umask 077
name=$1
prompt=$2
[[ $name =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$ ]] || exit 2
env_file="$HOME/.config/open-jarvis/jarvis.env"
home_dir=$(sed -n 's/^JARVIS_HOME=//p' "$env_file" 2>/dev/null | head -1 | tr -d '"' || true)
home_dir="${home_dir:-$HOME/jarvis-home}"
if [[ "$home_dir" = "~/"* ]]; then home_dir="$HOME/${home_dir:2}"; fi
[[ "$home_dir" = /* ]] || exit 2
out="$HOME/Library/Application Support/Open Jarvis/routines"
mkdir -p "$out"
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
cd "$home_dir"
report=$(mktemp "$out/$name-$(date +%Y-%m-%d-%H%M%S).XXXXXX")
result=0
# A prompt is data, even when its first character is a dash.
printf '%s\n' "$prompt" | claude -p > "$report" 2>&1 || result=$?
mv "$report" "$report.md"
# Keep the response off the lock screen. Never interpret it as AppleScript.
if [ "$result" -eq 0 ]; then
    osascript -e 'display notification "Your report is ready." with title "Open Jarvis"' >/dev/null 2>&1 || true
else
    osascript -e 'display notification "Check the local routine log." with title "Open Jarvis"' >/dev/null 2>&1 || true
fi
exit "$result"
