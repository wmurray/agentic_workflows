# todo-panel

A menu-bar app that shows the daily to-do list from [`lib/todo`](../../lib/todo/README.md)
in a floating panel. It reads and writes the list only by running `todo.py`, so `todo.py`
stays the list's only writer.

## Build and run

It needs macOS 14 or later and Xcode with Swift 6.

```bash
cd apps/todo-panel
./bundle.sh
open build/To-do.app --args --show
```

`bundle.sh` builds the release binary and wraps it in `build/To-do.app`, signed ad hoc for
this Mac. [NOTES.md](NOTES.md) explains the app folder, the signing, and where the list,
the logs and the settings live. `--show` opens the panel at launch. Without it the app
starts as a menu-bar item only.

An app started from Finder or `open` gets no shell environment, so it uses the defaults
below. To try other settings, run the binary from a terminal instead:

```bash
swift build -c release
.build/release/TodoPanel --show
```

| env | default | |
|---|---|---|
| `TODO_DIR` | `~/.local/state/todo` | the list's folder, the default `todo.py` and the runner use; passed on to `todo.py` |
| `TODO_PY` | `~/.claude/lib/todo/todo.py` | the script it runs |
| `TODO_TODAY` | the system date | passed on to `todo.py`; pins the day |

To try it on a fixture instead of your own list:

```bash
export TODO_DIR=$(mktemp -d) TODO_TODAY=2026-12-07 TODO_PY=$PWD/../../lib/todo/todo.py
python3 $TODO_PY write ../../lib/todo/test/fixtures/draft-day.md
.build/release/TodoPanel --show
```

## What it shows

The panel shows what the page from `serve.py` shows: the list's day, "N of M done", each
section that has items, and the proposed moves with a button per offer. A checkbox runs
`todo.py tick` and a move button runs `todo.py choose`. A Warm or Ice that was not the
proposed move asks for a date or a reason first. A meeting has no checkbox, and dims
once it ends. Pointing at it shows a Missed button, which runs `todo.py meeting`; a missed
meeting reads struck through, with a "Missed" chip and an Undo. A refusal from `todo.py` shows as its line
at the top of the panel.

The menu-bar item shows what is left, like "7 left". A click shows or hides the panel. A
right-click or Control-click opens a menu with Show Panel, Keep on Top, Refresh and Quit.

The pin in the panel's header keeps it above other windows. It is on by default. The app
has no Dock icon and is not in Cmd-Tab. The pin and the panel's position are kept in the
`local.todo.panel` defaults domain, and in `TodoPanel` for the bare binary, so the app's
first launch starts with the pin on and the panel centered.

## Refreshing

The app watches `$TODO_DIR` for changes to `today.md` and `today.state.json`, so a `/daily`
run rewriting the list, or a tick from the page, shows up at once. A folder event catches a
write as it lands. A poll every 5 seconds catches what folder events miss, such as the
folder being created after launch. The app also refreshes when the panel opens and when the
day changes.

## Tests

```bash
swift test
```

The tests run the repo's `lib/todo/todo.py` against temp folders with the day pinned. They
cover the `todo.py` bridge, the file watcher, the item text, the store, the default paths
and `bundle.sh`'s refusal of a linked `build`, without the GUI. They need `python3` and
never read `~/.local/state/todo`.

## Start at login

Nothing here installs a login item. Copy the app out of the build folder first, so a
rebuild does not replace the copy that starts at login:

```bash
ditto build/To-do.app ~/Applications/To-do.app
```

Then open System Settings, General, Login Items (Login Items & Extensions on newer macOS),
click + under Open at Login, and pick `~/Applications/To-do.app`. Quit from the menu lasts
until the next login. To stop it starting at login, select it there and click -.

A login item gets no shell environment, so the app reads `~/.local/state/todo` and runs
`~/.claude/lib/todo/todo.py` with `/usr/bin/python3`, the system Python 3.9, which
`todo.py` runs on.
