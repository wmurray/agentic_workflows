# todo

The daily to-do list behind `/daily --unattended` and `/eod --unattended`. The morning run
writes today's list. A display shows it as checkboxes and records ticks. The evening run
reads the ticks, proposes where each unfinished item should go, and wipes the list. The
next morning run files only the moves someone clicked.

```
todo.py write [DRAFT]          # write today's list from a draft (stdin or a file)
todo.py show                   # the list, ticks, proposals and today's move buttons as JSON
todo.py tick ID [--undo]       # record a tick
todo.py meeting ID missed|attended   # mark a meeting you missed, or clear the mark
todo.py propose [MOVES]        # /eod's proposed moves for items nobody ticked (JSON, stdin or a file)
todo.py choose ID MOVE [--next YYYY-MM-DD] [--reason TEXT]   # a click on a proposed move
todo.py wipe [--force]         # move the list and its ticks to archive/<day>/; proposals stay
todo.py archive                # move an earlier day's list and sidecar to archive/<day>/
todo.py apply --backlog PATH   # file every clicked move into the backlog
todo.py promote --backlog PATH # pull due Scheduled items, spawn due Recurring ones (JSON)
todo.py note-put SRC DEST      # replace a daily note atomically, never losing a line
todo.py dropped                # the work dropped in the last 14 days (JSON)
todo.py match TEXT...          # the day each item's work was dropped, or null (JSON)
todo.py match --file PATH      # the same for each item line of a file, such as a draft list

run-unattended.sh daily|eod    # run /daily or /eod headless, for a schedule
serve.py [--port N]            # the list as a page on 127.0.0.1

launchd/schedule.py render daily|eod        # print a filled LaunchAgent plist; installs nothing
launchd/schedule.py check daily|eod|PLIST   # say whether a scheduled run would start and sign in
```

Every command exits 0 on success. A refusal prints one line starting `todo:` and exits 1.

## Files

