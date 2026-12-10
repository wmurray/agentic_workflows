# todo

The daily to-do list behind `/daily --unattended` and `/eod --unattended`. The morning run
writes today's list. A display shows it as checkboxes and records ticks. The evening run
reads the ticks, proposes where each unfinished item should go, and wipes the list. The
next morning run files only the moves someone clicked.

```
todo.py write [DRAFT]          # write today's list from a draft (stdin or a file)
todo.py show                   # the list, ticks, proposals and today's move buttons as JSON
todo.py tick ID [--undo]       # record a tick
todo.py propose [MOVES]        # /eod's proposed moves for unticked items (JSON, stdin or a file)
todo.py choose ID MOVE [--next YYYY-MM-DD] [--reason TEXT]   # a click on a proposed move
todo.py wipe                   # delete the list and its ticks; proposals stay
todo.py apply --backlog PATH   # file every clicked move into the backlog
todo.py note-put SRC DEST      # replace a daily note atomically, never losing a line

run-unattended.sh daily|eod    # run /daily or /eod headless, for a schedule
serve.py [--port N]            # the list as a page on 127.0.0.1
```

Every command exits 0 on success. A refusal prints one line starting `todo:` and exits 1.

## Files

Two files under `$TODO_DIR` (default `~/.claude/todo`) are the interface. They are local:
never commit or sync them.

| file | written by | holds |
|---|---|---|
| `today.md` | `write` | the list; deleted by `wipe` |
| `today.state.json` | every other command | ticks and proposed moves, keyed by item id |

`todo.py` is the only writer. Writes go through a temp file and a rename, and every sidecar
write holds an exclusive lock on `today.state.json.lock`, so a click during a rewrite is not
lost.

### `today.md`

```markdown
<!-- todo v1 date:2026-12-10 -->
# To-do for Thursday, December 10

## Priorities
- [ ] Review [PR #123](https://example.com/pr/123) (~15m) <!-- id:review-pr-123 -->

## Needs your hands
- [ ] Review [PR #123](https://example.com/pr/123) (~15m) <!-- id:review-pr-123 -->

## Agents can run in parallel

## Step-by-step order
- [ ] Review [PR #123](https://example.com/pr/123) (~15m) <!-- id:review-pr-123 -->

## Radar
- [ ] Tidy the release checklist (~30m) <!-- id:tidy-the-release-checklist -->
```

The first line names the list's day. The five sections always appear, in this order.
Priorities holds at most 3 items and Radar at most 2; the others hold any number.

A draft is the same shape without the header, the title or the markers. `write` refuses a
draft with an unknown section, a line that is not a list item, an item with no estimate
written as `(~15m)` or `(~2h)` at its end, a vague time ("a bit", "some time"), or too many
items in a capped section.

An item's id is the first five words of its text, without link URLs, the estimate or a
`(due: ...)` or `(by: ...)` date, so a re-dated item keeps its id. An
item repeated in several sections has one id, so one tick covers every copy. When `write`
replaces a list, an item whose words are unchanged keeps its id and so its tick. A draft
can pin an id with its own `<!-- id:... -->` marker.

