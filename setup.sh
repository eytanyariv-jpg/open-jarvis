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

usage() {
    echo "Usage: ./setup.sh [--check]"
    echo "Use --check to verify the tools, app destination and profile without installing."
}
if (( $# > 1 )); then usage >&2; exit 2; fi
check_only=false
if (( $# )); then
    case "$1" in
        --check) check_only=true ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
fi

fail() { printf '%s\n' "$1" >&2; exit 1; }
[ "$(uname)" = Darwin ] || fail "Jarvis for Mac needs macOS 14 or later."
system=$(sw_vers -productVersion)
[[ "$system" =~ ^[0-9]+\. ]] && [ "${system%%.*}" -ge 14 ] || fail "Update to macOS 14 or later."

say "Checking this Mac"
echo "macOS $system"
command -v swift >/dev/null || fail "Install the Xcode command line tools with xcode-select --install."
version=$(swift --version 2>/dev/null) || fail "Check the active Xcode toolchain with xcode-select -p."
[[ "$version" =~ Swift[[:space:]]version[[:space:]]([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -ge 6 ] ||
    fail "Select a toolchain with Swift 6 or later."
echo "Swift ${BASH_REMATCH[1]}"
python3 -ISB -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null ||
    fail "Install Python 3.8 or later to prepare the home folder."
echo "Python 3 found"
# Reuse the installer's identity, signature, symlink and running app checks.
swift "$root/mac/scripts/install.swift" --check /Applications

if [[ -L "$config" || -L "$env_file" || ( -e "$config" && ! -d "$config" ) ||
      ( -e "$env_file" && ( ! -f "$env_file" || ! -r "$env_file" ) ) ]]; then
    fail "Choose a regular, readable settings file and folder for Open Jarvis."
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
for tool in claude t3; do
    if command -v "$tool" >/dev/null; then echo "Optional $tool command found."
    else echo "Optional $tool command missing. See docs/back-office.md to set it up."; fi
done
if $check_only; then
    if [ -e "$env_file" ]; then
        echo "Existing settings found."
        if [ "$(stat -f %Lp "$env_file")" != 600 ]; then
            echo "Review settings permissions. Setup will make this file private to your account."
        fi
    else
        echo "Setup would create a settings file."
    fi
    if [ -d "$home_dir" ]; then echo "Setup would keep the existing personal folder."
    else echo "Setup would create a personal folder."; fi
    echo "Checks passed. Run ./setup.sh to install."
    exit 0
fi

say "About you"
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

say "Home folder for the back office"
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

say "Building the menu bar app"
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
