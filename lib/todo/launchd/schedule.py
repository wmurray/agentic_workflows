#!/usr/bin/env python3
"""schedule.py: fill the launchd templates next to this file. It installs nothing.

  schedule.py render daily|eod          print the job's plist, filled from the environment
  schedule.py check daily|eod|PLIST     say whether the job, or an installed plist, is ready to run
"""

import datetime
import json
import os
import plistlib
import pwd
import re
import shlex
import shutil
import subprocess
import sys
from xml.parsers.expat import ExpatError

HERE = os.path.dirname(os.path.abspath(__file__))
MODES = ("daily", "eod")
TIMEOUT = 60
# What the runner, the commands and the gatherer read, copied when set, since launchd
# reads no shell profile. Secrets such as JIRA_API_TOKEN are never copied.
SETTINGS = [
    "TODO_DIR", "TODO_LOG_DIR", "TODO_MODEL", "TODO_TIMEOUT", "TODO_HOLIDAYS", "TODO_WRITE_ROOT",
    "TODO_GATHER", "TODO_COMMANDS_DIR", "BACKLOG_FILE", "VAULT_SYNC", "EOD_UNATTENDED_PUSH",
    "SOURCE_DIR", "REPOS", "GH_TEAM", "GIT_AUTHOR", "JIRA_PROJECT", "JIRA_EMAIL", "JIRA_BASE_URL",
]
# Zero-padded, since the runner compares TODO_NOT_BEFORE with `date +%H:%M` as text.
TIME_RE = re.compile(r"^([01][0-9]|2[0-3]):[0-5][0-9]$")


class Refused(Exception):
    """A value the schedule cannot use. main() prints it as one line and exits 1."""


def vault(path):
    if not path or "<your-vault>" in path:
        raise Refused("set VAULT to your vault's path")
    if not os.path.isdir(path):
        raise Refused(f"no vault at {path}")
    return path


def claude(name, path=None):
    found = shutil.which(name, path=path)
    if not found:
        raise Refused(f"no claude at {name}, set CLAUDE_BIN to its path")
    return os.path.abspath(found)


def template(mode):
    with open(os.path.join(HERE, f"local.todo.{mode}.plist"), "rb") as f:
        return plistlib.load(f)


def filled(mode):
    job = template(mode)
    job["ProgramArguments"][1] = os.path.join(os.path.dirname(HERE), "run-unattended.sh")
    env = job["EnvironmentVariables"]
    env["VAULT"] = vault(os.environ.get("VAULT", ""))
    env["CLAUDE_BIN"] = claude(os.environ.get("CLAUDE_BIN") or "claude")
    name = f"TODO_{mode.upper()}_AT"
    at = os.environ.get(name)
    if at:
        if not TIME_RE.match(at):
            raise Refused(f"{name} must be HH:MM, got {at}")
        hour, minute = (int(n) for n in at.split(":"))
        for slot in job["StartCalendarInterval"]:
            slot["Hour"], slot["Minute"] = hour, minute
        if "TODO_NOT_BEFORE" in env:
            env["TODO_NOT_BEFORE"] = at
    for name in SETTINGS:
        if os.environ.get(name):
            env[name] = os.environ[name]
    # A job starts in /, so a relative entry would name another folder there.
    env["PATH"] = ":".join(p for p in os.environ["PATH"].split(":") if p.startswith("/"))
    return job


def cmd_render(mode):
    job = filled(mode)
    sys.stdout.buffer.write(plistlib.dumps(job, sort_keys=False))
    # A file the shell creates gets your umask, and one it overwrites keeps its mode.
    dest = f"~/Library/LaunchAgents/{job['Label']}.plist"
    me = shlex.quote(os.path.join(HERE, "schedule.py"))
    print(f"schedule: the plist names your vault and Jira site, so save it readable only by you: "
          f"(umask 077 && {me} render {mode} >{dest}) && chmod 600 {dest}", file=sys.stderr)
    return 0