Three files under `$TODO_DIR` (default `~/.local/state/todo`) are the interface, and `archive/`
keeps earlier days' copies. They are local: never commit or sync them. They describe your
work, so only your user can read them: `todo.py` and the runner make the folder 0700 and new files
0600, whatever the umask. A file they replace keeps its mode, and a new note in the vault
gets the mode your umask gives. The page is another matter: any user of this Mac can reach
it (see [The page](#the-page)).

The folder was `~/.claude/todo` before. Claude Code refuses a `dontAsk` run's writes under any
folder named `.claude`, so an unattended run could not write its own scratch files there.
Nothing moves the old list for you. While `~/.claude/todo` holds a list (`today.md` or
`today.state.json`) and `~/.local/state/todo` holds none, the runner stops, and `todo.py` prints
one line after each success. Both say how to move it:
`mkdir -p ~/.local/state/todo && mv ~/.claude/todo/* ~/.local/state/todo/`.

| file | written by | holds |
|---|---|---|
| `today.md` | `write` | the list; moved to `archive/<day>/` by `wipe` and `archive` |
| `today.state.json` | every other command | ticks and proposed moves, keyed by item id |
| `archive/<day>/` | `wipe`, `archive` | an earlier day's `today.md` and sidecar, kept 14 days |
| `dropped.json` | `choose` | the work dropped in the last 14 days, for `/daily` to leave out |

`todo.py` is the only writer. Writes go through a temp file and a rename, and every write of
the sidecar or `dropped.json` holds an exclusive lock on `today.state.json.lock`, so a click
during a rewrite is not lost. A sidecar that is not one `todo.py` wrote, such as an empty file, is refused in one
line by every command; move it aside and the next write starts a new one.

### `today.md`

```markdown
<!-- todo v1 date:2026-12-10 -->
# To-do for Thursday, December 10

## Priorities
- [ ] Review [PR #123](https://example.com/pr/123) (~15m) <!-- id:review-pr-123 -->

## Meetings
- 9:30 AM Standup (~15m) <!-- id:9-30-am-standup -->

## Needs your hands
- [ ] Review [PR #123](https://example.com/pr/123) (~15m) <!-- id:review-pr-123 -->

## Agents can run in parallel

## Step-by-step order
- [ ] Review [PR #123](https://example.com/pr/123) (~15m) <!-- id:review-pr-123 -->

## Radar
- [ ] Tidy the release checklist (~30m) <!-- id:tidy-the-release-checklist -->
```

The first line names the list's day. The six sections always appear, in this order.
Priorities holds at most 3 items and Radar at most 2; the others hold any number.

Meetings holds the day's fixed times. Each one starts with its time, as `9:30 AM` or
`14:00`, and its estimate is how long it runs. A meeting has no tick box: `tick` refuses
one, and meetings stay out of the counts, the moves `propose` wants, the check `wipe` makes
and `archive`'s lists. `wipe` still moves them to the archive with the rest of the list.
`show` sorts them by time, gives each its `time` and `ends` as 24-hour `HH:MM`, and gives
every section a `ticks` flag, false for Meetings.

Every meeting counts as attended. `meeting ID missed` marks the one you skipped, and
`meeting ID attended` clears the mark. It takes only an item under Meetings. An unattended
run (`TODO_RUN` set) may not mark or clear one, since only you know whether you went.
`show` gives each meeting a `status`, `"attended"` or `"missed"`. A mark changes no count
and no proposal, and `wipe` does not wait on it. `/eod --unattended` writes the day's
meetings into the note from it, each as attended or missed.

A draft is the same shape without the header, the title or the markers. `write` refuses a
draft with no items, text before the first section heading, an unknown section, a line
that is not a list item, an item with no estimate written as `(~15m)` or `(~2h)` at its
end, a vague time ("a bit", "some time"), a due or by date that is not a real date, one id
on two items with different text, too many items in a capped section, a meeting that does
not start with its time, or a meeting's id under another section too.

An item's id is the first five words of its text, in letters a to z and digits, without
link URLs, the estimate or a `(due: ...)` or `(by: ...)` date, so a re-dated item keeps its
id. Its text, as `write` compares it, leaves out bold and code marks and keeps each link's
address, so links to PR #12 in two repos are two items. A plain `Review PR #12` is the same
item as the one linked `Review [PR #12](url)`, and its own item when two linked items have
those words. Adding, removing or changing a link drops the item's tick. An item with no
such words, such as one in another script, gets `item-` and a hash of its text. An item repeated in several sections has one id, so one tick covers every copy.
When `write` replaces a list, an item whose text is unchanged keeps its id. Two different
items whose ids would match, such as `Fix the C++ build` and `Fix the C# build`, each get a
short hash of their text added to the id; an item already on the list keeps its id.
A draft can pin an id with its own `<!-- id:... -->` marker. An item, a reason or a next
date with a line break or another control character is refused, and so is one with text
Obsidian would run or load once it reaches the backlog (see
[Writing daily notes](#writing-daily-notes)). Bidirectional and
zero-width characters are not control characters and pass, so an item can look different
from its text.

The checkboxes in `today.md` are always blank. Ticks live in the sidecar, each with a hash
of the item's text: a tick holds only while the item's text, less its estimate and date
tags, is the one ticked. A reworded item, or a new item that pins an old id, shows
unticked, and `write` drops the ticks of items no longer on the list. A tick saved with no
hash marks nothing. The hash covers each link's address, which it once left out, so an item
with a link that was ticked before that change shows unticked once and needs a new tick.

### Due and by dates

An item may carry `(due: YYYY-MM-DD)` or `(by: YYYY-MM-DD)` before its estimate. `due` is
a hard deadline, and nothing in the proposed-moves flow sets one. `by` is the soft target
that `week` and `nextweek` set: the last working day of that week.

`show` gives each row `due`, `by` and a `when` label, and leaves the tag out of the row's
`text`. A by-item always reads `by Fri 12-11`, even on that day; a hard-due item reads
`due today` or `due Fri 12-11`. Within each section but Step-by-step order, items due by
today go first. The other dated items swap among the places they hold: hard-due by date,
then by-items by date. Undated items, and the whole Step-by-step order, keep the order
`/daily` wrote.

### `today.state.json`

```json
{
  "version": 1,
  "date": "2026-12-10",
  "ticks": {"review-pr-123": {"at": "2026-12-10T11:02:40", "hash": "5f0c8e2a9b17", "source": "hand"}},
  "marks": {"2-00-pm-planning": {"status": "missed", "at": "2026-12-10T15:20:05", "hash": "0d6b41c3e8a2"}},
  "proposals": [
    {
      "id": "tidy-the-docs",
      "text": "Tidy the docs (~30m)",
      "move": "warm",
      "date": "2026-12-14",
      "by": null,
      "reason": null,
      "proposed_on": "2026-12-10",
      "earlier": ["2026-12-09"],
      "choice": null
    }
  ]
}
```

`choice` is null until someone clicks, then `{move, date, by, reason, click}`, where
`click` names the click so `apply` files it once. A new `propose` replaces an item's
unclicked proposals with the same text (ignoring case, spacing, the estimate and any due
or by date) and keeps their days in `earlier`. An id alone replaces nothing, since a list
written on another day can give other work the same id. Other proposals stay, and `show`
puts those for the same work on one card (see
[Same work in other words](#same-work-in-other-words)). A clicked proposal is never replaced:
a new proposal with its text takes its `click` instead, along with any backlog line an
interrupted `apply` saved for it.

A tick's `source` is `hand` for a tick from a display and `run` for one made with
`TODO_RUN` set, by an unattended run. A run's tick never replaces a hand tick. `show` gives
each row `done` and `ticked` (`"hand"`, `"run"` or null), and counts both ticks in `done`
and only hand ticks in `confirmed`.

`marks` holds only missed meetings, since attended is the default and stores nothing. A
mark carries the same hash of the meeting's text as a tick, so a reworded meeting loses its
mark. `wipe` and `archive` move the marks to `archive/<day>/` with the list and start the
next day with none. A sidecar from before marks reads as every meeting attended.

`show` also prints `offers`: the move buttons for the day it runs, each with its label and
the dates it would file, such as
`{"move": "week", "label": "This week (by Fri 12-11)", "date": "2026-12-11", "by": "2026-12-11"}`.
A display draws its buttons from it rather than reckoning dates itself. Each proposal, and
each choice, also carries a `label`: the words a display shows for it, such as
`Warm (next Mon 12-14)` or `Ice: waiting on review`. A proposal's `text` leaves out its date
tags, as a row's does.

## Lifecycle

1. Morning: before claude starts, the runner calls `archive`. It moves an earlier day's
   `today.md` and sidecar to `archive/<day>/`, starts the sidecar on today with no ticks,
   and keeps the proposals. It prints, as `unread_ticks`, the items a person ticked on that
   list, which `/eod` never read when it did not run (say the lid was shut), and the run
   adds them to "Yesterday, I". It prints apart, as `run_ticks`, the items only an `/eod`
   run ticked before it failed: nobody confirmed them, so the run plans them again. It
   prints as `unticked` the items outside the Radar and Meetings that nobody ticked or
   gave a move, and the run plans those again too. After an `/eod` that wiped the list there are none. It
   also prints `list`, whether that day had a list. With `--keep`, as the runner calls it,
   it keeps that report in `run/daily-last-list.json` until a daily run succeeds, with
   today's list and note written, so a retry after a failure still gets the ticks. A retry
   on a later day adds that day's report to the kept one when the failed run wrote no list.
   When it wrote one, that list planned the kept items again, so its report replaces the
   kept one. `archive` deletes folders
   dated more than 13 days ago. Then `/daily --unattended` runs `apply`, which files each
   click once and drops the proposals that click chose. Unclicked proposals stay and show again. Then
   it runs `promote`, which removes the Scheduled items dated today or earlier, sets the
   `(last:)` date of each Recurring item due today, and prints those items as JSON for the
   plan. It then writes the new list.
2. Day: a display (such as [the page](#the-page)) shows `today.md` with the ticks from the
   sidecar and calls `tick`. It shows the proposals with a button per move and calls
   `choose`.
3. Evening: `/eod --unattended` reads `show`, ticks items the evidence shows done, and
   proposes one move for every item outside the Radar and Meetings that a person did not
   tick: `drop` for those it ticked itself. Radar items already live in the backlog and
   meetings take no tick, so neither needs one. It then runs `wipe`, which refuses while an
   item outside the Radar and Meetings that no person ticked has no move proposed on the
   list's day, unless given `--force`. So the run's
   ticks are possible and show as done, but an item leaves the plan only by a click: its
   tick, or its proposed move the next day. `wipe` then moves the list and the sidecar's
   ticks to `archive/<day>/`, as `archive` does. A second list the same day goes to
   `archive/<day>-2/`, and so on, so no list is archived over another.

Nothing is filed until someone clicks. `apply` saves each clicked move's backlog line in
the sidecar first, then writes the backlog whole or not at all, then drops the filed
proposals. A line already in the backlog is not filed again, so an `apply` run again after
a failure at any step files each move once, and two clicks that make one line file it
once. A line with text Obsidian would act on (see
[What note-put refuses and why](#what-note-put-refuses-and-why)) is not filed: `apply`
prints it as `skipped` and the move goes back to unclicked, so it shows again, with why,
until the next click. A line counts as inside an HTML block, such as a comment or `<pre>`,
only where that block is still open.

`promote` removes only the Scheduled lines it prints and changes only the `(last:)` dates
of the Recurring lines it prints. A due Scheduled line with indented lines under it,
even past a blank line, stays, since removing it would move them under the line above;
`promote` prints it under `held`, and `/daily` adds a line under Needs your hands to move
it by hand. It keeps what it pulled in the sidecar before writing, until the same run
writes a list, so a `promote` after a failed run, the same day or a later one, prints those
items again. A list dates them to its own day, so a later run that day, which writes that
list again, gets them too. The runner gives each run a `TODO_RUN_ID`; without one, a list
written the day of the `promote` plans what it pulled.

## Same work in other words

`/daily` and `/eod` word an item afresh each day, so the same work can be proposed as
"Fix the failing CI on draft #52" one day and "Fix CI on draft #52" the next. `todo.py`
compares two items by their link targets, the `(url)` of each markdown link, and their
other words: lowercased, split on spaces with punctuation trimmed from each end, leaving
out the links (labels too), the estimate, any due or by date and the filler words
`the a an of on to for and in with is at by`. Overlap is the words both share over the
words either has. Two items are the same work when they:

- share a link target and overlap by 0.5 or more (`LINKED_OVERLAP`), however many links
  they share, since an epic or a spec can head many different PRs, or
- have no links at all, have words, and overlap by 0.7 or more (`UNLINKED_OVERLAP`).

A link target is compared with its scheme and host lowercased and without a `#fragment` or
a trailing slash, and a link with an empty target is no link. An item with a link and one
without are never the same work. The two constants sit together in `todo.py`.

`show` gives proposals with the same text or for the same work as one card: the newest
proposal, with `also_proposed`, the other days the work was proposed, oldest first. Two
proposals stay on separate cards when they carry different clicks, when one list proposed
both, as they are different items on it, or when they share an id but not the work. A
proposal made after a click with the text of one the click chose takes that click, so it
joins the card and `apply` files the card once. One in other words never joins a clicked
card, so it shows unclicked. A card's `id` is its newest proposal's id, with a 4-character
digest of that proposal's day and text added when two cards would share it, longer when
two digests would match. A click changes neither, so a card keeps its id when clicked, and
`choose` takes that id. `choose` sets one click on every proposal on the card.
`apply` files each click once, in the newest wording it chose, then drops only the
proposals that click chose. Grouping decides what shows, never what is deleted. `wipe` counts only proposals made on the list's own day, so a
proposal from another day for the same work does not let it drop an item.

A click on `drop` also writes the work to `dropped.json`, one entry per wording on the
card: `{text, links, words, day, expires}`, where `expires` is 14 days (`DROP_DAYS`) after
the click. A drop counts while today is before `expires`, and another click on the card
forgets it. `dropped` prints the drops still counted. `match` prints, for each item, the
`dropped_on` day of a counted drop of the same work, or null. `/daily --unattended` runs
both before it plans, leaves out each item that matches, and names it in the note as
`skipped: dropped on <day>`. It does not check what `promote` pulled from the backlog: a
click or the user put that there, so a drop never skips it. `write` reads no drops, so a
list written by hand keeps a dropped item. The matching has a limit: it sees links and words, not what happened since,
so an item that still matches stays dropped for the 14 days even after its PR gets a new
push. A `dropped.json` that is not a list of drops is refused in one line, as a bad sidecar is,
and so is every click while it is there: each drop needs `text` as a string, `links`
and `words` as lists of strings, and `day` and `expires` as YYYY-MM-DD with `expires` at
most 14 days after `day`.
`choose` saves the click before it writes the drop.

## Moves

| move | button | backlog section (heading contains) | line written |
|---|---|---|---|
| `tomorrow` | Tomorrow (Fri 12-11), or Mon 12-14 | `Scheduled` | `- [ ] [<next working day>] <text>` |
| `week` | This week (by Fri 12-11) | `Scheduled` | `- [ ] [<next working day>] <text> (by: <week's last working day>)` |
| `today` | Today | `Scheduled` | `- [ ] [<today>] <text>` |
| `nextweek` | Next week (by Fri 12-18) | `Scheduled` | `- [ ] [<next week's first working day>] <text> (by: <its last working day>)` |
| `warm` | Warm | `Warm` | `- [ ] <text> (since: <today>) (next: <date>)` |
| `ice` | Ice | `On ice` | `- [ ] <text> — parked: <reason>` |
| `drop` | Drop | none | nothing |

The `tomorrow` button says Tomorrow only when the next working day is the next calendar
day; on a Friday it reads `Mon 12-14`. A proposed or chosen `tomorrow` or `today` is named
the same way on the day it shows: `Today`, `Tomorrow (Tue 12-15)`, or the date alone.

Working days are Monday to Friday, less the dates in `$TODO_HOLIDAYS` (default
`$TODO_DIR/holidays.txt`: one `YYYY-MM-DD` per line, `#` starts a comment). With no file,
only weekends are off.

`week` means done by the last working day of the current week: Friday, or the working day
before a Friday holiday. Clicked on a Thursday, it surfaces Friday, by Friday. On the
week's last working day it is not offered; `today` and `nextweek` take its place. A day
that falls after the week's last working day, such as a Saturday, offers `nextweek` but not
`today`.

`propose` and `choose` refuse a dated move that the day does not offer. A click works out
its dates from the day of the click, and `/eod`'s proposals from the list's day. `show`
gives a dated proposal the dates and label of its move's button on the day it runs, so a
`tomorrow` proposed on Thursday reads `Mon 12-14` on Friday, the date a click on
it files. A move the day does not offer shows as the one in its place: `week` and
`nextweek` for each other, and `tomorrow` for `today`. `warm`, `ice` and `drop` show as
proposed. The
estimate and any old `(by: ...)` are dropped from the filed text; a `(due: ...)` stays.
`warm` needs a `next` date and `ice` a `reason`; a click on the proposed move reuses the
proposed ones. The `ice` line uses the dash that backlog's existing On-ice lines use.

## The page

`serve.py` serves the list as one page on 127.0.0.1, at port `$TODO_PORT` (default 7341).
It needs only the Python standard library, and the page needs no build step.

```bash
python3 lib/todo/serve.py
```

To open it as a window of its own, with no tabs or address bar:

```bash
open -na "Google Chrome" --args --app=http://127.0.0.1:7341/ --window-size=500,900
```

The page shows the list's day, the count of items you ticked, each section that has items,
and the proposed moves with a button per offer. An item only a run ticked shows with a clear
box and a "run ticked: confirm" chip, and a click confirms it. A meeting shows with no box,
and dims once it ends. Pointing at a meeting shows a Missed button; a missed meeting reads
struck through with a "Missed" chip and an Undo. A button for a Warm or Ice that was not proposed
asks for what the move needs first: a date or a reason. A click on the proposed Warm or Ice
reuses its date or reason. The page reloads the list every 5 seconds and when its window
gains focus.

| route | does |
|---|---|
| `GET /` | the page |
| `GET /api/show` | `todo.py show` |
| `POST /api/tick` `{"id", "undo"?}` | `todo.py tick`, then answers with the new `show` |
| `POST /api/choose` `{"id", "move", "next"?, "reason"?}` | `todo.py choose`, then answers with the new `show` |
| `POST /api/meeting` `{"id", "status"}` | `todo.py meeting`, then answers with the new `show` |

Every read and write runs `todo.py`, so the server holds no state and writes no file
itself. A refusal from `todo.py` comes back as a 409 whose `error` is its line without the
`todo:`. A `todo.py` that fails any other way is a 500 that says so in one line; its
traceback stays off the page. A malformed body, an `undo` that is not `true` or `false`, a
NUL in a field, or a Content-Length that is not 0 or more is a 400, and a `todo.py` that
does not answer in 10 seconds is a 503.

A link shows only its label, with its host in the tooltip, since a label can name one site
and link to another.

The server listens on 127.0.0.1 only. That keeps other machines out, not other users of
this Mac: it has no per-user token, so anyone signed in to the Mac, and any process they
run, can read the list and tick or choose at its port. It answers 403 to a request whose `Host` is not
`127.0.0.1` or `localhost` at its port, in any case, so a page elsewhere cannot point its own name here,
and 415 to a write that is not `application/json`, the only kind another site could send
without a CORS preflight. It grants no preflight. The page's content policy lets it fetch
only from its own server and lets no other site frame it.

## The panel

[`apps/todo-panel/`](../../apps/todo-panel/README.md) is a menu-bar app that shows the
same list in a floating panel, with a "7 left" badge. Like the page, it reads and writes
only by running `todo.py`. A row's tooltip names the hosts its links go to. A meeting row
shows its Missed button while the pointer is over it, and VoiceOver offers it as an action.

## Writing daily notes

`note-put SRC DEST` replaces a note in one rename. It refuses when the new text drops or
changes a line the note already has, in order. A checkbox may change state, and blank
lines and empty template bullets (`-` or `- [ ]`) may go. So a run can fill and tick but
never erase what someone wrote. It refuses to replace a symlink, and to read or write
anything in a `.obsidian` folder, where the vault's plugins keep their settings and keys.

### What note-put refuses and why

Obsidian and its plugins act on some text when they show a note: they fetch images, run
queries and scripts, and hide lines inside comments. A run drafts its note from PR titles,
tickets and earlier notes, which other people write, so `note-put` refuses a new line that
holds any of it. That means `<!--`, `-->` or `%%`, which could hide the lines around them;
an inline Dataview query (`$=`, or `=` after a backtick or at the start of a line, with any
whitespace between); a `dataview`, `dataviewjs`, `base`, `js` or
`javascript` fence; a Templater tag (`<%`); an embed or image in any form (`![`); raw HTML,
which is `<` followed by a letter, `!`, `?` or `/`; an HTML entity; and a link reference
definition. A line added inside a block Obsidian would run is refused too, in a callout or
a list as well, except the two Dataview blocks `daily.md`'s template puts in each new note,
exactly as written there. A note with a line break other than LF is refused. The refusal
names each such line and, where there is one, the rewrite that passes. `write`, `propose`
and `apply` hold items, reasons and backlog lines to the same rules, since those reach
notes and the backlog. This is a denylist, so it is best effort. The settings that close
these paths for good are Obsidian's: turn off Dataview's inline queries and JavaScript
queries, and Templater's trigger on new files.

Known limits:

- `<T>`, `<Enter>` and other words in angle brackets read as tags, so they are refused
  outside a code span. The message says to write them without the angle brackets.
- `-->` written as an arrow is refused, since it closes a comment.
- A code span holds only text on a line whose text outside its spans has no brackets
  except simple links, and no `$`, `|`, `\` or tags. On any other line, `<` and `&` in a
  span count as if outside it.
- `=` after a backtick or at the start of a line is refused even as plain text, as in
  `` `x` = y ``. Dataview runs any code that starts with `=`, in a span or a code block, and
  the check does not guess how backticks pair. The message says to put a word between the
  backtick and `=`. `==` passes, for highlights and setext headings.
- A fence in a quote inside a list item (``- > ```dataview``) is not tracked as a block, so
  a line added inside one the note already has is not refused. A new line like that is.
- Each new line is checked alone, so a new line that ends in an open backtick, put just
  above a line already in the note that starts with `=`, can make an inline query of the
  two.

`TODO_WRITE_ROOT`, when set, fences `note-put`, `apply` and `promote` to one folder. The runner sets
it to the vault, so a run with a temp vault cannot reach a real one.

The runner also sets four tighter fences, since a run follows text it reads. `TODO_RUN` is
the mode: the run may use only that mode's subcommands (daily: `write`, `note-put`,
`apply`, `promote`, `dropped` and `match`; eod: `show`, `tick`, `note-put`, `propose` and
`wipe`), and never `--undo` or `--force`. `TODO_SCRATCH` is the scratch folder: `write`,
`propose` and `note-put` read a draft only from a file inside it, never stdin, and `match`
takes items only from such a file, so a title from the review queue never sits in a shell
command. `TODO_NOTE` is today's note, the only file `note-put` writes. `TODO_BACKLOG` is the backlog, the only file `apply` and `promote`
write; neither replaces a symlink. So a run
cannot click its own proposals, copy a file from elsewhere into the vault, or write over
another note.

## Running headless

`run-unattended.sh daily|eod` runs the command file as a `claude -p` prompt with
`--unattended` as its argument. It passes this run's paths and dates in the system
prompt, so the model's commands match exact allow rules. The last list's report, whose
texts a run drafted, goes at the end of the prompt, marked as untrusted data. The command's "Unattended mode"
section says how the steps change, and a command without one fails the run before claude
starts. The run clears its scratch folder first, subfolders included.

The run uses `--permission-mode dontAsk`, which denies any tool call not on the list
without asking, and loads no user settings and no MCP servers. Its allow list is:

- Read in the vault's `Daily Notes` folder and in the run's scratch folder
  (`$TODO_DIR/run/<mode>`, also the working directory); daily also reads the backlog file
- Write and Edit in the scratch folder; no rule edits the backlog, which only `apply` and
  `promote` change
- Bash for the mode's `todo.py` subcommands (daily: `write`, `note-put`, `apply`,
  `promote`, `dropped` and `match --file`; eod:
  `show`, `tick`, `note-put`, `propose` and `wipe`), the exact gather command line, and
  `vault-sync.sh pull`; `push` only for eod with `EOD_UNATTENDED_PUSH=1`

A rule with no `*` matches only that exact command, so `show` and `wipe` take no
arguments and the gatherer takes no other repos. Claude Code checks each part of a command
on its own, so a `;`, `&&`, pipe, newline, redirect, command substitution or leading
`VAR=` cannot ride an allowed command. `TODO_LIVE=1 lib/todo/test/smoke.sh` checks these
rules against one real `claude -p` run in a temp vault.

The model ends its reply with `UNATTENDED: ok <summary>` or `UNATTENDED: fail <reason>`.
The runner prints that summary and exits 0, or prints one line and exits 1. It also
checks the files themselves: daily must leave a list for today, and eod must leave none.

Each run appends claude's full reply and one timestamped outcome line to
`~/Library/Logs/todo/<day>-<mode>.log` (`TODO_LOG_DIR` overrides the folder), so a run that
fails before claude starts is logged too. Console.app lists `~/Library/Logs` in its sidebar.
A run deletes the logs dated more than 13 days before its own, which keeps 14 days.

`VAULT` is required: unset, or still the template's `<your-vault>` placeholder, the run
fails before it starts claude. So is `JIRA_BASE_URL`, the address ticket links start
with. `TODO_TIMEOUT` (whole seconds, default 1200) stops claude and every command it
started, and the run fails. A TERM, INT or HUP sent to the runner stops them the same
way. `TODO_MODEL`, when set, goes to claude as `--model`; unset, claude picks.
`TODO_NOT_BEFORE=HH:MM` (00:00 to 23:59) makes a run that starts earlier in the day exit 0 and do nothing
(see Scheduling). So does a run on a date listed in `$TODO_HOLIDAYS` (see [Moves](#moves)). One run goes at a time: a run that starts while another holds
`run/lock` waits `TODO_LOCK_WAIT` seconds (default 60), then exits 0 with a skip line.

A scheduled run signs in with the claude.ai login in your login keychain. A job reads no
shell profile and `schedule.py render` copies no secret, so a `CLAUDE_CODE_OAUTH_TOKEN` or
`ANTHROPIC_API_KEY` set in your shell does not reach it. A claude.ai login ends on a date
`claude auth status --text` shows, and a run that nobody watches cannot sign in again.
`schedule.py check` says which sign-in a job would use and warns before it ends.

## Scheduling

`launchd/` holds two LaunchAgent templates. `local.todo.daily.plist` runs
`run-unattended.sh daily` at 08:30 Monday to Friday, and `local.todo.eod.plist` runs
`run-unattended.sh eod` at 17:30. As they stand they cannot run: their paths are
placeholders, and the runner refuses their vault. `launchd/schedule.py` fills them in and
checks them. It never installs, loads or starts a job.

`schedule.py render daily|eod` prints the filled plist. From your environment it sets:

- the path of this checkout's runner, so render from the checkout the job should use
- `VAULT`, which must be a folder
- `CLAUDE_BIN`, as the full path of the `claude` on your `PATH`
- `PATH`, as yours without relative entries, so the gatherer finds `gh`, `jira` and
  `icalBuddy`
- the time, from `TODO_DAILY_AT` or `TODO_EOD_AT` (`HH:MM`); the eod plist's
  `TODO_NOT_BEFORE` follows it
- each setting from the Config table, and each of the gatherer's (`SOURCE_DIR`, `REPOS`,
  `GH_TEAM`, `GIT_AUTHOR`, `JIRA_PROJECT`, `JIRA_EMAIL`), and `JIRA_BASE_URL`, that is
  set, since launchd reads no shell profile

It copies no secret, `JIRA_API_TOKEN` included, so the gatherer's Jira lists come back
empty unless the `jira` CLI finds its token another way. `check`'s `jira` line tests that.

`schedule.py check daily|eod|PLIST` runs no job. It builds the environment launchd gives
the job, from your environment or from an installed plist, and prints a line for each of:

| line | ok when |
|---|---|
| `runner` | the script the plist runs exists |
| `vault` | `VAULT` is a folder |
| `links` | `JIRA_BASE_URL` is set |
| `command` | `$TODO_COMMANDS_DIR/<mode>.md` has an "Unattended mode" section |
| `claude` | `CLAUDE_BIN` is found on the job's `PATH` |
| `sign-in` | `claude auth status`, run with that environment, says it is signed in |
| `jira` | `jira me`, run with that environment, finds jira's config and a token; otherwise it warns, never fails |

`sign-in` names the method claude reports and when a claude.ai login ends. It warns when that is
less than 7 days off, since the login can end up to 3 days before the date shown. It
fails when `claude auth status` gives no answer in 60 seconds or no JSON. `jira`
runs `jira me`, which reads jira's own config and contacts no server, and prints none
of its answer. It shows that jira finds a token without `JIRA_API_TOKEN`, the one thing
launchd changes, but not that Jira accepts the token. It only warns, since the gatherer
carries on without Jira. When it warns, check by hand where `jira` reads its token (its
config, `~/.netrc` or the keychain), then run `check` again.
Check exits 1 when any line says `fail`. A plist whose `ProgramArguments` name no runner
or mode fails those lines, and a file that is not a plist, or not a job, fails in one line.

The plist names your vault, Jira site and Jira email, so save it readable only by you.
`render` prints the command that does on stderr; the install lines below use it.

Install a job (from the checkout's root):

```sh
lib/todo/launchd/schedule.py check daily && (umask 077 && lib/todo/launchd/schedule.py render daily >~/Library/LaunchAgents/local.todo.daily.plist) && chmod 600 ~/Library/LaunchAgents/local.todo.daily.plist && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.todo.daily.plist
lib/todo/launchd/schedule.py check eod && (umask 077 && lib/todo/launchd/schedule.py render eod >~/Library/LaunchAgents/local.todo.eod.plist) && chmod 600 ~/Library/LaunchAgents/local.todo.eod.plist && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.todo.eod.plist
```

Uninstall a job:

```sh
launchctl bootout gui/$(id -u)/local.todo.daily && rm ~/Library/LaunchAgents/local.todo.daily.plist
launchctl bootout gui/$(id -u)/local.todo.eod && rm ~/Library/LaunchAgents/local.todo.eod.plist
```

launchd reads a plist only when it loads it, so to change a time or a setting, uninstall
the job and install it again. `schedule.py check ~/Library/LaunchAgents/local.todo.daily.plist`
checks the installed file. `launchctl kickstart gui/$(id -u)/local.todo.daily` starts a
run now; an eod run started before its time skips.

The jobs load only in a logged-in session (`LimitLoadToSessionType` `Aqua`), where the
login keychain is open. launchd starts a job missed while the Mac slept once it wakes,
and skips one missed while the Mac was off. The eod plist's `TODO_NOT_BEFORE` stops an eod
run that launchd starts the next morning from wiping that morning's list. The next daily
run then archives the unread list and adds its ticks to "Yesterday, I" (see
[Lifecycle](#lifecycle)). A wake after both times starts the daily and eod together: the
run lock lets one through and the other skips. The runner writes its own log, so the
plists set no `StandardOutPath`.

## Config

| env | default | used by |
|---|---|---|
| `TODO_DIR` | `~/.local/state/todo` | both, and the panel |
| `TODO_LOG_DIR` | `~/Library/Logs/todo` | runner; `schedule.py` copies it |
| `TODO_TODAY` | the system date | both; pins the day for tests |
| `TODO_HOLIDAYS` | `$TODO_DIR/holidays.txt` | `todo.py`, where missing means weekends only; runner, which skips a listed day |
| `TODO_WRITE_ROOT` | unset (runner: `$VAULT`) | `todo.py` |
| `TODO_SCRATCH`, `TODO_NOTE`, `TODO_BACKLOG` | unset (runner: the run's scratch folder, today's note, the backlog) | `todo.py` |
| `TODO_PORT` | `7341` | `serve.py`; `--port` overrides it, and `0` takes any free port |
| `VAULT` | required | runner, `schedule.py` |
| `JIRA_BASE_URL` | required | runner, for ticket links; `schedule.py` copies it |
| `BACKLOG_FILE` | `$VAULT/Areas/Engineering Process/Task Backlog.md` | runner |
| `TODO_GATHER` | `../workspace-context.sh` | runner |
| `VAULT_SYNC` | `../vault-sync.sh`, which this repo does not ship yet; the pull and push are skipped when it is missing | runner |
| `TODO_COMMANDS_DIR` | `~/.claude/commands` | runner |
| `CLAUDE_BIN` | `claude` | runner; `schedule.py` writes its full path |
| `TODO_MODEL` | unset, so claude picks | runner, as `--model` |
| `TODO_TIMEOUT` | `1200` | runner; whole seconds |
| `TODO_NOT_BEFORE` | unset | runner; `HH:MM`, set by the eod plist |
| `TODO_LOCK_WAIT` | `60` | runner; whole seconds a run waits for another to finish |
| `TODO_DAILY_AT` | `08:30` | `schedule.py render daily` |
| `TODO_EOD_AT` | `17:30` | `schedule.py render eod` |
| `EOD_UNATTENDED_PUSH` | `0` | runner; `1` lets eod push the vault |

## Tests

`test/smoke.sh` runs every command against temp folders and fixtures, the runner and
`schedule.py` against stub `claude`s and a stub `jira`, and the page server's routes
against a server it starts on a free port and stops. It needs no network beyond 127.0.0.1
and no credentials.
