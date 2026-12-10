#!/usr/bin/env python3
"""todo.py: the daily to-do list's file contract.

Two files under $TODO_DIR (default ~/.claude/todo) are the interface. Any display reads
them, and only this script writes them:

  today.md            the list, rewritten by `write`
  today.state.json    ticks and proposed moves, keyed by item id

`archive` keeps an earlier day's pair under archive/<day>/ for 14 days.

See README.md next to this file for the grammar, the sidecar schema and the lifecycle.
"""

import contextlib
import datetime
import fcntl
import hashlib
import json
import os
import re
import shutil
import stat
import sys
import tempfile

SECTIONS = [
    "Priorities",
    "Needs your hands",
    "Agents can run in parallel",
    "Step-by-step order",
    "Radar",
]
# A draft over these is refused. Other sections take any number of items.
CAPS = {"Priorities": 3, "Radar": 2}

ITEM_RE = re.compile(r"^(?:[-*]|\d+\.)\s+(?:\[[ xX~-]\]\s+)?(?P<body>.+?)\s*$")
MARKER_RE = re.compile(r"\s*<!--\s*id:(?P<id>[A-Za-z0-9][A-Za-z0-9-]*)(?P<attrs>(?:\s+[a-z]+:\S+)*)\s*-->\s*$")


class Refused(Exception):
    """A request the contract does not allow. main() prints it as one line and exits 1."""


def todo_dir():
    return os.environ.get("TODO_DIR") or os.path.expanduser("~/.claude/todo")


def today():
    raw = os.environ.get("TODO_TODAY")
    return datetime.date.fromisoformat(raw) if raw else datetime.date.today()


def inside(path, root):
    root = os.path.realpath(root)
    return os.path.commonpath([os.path.realpath(path), root]) == root


def not_settings(path):
    """Refuse a path in a vault's .obsidian folder, where plugins keep API keys."""
    if ".obsidian" in os.path.realpath(path).split(os.sep):
        raise Refused(f"will not touch the vault's .obsidian folder: {os.path.realpath(path)}")
    return path


def writable(path):
    """Return path if this run may write it. TODO_WRITE_ROOT, when set, fences every write
    to vault files inside one folder, so a test run cannot reach a real vault."""
    not_settings(path)
    root = os.environ.get("TODO_WRITE_ROOT")
    if root and not inside(path, root):
        raise Refused(f"will not write outside TODO_WRITE_ROOT: {os.path.realpath(path)}")
    return path


def readable(path):
    """Return path if this run may read it as a draft. An unattended run sets TODO_SCRATCH,
    so a run steered by what it read cannot copy a file from elsewhere into the vault."""
    scratch = os.environ.get("TODO_SCRATCH")
    if scratch and not inside(path, scratch):
        raise Refused(f"will not read outside TODO_SCRATCH: {os.path.realpath(path)}")
    return path


def umask_mode():
    """The mode the umask gives a new file, as any editor of the vault would."""
    umask = os.umask(0)
    os.umask(umask)
    return 0o666 & ~umask


def atomic_write(path, text, mode=0o600):
    """Replace path with text in one step. It keeps its mode; a new file gets mode."""
    folder = os.path.dirname(path) or "."
    os.makedirs(folder, exist_ok=True)
    try:
        mode = stat.S_IMODE(os.stat(path).st_mode)
    except FileNotFoundError:
        pass
    fd, tmp = tempfile.mkstemp(dir=folder, prefix=".tmp-")
    try:
        with os.fdopen(fd, "w") as f:
            os.fchmod(f.fileno(), mode)
            f.write(text)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def list_path():
    return os.path.join(todo_dir(), "today.md")


def state_path():
    return os.path.join(todo_dir(), "today.state.json")


def empty_state(date):
    return {"version": 1, "date": date.isoformat(), "ticks": {}, "proposals": []}


