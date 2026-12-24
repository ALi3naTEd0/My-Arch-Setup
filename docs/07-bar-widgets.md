# Bar widgets

Two indicators end-4's `ii` panel family doesn't ship. They live under
`~/.config/quickshell/ii/`, which `./setup install` overwrites — step 9
of [`end4-post-install.sh`](../scripts/end4-post-install.sh) puts them back.

The source is the
[`feat/ii-claude-usage`](https://github.com/ALi3naTEd0/dots-hyprland/tree/feat/ii-claude-usage)
branch of the dots fork, and the step downloads it from there. That branch
stacks the Claude robot on the updates ones (`feat/ii-updates-indicator`,
`feat/updates-sources`, `feat/updates-refresh`); both add an entry to
`BarContent.qml`, so they travel together. Nothing is read from the fork's `main`. The copy in [`quickshell/`](../quickshell) is the older,
simpler version, kept for reference; nothing installs it.

---

## Updates indicator

`waffle` has `UpdatesButton.qml`; `ii` has nothing, even though the `Updates`
service runs in both.

| File | What |
|---|---|
| `modules/ii/bar/UpdatesIndicator.qml` | icon + pending count (new file) |
| `modules/ii/bar/BarContent.qml` | insertion into the indicator row |
| `services/Updates.qml` | optional AUR and Flatpak sources; counts again after every transaction |
| `modules/common/Config.qml` | the `updates.aurHelper` and `updates.includeFlatpak` options |
| `modules/settings/ServicesConfig.qml` | the updates section in Settings → Services |
| `modules/waffle/bar/UpdatesButton.qml` | same update command as `ii` |

**All six or none.** The service reads options that only exist in the fork's
`Config.qml`. A file is replaced only while it is still the upstream version the
fork was built on (`FORK_BASE` in the script) or the fork's version from before the robot (`FORK_PREV`); if upstream changed one, the step
warns and installs nothing until the fork is rebased.

**The AUR is off until you choose a helper** in Settings → Services. With
`updates.aurHelper` empty, only the official repos are counted.

**It shows only above `updates.adviseUpdateThreshold`**, which end-4 ships at 75.
The Titan has it at 0, so it appears from the first pending package. The
post-install does not set it.

Left click runs the update command. The count refreshes by itself a few seconds
after any pacman transaction, wherever it was run from, because the service
watches `/var/log/pacman.log`.

### What it runs

```json
"update": "kitty --start-as=normal ~/.local/bin/end4-update"
```

The stock command is `pkexec pacman -Syu` inside fish, which **cannot work**:
pkexec does not pass a terminal, so it can never prompt for a password. It also
ignores the AUR.

[`end4-update`](../scripts/end4-update) prints what is pending grouped by source
before touching anything, then upgrades — roughly what HyDE's `system.update.py`
did, without the HyDE dependency:

```
  repo       3 pending
  AUR        1 pending
  flatpak    up to date

Repo (3)
  kitty                  0.48.2-1 -> 0.49.0-1
```

Two details worth keeping:

- **`checkupdates`, not `pacman -Sy`.** It refreshes a private copy of the
  database, so it never leaves the real one half-synced — which is how you get a
  partial upgrade. It needs `pacman-contrib`; without it the script falls back to
  the AUR helper and says so.
- **Named ansi colours only** (slots 1–6), so the output follows end-4's
  wallpaper palette. If those six look like two, that is `harmony`
  ([here](06-troubleshooting.md#the-terminal-palette-really-is-two-colors)), not
  this script.

`UpdatesIndicator` runs the string through `bash -c`, so `~` expands.

> If the icon isn't there, check there's actually something pending:
> `checkupdates | wc -l`, plus `paru -Qua | wc -l` if an AUR helper is selected. It
> stays hidden until the count passes the threshold above.

---

## Claude usage

A robot next to the system tray. Hover it to see how much of the 5-hour session
and of the week is used and when each resets; click to keep the panel open. It
changes color as a limit gets close, and is hidden where Claude Code is not
installed.

| File | What |
|---|---|
| `scripts/ai/claude-usage.py` | asks Claude Code and prints the limits as JSON |
| `services/ClaudeUsage.qml` | runs it every 10 minutes, and on hover |
| `modules/ii/bar/ClaudeUsageIndicator.qml` | the robot |
| `modules/ii/bar/ClaudeUsagePopup.qml` | the panel |
| `modules/ii/bar/BarContent.qml` | insertion into the bar |

**The source is `claude -p "/usage"`**, a local command: no model call, no tokens.
It leaves the figures in `~/.claude.json` under `cachedUsageUtilization`, which is
what the script reads. That cache is not kept fresh by anything else -- it was five
days old before the first run -- so reading it without running the command shows
old numbers. Anything older than an hour is reported as out of date, not shown.

The machine needs its own login: run `claude` once in a terminal.

---

## AI agent usage — removed 2026-09-15

The first attempt, replaced by the robot above. Kept for what went wrong.

Rate-limit and prompt counts for Claude Code and Codex, ported from
[Omarchy](https://github.com/basecamp/omarchy). **The quota half never worked
here, and it was removed rather than left showing a number nobody could trust.**

The collector probes `https://api.anthropic.com/api/oauth/usage` with the token
in `~/.claude/.credentials.json`. On this setup that file is not maintained:

```
token expired  2026-09-09 22:10
still the same 2026-09-15, after six days of daily use
probe           HTTP 401
```

Upstream's design assumes the Claude Code **CLI** refreshes it on every run, and
that is what I said would happen each time the number looked wrong. It did not.
Without a live token there is no quota, and the widget could only report prompt
counts scraped from local transcripts — which is not what it was added for.

Two things worth keeping from the attempt, because both cost real time:

**A cached limit with no `resetsAt` never expires.** `Session (5-hour) 0.0%` sat
in `~/.cache/agent-usage/claude-limits.json` for five days and was rendered as
the current quota the whole time. Its sibling `Weekly (7-day) 0.79` *did* carry
a reset time and was correctly dropped once it passed — so the panel kept
exactly the entry that should have gone first. Any cache of windowed
measurements needs to age out against its own fetch time, not only against a
timestamp the payload may not contain.

**`percent` was a 0..1 fraction and the key was `resetsAt`, not `resets_at`.**
Both were silent: 70% rendered as a plausible "0.7 %", and the reset row just
never appeared. Neither looked like a bug.

**StyledPopup needs `containsMouse`**, so a `hoverTarget` must be a `MouseArea`
with `hoverEnabled`, not a plain `Item` — the popup silently never opens. And
`StyledToolTip` has no `content` property; passing one crashes the shell.

Step 16 is now a cleanup: it deletes the old `AgentUsage` QML, the collectors and the cache from
any machine that still carries them.
