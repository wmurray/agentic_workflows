Update today's existing Obsidian daily note with anything completed since it was last written. This is an end-of-day update — do NOT recreate the note or overwrite existing content.

**Vault:** `$VAULT`

---

## Unattended mode

Skip this section unless the arguments include `--unattended`.

In this mode `run-unattended.sh` started the run and nobody is watching. Its system prompt gives this run's values: today's note, the gather command, backlog, scratch folder, `todo` (the path to `todo.py`), vault sync, push and the Jira base URL. Use them in place of the paths, dates and commands in the steps below. If the system prompt gives no such values, stop and reply `UNATTENDED: fail started without run-unattended.sh`.

Only these tools work: Read on the daily notes and the scratch folder, Write and Edit in the scratch folder, and Bash for `<todo> show`, `<todo> tick`, `<todo> note-put`, `<todo> propose`, `<todo> wipe`, the gather command exactly as given and the vault sync. Run each Bash command exactly as given, one per call, with no pipes, `&&`, `cd` or redirects. Read files with the Read tool.

The steps change like this:

- a. Pull first. If the vault sync is a path, run `<vault sync> pull`. On a conflict, carry on with the local copy and name the conflicted files in the result line.
- b. If today's note does not exist, reply `UNATTENDED: fail no note for today` and stop.
- c. Read what the note already records, as the steps say. Then read the to-do list: `<todo> show` prints it as JSON, with each item's `id`, `text` and `done`, each meeting's `status`, and under `offers` the moves allowed today with their dates. Its `date` is null when there is no list.
- d. Run the gather command exactly as given. Skip the ICM recall: an unattended run has no MCP servers.
- e. Find the gaps as the steps say. In sections where `ticks` is true, run `<todo> tick <id>` for each unticked item the evidence shows done. Never untick an item. Your ticks show as done but do not count as the user's: each item you tick still needs a `drop` move in step h, so it leaves only when the user clicks it.
- f. Skip the step that asks for anything else. Ask nothing, skip the stale-PR check, and never run `pr-bump.sh`.
- g. Write the whole updated note to `<scratch>/note.md`, then run `<todo> note-put "<scratch>/note.md" "<today's note>"`. Mark a plan checkbox `[x]` when its list item is ticked. When the list has meetings and no line of the note starts with exactly `- Meetings: `, add one under "📝 Notes": `- Meetings: ` then each meeting's text without its estimate, followed by `(attended)`, or by `(missed)` when `show` gives it `"status": "missed"`, joined by `; `, like `- Meetings: 9:30 AM Standup (attended); 2:00 PM Design review (missed)`. Leave out any meeting whose `ends` in `show` is later than the time in `created`, since it has not happened yet. A meeting counts as attended unless the user marked it missed in the panel, so never ask about meetings. note-put writes through a temp file and refuses a note that drops or changes a line already there, though ticking a checkbox is allowed. So add and tick, and keep every line you wrote. If it refuses, it names each line to fix: fix them all in the draft and run it once more. If it refuses again, reply fail with its message.
- h. Skip the demotion questions and the Triage sweep, and write nothing to the backlog. When there is a list, propose one destination for each item outside the Radar and Meetings that the user did not tick (`show` gives `"ticked": "hand"` for theirs), in `<scratch>/moves.json`:

   ```json
   [{"id": "pr-12", "move": "tomorrow"},
    {"id": "notes", "move": "warm", "next": "2026-12-14"},
    {"id": "thread", "move": "ice", "reason": "waiting on the design review"}]
   ```

   Take each move from `offers`: it holds only the moves allowed today, with their dates already worked out, so never reckon a weekday yourself. Use `tomorrow` for work that is still a priority and `week` for work to finish by the end of this week. On the week's last working day `week` is not offered, so use `nextweek`. Never propose `today`, since the day is over. Use `warm` with a `next` date for ongoing work with no deadline, `ice` with a `reason` for work blocked on someone or something, and `drop` for work that no longer matters or that you ticked done in step e. `propose` refuses a move that today does not offer. Then run `<todo> propose "<scratch>/moves.json"`. Nothing is filed now: You pick in the to-do panel, and the next `/daily` files only what you picked.
- i. Then run `<todo> wipe` to clear the list. It moves the list to the archive, and refuses while an item the user did not tick has no move proposed for this list: propose one and run it again, and never pass `--force`. Skip propose when the user ticked every item, and skip propose and wipe when `show` gave no list.
- j. Never push unless the system prompt says `push: yes`. Then run `<vault sync> push` at the end, unless today is Friday.