@contextlib.contextmanager
def locked():
    """Hold todo.py's exclusive lock, so writers take turns."""
    os.makedirs(todo_dir(), mode=0o700, exist_ok=True)
    with open(state_path() + ".lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


@contextlib.contextmanager
def locked_state():
    """Yield the sidecar as a dict under the lock, then save it atomically.

    Every writer (the list writer, a display's tick, /eod's proposals) goes through here,
    so a click landing during a rewrite cannot be lost.
    """
    with locked():
        state = read_state()
        yield state
        save_state(state)


def save_state(state):
    atomic_write(state_path(), json.dumps(state, indent=2) + "\n")


def parse_item(line):
    m = ITEM_RE.match(line)
    if not m:
        return None
    body = m.group("body")
    item = {"id": None, "attrs": {}}
    marker = MARKER_RE.search(body)
    if marker:
        item["id"] = marker.group("id").lower()
        for pair in marker.group("attrs").split():
            key, _, value = pair.partition(":")
            item["attrs"][key] = value
        body = body[: marker.start()]
    item["text"] = body.strip()
    return item


LINK_RE = re.compile(r"\[([^\]]*)\]\([^)]*\)")
ESTIMATE_RE = re.compile(r"\s*\(~\d+(?:\.\d+)?[mh]\)\s*$")
VAGUE_RE = re.compile(r"\b(a bit|some time|a while)\b", re.IGNORECASE)


TAG_RE = re.compile(r"\s*\((due|by): (\d{4}-\d{2}-\d{2})\)")
# A line break in a reason would start a new line in the backlog, so free text that reaches
# a file is one line of printable characters. Tabs are allowed.
CONTROL_RE = re.compile("[\x00-\x08\x0a-\x1f\x7f-\x9f\u2028\u2029]")


def words(text):
    """The item's words, lowercased, without link URLs, the time estimate or a due or by
    date, so an item keeps its id when only its dates change."""
    text = TAG_RE.sub("", ESTIMATE_RE.sub("", LINK_RE.sub(r"\1", text)))
    return re.findall(r"[a-z0-9]+", text.lower())


def slug(text, count=5):
    return "-".join(words(text)[:count]) or "item"


def parse_draft(text, known=None):
    """Parse a draft into sections. `known` maps an item's words to the id it already has."""
    known = known or {}
    sections = {name: [] for name in SECTIONS}
    current = None
    for line in text.splitlines():
        if line.startswith("## "):
            current = line[3:].strip()
            if current not in sections:
                raise Refused(f'unknown section "{current}"')
            continue
        if not line.strip() or current is None:
            continue
        item = parse_item(line)
        if item is None:
            raise Refused(f'not a list item under "{current}": {line.strip()}')
        if CONTROL_RE.search(item["text"]):
            raise Refused(f'an item under "{current}" has a control character')
        if not ESTIMATE_RE.search(item["text"]):
            raise Refused(f"no time estimate like (~15m): {item['text']}")
        vague = VAGUE_RE.search(item["text"])
        if vague:
            raise Refused(f'vague time "{vague.group(1)}": {item["text"]}')
        for kind, value in TAG_RE.findall(item["text"]):
            if not is_date(value):
                raise Refused(f'bad {kind} date "{value}": {item["text"]}')
        key = " ".join(words(item["text"]))
        made = not item["id"] and key not in known
        item["id"] = item["id"] or known.get(key) or slug(item["text"])
        sections[current].append(dict(item, key=key, made=made))
    unique_ids(sections)
    for name, items in sections.items():
        ids = [item["id"] for item in items]
        for twice in sorted({i for i in ids if ids.count(i) > 1}):
            raise Refused(f'id "{twice}" appears twice under "{name}"')
    for name, cap in CAPS.items():
        if len(sections[name]) > cap:
            raise Refused(f'"{name}" holds at most {cap} items, got {len(sections[name])}')
    return sections


def unique_ids(sections):
    """Give items with different words different ids. A pinned id, or one an item kept from
    the list it replaces, stays. An id made from the first five words gains a hash of all
    the words when an item with other words holds it too, so one tick marks one item."""
    items = [item for section in sections.values() for item in section]
    keys, kept = {}, {}
    for item in items:
        keys.setdefault(item["id"], set()).add(item["key"])
        if not item["made"]:
            kept.setdefault(item["id"], set()).add(item["key"])
    for item in items:
        if item["made"] and len(keys[item["id"]]) > 1 and item["key"] not in kept.get(item["id"], ()):
            item["id"] += "-" + hashlib.sha1(item["key"].encode()).hexdigest()[:6]
    for item in items:
        del item["key"], item["made"]


def render(date, sections):
    out = [f"<!-- todo v1 date:{date.isoformat()} -->", f"# To-do for {date:%A, %B} {date.day}", ""]
    for name in SECTIONS:
        out.append(f"## {name}")
        for item in sections[name]:
            attrs = "".join(f" {k}:{v}" for k, v in item["attrs"].items())
            out.append(f"- [ ] {item['text']} <!-- id:{item['id']}{attrs} -->")
        out.append("")
    return "\n".join(out)


def known_ids():
    """Words-to-id for the items on the current list, so a rewrite keeps their ticks."""
    try:
        _, sections = read_list()
    except Refused:
        return {}
    return {" ".join(words(i["text"])): i["id"] for items in sections.values() for i in items}


def read_input(args, usage):
    if len(args) > 1:
        raise Refused(f"usage: todo.py {usage}")
    if args:
        with open(readable(args[0])) as f:
            return f.read()
    if os.environ.get("TODO_SCRATCH"):
        raise Refused("will not read stdin with TODO_SCRATCH set, give a file inside it")
    return sys.stdin.read()


def cmd_write(args):
    sections = parse_draft(read_input(args, "write [DRAFT]"), known_ids())
    with locked_state() as state:
        if state["date"] != today().isoformat():
            # A new day that `archive` did not start, as with a list written by hand: the old
            # ticks go. Proposals nobody clicked stay, so they show again until chosen.
            state["date"] = today().isoformat()
            state["ticks"] = {}
        atomic_write(list_path(), render(today(), sections))
    print(list_path())
    return 0


HEADER_RE = re.compile(r"^<!-- todo v1 date:(\d{4}-\d{2}-\d{2}) -->$")


def read_list():
    """Return (date, sections) from today.md, or (None, empty sections) when there is none."""
    try:
        with open(list_path()) as f:
            text = f.read()
    except FileNotFoundError:
        return None, {name: [] for name in SECTIONS}
    m = HEADER_RE.match(text.split("\n", 1)[0])
    if not m:
        raise Refused(f"{list_path()} has no todo header line")
    return datetime.date.fromisoformat(m.group(1)), parse_draft(text)


def read_state():
    try:
        with open(state_path()) as f:
            state = json.load(f)
    except FileNotFoundError:
        return empty_state(today())
    except ValueError:
        state = None
    if not (isinstance(state, dict) and is_date(state.get("date"))
            and isinstance(state.get("ticks"), dict) and isinstance(state.get("proposals"), list)):
        raise Refused(f"{state_path()} is not a todo sidecar; move it aside and todo.py starts a new one")
    return state


def row(item, done):
    """A display row. `by` is a soft end-of-week target and always reads "by <day>";
    `due` is a hard deadline."""
    tags = dict(TAG_RE.findall(item["text"]))
    due, by = tags.get("due"), tags.get("by")
    when = None
    if due:
        when = "due today" if due == today().isoformat() else f"due {short(datetime.date.fromisoformat(due))}"
    elif by:
        when = f"by {short(datetime.date.fromisoformat(by))}"
    return {"id": item["id"], "text": TAG_RE.sub("", item["text"]), "attrs": item["attrs"], "done": done,
            "due": due, "by": by, "when": when}


def ordered(rows, day):
    """Hard-due items due by today go first. The other dated items keep the places they
    hold but swap among themselves: hard-due by date, then by-items by date. Undated
    items stay where /daily put them."""
    first = sorted((r for r in rows if r["due"] and r["due"] <= day), key=lambda r: r["due"])
    rest = [r for r in rows if r not in first]
    dated = iter(sorted((r for r in rest if r["due"] or r["by"]),
                        key=lambda r: (0, r["due"]) if r["due"] else (1, r["by"])))
    return first + [next(dated) if r["due"] or r["by"] else r for r in rest]


def move_label(m):
    """The words a display shows for a proposed or chosen move."""
    day = lambda key: short(datetime.date.fromisoformat(m[key]))
    return {
        "tomorrow": lambda: f"Tomorrow ({day('date')})",
        "today": lambda: "Today",
        "week": lambda: f"This week (by {day('by')})",
        "nextweek": lambda: f"Next week (by {day('by')})",
        "warm": lambda: f"Warm (next {day('date')})",
        "ice": lambda: f"Ice: {m['reason']}",
        "drop": lambda: "Drop",
    }[m["move"]]()


def view():
    date, sections = read_list()
    state = read_state()
    out, ids = [], []
    for name in SECTIONS:
        rows = []
        for item in sections[name]:
            rows.append(row(item, item["id"] in state["ticks"]))
            ids.append(item["id"])
        if name != "Step-by-step order":
            rows = ordered(rows, today().isoformat())
        out.append({"name": name, "items": rows})
    unique = list(dict.fromkeys(ids))
    return {
        "date": date.isoformat() if date else None,
        "done": sum(1 for i in unique if i in state["ticks"]),
        "total": len(unique),
        "sections": out,
        "proposals": [dict(p, text=TAG_RE.sub("", p["text"]), label=move_label(p),
                           choice=p["choice"] and dict(p["choice"], label=move_label(p["choice"])))
                      for p in state["proposals"]],
        "offers": offers(today()),
    }


def cmd_show(args):
    print(json.dumps(view(), indent=2))
    return 0


def now():
    return datetime.datetime.now().isoformat(timespec="seconds")


def list_ids():
    _, sections = read_list()
    return {item["id"] for items in sections.values() for item in items}


def cmd_tick(args):
    """tick ID [--undo]"""
    undo = "--undo" in args
    rest = [a for a in args if a != "--undo"]
    if len(rest) != 1:
        raise Refused("usage: tick ID [--undo]")
    item_id = rest[0].lower()
    with locked_state() as state:
        if undo:
            state["ticks"].pop(item_id, None)
            return 0
        if item_id not in list_ids():
            raise Refused(f'no item "{item_id}" on the list')
        state["ticks"][item_id] = now()
    return 0


MOVES = ["tomorrow", "today", "week", "nextweek", "warm", "ice", "drop"]


def is_date(value):
    try:
        datetime.date.fromisoformat(value)
        return True
    except (TypeError, ValueError):
        return False


def days_off():
    """Holidays from $TODO_HOLIDAYS (default $TODO_DIR/holidays.txt): one YYYY-MM-DD per
    line, # starts a comment. With no file, only weekends are off."""
    path = os.environ.get("TODO_HOLIDAYS") or os.path.join(todo_dir(), "holidays.txt")
    try:
        with open(path) as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        return set()
    off = set()
    for n, line in enumerate(lines, 1):
        entry = line.split("#", 1)[0].strip()
        if not entry:
            continue
        if not is_date(entry):
            raise Refused(f"{path} line {n} is not YYYY-MM-DD: {entry}")
        off.add(datetime.date.fromisoformat(entry))
    return off


def working(day, off):
    return day.weekday() < 5 and day not in off


def next_working_day(day, off):
    day += datetime.timedelta(days=1)
    while not working(day, off):
        day += datetime.timedelta(days=1)
    return day


def short(day):
    return f"{day:%a %m-%d}"


def week_span(day, off):
    """The first and last working day of the week that holds day, or None when the whole
    week is off."""
    monday = day - datetime.timedelta(days=day.weekday())
    days = [monday + datetime.timedelta(days=n) for n in range(5)]
    days = [d for d in days if working(d, off)]
    return (days[0], days[-1]) if days else None


def offers(day):
    """The move buttons for a day, each with the dates it would file.

    This week runs to the week's last working day, so on that day it gives way to
    today and next week.
    """
    off = days_off()
    nxt = next_working_day(day, off)
    this_week = week_span(day, off)
    out = [{"move": "tomorrow", "label": f"Tomorrow ({short(nxt)})", "date": nxt.isoformat()}]
    if this_week and nxt <= this_week[1]:
        last = this_week[1]
        out.append({"move": "week", "label": f"This week (by {short(last)})", "date": nxt.isoformat(), "by": last.isoformat()})
    else:
        ahead = day + datetime.timedelta(days=7)
        while not week_span(ahead, off):
            ahead += datetime.timedelta(days=7)
        start, end = week_span(ahead, off)
        if working(day, off):
            out.append({"move": "today", "label": "Today", "date": day.isoformat()})
        out.append({"move": "nextweek", "label": f"Next week (by {short(end)})", "date": start.isoformat(), "by": end.isoformat()})
    return out + [
        {"move": "warm", "label": "Warm"},
        {"move": "ice", "label": "Ice"},
        {"move": "drop", "label": "Drop"},
    ]


def resolve(item_id, move, day, next_date):
    """The (date, by) a move files on a given day. A dated move must be one of that day's
    offers, so this week cannot be chosen on the week's last working day."""
    if move in ("warm", "ice", "drop"):
        return (next_date if move == "warm" else None), None
    choices = offers(day)
    offer = next((o for o in choices if o["move"] == move), None)
    if offer is None:
        allowed = ", ".join(o["move"] for o in choices)
        raise Refused(f'"{item_id}" cannot move to {move} on {short(day)}, use {allowed}')
    return offer["date"], offer.get("by")


def read_moves(args):
    text = read_input(args, "propose [MOVES]")
    try:
        moves = json.loads(text)
        if not isinstance(moves, list) or not all(
            isinstance(m, dict) and isinstance(m.get("id"), str) and isinstance(m.get("move"), str)
            and all(isinstance(m.get(k), (str, type(None))) for k in ("next", "reason"))
            for m in moves
        ):
            raise ValueError
    except ValueError:
        raise Refused("moves must be a JSON list of {id, move, next?, reason?}")
    return {m["id"].lower(): dict(m, id=m["id"].lower()) for m in moves}


def check_fields(item_id, move, next_date, reason):
    for field, value in (("next date", next_date), ("reason", reason)):
        if value is not None and CONTROL_RE.search(value):
            raise Refused(f'"{item_id}" has a line break or other control character in its {field}')
    if move not in MOVES:
        raise Refused(f'unknown move "{move}" for "{item_id}", use {", ".join(MOVES[:-1])} or drop')
    if move == "warm" and not is_date(next_date):
        raise Refused(f'"{item_id}" moves to warm and needs "next" as YYYY-MM-DD')
    if move == "ice" and not str(reason or "").strip():
        raise Refused(f'"{item_id}" moves to ice and needs a "reason"')


def check_move(m, unticked, ticks):
    if m["id"] in ticks:
        raise Refused(f'"{m["id"]}" is ticked done and needs no move')
    if m["id"] not in unticked:
        raise Refused(f'no unticked item "{m["id"]}" outside the Radar')
    check_fields(m["id"], m["move"], m.get("next"), m.get("reason"))


def cmd_propose(args):
    """propose [MOVES]: /eod's moves for unticked items, a JSON list of {id, move, next?, reason?}.

    Every unticked item outside the Radar needs exactly one move; Radar items already live
    in the backlog. A new proposal for an id replaces the old one. Proposals for ids not in
    this set stay until someone chooses them.
    """
    moves = read_moves(args)
    list_date, sections = read_list()
    if list_date is None:
        raise Refused("no list to propose moves for")
    with locked_state() as state:
        items = {i["id"]: i for name in SECTIONS if name != "Radar"
                 for i in sections[name]}
        unticked = [item_id for item_id in items if item_id not in state["ticks"]]
        for m in moves.values():
            check_move(m, unticked, state["ticks"])
        for item_id in unticked:
            if item_id not in moves:
                raise Refused(f'no move for "{item_id}"')
        dated = {m["id"]: resolve(m["id"], m["move"], list_date, m.get("next")) for m in moves.values()}
        kept = [p for p in state["proposals"] if p["id"] not in moves]
        state["proposals"] = kept + [{
            "id": m["id"],
            "text": items[m["id"]]["text"],
            "move": m["move"],
            "date": dated[m["id"]][0],
            "by": dated[m["id"]][1],
            "reason": m.get("reason"),
            "proposed_on": list_date.isoformat(),
            "choice": None,
        } for m in moves.values()]
    return 0


def cmd_choose(args):
    """choose ID MOVE [--next YYYY-MM-DD] [--reason TEXT]: a click on a proposed move.

    Dates for tomorrow and this week count from the day of the click. Choosing the move
    that was proposed reuses its next date or reason when none is given.
    """
    rest = args[2:]
    flags = dict(zip(rest[::2], rest[1::2]))
    if len(args) < 2 or len(rest) % 2 or not set(flags) <= {"--next", "--reason"}:
        raise Refused("usage: choose ID MOVE [--next YYYY-MM-DD] [--reason TEXT]")
    item_id, move = args[0].lower(), args[1]
    with locked_state() as state:
        proposal = next((p for p in state["proposals"] if p["id"] == item_id), None)
        if proposal is None:
            raise Refused(f'no proposed move for "{item_id}"')
        same = move == proposal["move"]
        next_date = flags.get("--next") or (proposal["date"] if same else None)
        reason = flags.get("--reason") or (proposal["reason"] if same else None)
        check_fields(item_id, move, next_date, reason)
        date, by = resolve(item_id, move, today(), next_date)
        proposal["choice"] = {"move": move, "date": date, "by": by, "reason": reason}
        proposal.pop("line", None)
    return 0


def cmd_wipe(args):
    """wipe [--force]: delete today.md and its ticks after /eod has read them. Proposals stay.

    Refuses while an unticked item outside the Radar has no proposed move, since the wipe
    would lose it. --force wipes anyway.
    """
    if args not in ([], ["--force"]):
        raise Refused("usage: wipe [--force]")
    with locked_state() as state:
        if args != ["--force"]:
            _, sections = read_list()
            proposed = {p["id"] for p in state["proposals"]}
            for item_id in (i["id"] for name in SECTIONS if name != "Radar" for i in sections[name]):
                if item_id not in state["ticks"] and item_id not in proposed:
                    raise Refused(f'"{item_id}" is unticked and has no proposed move: propose one, or wipe --force')
        state["ticks"] = {}
        with contextlib.suppress(FileNotFoundError):
            os.unlink(list_path())
    return 0


def archive_dir():
    return os.path.join(todo_dir(), "archive")


def cmd_archive(args):
    """Move an earlier day's list and sidecar to archive/<day>/ before /daily writes today's.

    The sidecar starts on today with no ticks and keeps its proposals, so the next apply
    still files them. Prints the items ticked on that list, which /eod never read if it
    did not run.
    """
    report = {"date": None, "folder": None, "unread_ticks": []}
    with locked_state() as state:
        list_date, sections = read_list()
        day = list_date or datetime.date.fromisoformat(state["date"])
        if day < today():
            folder = os.path.join(archive_dir(), day.isoformat())
            os.makedirs(folder, exist_ok=True)
            if list_date is not None:
                os.replace(list_path(), os.path.join(folder, "today.md"))
            atomic_write(os.path.join(folder, "today.state.json"), json.dumps(state, indent=2) + "\n")
            ticked = {}
            for name in SECTIONS:
                for item in sections[name]:
                    if item["id"] in state["ticks"]:
                        ticked.setdefault(item["id"], TAG_RE.sub("", ESTIMATE_RE.sub("", item["text"])))
            report = {"date": day.isoformat(), "folder": folder, "unread_ticks": list(ticked.values())}
            state["date"] = today().isoformat()
            state["ticks"] = {}
    oldest = (today() - datetime.timedelta(days=13)).isoformat()
    with contextlib.suppress(FileNotFoundError):
        for name in os.listdir(archive_dir()):
            if is_date(name) and name < oldest:
                shutil.rmtree(os.path.join(archive_dir(), name))
    print(json.dumps(report))
    return 0


# Which backlog heading each move files under, matched by a word in the heading.
MOVE_SECTION = {"tomorrow": "Scheduled", "today": "Scheduled", "week": "Scheduled",
                "nextweek": "Scheduled", "warm": "Warm", "ice": "On ice"}


def backlog_line(proposal):
    choice = proposal["choice"]
    # A by date belongs to the move that set it, so a new move drops it. A due date stays.
    text = re.sub(r"\s*\(by: \d{4}-\d{2}-\d{2}\)", "", ESTIMATE_RE.sub("", proposal["text"]))
    if choice["move"] in ("tomorrow", "today", "week", "nextweek"):
        by = f" (by: {choice['by']})" if choice.get("by") else ""
        return f"- [ ] [{choice['date']}] {text}{by}"
    if choice["move"] == "warm":
        return f"- [ ] {text} (since: {today().isoformat()}) (next: {choice['date']})"
    return f"- [ ] {text} — parked: {choice['reason']}"


def file_under(lines, word, entry):
    """Insert entry after the last non-blank line of the first `## ` section naming word."""
    start = next((n for n, line in enumerate(lines) if line.startswith("## ") and word in line), None)
    if start is None:
        raise Refused(f'backlog has no "{word}" section')
    end = next((n for n in range(start + 1, len(lines)) if lines[n].startswith("## ")), len(lines))
    last = max(n for n in range(start, end) if lines[n].strip())
    lines.insert(last + 1, entry)


def cmd_apply(args):
    """apply --backlog PATH: file every clicked move, then forget those proposals.

    Unclicked proposals stay. Each clicked move's backlog line is saved in the sidecar
    before the backlog is written, and a line already in the backlog is not filed again,
    so an apply run again after a failure at any step files each move once.
    """
    if len(args) != 2 or args[0] != "--backlog":
        raise Refused("usage: apply --backlog PATH")
    path = writable(args[1])
    backlog = os.environ.get("TODO_BACKLOG")
    if backlog and os.path.realpath(path) != os.path.realpath(backlog):
        raise Refused(f"will file moves only in TODO_BACKLOG, not {os.path.realpath(path)}")
    with locked_state() as state:
        chosen = [p for p in state["proposals"] if p["choice"]]
        for proposal in chosen:
            if proposal["choice"]["move"] != "drop":
                proposal.setdefault("line", backlog_line(proposal))
        save_state(state)
        with open(path) as f:
            lines = f.read().split("\n")
        due = [p for p in chosen if "line" in p and p["line"] not in lines]
        for proposal in due:
            file_under(lines, MOVE_SECTION[proposal["choice"]["move"]], proposal["line"])
        if due:
            atomic_write(path, "\n".join(lines), umask_mode())
        state["proposals"] = [p for p in state["proposals"] if not p["choice"]]
        print(f"filed {len(chosen)} of {len(chosen) + len(state['proposals'])} proposed moves")
    return 0


def lost_line(old, new):
    """The first line of old that new does not keep, in order, or None.

    Lines match after trailing spaces are trimmed. A checkbox may change state. Blank
    lines and empty template bullets (a bare "-" or "- [ ]") are free to go.
    """
    def key(line):
        line = re.sub(r"^(\s*[-*] )\[[ xX~-]\]", r"\1[ ]", line.rstrip())
        return "" if re.fullmatch(r"\s*[-*]( \[ \])?", line) else line

    kept = iter(key(line) for line in new.splitlines())
    for line in old.splitlines():
        if key(line) and not any(key(line) == candidate for candidate in kept):
            return line.rstrip()
    return None


def cmd_note_put(args):
    """note-put SRC DEST: replace DEST with SRC in one atomic step, never losing a line."""
    if len(args) != 2:
        raise Refused("usage: note-put SRC DEST")
    src, dest = not_settings(readable(args[0])), writable(args[1])
    if os.path.islink(dest):
        raise Refused(f"will not replace a symlink: {dest}")
    note = os.environ.get("TODO_NOTE")
    if note and os.path.realpath(dest) != os.path.realpath(note):
        raise Refused(f"will write only TODO_NOTE, not {os.path.realpath(dest)}")
    with open(src) as f:
        text = f.read()
    with locked():
        try:
            with open(dest) as f:
                lost = lost_line(f.read(), text)
        except FileNotFoundError:
            lost = None
        if lost is not None:
            raise Refused(f"the new note drops a line already there: {lost}")
        atomic_write(dest, text, umask_mode())
    print(dest)
    return 0


COMMANDS = {
    "write": cmd_write,
    "show": cmd_show,
    "tick": cmd_tick,
    "propose": cmd_propose,
    "choose": cmd_choose,
    "wipe": cmd_wipe,
    "archive": cmd_archive,
    "apply": cmd_apply,
    "note-put": cmd_note_put,
}


# What an unattended run may use, by the TODO_RUN that run-unattended.sh sets. A click, the
# archive, an untick and a forced wipe are yours alone, so a run steered by what it read
# cannot make them. The run's allow rules list the same subcommands.
RUN_COMMANDS = {"daily": {"write", "note-put", "apply"},
                "eod": {"show", "tick", "note-put", "propose", "wipe"}}


def check_run(command, args):
    if "TODO_RUN" not in os.environ:
        return
    run = os.environ["TODO_RUN"]
    if run not in RUN_COMMANDS:
        raise Refused(f'TODO_RUN must be daily or eod, got "{run}"')
    if command not in RUN_COMMANDS[run]:
        raise Refused(f"an unattended {run} run may not use {command}")
    for flag in ("--undo", "--force"):
        if flag in args:
            raise Refused(f"an unattended run may not use {command} {flag}")


def main(argv):
    if not argv or argv[0] not in COMMANDS:
        print(f"usage: todo.py {{{','.join(COMMANDS)}}} ...", file=sys.stderr)
        return 2
    try:
        check_run(argv[0], argv[1:])
        return COMMANDS[argv[0]](argv[1:])
    except Refused as e:
        print(f"todo: {e}", file=sys.stderr)
        return 1
    except OSError as e:
        print(f"todo: {e.strerror}: {e.filename}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
