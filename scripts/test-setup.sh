#!/bin/bash
# Exercise the actual questionnaire and folder setup. Stub only the platform and install steps.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/user" CFFIXED_USER_HOME="$tmp/user"
export PATH="$tmp/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export JARVIS_HOME="$HOME/my personal folder"
mkdir -p "$HOME" "$tmp/bin" "$tmp/release/mac/scripts"
cp setup.sh "$tmp/release/"
cp -R home "$tmp/release/"
cd "$tmp/release"
cat > "$tmp/bin/swift" <<'STUB'
#!/bin/bash
if [ "$1" = --version ]; then echo "Apple Swift version ${SWIFT_FIXTURE:-6.2}"; else exit "${CHECK_RESULT:-0}"; fi
STUB
cat > "$tmp/bin/sw_vers" <<'STUB'
#!/bin/bash
echo "${MAC_FIXTURE:-15.3}"
STUB
for tool in claude t3; do
    printf '#!/bin/bash\necho unexpected >> "$HOME/agents"\nexit 1\n' > "$tmp/bin/$tool"
done
for tool in open security; do
    printf '#!/bin/bash\nexit 0\n' > "$tmp/bin/$tool"
done
printf '#!/bin/bash\necho simulated >> "$HOME/builds"\n' > mac/scripts/build.sh
chmod +x "$tmp"/bin/* mac/scripts/build.sh
settings="$HOME/.config/open-jarvis/jarvis.env"
./setup.sh --help </dev/null > /dev/null
./setup.sh --check </dev/null > "$tmp/report"
grep -q 'Checks passed' "$tmp/report"
if ./setup.sh --unknown </dev/null 2>/dev/null; then exit 1; fi
if SWIFT_FIXTURE=5.10 ./setup.sh --check </dev/null >/dev/null 2>&1; then exit 1; fi
if MAC_FIXTURE=13.6 ./setup.sh --check </dev/null >/dev/null 2>&1; then exit 1; fi
if CHECK_RESULT=1 ./setup.sh --check </dev/null >/dev/null 2>&1; then exit 1; fi
if JARVIS_HOME=relative ./setup.sh --check </dev/null >/dev/null 2>&1; then exit 1; fi
test -z "$(ls -A "$HOME")"
answers() { printf 'Dana\nBuilds pools\nPrepare estimates\nBlue Pools\n\n\nn\n'; }
if answers | CHECK_RESULT=1 ./setup.sh >/dev/null; then exit 1; fi
test ! -e "$settings"
test ! -e "$JARVIS_HOME"
answers | ./setup.sh >/dev/null
test "$(stat -f %Lp "$settings")" = 600
test "$(stat -f %Lp "$JARVIS_HOME")" = 700
test -f "$JARVIS_HOME/.claude/settings.json"
grep -q 'Prepare estimates' "$JARVIS_HOME/brain/BRAIN.md"
if grep -qE 'API_KEY|JARVIS_APP_TOKEN' "$settings"; then exit 1; fi
echo "Keep this note" > "$JARVIS_HOME/brain/ME.md"
echo 'TEST_SETTING="$(touch never-run)"' >> "$settings"
cp "$settings" "$tmp/first"
env -u JARVIS_HOME ./setup.sh --check </dev/null >"$tmp/report"
grep -q 'keep the existing personal folder' "$tmp/report"
if grep -qE 'Blue Pools|Dana|my personal folder|never-run' "$tmp/report"; then exit 1; fi
test ! -e never-run
test ! -e "$HOME/agents"
cmp "$settings" "$tmp/first"
printf '\n\nn\n' | env -u JARVIS_HOME ./setup.sh >/dev/null
cmp "$settings" "$tmp/first"
grep -q '^Keep this note$' "$JARVIS_HOME/brain/ME.md"
test ! -e "$HOME/jarvis-home"
test ! -e "$HOME/Library/LaunchAgents"
test "$(wc -l < "$HOME/builds" | tr -d ' ')" = 2
echo "Setup, permissions and repeat setup passed"
