#!/usr/bin/env bash
# smoke.sh — the to-do file contract, driven through todo.py against temp dirs.
#
# Every case runs with TODO_DIR and the vault paths pointed at a fresh temp dir, and
# TODO_TODAY pinned, so nothing here can reach ~/.claude/todo or a real vault.
#
#   ./lib/todo/test/smoke.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TODO_PY="$HERE/../todo.py"
FIX="$HERE/fixtures"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export TODO_DIR="$WORK/todo"
export TODO_TODAY=2026-12-07   # a Monday
unset TODO_WRITE_ROOT TODO_HOLIDAYS

pass=0; fail=0
red() { printf '\033[31m%s\033[0m\n' "$*"; }
grn() { printf '\033[32m%s\033[0m\n' "$*"; }

says() {
  local label="$1" want="$2" pat="$3"; shift 3
  local out; out="$("$@" 2>&1)"
  local hit=no; printf '%s' "$out" | grep -qE -e "$pat" && hit=yes
  if [ "$hit" = "$want" ]; then
    grn "  PASS  $label"; pass=$((pass+1))
  else
    red "  FAIL  $label (wanted match=$want for /$pat/)"
    printf '%s\n' "$out" | sed 's/^/          /'; fail=$((fail+1))
  fi
}

todo() { python3 "$TODO_PY" "$@"; }
fresh() { rm -rf "$TODO_DIR"; }
list() { cat "$TODO_DIR/today.md"; }
state() { cat "$TODO_DIR/today.state.json"; }
sj() { jq -rc "$1" "$TODO_DIR/today.state.json"; }
# draft "<markdown>": feed a draft to `write`; print "exit=<code> <stderr>" on one line
draft() { local err rc; err="$(printf '%s\n' "$1" | todo write 2>&1 >/dev/null)"; rc=$?; echo "exit=$rc $err"; }

echo "write: a draft becomes today.md"
fresh
todo write < "$FIX/draft-basic.md" >/dev/null
says "an explicit id is kept, line normalized" yes '^- \[ \] Review PR #12 for the parser fix \(~15m\) <!-- id:pr-12 -->$'  list
says "a missing id becomes a slug of the words" yes '<!-- id:merge-pr-40-after-ci -->$'  list
fresh
todo write "$FIX/draft-basic.md" </dev/null >/dev/null 2>&1
says "the draft may be a file path instead of stdin" yes '<!-- id:pr-12 -->$'  list

echo "write: a bad draft is refused whole"
fresh
says "an unknown heading is refused"          yes '^exit=1 todo: unknown section "Later"$'  draft $'## Later\n- Read the docs (~5m)'
says "  ... and no list is written"           no  'Read the docs'  list
says "prose inside a section is refused"     yes '^exit=1 todo: not a list item under "Priorities": Nothing urgent today$'  draft $'## Priorities\nNothing urgent today'
says "an item with no estimate is refused"   yes '^exit=1 todo: no time estimate like \(~15m\): Review the release notes$'  draft $'## Priorities\n- Review the release notes'
says "vague time words are refused"          yes '^exit=1 todo: vague time "a bit": Poke at the flaky spec for a bit \(~20m\)$'  draft $'## Priorities\n- Poke at the flaky spec for a bit (~20m)'
says "a fourth priority is refused"          yes '^exit=1 todo: "Priorities" holds at most 3 items, got 4$'  draft $'## Priorities\n- Do A (~5m)\n- Do B (~5m)\n- Do C (~5m)\n- Do D (~5m)'
says "a third radar item is refused"         yes '^exit=1 todo: "Radar" holds at most 2 items, got 3$'  draft $'## Radar\n- Do A (~5m)\n- Do B (~5m)\n- Do C (~5m)'
says "one id twice in a section is refused"   yes '^exit=1 todo: id "pr-12" appears twice under "Needs your hands"$'  draft $'## Needs your hands\n- Review PR 12 (~15m) <!-- id:pr-12 -->\n- Rebase PR 12 (~5m) <!-- id:pr-12 -->'

echo "write: sections other than Priorities and Radar have no cap"
fresh
todo write < "$FIX/draft-long.md" >/dev/null
says "all seven items are listed"              yes '^7$'  grep -c '^- \[ \] Do [A-G] ' "$TODO_DIR/today.md"

echo "show: the merged view a display reads"
fresh
todo write < "$FIX/draft-day.md" >/dev/null
view() { todo show | jq -rc "$1"; }
says "a task listed in three sections counts once" yes '^0 of 5$'  view '"\(.done) of \(.total)"'
todo tick pr-12 >/dev/null
says "a tick counts toward done"               yes '^1 of 5$'  view '"\(.done) of \(.total)"'
says "  ... and marks it done in every section" yes '^\[true,true,true\]$'  view '[.sections[].items[] | select(.id=="pr-12") | .done]'
says "ticking an id not on the list is refused" yes '^todo: no item "nope" on the list$'  todo tick nope
todo tick thread >/dev/null
todo tick thread --undo >/dev/null
says "an undone tick no longer counts"         yes '^1 of 5$'  view '"\(.done) of \(.total)"'

