# Notes on the panel as a Mac app

These notes are for someone who knows the shell and the web and is new to Mac apps. Each
section ties a Mac idea to the file in this folder that uses it.

## A package, a project and an app

This folder is a Swift package. `Package.swift` lists its targets, and `swift build`
compiles them with no Xcode project. A package builds a plain executable,
`.build/release/TodoPanel`. Started from a terminal, it runs and gets the terminal's
environment.

A Mac app is a folder named `<Name>.app` with a fixed layout:

```
To-do.app/
  Contents/
    Info.plist        what the app is
    MacOS/TodoPanel   the executable
```

Finder, `open` and Login Items start apps through LaunchServices, which reads
`Info.plist` first. An app started that way gets no shell environment: no `TODO_DIR`, and
a `PATH` of `/usr/bin:/bin:/usr/sbin:/sbin`, so `python3` is the system's Python 3.9.
An Xcode project builds the same folder, with icons, entitlements and signing settings.
The panel needs only the two files, so `bundle.sh` builds the folder by hand.

## Info.plist

`CFBundleIdentifier`, here `local.todo.panel`, is the app's name to the system. It keys
the app's preferences and its Login Items entry. `CFBundleExecutable` names the file in
`MacOS/`. `LSUIElement` set to true makes a menu-bar app: no Dock icon and no Cmd-Tab
entry, from the first frame. `main.swift` sets the `.accessory` activation policy, which
does the same for the bare executable, since it has no Info.plist. `LSMinimumSystemVersion`
matches the macOS 14 in `Package.swift`.

## Signing

Apple silicon runs only signed code, so the linker already signs the executable ad hoc.
`bundle.sh` signs the whole app again with `codesign --sign -`, so the signature also
covers `Info.plist`. An ad-hoc signature has no identity behind it. It is for this Mac
only: copied to another Mac, the app is refused by Gatekeeper, because no Developer ID
signed it and Apple did not notarize it. This repo does neither.

## Where the list lives

Mac apps keep their data in `~/Library/Application Support/<app>`. The list lives in
`~/.local/state/todo` instead.

The panel is one of four programs that share the folder. The other three are
command-line programs: `todo.py`, `serve.py` and the runner. `~/.local/state` is where
command-line programs keep state on both macOS and Linux, and `todo.py` and `serve.py`
run on Linux too. The path has no space, so it needs no quoting in a shell or a launchd
plist. The scheduled runs on the Mac this was built on already kept their list there.

The panel does not read `XDG_STATE_HOME`, and nor do the scripts. A login item gets no
shell environment, so the panel can only find the list at a path fixed in the code. If the
scripts honored a variable the panel could not see, the two would read different lists.
`TODO_DIR` is the one override, for a terminal launch or a launchd plist.

The folder was `~/.claude/todo` before. Claude Code refuses writes under any folder named
`.claude` when a run uses `--permission-mode dontAsk`, so an unattended run could not write
its own scratch files there.

## Logs

`~/Library/Logs/<program>` is where Mac programs keep text logs, and Console.app lists
`~/Library/Logs` in its sidebar. The runner writes one file per day and mode to
`~/Library/Logs/todo`; `TODO_LOG_DIR` moves it. The panel writes no log. The other Mac
way to log is the unified log (`os_log` and `Logger`), which Console shows live and
`log show` searches. A text file per run suits a scheduled script better.

## Preferences

`UserDefaults` keeps small settings: here the pin (`Pin` in `AppDelegate.swift`) and the
panel's frame (`setFrameAutosaveName`). Each app gets a domain named after its bundle id,
stored in `~/Library/Preferences/<domain>.plist`. The bare executable has no bundle id, so
its domain is its name, `TodoPanel`. The app's is `local.todo.panel`, so the first launch
of the app starts with the pin on and the panel centered.

`defaults read local.todo.panel` shows the settings and `defaults delete local.todo.panel`
resets them. Edit them through `defaults`: a daemon, `cfprefsd`, caches the file and
writes it. That daemon is also why a scratch `HOME`, or `CFFIXED_USER_HOME`, does not move
an app's preferences. A test launch under a scratch home still reads and writes the real
domain, so snapshot it before and restore it after.

## The panel and the menu-bar item

`AppDelegate.swift` builds both in AppKit. SwiftUI draws only what is inside the panel:
`PanelView`, hosted in an `NSHostingView`.

The menu-bar item is an `NSStatusItem`. Its button shows a checklist symbol and the
badge, like "7 left". A click shows or hides the panel, and a right-click builds the menu
on the spot.

The panel is an `NSPanel`, the window class for tool windows. `.nonactivatingPanel` lets
a click on a checkbox land without bringing the app to the front, so the app you were
typing in keeps focus. `hidesOnDeactivate = false` keeps the panel up while another app
is active, and `.canJoinAllSpaces` shows it on every desktop. The pin sets the panel's
`level` to `.floating`, above ordinary windows.

A meeting dims once it ends, so the panel has to redraw when the clock passes a meeting's
end even if the list has not changed. SwiftUI redraws a view only when its data changes,
and the time is not data it watches. `TimelineView(.everyMinute)` fixes that: it redraws
its content at the start of each minute and hands it the date, which `passed(_:now:)`
compares with each meeting's `ends`. The page does the same with its 5-second poll.

## Build and run

```bash
cd apps/todo-panel
./bundle.sh               # swift build -c release, then build/To-do.app, signed ad hoc
open build/To-do.app
```

`bundle.sh` replaces `build/To-do.app` each time and writes nothing outside `build/`. It
refuses to run when `build` is a link, since the app would then land wherever the link
points. To start the app at login, copy it to `~/Applications` with `ditto`, which keeps
the signature, and add the copy in System Settings under Login Items. The README has the
steps.
