#!/usr/bin/env bash
# run-unattended.sh: run /daily or /eod headless, for a schedule.
#
#   run-unattended.sh daily|eod
set -uo pipefail

mode="${1:-}"
case "$mode" in
  daily|eod) ;;
  *) echo "usage: run-unattended.sh daily|eod" >&2; exit 2 ;;
esac

fail() { echo "$mode: $*" >&2; exit 1; }

VAULT="${VAULT:-$HOME/Documents/Obsidian/<your-vault>}"
[ -d "$VAULT" ] || fail "no vault at $VAULT"

here="$(cd "$(dirname "$0")" && pwd)"
lib="$(cd "$here/.." && pwd)"
TODO_PY="$here/todo.py"
GATHER="${TODO_GATHER:-$lib/workspace-context.sh}"
VAULT_SYNC="${VAULT_SYNC:-$lib/vault-sync.sh}"
BACKLOG_FILE="${BACKLOG_FILE:-$VAULT/Areas/Engineering Process/Task Backlog.md}"
CLAUDE_BIN="${CLAUDE_BIN:-claude}"
COMMANDS_DIR="${TODO_COMMANDS_DIR:-$HOME/.claude/commands}"
[ -f "$COMMANDS_DIR/$mode.md" ] || fail "no command at $COMMANDS_DIR/$mode.md"
TODO_DIR="${TODO_DIR:-$HOME/.claude/todo}"
# todo.py refuses note and backlog writes outside this root.
TODO_WRITE_ROOT="${TODO_WRITE_ROOT:-$VAULT}"
export TODO_DIR TODO_WRITE_ROOT
day="${TODO_TODAY:-$(date +%F)}"

mkdir -p "$TODO_DIR/log" || fail "cannot make $TODO_DIR/log"
log="$TODO_DIR/log/$day-$mode.log"
reply="$(mktemp)"
trap 'rm -f "$reply"' EXIT

# Drafts go here. claude starts in it, so reads it allows by default stay in this folder.
scratch="$TODO_DIR/run/$mode"
mkdir -p "$scratch" && rm -f "$scratch"/* || fail "cannot clear $scratch"

# The run may do only these. dontAsk denies the rest without asking. A rule's leading
# "/" plus an absolute path makes the "//" that marks a path from the filesystem root.
rules=("Read(/$VAULT/**)" "Read(/$scratch/**)" "Edit(/$scratch/**)")
[ "$mode" = daily ] && rules+=("Edit(/$BACKLOG_FILE)")
rules+=("Bash($TODO_PY *)" "Bash($GATHER *)")
[ -x "$VAULT_SYNC" ] && rules+=("Bash($VAULT_SYNC pull)")
push=no
if [ "$mode" = eod ] && [ "${EOD_UNATTENDED_PUSH:-0}" = 1 ] && [ -x "$VAULT_SYNC" ]; then
  push=yes; rules+=("Bash($VAULT_SYNC push)")
fi

# The C locale keeps month and day names in English, as the vault's paths spell them.
on() { LC_ALL=C date -j -v"$1" -f %F "$day" "$2"; }
note_of() { echo "$VAULT/Daily Notes/$(on "$1" +%Y/%m-%B/%Y-%m-%d-%A).md"; }
if [ "$mode" = eod ]; then
  window=(today 1)
elif [ "$(on +0d +%u)" = 1 ]; then
  window=("3 days ago" 3)   # Monday reaches back over the weekend to Friday
else
  window=("2 days ago" 2)
fi
if [ -x "$VAULT_SYNC" ]; then sync="$VAULT_SYNC"; else sync="none, skip the pull and push"; fi

values="This is an unattended run of /$mode: nobody is watching, so never ask a question. Follow the command's \"Unattended mode\" section, and use these values in place of the command's own paths and dates.

- today: $day ($(on +0d +%A))
- vault: $VAULT
- today's note: $(note_of +0d)
- yesterday's note: $(note_of -1d)
- display: $(on +0d '+%A, %B %-d, %Y'); yesterday link: $(on -1d +%Y-%m-%d-%A); tomorrow link: $(on +1d +%Y-%m-%d-%A)
- created: $day $(date +%H:%M)
- gather: $GATHER --since \"${window[0]}\" --jira-days ${window[1]} --recent-days ${window[1]}
- backlog: $BACKLOG_FILE; scratch: $scratch; todo: $TODO_PY
- vault sync: $sync; push: $push

End your reply with one line, and nothing after it:
UNATTENDED: ok <one-line summary>
or
UNATTENDED: fail <one-line reason>"

prompt="$(cat "$COMMANDS_DIR/$mode.md")"
# Claude Code appends the arguments this way to a command that has no slot for them.
case "$prompt" in
  *'$ARGUMENTS'*) prompt="${prompt//\$ARGUMENTS/--unattended}" ;;
  *) prompt="$prompt"$'\n\nARGUMENTS: --unattended' ;;
esac
(cd "$scratch" && "$CLAUDE_BIN" -p "$prompt" --append-system-prompt "$values" \
  --permission-mode dontAsk --setting-sources project --strict-mcp-config --no-session-persistence \
  --allowedTools "${rules[@]}" </dev/null) >"$reply" 2>&1
status=$?
{ echo "--- $(date '+%F %T')"; cat "$reply"; } >>"$log"
[ "$status" -eq 0 ] || fail "claude exited $status, see $log"
result="$(grep -E '^UNATTENDED: (ok|fail)( |$)' "$reply" | tail -1)"
case "$result" in
  "") fail "no result line, see $log" ;;
  "UNATTENDED: fail"*) fail "${result#UNATTENDED: fail }" ;;
esac

# Trust the files, not the reply.
if [ "$mode" = daily ] && [ "$(head -1 "$TODO_DIR/today.md" 2>/dev/null)" != "<!-- todo v1 date:$day -->" ]; then
  fail "said ok but today.md has no list for $day"
fi
if [ "$mode" = eod ] && [ -e "$TODO_DIR/today.md" ]; then
  fail "said ok but today.md is still there"
fi
echo "$mode: ${result#UNATTENDED: ok }"