echo "offers: the move buttons for the day the panel is viewed"
# offers <day>: the labels show gives for that day, joined by |
offers() { TODO_TODAY="$1" todo show | jq -r '[.offers[].label] | join("|")'; }
says "Monday: tomorrow, or this week by Friday" yes '^Tomorrow \(Tue 12-08\)\|This week \(by Fri 12-11\)\|Warm\|Ice\|Drop$'  offers 2026-12-07
says "Friday: no this week, but today or next week" yes '^Tomorrow \(Mon 12-14\)\|Today\|Next week \(by Fri 12-18\)\|Warm\|Ice\|Drop$'  offers 2026-12-11
# off <cmd...>: run with the holiday file below
off() { TODO_HOLIDAYS="$WORK/holidays.txt" "$@"; }
printf '%s\n' '# days off' '2026-12-25' '2027-01-01  # new year' >"$WORK/holidays.txt"
says "Thursday before a Friday holiday: today or next week" yes '^Tomorrow \(Mon 12-28\)\|Today\|Next week \(by Thu 12-31\)\|Warm\|Ice\|Drop$'  off offers 2026-12-24
says "Wednesday: this week is by Friday"           yes '^Tomorrow \(Thu 12-10\)\|This week \(by Fri 12-11\)\|Warm\|Ice\|Drop$'  offers 2026-12-09
says "Thursday: this week surfaces Friday, by Friday" yes '^2026-12-11 by 2026-12-11$'  sh -c 'TODO_TODAY=2026-12-10 python3 "$0" show | jq -r ".offers[] | select(.move==\"week\") | \"\(.date) by \(.by)\""' "$TODO_PY"
says "Wednesday before a Friday holiday: by Thursday" yes '^Tomorrow \(Thu 12-24\)\|This week \(by Thu 12-24\)\|Warm\|Ice\|Drop$'  off offers 2026-12-23
mkdir -p "$TODO_DIR"; cp "$WORK/holidays.txt" "$TODO_DIR/holidays.txt"
says "the holiday file defaults to TODO_DIR/holidays.txt" yes '^Tomorrow \(Mon 12-28\)\|Today'  offers 2026-12-24
printf '%s\n' '2026-12-25' 'Christmas' >"$TODO_DIR/holidays.txt"
says "a holiday line that is not a date is refused" yes '^todo: .*/holidays\.txt line 2 is not YYYY-MM-DD: Christmas$'  todo show
rm "$TODO_DIR/holidays.txt"

echo "show: by dates and hard due dates"
# dl <cmd...>: run on Friday 12-11 in a separate todo dir
dl() { TODO_DIR="$WORK/deadlines" TODO_TODAY=2026-12-11 "$@"; }
dlview() { dl python3 "$TODO_PY" show | jq -rc "$1"; }
printf '%s\n' '## Priorities' '- Ship the release notes (by: 2026-12-11) (~30m)' '- Renew the staging certificate (due: 2026-12-11) (~15m)' '- Reply to the design thread (~10m)' | dl todo write >/dev/null
says "a by-item on its own date still reads by Fri 12-11" yes '^by Fri 12-11$'  dlview '.sections[0].items[] | select(.id | startswith("ship")) | .when'
says "a due-today item sorts above the by-item" yes '^renew-the-staging-certificate ship-the-release-notes reply-to-the-design-thread$'  dlview '[.sections[0].items[].id] | join(" ")'
says "a hard-due item on its date reads due today" yes '^due today$'  dlview '.sections[0].items[] | select(.id | startswith("renew")) | .when'
says "  ... and the row text leaves the tag to the label" yes '^Renew the staging certificate \(~15m\)$'  dlview '.sections[0].items[] | select(.id | startswith("renew")) | .text'
printf '%s\n' '## Step-by-step order' '- Ship the release notes (by: 2026-12-11) (~30m)' '- Renew the staging certificate (due: 2026-12-11) (~15m)' | TODO_DIR="$WORK/steps" TODO_TODAY=2026-12-11 todo write >/dev/null
says "Step-by-step order keeps the order /daily wrote" yes '^ship-the-release-notes renew-the-staging-certificate$'  sh -c 'TODO_DIR="$0/steps" TODO_TODAY=2026-12-11 python3 "$1" show | jq -r "[.sections[3].items[].id] | join(\" \")"' "$WORK" "$TODO_PY"
printf '%s' '[{"id":"ship-the-release-notes","move":"nextweek"},{"id":"renew-the-staging-certificate","move":"tomorrow"},{"id":"reply-to-the-design-thread","move":"drop"}]' | dl todo propose
dl todo choose ship-the-release-notes nextweek >/dev/null
dl todo choose renew-the-staging-certificate tomorrow >/dev/null
says "a proposal's text leaves its tag to the labels too" yes '^Ship the release notes \(~30m\)$'  dlview '.proposals[] | select(.id=="ship-the-release-notes") | .text'
cp "$FIX/backlog.md" "$WORK/backlog-dl.md"
TODO_TODAY=2026-12-14 TODO_DIR="$WORK/deadlines" todo apply --backlog "$WORK/backlog-dl.md" >/dev/null
says "re-filing replaces an old by date"        yes '^- \[ \] \[2026-12-14\] Ship the release notes \(by: 2026-12-18\)$'  cat "$WORK/backlog-dl.md"
says "  ... and keeps a hard due date"          yes '^- \[ \] \[2026-12-14\] Renew the staging certificate \(due: 2026-12-11\)$'  cat "$WORK/backlog-dl.md"

