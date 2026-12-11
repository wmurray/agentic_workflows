# todo-panel

A menu-bar app that shows the daily to-do list from [`lib/todo`](../../lib/todo/README.md)
in a floating panel. It reads and writes the list only by running `todo.py`, so `todo.py`
stays the list's only writer.

## Build and run

It needs macOS 14 or later and Xcode with Swift 6. There is no signing step: the app runs
from its build folder.

```bash
cd apps/todo-panel
swift build -c release
.build/release/TodoPanel --show
```

`--show` opens the panel at launch. Without it the app starts as a menu-bar item only.

| env | default | |
|---|---|---|
| `TODO_DIR` | `~/.claude/todo` | the list's folder; passed on to `todo.py` |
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
proposed move asks for a date or a reason first. A refusal from `todo.py` shows as its line
at the top of the panel.

The menu-bar item shows what is left, like "7 left". A click shows or hides the panel. A
right-click or Control-click opens a menu with Show Panel, Keep on Top, Refresh and Quit.

The pin in the panel's header keeps it above other windows. It is on by default. The app
has no Dock icon and is not in Cmd-Tab. The pin and the panel's position are kept in the
`TodoPanel` defaults domain.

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
cover the `todo.py` bridge, the file watcher, the item text and the store, without the GUI.
They need `python3` and never read `~/.claude/todo`.

## Start at login

Nothing here installs a login item. To start the app at login, build the release binary and
save this as `~/Library/LaunchAgents/local.todo-panel.plist`, with the absolute path to
your build:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.todo-panel</string>
  <key>ProgramArguments</key>
  <array>
    <string>/path/to/apps/todo-panel/.build/release/TodoPanel</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
</dict>
</plist>
```

To start it now without logging out:

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.todo-panel.plist
```

To stop it starting at login:

```bash
launchctl bootout gui/$(id -u)/local.todo-panel
rm ~/Library/LaunchAgents/local.todo-panel.plist
```

The plist has no `KeepAlive`, so Quit from the menu lasts until the next login.

A launch agent starts with a short `PATH`, so `python3` is `/usr/bin/python3`, the system
Python 3.9. `todo.py` runs on it. To use another Python, or a `TODO_DIR` or `TODO_PY` other
than the defaults, add an `EnvironmentVariables` dict to the plist.
