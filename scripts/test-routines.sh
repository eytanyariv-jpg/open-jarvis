#!/bin/bash
# No real scheduler or agent. Keep even the example launch files inside a temporary home.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" CFFIXED_USER_HOME="$tmp/home"
export PATH="$tmp/bin:/usr/bin:/bin:/usr/sbin:/sbin"
mkdir -p "$HOME" "$tmp/bin"
cat > "$tmp/bin/launchctl" <<'STUB'
#!/bin/bash
echo "$1" >> "$HOME/calls"
if [ "$1" = bootstrap ]; then exit "${BOOTSTRAP_RESULT:-0}"; fi
STUB
for tool in claude osascript; do
    printf '#!/bin/bash\ntouch "$HOME/unexpected"\nexit 1\n' > "$tmp/bin/$tool"
done
chmod +x "$tmp/bin/"*
test "$(command -v launchctl)" = "$tmp/bin/launchctl"
routine=scripts/add-routine.sh
expect_failure() {
    if "$routine" "$@" >"$tmp/output" 2>&1; then
        echo "Unexpected success: $1" >&2
        exit 1
    fi
}
folder="$HOME/Library/LaunchAgents"
file="$folder/local.jarvis.routine.demo.plist"
prompt='test-only content $(touch "$HOME/unexpected")'
"$routine" --list >"$tmp/output"
grep -q 'No saved routines' "$tmp/output"
"$routine" --preview demo '30 7 * * 1-5' "$prompt" >"$tmp/preview"
grep -q 'Mon, Tue, Wed, Thu, Fri at 07:30 local' "$tmp/preview"
grep -Eq 'Next match [0-9]{4}-[0-9]{2}-[0-9]{2} 07:30' "$tmp/preview"
"$routine" --dry-run demo '0 0 * * 0,7' "$prompt" >"$tmp/output"
grep -q 'Sun at 00:00 local' "$tmp/output"
"$routine" --preview demo '59 23 * * *' "$prompt" >"$tmp/output"
grep -q 'Daily at 23:59 local' "$tmp/output"
expect_failure --preview demo '0 24 * * 1' "$prompt"
expect_failure --preview demo '60 7 * * 1' "$prompt"
expect_failure --preview demo '0 7 * * 5-1' "$prompt"
expect_failure --preview demo '0 7 * * 8' "$prompt"
expect_failure --preview demo '0 7 * * 1' ' '
expect_failure --preview ../demo '0 7 * * 1' "$prompt"
expect_failure --list demo
expect_failure --preview --remove demo
expect_failure --preview demo '0 7 * * 1' $'bad\001char'
expect_failure --rem demo
test ! -e "$HOME/Library/LaunchAgents"
test ! -e "$HOME/calls"
test ! -e "$HOME/unexpected"

"$routine" demo '30 7 * * 1-5' "$prompt" > /dev/null
test "$(cat "$HOME/calls")" = bootstrap
cp "$file" "$tmp/first"
"$routine" --list >"$tmp/saved"
grep -q 'demo  Mon, Tue, Wed, Thu, Fri at 07:30 local' "$tmp/saved"
"$routine" --preview demo '30 7 * * 1-5' "$prompt" >"$tmp/conflict"
grep -q 'already exists' "$tmp/conflict"
if grep -q 'test-only content' "$tmp/saved" "$tmp/preview" "$tmp/conflict"; then exit 1; fi
expect_failure demo '30 7 * * 1-5' 'second'
cmp "$tmp/first" "$file"
ln -s "$file" "$folder/local.jarvis.routine.alias.plist"
printf 'invalid' >"$folder/local.jarvis.routine.broken.plist"
cp "$file" "$folder/local.jarvis.routine.foreign.plist"
printf '<?xml version="1.0"?><plist>' >"$folder/local.jarvis.routine.partial.plist"
"$routine" --list >"$tmp/inventory"
test "$(grep -c 'Unrecognized' "$tmp/inventory")" = 4
for name in alias broken foreign partial; do expect_failure --remove "$name"; done
test "$(cat "$HOME/calls")" = bootstrap
cmp "$tmp/first" "$file"
"$routine" --remove demo > /dev/null 2>&1
test ! -e "$file"
test "$(tail -1 "$HOME/calls")" = bootout
BOOTSTRAP_RESULT=1 expect_failure failure '0 8 * * *' "$prompt"
test ! -e "$folder/local.jarvis.routine.failure.plist"
test ! -e "$HOME/unexpected"
echo "Routine preview, listing, conflicts, removal and rollback passed"
