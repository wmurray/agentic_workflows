#!/usr/bin/env python3
"""todo.py: the daily to-do list's file contract.

Two files under $TODO_DIR (default ~/.local/state/todo) are the interface. Any display reads
them, and only this script writes them:

  today.md            the list, rewritten by `write`
  today.state.json    ticks, missed meetings and proposed moves, keyed by item id

`archive` keeps an earlier day's pair under archive/<day>/ for 14 days. `choose` also keeps
dropped.json, the work dropped in the last 14 days, for /daily to leave out.

See README.md next to this file for the grammar, the sidecar schema and the lifecycle.
"""

import collections
import contextlib
import datetime
import fcntl
import hashlib
import html.entities
import json
import os
import pwd
import re
import secrets
import shutil
import stat
import sys
import tempfile
import urllib.parse

SECTIONS = [
    "Priorities",
    "Meetings",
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


def home():
    """HOME, or the login's home when HOME is unset or empty, as the runner and the panel
    read it."""
    return os.environ.get("HOME") or pwd.getpwuid(os.getuid()).pw_dir


def default_dir():
    return os.path.join(home(), ".local", "state", "todo")


def todo_dir():
    return os.environ.get("TODO_DIR") or default_dir()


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


def read_text(path):
    """A file's text exactly as stored, refused in one line when it is not UTF-8."""
    try:
        with open(path, encoding="utf-8", newline="") as f:
            return f.read()
    except UnicodeDecodeError:
        raise Refused(f"not UTF-8 text: {path}")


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
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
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
    return {"version": 1, "date": date.isoformat(), "ticks": {}, "marks": {}, "proposals": []}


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


LINK_RE = re.compile(r"\[([^\]]*)\]\(([^)]*)\)")
ESTIMATE_RE = re.compile(r"\s*\(~\d+(?:\.\d+)?[mh]\)\s*$")
VAGUE_RE = re.compile(r"\b(a bit|some time|a while)\b", re.IGNORECASE)


TAG_RE = re.compile(r"\s*\((due|by): (\d{4}-\d{2}-\d{2})\)")
LENGTH_RE = re.compile(r"\(~(\d+(?:\.\d+)?)([mh])\)\s*$")
# A meeting starts with its time: 9:30 AM, or 14:00 with no AM or PM.
TIME_RE = re.compile(r"^(?P<hour>[0-9]{1,2}):(?P<minute>[0-9]{2})(?:\s*(?P<half>[AaPp])\.?[Mm]\.?)?(?![0-9A-Za-z])")
# A line break in a reason would start a new line in the backlog, so free text that reaches
# a file is one line of printable characters. Tabs are allowed.
CONTROL_RE = re.compile("[\x00-\x08\x0a-\x1f\x7f-\x9f\u2028\u2029]")


def words(text):
    """The item's words, lowercased, without link URLs, the time estimate or a due or by
    date, so an item keeps its id when only its dates change."""
    text = TAG_RE.sub("", ESTIMATE_RE.sub("", LINK_RE.sub(r"\1", text)))
    return re.findall(r"[a-z0-9]+", text.lower())


def loose(text):
    """The item's text as a key: lowercased, spaces collapsed, links as their labels, without
    bold or code marks, the time estimate or a due or by date. Other punctuation and letters
    outside a-z count, so "Fix C++" and "Fix C#" are different items."""
    text = re.sub(r"[*`]", "", LINK_RE.sub(r"\1", text))
    return " ".join(ESTIMATE_RE.sub("", TAG_RE.sub("", text)).lower().split())


def norm(text):
    """loose() with each link's address after its label, so links to PR #12 in two repos
    are two items."""
    return loose(LINK_RE.sub(lambda m: f"{m.group(1)} <{m.group(2)}>", text))


def digest(text, size):
    return hashlib.sha1(text.encode()).hexdigest()[:size]


def slug(text, count=5):
    return "-".join(words(text)[:count]) or "item-" + digest(norm(text), 6)


# /daily and /eod word the same work differently from day to day. Two items are the same
# work when they share a link target and LINKED_OVERLAP of their other words, however many
# links they share, since an epic or a spec can head many different PRs. With no link on
# either, they need UNLINKED_OVERLAP of their words.
LINKED_OVERLAP = 0.5
UNLINKED_OVERLAP = 0.7
FILLER = frozenset("the a an of on to for and in with is at by".split())
# Stripped from each end of a word, so "C++" and "C#" stay two words.
EDGES = ".,;:!?()[]{}<>\"'*`"


def link_target(url):
    """A link's address as matched: its scheme and host lowercased, without a #fragment or a
    trailing slash. An empty address is no link."""
    try:
        parts = urllib.parse.urlsplit(url.strip())
    except ValueError:
        return url.strip()
    target = urllib.parse.urlunsplit((parts.scheme.lower(), parts.netloc.lower(), parts.path.rstrip("/"), parts.query, ""))
    return target or None


def work_key(text):
    """The link targets and the other words an item is matched by: lowercased, without the
    links, the time estimate, a due or by date or a filler word."""
    rest = TAG_RE.sub("", ESTIMATE_RE.sub("", LINK_RE.sub(" ", text)))
    links = {link_target(m.group(2)) for m in LINK_RE.finditer(text)} - {None}
    return links, {w.strip(EDGES) for w in rest.lower().split()} - FILLER - {""}


def overlap(a, b):
    return len(a & b) / len(a | b) if a | b else 1.0


def same_work(a, b):
    """Whether two work_key()s are the same work."""
    if not (a[0] or b[0]):
        return bool(a[1] and b[1]) and overlap(a[1], b[1]) >= UNLINKED_OVERLAP
    return bool(a[0] & b[0]) and overlap(a[1], b[1]) >= LINKED_OVERLAP


# /daily builds the list afresh from the review queue and the tracker, so an item dropped
# yesterday comes back unless /daily can ask whether it was dropped.
DROP_DAYS = 14


def drops_path():
    return os.path.join(todo_dir(), "dropped.json")


def read_drops():
    """The drops still remembered today: a JSON list of {text, links, words, day, expires}."""
    try:
        with open(drops_path()) as f:
            drops = json.load(f)
    except FileNotFoundError:
        return []
    except ValueError:
        drops = None
    if not (isinstance(drops, list) and all(is_drop(d) for d in drops)):
        raise Refused(f"{drops_path()} is not a list of drops; move it aside and todo.py starts a new one")
    return [d for d in drops if today() < as_date(d["expires"])]


def is_drop(d):
    """Whether d is a drop as remember() writes it, expiring no later than DROP_DAYS after its day."""
    strings = lambda v: isinstance(v, list) and all(isinstance(s, str) for s in v)
    if not (isinstance(d, dict) and isinstance(d.get("text"), str) and strings(d.get("links")) and strings(d.get("words"))):
        return False
    day, expires = as_date(d.get("day")), as_date(d.get("expires"))
    return bool(day and expires) and day <= expires <= day + datetime.timedelta(days=DROP_DAYS)


def drop_key(drop):
    return set(drop["links"]), set(drop["words"])


def remember(group, move, drops):
    """Under the lock, after a click on a card: a drop is remembered by each wording on the
    card for DROP_DAYS, and any other move forgets an earlier drop of the same work."""
    wordings = {}
    for p in group:
        links, words = work_key(p["text"])
        wordings.setdefault((frozenset(links), frozenset(words)), p["text"])
    kept = [d for d in drops if not any(same_work(drop_key(d), key) for key in wordings)]
    if move == "drop":
        day = today()
        kept += [{"text": text, "links": sorted(links), "words": sorted(words), "day": day.isoformat(),
                  "expires": (day + datetime.timedelta(days=DROP_DAYS)).isoformat()}
                 for (links, words), text in wordings.items()]
    if move == "drop" or kept != drops:
        atomic_write(drops_path(), json.dumps(kept, indent=2) + "\n")


def parse_draft(text, known=None, check=False):
    """Parse a draft into sections. `known` maps an item's key to the id it already has.
    With check, refuse text Obsidian would act on, here or once apply strips its tags.

    An item's key is its norm(). A copy with no link takes the key of the one linked item
    with its words, so a linked item and its plain copy share an id and a tick."""
    known = known or {}
    sections = {name: [] for name in SECTIONS}
    parsed = []
    current = None
    for line in text.splitlines():
        if line.startswith("## "):
            current = line[3:].strip()
            if current not in sections:
                raise Refused(f'unknown section "{current}"')
            continue
        if not line.strip():
            continue
        if current is None:
            raise Refused(f"text before the first section heading: {line.strip()}")
        item = parse_item(line)
        if item is None:
            raise Refused(f'not a list item under "{current}": {line.strip()}')
        if CONTROL_RE.search(item["text"]):
            raise Refused(f'an item under "{current}" has a control character')
        for text in (item["text"], TAG_RE.sub("", ESTIMATE_RE.sub("", item["text"]))) if check else ():
            reason = line_reason(text)
            if reason:
                raise Refused(f'an item under "{current}" has text {described(reason)}: {item["text"]}')
        if not ESTIMATE_RE.search(item["text"]):
            raise Refused(f"no time estimate like (~15m): {item['text']}")
        if current == "Meetings" and start_of(item["text"]) is None:
            raise Refused(f"a meeting starts with its time, like 9:30 AM or 14:00: {item['text']}")
        vague = VAGUE_RE.search(item["text"])
        if vague:
            raise Refused(f'vague time "{vague.group(1)}": {item["text"]}')
        for kind, value in TAG_RE.findall(item["text"]):
            if not is_date(value):
                raise Refused(f'bad {kind} date "{value}": {item["text"]}')
        parsed.append((current, item))
    linked = {}
    for _, item in parsed:
        if LINK_RE.search(item["text"]):
            linked.setdefault(loose(item["text"]), set()).add(norm(item["text"]))
    for name, item in parsed:
        key = norm(item["text"])
        variants = () if LINK_RE.search(item["text"]) else linked.get(key, ())
        if len(variants) == 1:
            key = next(iter(variants))
        made = not item["id"] and key not in known
        item["id"] = item["id"] or known.get(key) or slug(item["text"])
        sections[name].append(dict(item, key=key, made=made))
    unique_ids(sections)
    for name, items in sections.items():
        ids = [item["id"] for item in items]
        for twice in sorted({i for i in ids if ids.count(i) > 1}):
            raise Refused(f'id "{twice}" appears twice under "{name}"')
    # A meeting has no tick, so an id under Meetings and elsewhere could not be ticked.
    meetings = {item["id"] for item in sections["Meetings"]}
    for name, items in sections.items():
        for item in items if name != "Meetings" else ():
            if item["id"] in meetings:
                raise Refused(f'"{item["id"]}" is a meeting, so it may not also be under "{name}"')
    # One tick marks every item with an id, so one id never covers two different items.
    texts = {}
    for item in (item for items in sections.values() for item in items):
        texts.setdefault(item["id"], {}).setdefault(item["key"], item["text"])
    for item_id, seen in texts.items():
        if len(seen) > 1:
            first, second = list(seen.values())[:2]
            raise Refused(f'id "{item_id}" is on two items with different text: "{first}" and "{second}"')
    for name, cap in CAPS.items():
        if len(sections[name]) > cap:
            raise Refused(f'"{name}" holds at most {cap} items, got {len(sections[name])}')
    return sections


def unique_ids(sections):
    """Give items with different text different ids. A pinned id, or one an item kept from
    the list it replaces, stays. An id made from the first five words gains a hash of the
    text when an item with other text holds it too, so one tick marks one item."""
    items = [item for section in sections.values() for item in section]
    keys, kept = {}, {}
    for item in items:
        keys.setdefault(item["id"], set()).add(item["key"])
        if not item["made"]:
            kept.setdefault(item["id"], set()).add(item["key"])
    for item in items:
        if item["made"] and len(keys[item["id"]]) > 1 and item["key"] not in kept.get(item["id"], ()):
            item["id"] += "-" + digest(item["key"], 6)
    for item in items:
        del item["made"]


def render(date, sections):
    out = [f"<!-- todo v1 date:{date.isoformat()} -->", f"# To-do for {date:%A, %B} {date.day}", ""]
    for name in SECTIONS:
        out.append(f"## {name}")
        for item in sections[name]:
            attrs = "".join(f" {k}:{v}" for k, v in item["attrs"].items())
            box = "" if name == "Meetings" else "[ ] "
            out.append(f"- {box}{item['text']} <!-- id:{item['id']}{attrs} -->")
        out.append("")
    return "\n".join(out)


def known_ids(sections):
    """Text-to-id for the items on the current list, so a rewrite keeps their ids."""
    return {i["key"]: i["id"] for items in sections.values() for i in items}


def read_input(args, usage):
    if len(args) > 1:
        raise Refused(f"usage: todo.py {usage}")
    if args:
        text = read_text(readable(args[0]))
    elif os.environ.get("TODO_SCRATCH"):
        raise Refused("will not read stdin with TODO_SCRATCH set, give a file inside it")
    else:
        try:
            text = sys.stdin.buffer.read().decode("utf-8")
        except UnicodeDecodeError:
            raise Refused("not UTF-8 text: stdin")
    return text[1:] if text.startswith("\ufeff") else text


def cmd_write(args):
    text = read_input(args, "write [DRAFT]")
    with locked_state() as state:
        try:
            _, old = read_list()
        except Refused as e:
            raise Refused(f"will not replace a list it cannot read, fix or move {list_path()} first: {e}")
        sections = parse_draft(text, known_ids(old), check=True)
        if not any(sections.values()):
            raise Refused("the draft has no items")
        if state["date"] != today().isoformat():
            # A new day that `archive` did not start, as with a list written by hand: the old
            # ticks and marks go. Proposals nobody clicked stay, so they show again until chosen.
            state["date"] = today().isoformat()
            state["ticks"], state["marks"] = {}, {}
        firsts = first_items(sections)
        state["ticks"] = {i: t for i, t in state["ticks"].items()
                          if i in firsts and tick_of(state, firsts[i])}
        meetings = {m["id"]: m for m in sections["Meetings"]}
        state["marks"] = {i: m for i, m in state["marks"].items()
                          if i in meetings and held(state["marks"], meetings[i])}
        atomic_write(list_path(), render(today(), sections))
        record, run = state.get("promoted"), os.environ.get("TODO_RUN_ID")
        # A list plans what its own run's promote pulled, even one just before midnight.
        # Without a run, it plans what a promote pulled that day.
        if (isinstance(record, dict) and record.get("run") == run
                and (run or record.get("date") == today().isoformat())):
            # Dated by the list, so a later run that day, which writes it again, plans them too.
            record["written"], record["date"] = True, today().isoformat()
    print(list_path())
    return 0


HEADER_RE = re.compile(r"^<!-- todo v1 date:(\d{4}-\d{2}-\d{2}) -->$")


def read_list():
    """Return (date, sections) from today.md, or (None, empty sections) when there is none."""
    try:
        text = read_text(list_path())
    except FileNotFoundError:
        return None, {name: [] for name in SECTIONS}
    m = HEADER_RE.match(text.split("\n", 1)[0])
    if not m:
        raise Refused(f"{list_path()} has no todo header line")
    body = re.split(r"^(?=## )", text, maxsplit=1, flags=re.MULTILINE)[1:]
    return datetime.date.fromisoformat(m.group(1)), parse_draft("".join(body))


def read_state():
    try:
        with open(state_path()) as f:
            state = json.load(f)
    except FileNotFoundError:
        return empty_state(today())
    except ValueError:
        state = None
    if not (isinstance(state, dict) and is_date(state.get("date"))
            and isinstance(state.get("ticks"), dict) and isinstance(state.get("marks", {}), dict)
            and isinstance(state.get("proposals"), list)):
        raise Refused(f"{state_path()} is not a todo sidecar; move it aside and todo.py starts a new one")
    # A sidecar from before marks has none: every meeting on it was attended.
    state.setdefault("marks", {})
    return state


def first_items(sections, skip=()):
    """Each id's first item in section order, so an id listed in three sections counts once.
    Meetings are never in it: they take no tick, no count and no move."""
    out = {}
    for name in SECTIONS:
        if name not in skip and name != "Meetings":
            for item in sections[name]:
                out.setdefault(item["id"], item)
    return out


def text_hash(item):
    return digest(item["key"], 12)


def held(entries, item):
    """The tick or mark under the item's id, when it was made while the item had the text it
    has now. A pinned id on a new item does not inherit the old item's tick or mark, and one
    with no hash of its text marks nothing."""
    entry = entries.get(item["id"])
    if isinstance(entry, dict) and entry.get("hash") == text_hash(item):
        return entry
    return None


def tick_of(state, item):
    return held(state["ticks"], item)


def missed(state, meeting):
    """Every meeting is attended unless you marked this one, as it reads now, missed."""
    mark = held(state["marks"], meeting)
    return mark is not None and mark.get("status") == "missed"


def by_hand(tick):
    """A tick you made. An unattended run's tick shows as done, but /eod must still propose
    a move for the item, so dropping it waits for your click."""
    return tick is not None and tick.get("source") == "hand"


def row(item, tick):
    """A display row. `by` is a soft end-of-week target and always reads "by <day>";
    `due` is a hard deadline."""
    tags = dict(TAG_RE.findall(item["text"]))
    due, by = tags.get("due"), tags.get("by")
    when = None
    if due:
        when = "due today" if due == today().isoformat() else f"due {short(datetime.date.fromisoformat(due))}"
    elif by:
        when = f"by {short(datetime.date.fromisoformat(by))}"
    return {"id": item["id"], "text": TAG_RE.sub("", item["text"]), "attrs": item["attrs"],
            "done": tick is not None, "ticked": tick and tick.get("source"), "due": due, "by": by, "when": when}


def start_of(text):
    """A meeting's start in minutes after midnight, or None when the text does not start with
    a time."""
    m = TIME_RE.match(text)
    if not m:
        return None
    hour, minute, half = int(m["hour"]), int(m["minute"]), (m["half"] or "").lower()
    if minute > 59 or (not 1 <= hour <= 12 if half else hour > 23):
        return None
    if half:
        hour = hour % 12 + (12 if half == "p" else 0)
    return hour * 60 + minute


def hhmm(minutes):
    return f"{minutes // 60:02d}:{minutes % 60:02d}"


def meeting_row(item, status):
    """A meeting's row: never done, with its start, its end, which is the start plus the
    estimate and at most midnight, and whether you attended it."""
    start = start_of(item["text"])
    amount, unit = LENGTH_RE.search(item["text"]).groups()
    length = round(min(float(amount) * (60 if unit == "h" else 1), 24 * 60))
    return dict(row(item, None), time=hhmm(start), ends=hhmm(min(start + length, 24 * 60)), status=status)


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
    when = lambda: day_label(datetime.date.fromisoformat(m["date"]), today())
    return {
        "tomorrow": when,
        "today": when,
        "week": lambda: f"This week (by {day('by')})",
        "nextweek": lambda: f"Next week (by {day('by')})",
        "warm": lambda: f"Warm (next {day('date')})",
        "ice": lambda: f"Ice: {m['reason']}",
        "drop": lambda: "Drop",
    }[m["move"]]()


def view():
    date, sections = read_list()
    state = read_state()
    ticks = {i: tick_of(state, item) for i, item in first_items(sections).items()}
    buttons = offers(today())
    out = []
    for name in SECTIONS:
        if name == "Meetings":
            rows = sorted((meeting_row(item, "missed" if missed(state, item) else "attended")
                           for item in sections[name]), key=lambda r: r["time"])
        else:
            rows = [row(item, ticks[item["id"]]) for item in sections[name]]
        if name not in ("Meetings", "Step-by-step order"):
            rows = ordered(rows, today().isoformat())
        out.append({"name": name, "ticks": name != "Meetings", "items": rows})
    return {
        "date": date.isoformat() if date else None,
        "done": sum(1 for t in ticks.values() if t),
        "confirmed": sum(1 for t in ticks.values() if by_hand(t)),
        "total": len(ticks),
        "sections": out,
        "proposals": [card(card_id, g) for card_id, g in cards([current(p, buttons) for p in state["proposals"]])],
        "offers": buttons,
    }


def click_of(proposal, index):
    """The click that chose a proposal, or None. A choice saved before clicks were stamped
    belongs to its own proposal alone."""
    choice = proposal["choice"]
    return choice and choice.get("click", f"own:{index}")


def grouped(proposals):
    """The proposals in groups of the same work, newest first in each, and the groups in the
    order of their newest. A proposal joins the first group holding one with its text or the
    same work, unless the group holds another click, or another item from its own list."""
    keys = [work_key(p["text"]) for p in proposals]
    texts = [norm(p["text"]) for p in proposals]
    clicks = [click_of(p, i) for i, p in enumerate(proposals)]

    def matches(i, j):
        return texts[i] == texts[j] or same_work(keys[i], keys[j])

    def apart(i, j):
        a, b = proposals[i], proposals[j]
        return clicks[i] != clicks[j] or (a.get("proposed_on") == b.get("proposed_on") and a["id"] != b["id"])

    groups = []
    for i in sorted(range(len(proposals)), key=lambda i: (proposals[i].get("proposed_on") or "", i), reverse=True):
        group = next((g for g in groups if any(matches(i, j) for j in g) and not any(apart(i, j) for j in g)), None)
        if group is None:
            groups.append([i])
        else:
            group.append(i)
    return [[proposals[i] for i in g] for g in sorted(groups, key=lambda g: g[0])]


def cards(proposals):
    """The groups with the id a click names each by: its newest proposal's id, with a digest
    of that proposal's day and text added when two groups share it, longer when two digests
    would match. A click changes neither, so it keeps the id a display shows."""
    groups = grouped(proposals)
    shared = collections.Counter(g[0]["id"] for g in groups)
    ids = []
    for lead in (g[0] for g in groups):
        if shared[lead["id"]] == 1:
            ids.append(lead["id"])
            continue
        full = digest(json.dumps([lead.get("proposed_on"), lead["text"]]), 40)
        longer = (f'{lead["id"]}-{full[:n]}' for n in range(4, 41, 4))
        ids.append(next((c for c in longer if c not in ids), f'{lead["id"]}-{full}-{len(ids)}'))
    return list(zip(ids, groups))


def card(card_id, group):
    """One group as a display shows it: its newest proposal, the other days it was proposed,
    and the click that chose them all, if one did."""
    lead = group[0]
    choice = lead["choice"]
    days = {d for p in group for d in [p.get("proposed_on"), *p.get("earlier", [])]} - {lead.get("proposed_on"), None}
    return dict(lead, id=card_id, text=TAG_RE.sub("", lead["text"]), label=move_label(lead),
                choice=choice and dict(choice, label=move_label(choice)), also_proposed=sorted(days))


# The button a dated move takes on a day that has none of its own. Every day offers
# tomorrow, and one of this week and next week.
STAND_IN = {"week": "nextweek", "nextweek": "week", "today": "tomorrow"}


def current(proposal, buttons):
    """A dated proposal as a button files it today, so a tomorrow made on Thursday reads
    Monday on Friday. Warm, ice and drop stay as proposed."""
    if proposal["move"] in ("warm", "ice", "drop"):
        return proposal
    by_move = {o["move"]: o for o in buttons}
    offer = by_move.get(proposal["move"]) or by_move[STAND_IN[proposal["move"]]]
    return dict(proposal, move=offer["move"], date=offer["date"], by=offer.get("by"))


def cmd_show(args):
    print(json.dumps(view(), indent=2))
    return 0


def cmd_dropped(args):
    """dropped: the drops remembered today, as JSON, for /daily to leave out."""
    if args:
        raise Refused("usage: todo.py dropped")
    print(json.dumps(read_drops(), indent=2))
    return 0


def cmd_match(args):
    """match TEXT... | match --file PATH: for each item, or each item line of PATH such as a
    draft list, the day the same work was dropped, as JSON [{text, dropped_on}], with
    dropped_on null when it was not dropped in the last DROP_DAYS."""
    usage = "usage: todo.py match TEXT... | match --file PATH"
    if args[:1] == ["--file"]:
        if len(args) != 2:
            raise Refused(usage)
        items = (parse_item(line) for line in read_text(readable(args[1])).splitlines())
        texts = [item["text"] for item in items if item]
    elif os.environ.get("TODO_SCRATCH"):
        raise Refused("will not take item text as arguments with TODO_SCRATCH set, give a file inside it")
    elif args:
        texts = args
    else:
        raise Refused(usage)
    drops = read_drops()
    print(json.dumps([{"text": text, "dropped_on": next(
        (d["day"] for d in drops if same_work(drop_key(d), work_key(text))), None)} for text in texts], indent=2))
    return 0


def now():
    return datetime.datetime.now().isoformat(timespec="seconds")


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
        sections = read_list()[1]
        item = first_items(sections).get(item_id)
        if item is None and any(m["id"] == item_id for m in sections["Meetings"]):
            raise Refused(f'"{item_id}" is a meeting, which has no tick')
        if item is None:
            raise Refused(f'no item "{item_id}" on the list')
        if not by_hand(tick_of(state, item)):
            source = "run" if os.environ.get("TODO_RUN") else "hand"
            state["ticks"][item_id] = {"at": now(), "hash": text_hash(item), "source": source}
    return 0


def cmd_meeting(args):
    """meeting ID missed|attended: mark a meeting you missed, or clear the mark. A meeting
    is attended unless marked, so attended stores nothing."""
    if len(args) != 2 or args[1] not in ("missed", "attended"):
        raise Refused("usage: meeting ID missed|attended")
    item_id = args[0].lower()
    with locked_state() as state:
        meeting = next((m for m in read_list()[1]["Meetings"] if m["id"] == item_id), None)
        if meeting is None:
            raise Refused(f'no meeting "{item_id}" on the list')
        if args[1] == "missed":
            state["marks"][item_id] = {"status": "missed", "at": now(), "hash": text_hash(meeting)}
        else:
            state["marks"].pop(item_id, None)
    return 0


MOVES = ["tomorrow", "today", "week", "nextweek", "warm", "ice", "drop"]


def as_date(value):
    """value as a date when it is one written YYYY-MM-DD, else None. Python 3.11 and later
    also read other forms, such as 20261207, which todo.py does not write."""
    if isinstance(value, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        try:
            return datetime.date.fromisoformat(value)
        except ValueError:
            pass
    return None


def is_date(value):
    return as_date(value) is not None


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


def day_label(date, day):
    """How a display seen on day names date: Today, Tomorrow (Tue 12-15) for the next
    calendar day, otherwise the date alone, so a Friday's next working day reads Mon 12-14."""
    if date == day:
        return "Today"
    if date == day + datetime.timedelta(days=1):
        return f"Tomorrow ({short(date)})"
    return short(date)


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
    out = [{"move": "tomorrow", "label": day_label(nxt, day), "date": nxt.isoformat()}]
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
        active = value is not None and line_reason(value)
        if active:
            raise Refused(f'"{item_id}" has text Obsidian {active[0]} in its {field}'
                          + (f", so {active[1]}" if active[1] else ""))
    if move not in MOVES:
        raise Refused(f'unknown move "{move}" for "{item_id}", use {", ".join(MOVES[:-1])} or drop')
    if move == "warm" and not is_date(next_date):
        raise Refused(f'"{item_id}" moves to warm and needs "next" as YYYY-MM-DD')
    if move == "ice" and not str(reason or "").strip():
        raise Refused(f'"{item_id}" moves to ice and needs a "reason"')


def check_move(m, unticked, hand_ticked):
    if m["id"] in hand_ticked:
        raise Refused(f'"{m["id"]}" is ticked done and needs no move')
    if m["id"] not in unticked:
        raise Refused(f'no unticked item "{m["id"]}" outside the Radar and Meetings')
    check_fields(m["id"], m["move"], m.get("next"), m.get("reason"))


def cmd_propose(args):
    """propose [MOVES]: /eod's moves for unticked items, a JSON list of {id, move, next?, reason?}.

    Every item outside the Radar and Meetings that you did not tick needs exactly one move,
    including one an unattended run ticked; Radar items already live in the backlog, and
    meetings take no tick. A new proposal replaces an unchosen one with the same text, and
    takes the click of a chosen one with the same text. Other proposals stay until a click
    files them, and `show` puts those for the same work on one card.
    """
    moves = read_moves(args)
    list_date, sections = read_list()
    if list_date is None:
        raise Refused("no list to propose moves for")
    with locked_state() as state:
        items = first_items(sections, skip=("Radar",))
        unticked = [i for i, item in items.items() if not by_hand(tick_of(state, item))]
        for m in moves.values():
            check_move(m, unticked, set(items) - set(unticked))
        for item_id in unticked:
            if item_id not in moves:
                if tick_of(state, items[item_id]):
                    raise Refused(f'no move for "{item_id}", which the run ticked: propose drop')
                raise Refused(f'no move for "{item_id}"')
        dated = {m["id"]: resolve(m["id"], m["move"], list_date, m.get("next")) for m in moves.values()}
        replaced = {i: [p for p in state["proposals"] if replaces(p, items[i]["text"])] for i in moves}
        clicked = {i: clicked_with(state["proposals"], items[i]["text"]) for i in moves}
        gone = {id(p) for old in replaced.values() for p in old}
        kept = [p for p in state["proposals"] if id(p) not in gone]
        state["proposals"] = kept + [dict({
            "id": m["id"],
            "text": items[m["id"]]["text"],
            "move": m["move"],
            "date": dated[m["id"]][0],
            "by": dated[m["id"]][1],
            "reason": m.get("reason"),
            "proposed_on": list_date.isoformat(),
            "earlier": sorted({d for p in replaced[m["id"]] for d in [p.get("proposed_on"), *p.get("earlier", [])]}
                              - {list_date.isoformat(), None}),
            "choice": None,
        }, **taken(clicked[m["id"]])) for m in moves.values()]
    return 0


def replaces(proposal, text):
    """Whether a new proposal for an item replaces an old one: an unchosen one with the same
    text. An id alone can name another item on another day, and a choice is never lost."""
    return not proposal["choice"] and norm(proposal["text"]) == norm(text)


def clicked_with(proposals, text):
    """The newest proposal a click chose with this text, or None. Same text is the same item,
    so a new proposal for it takes that click and joins its card, and apply files it once."""
    same = [p for p in proposals if p["choice"] and norm(p["text"]) == norm(text)]
    return sorted(same, key=lambda p: p.get("proposed_on") or "")[-1] if same else None


def taken(proposal):
    """The fields a new proposal takes from the clicked one it joins: the click, and the
    backlog line an interrupted apply saved for it."""
    if proposal is None:
        return {}
    return {"choice": dict(proposal["choice"]), **({"line": proposal["line"]} if "line" in proposal else {})}


def cmd_choose(args):
    """choose ID MOVE [--next YYYY-MM-DD] [--reason TEXT]: a click on a proposed move.

    Dates for tomorrow and this week count from the day of the click. Choosing the move
    that was proposed reuses its next date or reason when none is given. ID is the card's
    id from `show`, and the click is for every proposal on the card.
    """
    rest = args[2:]
    flags = dict(zip(rest[::2], rest[1::2]))
    if len(args) < 2 or len(rest) % 2 or not set(flags) <= {"--next", "--reason"}:
        raise Refused("usage: choose ID MOVE [--next YYYY-MM-DD] [--reason TEXT]")
    item_id, move = args[0].lower(), args[1]
    with locked():
        state = read_state()
        group = next((g for card_id, g in cards(state["proposals"]) if card_id == item_id), None)
        if group is None:
            raise Refused(f'no proposed move for "{item_id}"')
        proposal = group[0]
        same = move == proposal["move"]
        next_date = flags.get("--next") or (proposal["date"] if same else None)
        reason = flags.get("--reason") or (proposal["reason"] if same else None)
        check_fields(item_id, move, next_date, reason)
        date, by = resolve(item_id, move, today(), next_date)
        drops = read_drops()
        click = secrets.token_hex(6)
        for p in group:
            p["choice"] = {"move": move, "date": date, "by": by, "reason": reason, "click": click}
            p.pop("line", None)
            p.pop("skipped", None)
        # The click is saved before the drop, so a crash between them cannot leave a drop no click made.
        save_state(state)
        remember(group, move, drops)
    return 0


def cmd_wipe(args):
    """wipe [--force]: move today.md, its ticks and its marks to archive/<the list's day>/
    after /eod has read them. Proposals stay.

    Refuses while an item outside the Radar and Meetings has neither your tick nor a move proposed for
    this list, since the wipe would lose it. A tick an unattended run made does not count.
    --force wipes anyway.
    """
    if args not in ([], ["--force"]):
        raise Refused("usage: wipe [--force]")
    with locked_state() as state:
        list_date, sections = read_list()
        if list_date is None:
            state["ticks"], state["marks"] = {}, {}
            return 0
        if args != ["--force"]:
            proposed = {p["id"] for p in state["proposals"] if p.get("proposed_on") == list_date.isoformat()}
            for item_id, item in first_items(sections, skip=("Radar",)).items():
                tick = tick_of(state, item)
                if item_id in proposed or by_hand(tick):
                    continue
                if tick:
                    raise Refused(f'"{item_id}" was ticked by the run, not by you, and has no proposed move: '
                                  "propose drop, or wipe --force")
                raise Refused(f'"{item_id}" is unticked and has no proposed move: propose one, or wipe --force')
        folder = archive_folder(list_date)
        os.makedirs(folder, exist_ok=True)
        atomic_write(os.path.join(folder, "today.state.json"), json.dumps(state, indent=2) + "\n")
        os.replace(list_path(), os.path.join(folder, "today.md"))
        state["ticks"], state["marks"] = {}, {}
    return 0


def archive_dir():
    return os.path.join(todo_dir(), "archive")


ARCHIVE_NAME_RE = re.compile(r"(\d{4}-\d{2}-\d{2})(?:-\d+)?")


def archive_folder(day, new=True):
    """archive/<day>, or <day>-2, -3 and on when that day had more than one list. With new,
    the first that holds no list yet; without, the last that holds one."""
    base = os.path.join(archive_dir(), day.isoformat())
    folder, last, n = base, base, 1
    while os.path.exists(os.path.join(folder, "today.md")):
        last, n = folder, n + 1
        folder = f"{base}-{n}"
    return folder if new else last


REPORT_LISTS = ("unread_ticks", "run_ticks", "unticked")


def kept_path():
    return os.path.join(todo_dir(), "run", "daily-last-list.json")


def read_kept():
    """The report an earlier daily run kept, or None when there is none or it is not one."""
    try:
        with open(kept_path(), encoding="utf-8") as f:
            kept = json.load(f)
    except (OSError, ValueError):
        return None
    if isinstance(kept, dict) and all(isinstance(kept.get(key), list)
                                      and all(isinstance(entry, str) for entry in kept[key])
                                      for key in REPORT_LISTS):
        return kept
    return None


def keep_report(report):
    """The report an unattended daily run gets, which stays in run/ until one succeeds. With
    nothing new to archive, as on a retry, it is the kept one. After a day with no list, it
    is the kept one with that day's added. After a day with a list, it is that day's alone,
    since the list planned the kept one's items again."""
    kept = read_kept()
    if report["date"] is None:
        return kept or report
    if kept and not report["list"]:
        report.update({key: list(dict.fromkeys(kept[key] + report[key])) for key in REPORT_LISTS})
    atomic_write(kept_path(), json.dumps(report) + "\n")
    return report


def cmd_archive(args):
    """archive [--keep]: move an earlier day's list and sidecar to archive/<day>/ before
    /daily writes today's.

    The sidecar starts on today with no ticks or marks and keeps its proposals, so the next apply
    still files them. Prints whether that day had a list, the items you ticked on it, which
    /eod never read if it did not finish, apart from them the items only an unattended run
    ticked, which are not done until you say so, and the items outside the Radar and
    Meetings that nobody ticked or gave a move. With --keep, prints keep_report's report instead.
    """
    if args not in ([], ["--keep"]):
        raise Refused("usage: archive [--keep]")
    report = {"date": None, "folder": None, "list": False, "unread_ticks": [], "run_ticks": [], "unticked": []}
    with locked_state() as state:
        try:
            list_date, sections = read_list()
        except Refused as e:
            raise Refused(f"will not archive a list it cannot read, fix or move {list_path()} first: {e}")
        day = list_date or datetime.date.fromisoformat(state["date"])
        if day < today():
            # With no list, /eod's wipe archived it with the state of that moment: keep that.
            folder = archive_folder(day, new=list_date is not None)
            os.makedirs(folder, exist_ok=True)
            kept = os.path.join(folder, "today.state.json")
            if list_date is not None:
                os.replace(list_path(), os.path.join(folder, "today.md"))
            if list_date is not None or not os.path.exists(kept):
                atomic_write(kept, json.dumps(state, indent=2) + "\n")
            bare = lambda item: TAG_RE.sub("", ESTIMATE_RE.sub("", item["text"]))
            ticks = [(bare(item), tick_of(state, item)) for item in first_items(sections).values()]
            proposed = {p["id"] for p in state["proposals"] if p.get("proposed_on") == day.isoformat()}
            report = {"date": day.isoformat(), "folder": folder,
                      "list": os.path.exists(os.path.join(folder, "today.md")),
                      "unread_ticks": [text for text, tick in ticks if by_hand(tick)],
                      "run_ticks": [text for text, tick in ticks if tick and not by_hand(tick)],
                      "unticked": [bare(item) for item_id, item in first_items(sections, skip=("Radar",)).items()
                                   if item_id not in proposed and not tick_of(state, item)]}
            state["date"] = today().isoformat()
            state["ticks"], state["marks"] = {}, {}
        if args:
            report = keep_report(report)
    oldest = (today() - datetime.timedelta(days=13)).isoformat()
    with contextlib.suppress(FileNotFoundError):
        for name in os.listdir(archive_dir()):
            m = ARCHIVE_NAME_RE.fullmatch(name)
            if m and is_date(m.group(1)) and m.group(1) < oldest:
                shutil.rmtree(os.path.join(archive_dir(), name))
    print(json.dumps(report))
    return 0


# Which backlog heading each move files under, matched by a word in the heading.
MOVE_SECTION = {"tomorrow": "Scheduled", "today": "Scheduled", "week": "Scheduled",
                "nextweek": "Scheduled", "warm": "Warm", "ice": "On ice"}
NEW_HEADING = {"Scheduled": "## 🗓 Scheduled", "Warm": "## 🔥 Warm", "On ice": "## 🧊 On ice"}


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
    """Insert entry after the last non-blank line of the first `## ` section naming word,
    adding that section at the end when the backlog has none, and return where it went. A
    CRLF backlog stays CRLF."""
    end = "\r" if lines and lines[0].endswith("\r") else ""
    span = section_span(lines, word)
    if span is None:
        tail = len(lines) - 1 if lines and not lines[-1].strip() else len(lines)
        lines[tail:tail] = [end, NEW_HEADING[word] + end]
        span = range(tail + 2, tail + 2)
    last = max(n for n in range(span.start - 1, span.stop) if lines[n].strip())
    lines.insert(last + 1, entry + end)
    return last + 1


def backlog_arg(args, command):
    """The --backlog PATH a backlog command may write: inside TODO_WRITE_ROOT, the
    TODO_BACKLOG file when that is set, and never a symlink to somewhere else."""
    if len(args) != 2 or args[0] != "--backlog":
        raise Refused(f"usage: {command} --backlog PATH")
    path = writable(args[1])
    backlog = os.environ.get("TODO_BACKLOG")
    if backlog and os.path.realpath(path) != os.path.realpath(backlog):
        raise Refused(f"will touch only TODO_BACKLOG, not {os.path.realpath(path)}")
    if os.path.islink(path):
        raise Refused(f"will not replace a symlink: {path}")
    return path


def cmd_apply(args):
    """apply --backlog PATH: file every click once, then forget the proposals it chose.

    Unclicked proposals stay. Each clicked move's backlog line is saved in the sidecar
    before the backlog is written, and a line already in the backlog is not filed again,
    so an apply run again after a failure at any step files each move once, and two clicks
    that make the same line file it once.
    """
    path = backlog_arg(args, "apply")
    with locked_state() as state:
        clicks = {}
        for i, p in enumerate(state["proposals"]):
            if p["choice"]:
                clicks.setdefault(click_of(p, i), []).append(p)
        # A click files once, from the newest proposal it chose.
        chosen = [(sorted(group, key=lambda p: p.get("proposed_on") or "")[-1], group) for group in clicks.values()]
        for proposal, _ in chosen:
            if proposal["choice"]["move"] != "drop":
                proposal.setdefault("line", backlog_line(proposal))
        save_state(state)
        lines = read_text(path).split("\n")
        there = {line.rstrip("\r") for line in lines}
        due = [(p, g) for p, g in chosen if "line" in p and p["line"] not in there]
        for proposal, group in due:
            if proposal["line"] in there:
                continue
            placed = list(lines)
            n = file_under(placed, MOVE_SECTION[proposal["choice"]["move"]], proposal["line"])
            reason = active_reason(proposal["line"], n in inert_lines(placed))
            if reason:
                # Back to unclicked, so it shows again, with why, and a click on drop clears it.
                skipped = f"its line has text Obsidian {reason[0]}"
                print(f'skipped "{proposal["id"]}": {skipped}: {proposal["line"]}')
                del proposal["line"]
                for p in group:
                    p["choice"] = None
                    p["skipped"] = skipped
            else:
                lines = placed
                there.add(proposal["line"])
        if any(p["choice"] for p, _ in due):
            atomic_write(path, "\n".join(lines), umask_mode())
        filed = [g for p, g in chosen if p["choice"]]
        gone = {id(p) for g in filed for p in g}
        state["proposals"] = [p for p in state["proposals"] if id(p) not in gone]
        print(f"filed {len(filed)} of {len(filed) + len(grouped(state['proposals']))} proposed moves")
    return 0


SCHEDULED_RE = re.compile(r"- \[ \] \[(\d{4}-\d{2}-\d{2})\] (.+)")
RECURRING_RE = re.compile(r"- \[ \] \[every: (\w+)\] (.+) \(last: (\d{4}-\d{2}-\d{2})\)")
WEEKDAYS = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]


def section_span(lines, word):
    """The line numbers under the first `## ` heading naming word, or None."""
    start = next((n for n, line in enumerate(lines) if line.startswith("## ") and word in line), None)
    if start is None:
        return None
    end = next((n for n in range(start + 1, len(lines)) if lines[n].startswith("## ")), len(lines))
    return range(start + 1, end)


def recurring_due(every, last, day):
    if not is_date(last):
        return False
    last = datetime.date.fromisoformat(last)
    if every == "daily":
        return last < day
    if every == "weekly":
        return (day - last).days >= 7
    if every == "monthly":
        return (last.year, last.month) < (day.year, day.month)
    if every in WEEKDAYS:
        return day.weekday() == WEEKDAYS.index(every) and last != day
    return False


def promoted(lines, day):
    """The backlog with due Scheduled lines removed and due Recurring lines' (last:) set
    to day, and what that pulled. Every other byte stays. A due line with indented lines
    under it, past any blank ones, stays too, since removing it would leave them under the
    line above: it is printed as held."""
    out = {"scheduled": [], "recurring": [], "held": []}
    drop, bump = set(), {}
    for n in section_span(lines, "Scheduled") or ():
        m = SCHEDULED_RE.fullmatch(lines[n].rstrip())
        if m and is_date(m.group(1)) and m.group(1) <= day.isoformat():
            item = {"date": m.group(1), "text": m.group(2)}
            nxt = next((line for line in lines[n + 1:] if line.strip()), "")
            if nxt[:1] in (" ", "\t"):
                out["held"].append(item)
            else:
                drop.add(n)
                out["scheduled"].append(item)
    for n in section_span(lines, "Recurring") or ():
        m = RECURRING_RE.fullmatch(lines[n].rstrip())
        if m and recurring_due(m.group(1).lower(), m.group(3), day):
            bump[n] = lines[n][:m.start(3)] + day.isoformat() + lines[n][m.end(3):]
            out["recurring"].append({"every": m.group(1).lower(), "text": m.group(2)})
    new = [bump.get(n, line) for n, line in enumerate(lines) if n not in drop]
    return new, out


def cmd_promote(args):
    """promote --backlog PATH: /daily's step that pulls due Scheduled items and spawns due
    Recurring ones, done here so the run never edits the backlog itself.

    Prints what it pulled as JSON. What it pulled is kept in the sidecar before the backlog
    is written, until the same run (TODO_RUN_ID) writes a list, so a retry after a failed
    run prints it again, on the same day or a later one.
    """
    path = backlog_arg(args, "promote")
    day = today()
    with locked_state() as state:
        lines = read_text(path).split("\n")
        new, pulled = promoted(lines, day)
        record = state.get("promoted")
        if not (isinstance(record, dict)
                and (record.get("date") == day.isoformat() or record.get("written", True) is False)):
            record = {"scheduled": [], "recurring": [], "written": False}
        record["date"], record["run"] = day.isoformat(), os.environ.get("TODO_RUN_ID")
        for kind in ("scheduled", "recurring"):
            added = [p for p in pulled[kind] if p not in record[kind]]
            record[kind] += added
            if added:
                record["written"] = False
        state["promoted"] = record
        save_state(state)
        if new != lines:
            atomic_write(path, "\n".join(new), umask_mode())
    print(json.dumps({"scheduled": record["scheduled"], "recurring": record["recurring"],
                      "held": pulled["held"]}))
    return 0


def note_key(line):
    """A note line as note-put compares it: trailing spaces trimmed, any checkbox state the
    same, and blank lines and empty template bullets ("-", "- [ ]") all ""."""
    line = re.sub(r"^(\s*[-*] )\[[ xX~-]\]", r"\1[ ]", line.rstrip())
    return "" if re.fullmatch(r"\s*[-*]( \[ \])?", line) else line


def lost_line(old, new):
    """The first line of old that new does not keep, in order, or None."""
    kept = iter(note_key(line) for line in new.split("\n"))
    for line in old.split("\n"):
        if note_key(line) and not any(note_key(line) == candidate for candidate in kept):
            return line.rstrip()
    return None


# What Obsidian runs, fetches or hides when it shows a note: Dataview blocks and inline
# queries, DataviewJS, Bases, Templater tags, JavaScript fences, embeds and images in any
# form, raw HTML, comments, link reference definitions, and the entities that could spell
# any of them. A line may sit in a callout or a list, so a fence or a definition may
# follow ">", list markers and indent. It is a denylist, kept to what the vault runs.
CONTAINER = r"[\s>*+\-\d.)]*"
RUNNING_FENCES = {"base", "dataview", "dataviewjs", "js", "javascript"}
RUN_RE = re.compile(
    r"dataviewjs|\$=|<%|%>|!\["
    r"|^" + CONTAINER + r"(`{3,}|~{3,})\s*(" + "|".join(sorted(RUNNING_FENCES)) + r")\b", re.IGNORECASE)
COMMENT_RE = re.compile(r"<!--|-->|%%")
# A "<" that starts a tag, a comment, a declaration or a processing instruction. A spaced
# "<" does not, and an autolink loads nothing.
HTML_RE = re.compile(r"<(?:[a-z!?]|/[a-z])", re.IGNORECASE)
AUTOLINK_RE = re.compile(r"<https?://[^\s<>]*>", re.IGNORECASE)
ENTITY_RE = re.compile(r"&(?:#|([a-z][a-z0-9]*;))", re.IGNORECASE)
# HTML blocks that a blank line does not end, as how each starts and how it ends.
HTML_BLOCKS = [(re.compile(start, re.IGNORECASE), re.compile(end, re.IGNORECASE)) for start, end in (
    (r"<(?:pre|script|style|textarea)\b", r"</(?:pre|script|style|textarea)>"),
    (r"<!--", r"-->"), (r"<\?", r"\?>"), (r"<!\[CDATA\[", r"\]\]>"), (r"<![a-z]", r">"))]
LABEL = r"(?:\\.|[^\\\[\]])+"
DESTINATION = r"""(?:<[^>]*>|\S+)(?:\s+(?:"[^"]*"?|'[^']*'?|\([^)]*\)?))?"""
# A definition's label, and its title, may go on over more than one line.
DEFINITION_RE = re.compile(
    r"(?:" + CONTAINER + r"\[" + LABEL + r"\]:\s*(?:" + DESTINATION + r")?|" + LABEL + r"\]:\s*" + DESTINATION + r")\s*")
# Simple links hold no backtick, so they cannot change how spans pair.
SIMPLE_LINK_RE = re.compile(r"\[\[[^\[\]`]*\]\]|\[[^\[\]`]*\](?:\([^\s()`]*\)|(?!\())")
UNSURE_RE = re.compile(r"[\[\]$|\\]|%%|<(?:[a-z!?]|/[a-z])", re.IGNORECASE)
# Dataview runs any code element whose text, trimmed as JavaScript trims, starts with "=":
# a span however the backticks pair, a span that goes on from the line before, and a
# fenced or indented code block. So a line may not put "=" after a backtick, or start
# with it, whatever whitespace comes between. "==" starts a highlight or a setext heading.
QUERY_RE = re.compile(r"`[\s\ufeff]*=(?!=)|^[\s\ufeff>*+\-\d.)]*=(?!=)")
QUERY_FIX = "put a word between a backtick and =, and start no line with ="
QUOTE_RE = re.compile(r"(?:[ \t]*>[ \t]?)*")
OPENER_RE = re.compile(r"((?:[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+)*[ \t]*)(`{3,}|~{3,})[ \t]*([^`\s]*)")
CLOSER_RE = re.compile(r"([ \t]*)(`{3,}|~{3,})[ \t]*")
# The two Dataview blocks daily.md's template puts in every new note. A new note may carry
# them exactly as the template has them, outside any other block.
TEMPLATE_QUERIES = (
    'LIST FROM "" WHERE file.cday = date(today) SORT file.ctime asc',
    'LIST FROM "" WHERE file.mday = date(today) SORT file.mtime asc',
)
# Line breaks that Python's splitlines and Obsidian may read as one, besides LF.
OTHER_BREAKS = "\r\f\v\x1c\x1d\x1e\x85\u2028\u2029"


def quoted(line):
    """The line's quote depth, as a callout or blockquote nests it, and the rest of it."""
    prefix = QUOTE_RE.match(line).group()
    return prefix.count(">"), line[len(prefix):]


def closes(line, fence):
    """Whether line surely ends the running fence (depth, column, marker). It counts only
    when Obsidian could not read it as a line inside the block: quoted no deeper, indented
    no further, so a tab counts four columns here and one in the opener."""
    depth, rest = quoted(line)
    m = CLOSER_RE.fullmatch(rest)
    return bool(m and depth <= fence[0] and len(m.group(1).replace("\t", "    ")) <= fence[1]
                and m.group(2)[0] == fence[2][0] and len(m.group(2)) >= len(fence[2]))


def code_spans(line):
    """The code spans CommonMark finds on one line, as (start, end, contents, closed): a
    run of n backticks closes at the next run of exactly n, and one with none stays open
    to the end of the line, where a span may go on to the next."""
    runs = [m.span() for m in re.finditer(r"`+", line)]
    spans, i = [], 0
    while i < len(runs):
        start, end = runs[i]
        close = next((k for k in range(i + 1, len(runs)) if runs[k][1] - runs[k][0] == end - start), None)
        if close is None:
            spans.append((start, len(line), line[end:], False))
            i += 1
        else:
            spans.append((start, runs[close][1], line[end:runs[close][0]], True))
            i = close + 1
    return spans


def outside_spans(line):
    """The line with its code spans cut out, or None when it leaves a backtick run open."""
    spans = code_spans(line)
    if not all(closed for *_, closed in spans):
        return None
    parts, at = [], 0
    for start, end, _, _ in spans:
        parts.append(line[at:start])
        at = end
    return "`".join(parts + [line[at:]])


def clean(line):
    """Whether the line's code spans pair as they do on it alone: it closes every run, and
    outside them it has no link but simple ones, no math, escape, table cell, comment or
    tag, any of which could take a backtick first."""
    outside = outside_spans(line)
    return outside is not None and not UNSURE_RE.search(SIMPLE_LINK_RE.sub("", AUTOLINK_RE.sub(" ", outside)))


def html_open(lines):
    """The line numbers that leave an HTML block open: one a blank line does not end,
    started on that line or before and not yet ended. Each kind ends only by its own end."""
    out = set()
    for start, end in HTML_BLOCKS:
        opened = False
        for n, line in enumerate(lines):
            pos = 0
            while m := (end if opened else start).search(line, pos):
                opened, pos = not opened, m.end()
            if opened:
                out.add(n)
    return out


def inert_lines(lines):
    """The line numbers whose code spans hold only text: every line of the paragraph up to
    and including it is clean, and no HTML block that a blank line does not end is open
    where it starts."""
    out, run, opened = set(), True, html_open(lines)
    for n, line in enumerate(lines):
        if not line.strip():
            run = True
        else:
            run = run and clean(line)
            if run and n - 1 not in opened:
                out.add(n)
    return out


def active_reason(line, inert=False):
    """What Obsidian would make of the line beyond text, as (what it would do, what to
    rewrite or None), or None. With inert, its code spans hold only text, though an
    inline query in one still runs."""
    if COMMENT_RE.search(line):
        return "would read as a comment", "leave out <!--, --> and %%"
    if RUN_RE.search(line):
        return "would run or load", None
    if QUERY_RE.search(line):
        return "would run or load", QUERY_FIX
    text = AUTOLINK_RE.sub(" ", outside_spans(line) if inert else line)
    if HTML_RE.search(text):
        return "would read as HTML", "write it without the angle brackets"
    if any(m.group(1) is None or m.group(1) in html.entities.html5 for m in ENTITY_RE.finditer(text)):
        return "would read as an HTML entity", "write the character itself"
    if DEFINITION_RE.fullmatch(line):
        return "would read as a link definition", "reword the start of the line"
    return None


def described(reason):
    what, fix = reason
    return f"Obsidian {what}, so {fix}" if fix else f"Obsidian {what}"


def line_reason(text):
    """active_reason for one line on its own, as an item, a reason or a backlog line."""
    return active_reason(text, clean(text))


def template_block(lines, n):
    """Whether lines n to n + 2 are one of the template's Dataview blocks."""
    return [line.rstrip() for line in lines[n:n + 3]] in (["```dataview", query, "```"] for query in TEMPLATE_QUERIES)


def running_lines(lines, allow=False):
    """The keys of the lines Obsidian would run, counted: those in a Dataview, DataviewJS,
    Bases or JavaScript fence, its fence lines included, and those inside a Templater tag.
    A fence may sit in a callout or a list. Other fences do not hide one, so a block runs
    from any line that opens it to the first line that surely closes it. With allow, the
    template's Dataview blocks are not counted, and their line numbers come back apart."""
    out, allowed = collections.Counter(), set()
    fence, tag = None, False
    for n, line in enumerate(lines):
        if n in allowed:
            continue
        if allow and fence is None and not tag and template_block(lines, n):
            allowed.update(range(n, n + 3))
            continue
        running = tag or "<%" in line or fence is not None
        for token in re.findall(r"<%|%>", line):
            tag = token == "<%"
        if fence is not None:
            if closes(line, fence):
                fence = None
        else:
            depth, rest = quoted(line)
            m = OPENER_RE.match(rest)
            if m and m.group(3).lower() in RUNNING_FENCES:
                fence, running = (depth, len(m.group(1)), m.group(2)), True
        if running and note_key(line):
            out[note_key(line)] += 1
    return out, allowed


def active_line(old, new):
    """The refusal for a new note that adds lines Obsidian would run or load, or that
    puts lines inside a block it runs, one line of it for each, or None. Lines already
    there may stay, and so may the template's Dataview blocks. The old note's are counted
    as running, so a line put inside one is caught."""
    old_lines, new_lines = old.split("\n"), new.split("\n")
    old_running, _ = running_lines(old_lines)
    new_running, allowed = running_lines(new_lines, allow=True)
    inert = inert_lines(new_lines)
    added = collections.Counter(map(note_key, new_lines)) - collections.Counter(map(note_key, old_lines))
    out = {}
    for n, line in enumerate(new_lines):
        if n not in allowed and added[note_key(line)]:
            reason = active_reason(line, n in inert)
            if reason:
                out.setdefault(line.rstrip(), f"the new note adds a line {described(reason)}: {line.rstrip()}")
    grew = new_running - old_running
    for n, line in enumerate(new_lines):
        if n not in allowed and grew[note_key(line)]:
            out.setdefault(line.rstrip(), f"the new note puts a line inside a block Obsidian would run: {line.rstrip()}")
    return "\n".join(out.values()) or None


def plain_note(path):
    text = read_text(path)
    if any(c in text for c in OTHER_BREAKS):
        raise Refused(f"will not write a note with a line break other than LF: {path}")
    return text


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
    text = plain_note(src)
    with locked():
        old = plain_note(dest) if os.path.exists(dest) else ""
        lost = lost_line(old, text)
        if lost is not None:
            raise Refused(f"the new note drops a line already there: {lost}")
        active = active_line(old, text)
        if active is not None:
            raise Refused(active)
        atomic_write(dest, text, umask_mode())
    print(dest)
    return 0


COMMANDS = {
    "write": cmd_write,
    "show": cmd_show,
    "tick": cmd_tick,
    "meeting": cmd_meeting,
    "propose": cmd_propose,
    "choose": cmd_choose,
    "wipe": cmd_wipe,
    "archive": cmd_archive,
    "apply": cmd_apply,
    "promote": cmd_promote,
    "note-put": cmd_note_put,
    "dropped": cmd_dropped,
    "match": cmd_match,
}


# What an unattended run may use, by the TODO_RUN that run-unattended.sh sets. A click, the
# archive, an untick and a forced wipe are yours alone, so a run steered by what it read
# cannot make them. The run's allow rules list the same subcommands.
RUN_COMMANDS = {"daily": {"write", "note-put", "apply", "promote", "dropped", "match"},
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


def holds_list(folder):
    return any(os.path.exists(os.path.join(folder, name)) for name in ("today.md", "today.state.json"))


def moved_notice():
    """The list's folder was ~/.claude/todo before, where Claude Code refuses an unattended
    run's writes. While the old one holds a list and the new one holds none, say how to move
    it, and move nothing. The move works whether or not a writer has made the new folder."""
    old, new = os.path.join(home(), ".claude", "todo"), default_dir()
    if not os.environ.get("TODO_DIR") and holds_list(old) and not holds_list(new):
        return (f"todo: the list now lives in {new}, and {old} still holds a list; "
                f"move it: mkdir -p {new} && mv {old}/* {new}/")
    return None


def main(argv):
    if not argv or argv[0] not in COMMANDS:
        print(f"usage: todo.py {{{','.join(COMMANDS)}}} ...", file=sys.stderr)
        return 2
    notice = moved_notice()
    try:
        check_run(argv[0], argv[1:])
        done = COMMANDS[argv[0]](argv[1:])
        # After a success only: the page and the panel show a refusal's stderr as one line.
        if notice:
            print(notice, file=sys.stderr)
        return done
    except Refused as e:
        print(f"todo: {e}", file=sys.stderr)
        return 1
    except OSError as e:
        print(f"todo: {e.strerror}: {e.filename}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