def launchd_env(job):
    """The environment launchd gives the job: some session values, its PATH, then the plist's."""
    env = {k: os.environ[k] for k in ("HOME", "USER", "LOGNAME", "TMPDIR", "SHELL") if k in os.environ}
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    values = job.get("EnvironmentVariables")
    if isinstance(values, dict):
        env.update((k, v) for k, v in values.items() if isinstance(v, str))
    return env


def argument(job, index, what):
    args = job.get("ProgramArguments")
    if not isinstance(args, list) or len(args) <= index or not isinstance(args[index], str):
        raise Refused(f"the plist's ProgramArguments name no {what}")
    return args[index]


def sign_in(env):
    try:
        done = subprocess.run(
            [env["CLAUDE_BIN"], "auth", "status", "--json"],
            env=env, cwd="/", stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=TIMEOUT,
        )
    except subprocess.TimeoutExpired:
        return "fail", f"claude auth status gave no answer in {TIMEOUT}s"
    if done.returncode != 0:
        said = (done.stderr.strip() or done.stdout.strip()).splitlines() or [""]
        return "fail", f"claude auth status exited {done.returncode}: {said[0]}"
    # What it printed may name the account, so none of it goes in the line.
    try:
        status = json.loads(done.stdout)
        if not isinstance(status, dict):
            raise ValueError
    except ValueError:
        return "fail", "claude auth status --json gave no JSON, so this claude may be too old to check"
    if not status.get("loggedIn"):
        return "fail", "not signed in, run claude and /login"
    method = status.get("authMethod")
    if not status.get("loginExpiresAt"):
        return "ok", f"{method}, no end date given"
    ends = datetime.datetime.fromisoformat(status["loginExpiresAt"].replace("Z", "+00:00")).astimezone()
    when = f"{ends:%a %-d %b %H:%M}"
    if ends <= datetime.datetime.now().astimezone():
        return "fail", f"{method} login ended {when}, run claude and /login"
    # `claude auth status --text` puts the end of a sign-in in a window that opens 3 days early.
    if ends - datetime.datetime.now().astimezone() < datetime.timedelta(days=7):
        return "warn", f"{method} login ends {when} or up to 3 days sooner, run claude and /login before then"
    return "ok", f"{method} login, ends {when}"


def jira(env):
    found = shutil.which("jira", path=env["PATH"])
    if not found:
        return "warn", "no jira on the job's PATH, so the gather's Jira lists will be empty"
    by_hand = "check by hand that jira finds its token without JIRA_API_TOKEN, which the plist leaves out"
    # `jira me` reads only jira's config and contacts no server. Nothing it prints is kept:
    # its answer names the account.
    try:
        done = subprocess.run(
            [found, "me"],
            env=env, cwd="/", stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            timeout=TIMEOUT,
        )
    except subprocess.TimeoutExpired:
        return "warn", f"jira me gave no answer in {TIMEOUT}s with the job's environment: {by_hand}"
    if done.returncode != 0:
        return "warn", (f"jira me exited {done.returncode} with the job's environment, so the gather's Jira lists "
                        f"will be empty: {by_hand}")
    return "ok", "jira finds its config and a token with the job's environment"


# launchd's Weekday (0 and 7 are Sunday) as the day letters `pmset repeat` takes.
PMSET_DAYS = "UMTWRFSU"
REPEAT_WAKE_RE = re.compile(r"^\s*(wake|poweron|wakepoweron) at (\d{1,2}):(\d{2})\s*([AP]M)\b(.*)$", re.I)


