#!/bin/bash
# Sets up Jarvis on this Mac: a home folder for the back office, your settings, and the menu bar app.
# Safe to run again: it never overwrites your home folder or an existing setting.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
root=$(pwd)
config="$HOME/.config/open-jarvis"
env_file="$config/jarvis.env"

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }
ask() { local prompt=$1 default=${2:-} answer; read -r -p "$prompt${default:+ [$default]}: " answer; printf '%s\n' "${answer:-$default}"; }
has() { [ -f "$env_file" ] && grep -q "^$1=" "$env_file"; }
put() { has "$1" || printf '%s="%s"\n' "$1" "${2//\"/}" >> "$env_file"; }

[ "$(uname)" = Darwin ] || { echo "Jarvis for Mac needs macOS 14 or later."; exit 1; }

say "1/4 Checking tools"
command -v swift >/dev/null || { echo "Install the Xcode command line tools first: xcode-select --install"; exit 1; }
command -v python3 >/dev/null || { echo "Install Python 3 to prepare the home folder."; exit 1; }
swift "$root/mac/scripts/install.swift" --check /Applications
echo "swift: $(swift --version 2>/dev/null | head -1)"
if command -v claude >/dev/null; then echo "claude: $(claude --version 2>/dev/null | head -1)"
else echo "Claude Code isn't installed. The back office needs it: https://docs.claude.com/en/docs/claude-code (then run 'claude' once to sign in)."; fi
command -v t3 >/dev/null && echo "t3: found (you can use the T3 Code back office instead; see docs/back-office.md)"

say "2/4 About you (Jarvis uses this in every prompt; edit later in $env_file)"
if [ -L "$config" ] || [ -L "$env_file" ]; then
    echo "Choose a regular settings folder and file for Open Jarvis." >&2
    exit 1
fi
# Interpret the path as data. Never source or evaluate the settings file.
saved_home=$(sed -n 's/^JARVIS_HOME=//p' "$env_file" 2>/dev/null | head -1 | tr -d '"' || true)
home_dir="${saved_home:-${JARVIS_HOME:-$HOME/jarvis-home}}"
if [[ "$home_dir" = "~/"* ]]; then home_dir="$HOME/${home_dir:2}"; fi
if [[ "$home_dir" != /* || "$home_dir" = *$'\n'* || "$home_dir" = *'"'* ]]; then
    echo "Choose an absolute JARVIS_HOME path without quotes or line breaks." >&2
    exit 1
fi
if [ -L "$home_dir" ] || { [ -e "$home_dir" ] && ! [ -d "$home_dir" ]; }; then
    echo "Choose an ordinary directory for JARVIS_HOME." >&2
    exit 1
fi
mkdir -p "$config"; chmod 700 "$config"; touch "$env_file"; chmod 600 "$env_file"
if has JARVIS_USER_NAME; then echo "Keeping your existing profile."
    name=""; about=""; goal=""
else
    name=$(ask "Your name")
    about=$(ask "One sentence about you and your company (e.g. 'Dana runs Blue Pools, a 12-person pool builder in Austin.')")
    goal=$(ask "Your main goal right now" "grow revenue")
    vocab=$(ask "Names dictation should know, comma separated (company, clients, tools)" "")
    put JARVIS_USER_NAME "$name"
    put JARVIS_ABOUT "$about"
    put JARVIS_VOCABULARY "$vocab"
fi
put JARVIS_BACKOFFICE claude
put JARVIS_HOME "$home_dir"

say "3/4 Home folder for the back office: $home_dir"
if [ -d "$home_dir" ]; then echo "Already there, left as is."
else
    mkdir -p "$(dirname "$home_dir")"
    cp -R "$root/home" "$home_dir"
    chmod 700 "$home_dir"
    tz=$(readlink /etc/localtime | sed 's#.*/zoneinfo/##')
    python3 - "$home_dir/brain/BRAIN.md" "$name" "$about" "$goal" "$tz" <<'PY'
import sys
path, name, about, goal, tz = sys.argv[1:]
text = open(path).read()
for key, value in {"{{NAME}}": name or "The owner", "{{ABOUT}}": about, "{{GOAL}}": goal or "(fill in)", "{{TIMEZONE}}": tz}.items():
    text = text.replace(key, value)
open(path, "w").write(text)
PY
    echo "Created. Fill in brain/ME.md and brain/VOICE.md when you have five minutes."
fi

if ! has ANTHROPIC_API_KEY; then
    echo
    echo "The Mac app talks to Claude with an API key from console.anthropic.com (separate from your Claude Code sign-in)."
    read -r -s -p "Paste it now (hidden), or press Return to paste it in the app later: " key; echo
    [ -n "$key" ] && put ANTHROPIC_API_KEY "$key"
fi
if ! has ELEVENLABS_API_KEY; then
    read -r -s -p "Optional ElevenLabs key for a natural voice (hidden, Return to skip): " key; echo
    [ -n "$key" ] && put ELEVENLABS_API_KEY "$key"
fi
unset key

say "4/4 Building the menu bar app"
cd "$root/mac"
if ! security find-identity -p codesigning 2>/dev/null | grep -q "Open Jarvis Local Signing"; then
    echo "A local signing identity in your login keychain can keep app permissions stable after updates."
    if read -r -p "Create an Open Jarvis signing identity? [y/N] " answer && [[ "$answer" =~ ^[Yy]$ ]]; then
        scripts/make-signing-cert.sh
    fi
fi
scripts/build.sh
open /Applications/Jarvis.app

say "Done"
cat <<EOF
Open the flame in the menu bar or press Option+Shift+B to show your board.
For voice, press Option+Shift+J. Finish setup and press it again to start talking.

Settings are in $env_file
Your optional back office lives in $home_dir
EOF