The checkboxes in `today.md` are always blank. Ticks live in the sidecar.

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
  "ticks": {"review-pr-123": "2026-12-10T11:02:40"},
  "proposals": [
    {
      "id": "tidy-the-docs",
      "text": "Tidy the docs (~30m)",
      "move": "warm",
      "date": "2026-12-14",
      "by": null,
      "reason": null,
      "proposed_on": "2026-12-10",
      "choice": null
    }
  ]
}
```

`choice` is null until someone clicks, then `{move, date, by, reason}`.

`show` also prints `offers`: the move buttons for the day it runs, each with its label and
the dates it would file, such as
`{"move": "week", "label": "This week (by Fri 12-11)", "date": "2026-12-11", "by": "2026-12-11"}`.
A display draws its buttons from it rather than reckoning dates itself. Each proposal, and
each choice, also carries a `label`: the words a display shows for it, such as
`Warm (next Mon 12-14)` or `Ice: waiting on review`. A proposal's `text` leaves out its date
tags, as a row's does.

## Lifecycle

1. Morning: `/daily --unattended` runs `apply`, which files each clicked move and drops
   those proposals. Unclicked proposals stay and show again. It then writes the new list.
   On a new day `write` clears the previous day's ticks.
2. Day: a display (such as [the page](#the-page)) shows `today.md` with the ticks from the
   sidecar and calls `tick`. It shows the proposals with a button per move and calls
   `choose`.
3. Evening: `/eod --unattended` reads `show`, ticks items the evidence shows done, and
   proposes one move for every unticked item outside the Radar. Radar items already live
   in the backlog, so they need none. It then runs `wipe`.

Nothing is filed until someone clicks. `apply` writes the backlog whole or not at all,
before it forgets the proposals, so a failure files nothing twice.

## Moves

| move | button | backlog section (heading contains) | line written |
|---|---|---|---|
| `tomorrow` | Tomorrow (Fri 12-11) | `Scheduled` | `- [ ] [<next working day>] <text>` |
| `week` | This week (by Fri 12-11) | `Scheduled` | `- [ ] [<next working day>] <text> (by: <week's last working day>)` |
| `today` | Today | `Scheduled` | `- [ ] [<today>] <text>` |
| `nextweek` | Next week (by Fri 12-18) | `Scheduled` | `- [ ] [<next week's first working day>] <text> (by: <its last working day>)` |
| `warm` | Warm | `Warm` | `- [ ] <text> (since: <today>) (next: <date>)` |
| `ice` | Ice | `On ice` | `- [ ] <text> — parked: <reason>` |
| `drop` | Drop | none | nothing |

Working days are Monday to Friday, less the dates in `$TODO_HOLIDAYS` (default
`$TODO_DIR/holidays.txt`: one `YYYY-MM-DD` per line, `#` starts a comment). With no file,
only weekends are off.

`week` means done by the last working day of the current week: Friday, or the working day
before a Friday holiday. Clicked on a Thursday, it surfaces Friday, by Friday. On the
week's last working day it is not offered; `today` and `nextweek` take its place. A day
that falls after the week's last working day, such as a Saturday, offers `nextweek` but not
`today`.

`propose` and `choose` refuse a dated move that the day does not offer. A click works out
its dates from the day of the click, and `/eod`'s proposals from the list's day. The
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

The page shows the list's day, the done count, each section that has items, and the
proposed moves with a button per offer. A button for a Warm or Ice that was not proposed
asks for what the move needs first: a date or a reason. A click on the proposed Warm or Ice
reuses its date or reason. The page reloads the list every 5 seconds and when its window
gains focus.

| route | does |
|---|---|
| `GET /` | the page |
| `GET /api/show` | `todo.py show` |
| `POST /api/tick` `{"id", "undo"?}` | `todo.py tick`, then answers with the new `show` |
| `POST /api/choose` `{"id", "move", "next"?, "reason"?}` | `todo.py choose`, then answers with the new `show` |

Every read and write runs `todo.py`, so the server holds no state and writes no file
itself. A refusal from `todo.py` comes back as a 409 whose `error` is its line without the
`todo:`. A malformed body is a 400.

The server listens on 127.0.0.1 only. It answers 403 to a request whose `Host` is not
`127.0.0.1` or `localhost` at its port, so a page elsewhere cannot point its own name here,
and 415 to a write that is not `application/json`, the only kind another site could send
without a CORS preflight. It grants no preflight. The page's content policy lets it fetch
only from its own server and lets no other site frame it.

## The panel

[`apps/todo-panel/`](../../apps/todo-panel/README.md) is a menu-bar app that shows the
same list in a floating panel, with a "7 left" badge. Like the page, it reads and writes
only by running `todo.py`.

## Writing daily notes

`note-put SRC DEST` replaces a note in one rename. It refuses when the new text drops or
changes a line the note already has, in order. A checkbox may change state, and blank
lines and empty template bullets (`-` or `- [ ]`) may go. So a run can fill and tick but
never erase what someone wrote.

`TODO_WRITE_ROOT`, when set, fences `note-put` and `apply` to one folder. The runner sets
it to the vault, so a run with a temp vault cannot reach a real one.

## Running headless

`run-unattended.sh daily|eod` runs the command file as a `claude -p` prompt with
`--unattended` as its argument. It passes this run's paths and dates in the system
prompt, so the model's commands match exact allow rules. The command's "Unattended mode"
section says how the steps change.

The run uses `--permission-mode dontAsk`, which denies any tool call not on the list
without asking, and loads no user settings and no MCP servers. Its allow list is:

- Read in the vault and in the run's scratch folder (`$TODO_DIR/run/<mode>`, also the
  working directory)
- Write and Edit in the scratch folder
- Edit on the backlog file (daily only)
- Bash for `todo.py`, the gatherer and `vault-sync.sh pull`; `push` only for eod with
  `EOD_UNATTENDED_PUSH=1`

The model ends its reply with `UNATTENDED: ok <summary>` or `UNATTENDED: fail <reason>`.
The runner prints that summary and exits 0, or prints one line and exits 1. It also
checks the files themselves: daily must leave a list for today, and eod must leave none.
Each run's full reply is appended to `$TODO_DIR/log/<day>-<mode>.log`.

A scheduled job cannot renew a browser sign-in. Create a long-lived token with
`claude setup-token` before you schedule the runner.

## Config

| env | default | used by |
|---|---|---|
| `TODO_DIR` | `~/.claude/todo` | both |
| `TODO_TODAY` | the system date | both; pins the day for tests |
| `TODO_HOLIDAYS` | `$TODO_DIR/holidays.txt` | `todo.py`; missing means weekends only |
| `TODO_WRITE_ROOT` | unset (runner: `$VAULT`) | `todo.py` |
| `TODO_PORT` | `7341` | `serve.py`; `--port` overrides it, and `0` takes any free port |
| `VAULT` | `~/Documents/Obsidian/<your-vault>` | runner |
| `BACKLOG_FILE` | `$VAULT/Areas/Engineering Process/Task Backlog.md` | runner |
| `TODO_GATHER` | `../workspace-context.sh` | runner |
| `VAULT_SYNC` | `../vault-sync.sh`; the pull and push are skipped when it is missing | runner |
| `TODO_COMMANDS_DIR` | `~/.claude/commands` | runner |
| `CLAUDE_BIN` | `claude` | runner |
| `EOD_UNATTENDED_PUSH` | `0` | runner; `1` lets eod push the vault |

## Tests

`test/smoke.sh` runs every command against temp folders and fixtures, the runner against a
stub `claude`, and the page server's routes against a server it starts on a free port and
stops. It needs no network beyond 127.0.0.1 and no credentials.