def wake(job):
    slots = job.get("StartCalendarInterval") or []
    if isinstance(slots, dict):
        slots = [slots]
    start = min((s.get("Hour", 0), s.get("Minute", 0)) for s in slots) if slots else (0, 0)
    at = f"{start[0]:02}:{start[1]:02}"
    unknown = f"so whether the Mac wakes before the {at} start is unknown"
    pmset = os.environ.get("TODO_PMSET") or "/usr/bin/pmset"
    try:
        done = subprocess.run([pmset, "-g", "sched"], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                              timeout=TIMEOUT)
    except OSError:
        return "warn", f"no pmset at {pmset}, {unknown}"
    except subprocess.TimeoutExpired:
        return "warn", f"pmset -g sched gave no answer in {TIMEOUT}s, {unknown}"
    if done.returncode != 0:
        return "warn", f"pmset -g sched exited {done.returncode}, {unknown}"
    _, _, repeating = done.stdout.partition("Repeating power events:")
    for line in repeating.splitlines():
        m = REPEAT_WAKE_RE.match(line)
        if not m:
            continue
        hour = int(m[2]) % 12 + (12 if m[4].upper() == "PM" else 0)
        if (hour, int(m[3])) < start:
            return "ok", f"pmset wakes the Mac at {m[2]}:{m[3]}{m[4].upper()}{m[5].rstrip()}, before the {at} start"
    minutes = max(start[0] * 60 + start[1] - 5, 0)
    days = "".join(dict.fromkeys(PMSET_DAYS[s["Weekday"] % 8] for s in slots if "Weekday" in s)) or "MTWRFSU"
    return "warn", (f"no repeating wake before the {at} start, so a sleeping Mac runs the daily late in a short "
                    f"dark wake; set one with: sudo pmset repeat wakeorpoweron {days} "
                    f"{minutes // 60:02}:{minutes % 60:02}:00 (pmset repeat keeps one wake time)")


def runner(path):
    if not os.path.isfile(path):
        raise Refused(f"no runner at {path}")
    return path


def links(url):
    if not url:
        raise Refused("set JIRA_BASE_URL to your Jira site's address, for ticket links")
    return url


def command(env, mode):
    home = env.get("HOME") or pwd.getpwuid(os.getuid()).pw_dir
    folder = env.get("TODO_COMMANDS_DIR") or os.path.join(home, ".claude", "commands")
    path = os.path.join(folder, f"{mode}.md")
    if not os.path.isfile(path):
        raise Refused(f"no command at {path}")
    with open(path, encoding="utf-8") as f:
        if not re.search(r"^#+ Unattended mode\s*$", f.read(), re.M):
            raise Refused(f"{path} has no Unattended mode section")
    return path


def checked(what, test):
    try:
        return "ok", what, test()
    except Refused as e:
        return "fail", what, str(e)


def cmd_check(target):
    if target in MODES:
        job = filled(target)
    else:
        with open(target, "rb") as f:
            try:
                job = plistlib.load(f)
            except (ValueError, ExpatError):
                raise Refused(f"{target} is not a plist") from None
        if not isinstance(job, dict):
            raise Refused(f"{target} is not a launchd job")
    env = launchd_env(job)
    results = [
        checked("runner", lambda: runner(argument(job, 1, "runner"))),
        checked("vault", lambda: vault(env.get("VAULT", ""))),
        checked("links", lambda: links(env.get("JIRA_BASE_URL", ""))),
        checked("command", lambda: command(env, argument(job, 2, "mode"))),
        checked("claude", lambda: claude(env.get("CLAUDE_BIN") or "claude", env["PATH"])),
    ]
    if results[-1][0] == "ok":
        env["CLAUDE_BIN"] = results[-1][2]
        level, detail = sign_in(env)
        results.append((level, "sign-in", detail))
    level, detail = jira(env)
    results.append((level, "jira", detail))
    if job.get("ProgramArguments", [None] * 3)[2:3] == ["daily"]:
        level, detail = wake(job)
        results.append((level, "wake", detail))
    for level, what, detail in results:
        print(f"{level:<5} {what}: {detail}")
    return 1 if any(level == "fail" for level, _, _ in results) else 0


def main(argv):
    commands = {"render": cmd_render, "check": cmd_check}
    if len(argv) != 2 or argv[0] not in commands or (argv[0] == "render" and argv[1] not in MODES):
        print("usage: schedule.py render daily|eod, or check daily|eod|PLIST", file=sys.stderr)
        return 2
    try:
        return commands[argv[0]](argv[1])
    except Refused as e:
        print(f"schedule: {e}", file=sys.stderr)
        return 1
    except OSError as e:
        print(f"schedule: {e.strerror}: {e.filename}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