echo "write: a rewrite the same day keeps ticks; a new day starts clean"
todo write < "$FIX/draft-day.md" >/dev/null
says "a same-day rewrite keeps the tick"       yes '^1 of 5$'  view '"\(.done) of \(.total)"'
TODO_TODAY=2026-12-08 todo write < "$FIX/draft-day.md" >/dev/null
says "the next day's list has no ticks"        yes '^0 of 5$'  view '"\(.done) of \(.total)"'
says "  ... and the sidecar carries the new date" yes '^2026-12-08$'  sj .date

echo "write: a rewritten line with no id keeps this morning's id"
fresh
todo write < "$FIX/draft-day.md" >/dev/null
todo tick thread >/dev/null
draft $'## Needs your hands\n- Reply to the design thread (~15m)' >/dev/null
says "same words, new estimate: same id, still ticked" yes '^thread true$'  view '.sections[1].items[0] | "\(.id) \(.done)"'


echo "propose: /eod records a destination for each unticked item"
fresh
todo write < "$FIX/draft-day.md" >/dev/null
todo tick pr-12 >/dev/null
# propose '<json>': print "exit=<code> <stderr>" on one line
propose() { local err rc; err="$(printf '%s\n' "$1" | todo propose 2>&1 >/dev/null)"; rc=$?; echo "exit=$rc $err"; }
moves='[{"id":"notes","move":"tomorrow"},{"id":"thread","move":"week"},{"id":"bisect","move":"warm","next":"2026-12-14"}]'
says "a full set of moves is accepted"         yes '^exit=0 $'  propose "$moves"
says "this week surfaces the next working day, by the week's last" yes '^notes:tomorrow:2026-12-08:null thread:week:2026-12-08:2026-12-11 bisect:warm:2026-12-14:null$'  view '[.proposals[] | "\(.id):\(.move):\(.date):\(.by)"] | join(" ")'
says "each proposal carries the label a display shows" yes '^Tomorrow \(Tue 12-08\)\|This week \(by Fri 12-11\)\|Warm \(next Mon 12-14\)$'  view '[.proposals[].label] | join("|")'
says "a set that skips an unticked item is refused" yes '^exit=1 todo: no move for "thread"$'  propose '[{"id":"notes","move":"tomorrow"},{"id":"bisect","move":"drop"}]'
says "a move for a ticked item is refused"     yes '^exit=1 todo: "pr-12" is ticked done and needs no move$'  propose "${moves%]},{\"id\":\"pr-12\",\"move\":\"drop\"}]"
says "a move for an item not on the list is refused" yes '^exit=1 todo: no unticked item "ghost" outside the Radar$'  propose "${moves%]},{\"id\":\"ghost\",\"move\":\"drop\"}]"
says "a move for a Radar item is refused"      yes '^exit=1 todo: no unticked item "cache-spike" outside the Radar$'  propose "${moves%]},{\"id\":\"cache-spike\",\"move\":\"drop\"}]"
says "an unknown move is refused"           yes '^exit=1 todo: unknown move "later" for "notes", use tomorrow, today, week, nextweek, warm, ice or drop$'  propose '[{"id":"notes","move":"later"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "warm with no next date is refused"     yes '^exit=1 todo: "notes" moves to warm and needs "next" as YYYY-MM-DD$'  propose '[{"id":"notes","move":"warm"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "ice with no reason is refused"         yes '^exit=1 todo: "notes" moves to ice and needs a "reason"$'  propose '[{"id":"notes","move":"ice"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
propose "$moves" >/dev/null
says "proposing again replaces, never duplicates" yes '^3$'  view '.proposals | length'
says "a broken payload is refused in one line" yes '^exit=1 todo: moves must be a JSON list of \{id, move, next\?, reason\?\}$'  propose '{"id":"notes"'
printf '%s\n' '[{"id":"notes","move":"drop"},{"id":"thread","move":"week"},{"id":"bisect","move":"warm","next":"2026-12-14"}]' >"$WORK/moves.json"
todo propose "$WORK/moves.json" </dev/null >/dev/null 2>&1
says "the moves may be a file path instead of stdin" yes '^notes:drop$'  view '.proposals[] | select(.id=="notes") | "\(.id):\(.move)"'
propose "$moves" >/dev/null

echo "choose: a click records the decision the next /daily applies"
choice() { view ".proposals[] | select(.id==\"$1\") | .choice | \"\(.move) \(.date) \(.by)\""; }
todo choose notes week >/dev/null
says "a click stores the chosen move with its dates" yes '^week 2026-12-08 2026-12-11$'  choice notes
says "  ... and show labels the choice"           yes '^This week \(by Fri 12-11\)$'  view '.proposals[] | select(.id=="notes") | .choice.label'
todo choose bisect warm >/dev/null
says "accepting the proposed warm move keeps its next date" yes '^warm 2026-12-14 null$'  choice bisect
says "a click on ice with no reason is refused" yes '^todo: "thread" moves to ice and needs a "reason"$'  todo choose thread ice
says "a click with no proposal behind it is refused" yes '^todo: no proposed move for "pr-12"$'  todo choose pr-12 drop
says "a this-week click on the week's last working day is refused" yes '^todo: "thread" cannot move to week on Fri 12-11, use tomorrow, today, nextweek, warm, ice, drop$'  env TODO_TODAY=2026-12-11 python3 "$TODO_PY" choose thread week
# friday <cmd...>: run in a separate todo dir holding Friday's list
friday() { TODO_DIR="$WORK/friday" TODO_TODAY=2026-12-11 "$@"; }
friday todo write < "$FIX/draft-day.md" >/dev/null
says "/eod on the last working day cannot propose this week" yes '^todo: "thread" cannot move to week on Fri 12-11, use tomorrow, today, nextweek, warm, ice, drop$'  friday sh -c 'printf "%s" "$1" | python3 "$0" propose' "$TODO_PY" '[{"id":"pr-12","move":"drop"},{"id":"notes","move":"today"},{"id":"thread","move":"week"},{"id":"bisect","move":"drop"}]'
printf '%s' '[{"id":"pr-12","move":"drop"},{"id":"notes","move":"today"},{"id":"thread","move":"nextweek"},{"id":"bisect","move":"drop"}]' | friday todo propose
says "  ... next week surfaces Monday, by Friday; today stays today" yes '^notes:today:2026-12-11:null thread:nextweek:2026-12-14:2026-12-18$'  friday sh -c 'python3 "$0" show | jq -r "[.proposals[] | select(.move != \"drop\") | \"\(.id):\(.move):\(.date):\(.by)\"] | join(\" \")"' "$TODO_PY"

echo "wipe: /eod clears the list once it has read it"
todo wipe >/dev/null
says "today.md is gone"                        no  'exists'  sh -c '[ -e "$TODO_DIR/today.md" ] && echo exists'
says "  ... the proposals stay for the panel"  yes '^0 items, 3 proposals$'  view '"\(.total) items, \(.proposals | length) proposals"'

echo "apply: the next /daily files only the clicked moves"
cp "$FIX/backlog.md" "$WORK/backlog.md"
# section <word>: the backlog lines under the heading that holds <word>
section() { awk -v w="$1" '/^## /{on = index($0, w) > 0; next} on && NF' "$WORK/backlog.md"; }
TODO_TODAY=2026-12-08 todo apply --backlog "$WORK/backlog.md" >/dev/null
says "a clicked week move lands in Scheduled, by the week's end" yes '^- \[ \] \[2026-12-08\] Ship the release notes draft \(by: 2026-12-11\)$'  section Scheduled
says "a clicked warm move lands in Warm with since and next" yes '^- \[ \] Run the flaky-spec bisect on the CI branch \(since: 2026-12-08\) \(next: 2026-12-14\)$'  section Warm
says "the unclicked proposal stays for later"  yes '^thread$'  view '[.proposals[].id] | join(" ")'
says "no existing backlog line changed or moved" no '^[<>-]'  sh -c 'diff "$0/backlog.md" "$1/backlog.md" | grep -v "^> " | grep -v "^[0-9]"' "$FIX" "$WORK"
cp "$WORK/backlog.md" "$WORK/backlog.once"
TODO_TODAY=2026-12-08 todo apply --backlog "$WORK/backlog.md" >/dev/null
says "a second apply files nothing twice"      yes '^same$'  sh -c 'cmp -s "$0" "$1" && echo same' "$WORK/backlog.once" "$WORK/backlog.md"
todo choose thread ice --reason "waiting on the design review" >/dev/null
grep -v 'On ice' "$WORK/backlog.md" > "$WORK/no-ice.md"
says "a backlog with no On ice heading is refused" yes '^todo: backlog has no "On ice" section$'  todo apply --backlog "$WORK/no-ice.md"
says "  ... and the proposal is still there"    yes '^thread$'  view '[.proposals[].id] | join(" ")'
todo apply --backlog "$WORK/backlog.md" >/dev/null
says "a clicked ice move lands in On ice with its reason" yes '^- \[ \] Reply to the design thread — parked: waiting on the design review$'  section "On ice"
says "with TODO_WRITE_ROOT set, a backlog outside it is refused" yes '^todo: will not write outside TODO_WRITE_ROOT: .*/backlog\.md$'  env TODO_WRITE_ROOT="$WORK/sandbox" python3 "$TODO_PY" apply --backlog "$WORK/backlog.md"
says "a missing backlog is refused in one line" yes '^todo: No such file or directory: .*/nowhere\.md$'  todo apply --backlog "$WORK/nowhere.md"
says "an unknown choose flag is refused"       yes '^todo: usage: choose ID MOVE \[--next YYYY-MM-DD\] \[--reason TEXT\]$'  todo choose thread drop --why

echo "note-put: the daily note is replaced whole, and never loses a line"
note="$WORK/vault/2026-12-07.md"
printf '# Monday\n\n## Plan\n- [ ] Review PR 12\n' > "$WORK/draft-note.md"
todo note-put "$WORK/draft-note.md" "$note" >/dev/null
says "a new note is written"                   yes '^- \[ \] Review PR 12$'  cat "$note"
printf '# Monday\n\n## Plan\n- [ ] Review PR 12\n- Call the vendor at 3\n' > "$note"
printf '# Monday\n\n## Plan\n- [ ] Review PR 12\n- [ ] Rebase the parser branch\n' > "$WORK/draft-note.md"
says "a draft that drops a line of the note is refused" yes '^todo: the new note drops a line already there: - Call the vendor at 3$'  todo note-put "$WORK/draft-note.md" "$note"
says "  ... and the note is unchanged"         yes '^- Call the vendor at 3$'  cat "$note"
printf '# Monday\n\n## Plan\n- [x] Review PR 12\n- Call the vendor at 3\n' > "$WORK/draft-note.md"
todo note-put "$WORK/draft-note.md" "$note" >/dev/null
says "ticking a box in the note is allowed"    yes '^- \[x\] Review PR 12$'  cat "$note"
printf '# Tuesday\n\n## Notes\n-\n\n## Wins\n- [ ] \n' > "$note"
printf '# Tuesday\n\n## Notes\n- Paired on the parser\n\n## Wins\n- Shipped the fix\n' > "$WORK/draft-note.md"
says "empty template bullets may be filled in" yes '^exit=0$'  sh -c 'python3 "$0" note-put "$1" "$2" >/dev/null; echo "exit=$?"' "$TODO_PY" "$WORK/draft-note.md" "$note"
says "with TODO_WRITE_ROOT set, a note outside it is refused" yes '^todo: will not write outside TODO_WRITE_ROOT: '  env TODO_WRITE_ROOT="$WORK/sandbox" python3 "$TODO_PY" note-put "$WORK/draft-note.md" "$note"

echo "run-unattended: one headless run, one line out, an exit code a schedule can read"
RUN="$HERE/../run-unattended.sh"
# runenv [VAR=value...] CMD...: print "exit=<code> <output>"; run MODE runs the runner.
runenv() { local out rc; out="$(env "$@" 2>&1 </dev/null)"; rc=$?; printf 'exit=%s %s\n' "$rc" "$out"; }
run() { runenv "$RUN" "$@"; }
says "an unknown mode prints usage and exits 2" yes '^exit=2 usage: run-unattended.sh daily\|eod$'  run lunch

# A stub claude: saves its arguments one per line, does $STUB_DO, prints $STUB_SAYS.
mkdir -p "$WORK/bin" "$WORK/vault/Work/Daily Notes"
cat >"$WORK/bin/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_ARGS"
pwd -P >"$STUB_ARGS.pwd"
echo "${TODO_WRITE_ROOT:-unset} ${TODO_DIR:-unset}" >"$STUB_ARGS.env"
eval "${STUB_DO:-}"
printf '%s\n' "${STUB_SAYS:-}"
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$WORK/bin/claude"
export CLAUDE_BIN="$WORK/bin/claude" STUB_ARGS="$WORK/claude.args"
export VAULT_ROOT="$WORK/vault" VAULT="$WORK/vault/Work"
export BACKLOG_FILE="$VAULT/Task Backlog.md"
export TODO_COMMANDS_DIR="$FIX/commands"
cp "$FIX/backlog.md" "$BACKLOG_FILE"
rm -f "$STUB_ARGS"
says "a missing vault fails in one line"      yes '^exit=1 daily: no vault at .*/nope$'  runenv VAULT="$WORK/nope" "$RUN" daily
says "  ... before claude is called"          yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"

export STUB_DO='python3 "$TODO_PY" write "$FIX/draft-day.md" >/dev/null' STUB_SAYS=$'Drafted the note.\nUNATTENDED: ok wrote the note and 6 items'
export TODO_PY FIX
fresh
says "an ok line exits 0 with its summary"   yes '^exit=0 daily: wrote the note and 6 items$'  run daily
says "a fail line exits 1 with its reason"   yes '^exit=1 daily: vault pull hit a conflict$'  runenv STUB_SAYS="UNATTENDED: fail vault pull hit a conflict" "$RUN" daily
says "no result line fails and names the log" yes '^exit=1 daily: no result line, see .*/todo/log/2026-12-07-daily\.log$'  runenv STUB_SAYS="I lost the thread" "$RUN" daily
says "  ... and the log holds the whole reply" yes '^I lost the thread$'  cat "$TODO_DIR/log/2026-12-07-daily.log"
says "claude exiting non-zero fails, whatever it said" yes '^exit=1 daily: claude exited 3, see .*/2026-12-07-daily\.log$'  runenv STUB_EXIT=3 "$RUN" daily
fresh
says "daily ok with no list for today fails"  yes '^exit=1 daily: said ok but today.md has no list for 2026-12-07$'  runenv STUB_DO=true "$RUN" daily
runenv TODO_TODAY=2026-12-04 "$RUN" daily >/dev/null
says "  ... and so does yesterday's list"     yes '^exit=1 daily: said ok but today.md has no list for 2026-12-07$'  runenv STUB_DO=true "$RUN" daily
run daily >/dev/null
says "eod ok with the list still there fails" yes '^exit=1 eod: said ok but today.md is still there$'  runenv STUB_DO=true "$RUN" eod
says "eod ok after a wipe exits 0"            yes '^exit=0 eod: wrote the note and 6 items$'  runenv STUB_DO='python3 "$TODO_PY" wipe' "$RUN" eod

# after(FLAG): the argument that follows FLAG in the stub's saved arguments
after() { grep -A1 -x -- "$1" "$STUB_ARGS" | tail -1; }
run daily >/dev/null
says "claude runs in dontAsk mode"            yes '^dontAsk$'  after --permission-mode
says "  ... with project settings only, so no user hooks or allow rules" yes '^project$'  after --setting-sources
says "  ... with no MCP servers"              yes '^--strict-mcp-config$'  cat "$STUB_ARGS"
says "  ... and no saved session"             yes '^--no-session-persistence$'  cat "$STUB_ARGS"
says "  ... from the run's scratch folder"    yes '/todo/run/daily$'  cat "$STUB_ARGS.pwd"

printf '#!/bin/sh\necho "vault-sync $*"\n' >"$WORK/bin/vault-sync.sh"; chmod +x "$WORK/bin/vault-sync.sh"
export VAULT_SYNC="$WORK/bin/vault-sync.sh"
run daily >/dev/null
rules() { grep -A100 -x -- --allowedTools "$STUB_ARGS" | tail -n +2; }
says "daily may read the vault"               yes "^Read\(/$WORK/vault/Work/\*\*\)$"  rules
says "  ... read and write its scratch folder" yes "^Read\(/$TODO_DIR/run/daily/\*\*\) Edit\(/$TODO_DIR/run/daily/\*\*\)$"  sh -c 'grep -A100 -x -- --allowedTools "$0" | grep -F "/run/daily/" | paste -sd" " -' "$STUB_ARGS"
says "  ... edit the backlog to promote due items" yes "^Edit\(/$WORK/vault/Work/Task Backlog\.md\)$"  rules
says "  ... run todo.py"                      yes '^Bash\(/.*/lib/todo/todo\.py \*\)$'  rules
says "  ... run the gatherer"                 yes '^Bash\(/.*/lib/workspace-context\.sh \*\)$'  rules
says "  ... and pull the vault"               yes "^Bash\($WORK/bin/vault-sync\.sh pull\)$"  rules
says "  ... and nothing else"                 yes '^7$'  sh -c 'grep -A100 -x -- --allowedTools "$0" | tail -n +2 | wc -l | tr -d " "' "$STUB_ARGS"
run daily >/dev/null; runenv STUB_DO='python3 "$TODO_PY" wipe' "$RUN" eod >/dev/null
says "eod may not edit the backlog"           no  'Task Backlog'  rules
says "  ... or push the vault"                no  'push'  rules
run daily >/dev/null; runenv STUB_DO='python3 "$TODO_PY" wipe' EOD_UNATTENDED_PUSH=1 "$RUN" eod >/dev/null
says "EOD_UNATTENDED_PUSH=1 lets eod push"     yes "^Bash\($WORK/bin/vault-sync\.sh push\)$"  rules
runenv EOD_UNATTENDED_PUSH=1 "$RUN" daily >/dev/null
says "  ... but never daily"                  no  'push'  rules

run daily >/dev/null
says "the prompt is the command, run with --unattended" yes '^Fixture daily command\. Arguments: --unattended$'  after -p
mkdir -p "$WORK/plaincmd" && echo "Plain command." >"$WORK/plaincmd/daily.md"
runenv TODO_COMMANDS_DIR="$WORK/plaincmd" "$RUN" daily >/dev/null
says "  ... appended when the command has no \$ARGUMENTS" yes '^ARGUMENTS: --unattended$'  cat "$STUB_ARGS"
run daily >/dev/null
says "the run's values ride in the system prompt" yes '^This is an unattended run of /daily'  after --append-system-prompt
says "  ... today's note for a pinned day"    yes "^- today's note: $WORK/vault/Work/Daily Notes/2026/12-December/2026-12-07-Monday\.md$"  cat "$STUB_ARGS"
says "  ... yesterday's note"                 yes "^- yesterday's note: $WORK/vault/Work/Daily Notes/2026/12-December/2026-12-06-Sunday\.md$"  cat "$STUB_ARGS"
says "  ... the heading and links"            yes '^- display: Monday, December 7, 2026; yesterday link: 2026-12-06-Sunday; tomorrow link: 2026-12-08-Tuesday$'  cat "$STUB_ARGS"
says "  ... a Monday gathers back to Friday"  yes "^- gather: /.*/lib/workspace-context\.sh --since \"3 days ago\" --jira-days 3 --recent-days 3$"  cat "$STUB_ARGS"
says "  ... the backlog, scratch and todo paths" yes "^- backlog: $WORK/vault/Work/Task Backlog\.md; scratch: $TODO_DIR/run/daily; todo: /.*/lib/todo/todo\.py$"  cat "$STUB_ARGS"
says "  ... the vault pull and push"          yes "^- vault sync: $WORK/bin/vault-sync\.sh; push: no$"  cat "$STUB_ARGS"
says "  ... and the result-line contract"     yes '^UNATTENDED: ok <one-line summary>$'  cat "$STUB_ARGS"
runenv TODO_TODAY=2026-12-08 "$RUN" daily >/dev/null
says "a Tuesday gathers two days"             yes 'gather: .* --since "2 days ago" --jira-days 2 --recent-days 2$'  cat "$STUB_ARGS"
run daily >/dev/null; runenv STUB_DO='python3 "$TODO_PY" wipe' "$RUN" eod >/dev/null
says "eod gathers today only"                 yes 'gather: .* --since "today" --jira-days 1 --recent-days 1$'  cat "$STUB_ARGS"
run daily >/dev/null; runenv STUB_DO='python3 "$TODO_PY" wipe' VAULT_SYNC="$WORK/none" "$RUN" eod >/dev/null
says "with no vault-sync, the run is told to skip it" yes '^- vault sync: none, skip the pull and push; push: no$'  cat "$STUB_ARGS"
rm -f "$STUB_ARGS"
says "a missing command file fails in one line" yes '^exit=1 daily: no command at .*/nocmd/daily\.md$'  runenv TODO_COMMANDS_DIR="$WORK/nocmd" "$RUN" daily
says "  ... before claude is called"          yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"
run daily >/dev/null
says "todo.py inside the run may write only in the vault" yes "^$WORK/vault/Work $TODO_DIR\$"  cat "$STUB_ARGS.env"
runenv TODO_WRITE_ROOT="$WORK/vault/Work/Daily Notes" "$RUN" daily >/dev/null
says "  ... or a narrower root the caller set" yes "^$WORK/vault/Work/Daily Notes "  cat "$STUB_ARGS.env"

echo "serve: the page and its routes, every read and write through todo.py"
SERVE_DIR="$WORK/serve"
# sv <cmd...>: run against the server's todo dir
sv() { TODO_DIR="$SERVE_DIR" "$@"; }
sv todo write < "$FIX/draft-day.md" >/dev/null
mkfifo "$WORK/serve.ready"
# No function wrapper here: $! must be the server itself, so the trap can stop it.
TODO_DIR="$SERVE_DIR" python3 "$HERE/../serve.py" --port 0 >"$WORK/serve.ready" 2>"$WORK/serve.err" </dev/null &
SERVE_PID=$!
trap '{ kill "$SERVE_PID"; wait "$SERVE_PID"; } 2>/dev/null; rm -rf "$WORK"' EXIT
exec 3<"$WORK/serve.ready"
read -r -t 10 ready <&3 || ready="$(cat "$WORK/serve.err")"
URL="${ready#todo: serving }"; URL="${URL%/}"
says "it says where it listens, on 127.0.0.1"  yes '^todo: serving http://127\.0\.0\.1:[0-9]+/$'  echo "$ready"
says "  ... and listens on no other address"  yes "^127\\.0\\.0\\.1:${URL##*:}\$"  sh -c 'lsof -nP -a -p "$0" -iTCP -sTCP:LISTEN -Fn | sed -n "s/^n//p"' "$SERVE_PID"
# hit <jq> METHOD PATH [BODY [CONTENT-TYPE]]: print "<status> <body through jq>"
hit() {
  local jqx="$1" method="$2" path="$3" code
  : >"$WORK/body"
  if [ $# -ge 4 ]; then
    code=$(curl -s -o "$WORK/body" -w '%{http_code}' -X "$method" -H "Content-Type: ${5:-application/json}" --data "$4" "$URL$path")
  else
    code=$(curl -s -o "$WORK/body" -w '%{http_code}' -X "$method" "$URL$path")
  fi
  printf '%s %s\n' "$code" "$(jq -rc "$jqx" "$WORK/body" 2>/dev/null || head -c 200 "$WORK/body")"
}
says "GET / is the page"                     yes '^200 text/html; charset=utf-8$'  curl -s -o /dev/null -w '%{http_code} %{content_type}' "$URL/"
says "  ... which no other site may frame"     yes "^Content-Security-Policy: .*frame-ancestors 'none'"  curl -s -D - -o /dev/null "$URL/"
says "GET /api/show is todo.py's view"        yes '^200 0 of 5$'  hit '"\(.done) of \(.total)"' GET /api/show
says "POST /api/tick ticks and answers with the new view" yes '^200 1 of 5$'  hit '"\(.done) of \(.total)"' POST /api/tick '{"id":"pr-12"}'
says "  ... and the tick is in todo.py's sidecar" yes '^pr-12$'  sv sh -c 'python3 "$0" show | jq -r ".sections[].items[] | select(.done) | .id" | sort -u' "$TODO_PY"
says "an undo unticks"                        yes '^200 0 of 5$'  hit '"\(.done) of \(.total)"' POST /api/tick '{"id":"pr-12","undo":true}'
says "a refusal is a 409 with todo.py's line"  yes '^409 no item "nope" on the list$'  hit '.error' POST /api/tick '{"id":"nope"}'
printf '%s' '[{"id":"pr-12","move":"tomorrow"},{"id":"notes","move":"week"},{"id":"thread","move":"ice","reason":"waiting on the design review"},{"id":"bisect","move":"warm","next":"2026-12-14"}]' | sv todo propose
pick() { printf '.proposals[] | select(.id=="%s") | .choice.label' "$1"; }
says "POST /api/choose records a click"       yes '^200 Tomorrow \(Tue 12-08\)$'  hit "$(pick notes)" POST /api/choose '{"id":"notes","move":"tomorrow"}'
says "  ... with a next date for warm"       yes '^200 Warm \(next Wed 12-16\)$'  hit "$(pick pr-12)" POST /api/choose '{"id":"pr-12","move":"warm","next":"2026-12-16"}'
says "  ... and a reason for ice"             yes '^200 Ice: blocked on the vendor$'  hit "$(pick notes)" POST /api/choose '{"id":"notes","move":"ice","reason":"blocked on the vendor"}'

echo "serve: only this machine's own page may write"
# A cross-site form or a fetch with no preflight can only send a simple content type.
says "a write that is not JSON is refused"    yes '^415 '  hit '.error' POST /api/tick '{"id":"pr-12"}' text/plain
says "  ... and nothing is ticked"            yes '^200 0 of 5$'  hit '"\(.done) of \(.total)"' GET /api/show
# status <curl args...>: the status code alone
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
says "a request naming another host is refused" yes '^403$'  status -H "Host: rebind.example:${URL##*:}" "$URL/api/show"

echo "serve: a bad request gets one line back"
says "a body that is not a JSON object is a 400" yes '^400 send a JSON object with a string "id"$'  hit '.error' POST /api/tick '{"id":'
says "an unknown route is a 404"             yes '^404 no route GET /nope$'  hit '.error' GET /nope
says "a GET on a write route is a 405"      yes '^405 /api/tick takes POST$'  hit '.error' GET /api/tick
says "a write to an unknown route is a 404" yes '^404 no route POST /api/nope$'  hit '.error' POST /api/nope '{"id":"pr-12"}'
says "a non-string next date is refused, not a crash" yes '^409 '  hit '.error' POST /api/choose '{"id":"pr-12","move":"warm","next":5}'
cp "$SERVE_DIR/today.md" "$WORK/today.good"
printf '%s\n' '<!-- todo v1 date:2026-12-07 -->' '## Someday' '- Read the docs (~5m)' >"$SERVE_DIR/today.md"
says "a list todo.py cannot read is a 500 with its line" yes '^500 unknown section "Someday"$'  hit '.error' GET /api/show
cp "$WORK/today.good" "$SERVE_DIR/today.md"
says "a taken port is one line and exit 1"  yes "^exit=1 todo: port ${URL##*:} is taken; set TODO_PORT or pass --port\$"  \
  sh -c 'err="$(python3 "$0" --port "$1" 2>&1 </dev/null >/dev/null)"; echo "exit=$? $err"' "$HERE/../serve.py" "${URL##*:}"
says "requests leave its log quiet (the page polls)" no '.'  cat "$WORK/serve.err"

echo
if [ "$fail" -eq 0 ]; then grn "$pass passed, 0 failed"; else red "$pass passed, $fail FAILED"; fi
[ "$fail" -eq 0 ] || exit 1