The result line says what happened, like `UNATTENDED: ok updated 2026-12-10-Thursday, 5 of 9 done, 4 moves proposed`.

---

## 1. Read today's note

```bash
echo "today=Daily Notes/$(date +%Y)/$(date +%m-%B)/$(date +%Y-%m-%d-%A).md"
```

Read the full path. If it doesn't exist, stop — run `/daily` instead.

---

## 2. Check what's already recorded

Read the current "🚀 plan for today" section and note which items are already checked off (`[x]`) and which are still open (`[ ]`).

---

## 3. Gather fresh context (since the note was last written)

Pull today's git / PRs / issue tracker data in one call via the shared gatherer (single source of truth across `/daily`, `/eod`, `/sitrep`):

```bash
~/.claude/lib/workspace-context.sh --since "today" --jira-days 1
```

From the returned JSON, read:
- `prs_recent` — `[{repo, number, title, url, state, createdAt, updatedAt, mergedAt}]` — PRs **merged or updated today** (filter `mergedAt`/`updatedAt` to today) are the main "what got done since this morning" signal.
- `git` — `[{repo, line}]` commits today.
- `jira_recent` — `[{key, status, summary}]` tickets touched in the last day; a status now `Done`/`Code Review` corroborates completion.
- `prs_authored` — `[{repo, number, title, url, isDraft, reviewDecision, updatedAt, staleDays, bumpedDaysAgo, bumpNote, ci}]` for any of today's open-PR state changes worth noting, and for the stale-PR check in Step 5. `staleDays` = **working** days untouched.

**ICM — anything the agent team completed today (optional):**
If the `icm_memory_recall` MCP tool is available, use it with query "work completed tickets PRs today" to surface agent-team sessions from today.

---

## 4. Identify gaps

Compare the fresh context against what's already in the note. Find:
- Open `[ ]` checkboxes that now appear to be done → mark as `[x]`
- Work completed that isn't on the list at all → add as new `[x]` bullets
- Anything worth noting in the 📝 Notes section

---

## 5. Ask for anything else (+ bump slipping PRs before logging off)

> "Anything else to add before wrapping up today? Meetings, conversations, blockers, or anything not in git/GitHub/your issue tracker?"

**Stale-PR check:** scan `prs_authored` for any non-draft PR with `staleDays >= 2` that isn't freshly bumped (`bumpedDaysAgo` null or ≥ 1). End-of-day is the moment to act before it slips another day — surface them briefly:

> "Before you log off — [PR #N](url) has sat Nwd untouched. Bump it, or want me to note you've nudged it?"

If already pinged out-of-band (Slack, etc.), record it: `~/.claude/lib/pr-bump.sh <Repo>#<Number> "..."` (suppresses the nudge until the next working day). If it's actually merged/closed, `~/.claude/lib/pr-bump.sh --clear <Repo>#<Number>`. Don't run these unprompted.

---

## 6. Update the note

Edit only the changed sections in place. Preserve everything already written. Link all ticket and PR references:
- Tickets: use your tracker's URL format (Jira example: `[PROJ-123]($JIRA_BASE_URL/browse/PROJ-123)`)
- PRs: `[PR #N](url)`

---

## 7. Demote unfinished work (the slippage gate)

This is the step that stops tasks from rotting silently. After the note is updated, look at today's plan for items **still unchecked** (`[ ]` / `[~]`). For each one, don't just leave it — ask where it should go. Present them as a short list with a recommended destination each, e.g.:

> "These didn't get finished today — where should each land?
>  • PROJ-1472 Pairing session → reschedule 🗓 (needs a 2nd person — pick a day?)
>  • Review #6154 → 🔥 Warm (in progress, resume soon)
>  • Add bin/doctor note → ❄️ Cool (~15m, whenever)"

Destinations (write to `$BACKLOG_FILE`, preserving existing content):
- **🗓 Scheduled** — `- [ ] [YYYY-MM-DD] …` for a specific day
- **🔁 Recurring** — if it should repeat
- **🔥 Warm** — `- [ ] … (since: <today>)` to keep top-of-mind without a date
- **❄️ Cool** — `- [ ] [~Xm] …` quick-win pool
- **🧊 On ice** — `- [ ] … — parked: <reason>`
- **Drop** — if it no longer matters

Also sweep the backlog's **📥 Triage** section: if anything was dumped there today, offer to sort each into a tier. Only write what is confirmed — never silently re-file.
