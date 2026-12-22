# Troubleshooting

Real failures from these three machines. Each one lists **the symptom as it is
actually perceived**, which almost never points at the cause.

---

## Session dies in a loop · OOM from the thumbnail generator

**Perceived symptoms:** "the keyboard isn't detected", "the mouse is super
slow", "the keybinds don't work", the machine reboots on its own.

The first three are **the same failure**: there is no compositor. We chased the
SDDM greeter for a while before looking at the systemd journal.

**Cause.** `~/.config/quickshell/ii/scripts/thumbnails/generate-thumbnails-magick.sh`
spawns one `magick` per file with **no concurrency limit**:

```bash
for f in "$TARGET"/*; do
    generate_thumbnail "$f" &      # 954 wallpapers = 954 processes
done
wait
```

ImageMagick configures itself to be allowed **all of the machine's RAM**
(`magick -list resource` reports `Memory: 7.53GiB` on a 7.5 GB box). The OOM
killer picks `qs` because the session slice carries `oom_score_adj=200`, and
when quickshell dies the whole session goes with it.

```
kernel: magick invoked oom-killer
kernel: Out of memory: Killed process 4283 (qs)
systemd: wayland-wm@hyprland.desktop.service: Failed with result 'oom-kill'
```

**Quick diagnosis:**
```bash
journalctl -b | grep -iE "oom-kill|Killed process"
systemctl --user status wayland-wm@hyprland.desktop.service
```

**Fix** (applied by `end4-post-install.sh`): cap at one job per core and put a
ceiling on ImageMagick. This also hit the 15 GiB machine — having plenty of RAM
is not enough.

> `./setup install` overwrites this file. Without reapplying the patch, it
> comes back.

---

## The screen never locks

hypridle runs, the config looks right, and nothing ever happens. `loginctl
show-session N -p LockedHint` stays `no` and no lock surface appears.

end-4's `hypridle.conf` ships the 5-minute listener as:

```
listener {
    timeout = 300 # 5mins
    on-timeout = loginctl lock-session
}
```

That asks logind to lock the session, and **nothing answers logind's Lock
signal** here — so the timer fires into the void. Meanwhile the file also
defines a `$lock_cmd` that does work, but only wires it to `general.lock_cmd`,
which hypridle runs when logind asks *it* to lock. A request that never comes.

Test the two paths apart:

```bash
loginctl lock-session 2                                    # no-op
hyprctl dispatch 'hl.dsp.global("quickshell:lock")'        # locks
```

Fix: point the listener at the command that works.

```
    on-timeout = $lock_cmd
```

`hypridle.conf` belongs to end-4, so `./setup install` restores the broken
version. Step 3 of the post-install reapplies it.

> Pick the session by `Type=wayland`, not `list-sessions | head -1` — the first
> row is usually the systemd user manager, and locking it returns
> *"Session does not support lock screen"*.

---

## The updates indicator vanished from one machine only

Removing the AI usage widget took the updates indicator with it on the Lenovo,
and not on the Titan. The remover matched with a regex:

```python
r"[ \t]*Revealer \{\n(?:[^\n]*\n)*?[ \t]*AgentUsageIndicator \{\n..."
```

`Revealer {` is not unique — every bar indicator is wrapped in one. The pattern
is non-greedy *after* the opening, but the **regex engine still picks the
earliest possible start**, so where the updates `Revealer` sits immediately
above, the match began there and swallowed both blocks. On the Titan the
intervening structure differed just enough that it started on the right one, so
the same command produced two different results and neither reported a problem.

Both files are in `~/.config/quickshell/ii/`, which `./setup install`
overwrites — so this is not the kind of damage an update repairs.

```bash
grep -c UpdatesIndicator ~/.config/quickshell/ii/modules/ii/bar/BarContent.qml   # want 1
```

Recover from the backup the remover leaves:

```bash
cp BarContent.qml.bak-agentusage BarContent.qml
```

Step 16 now brace-matches instead: find the line declaring
`AgentUsageIndicator`, walk back to the `Revealer {` that encloses it, walk
forward counting braces to its close — and **refuse** if the result would drop
`UpdatesIndicator`. A structural edit to QML wants a brace counter, not a
pattern; a regex that spans nested blocks has no way to know which block it is
standing in.

> The indicator also hides itself when there is nothing pending, by design.
> Check before assuming damage:
> `{ checkupdates; paru -Qua; } | wc -l`

---

## `end4-locker: command not found` (and the other scripts too)

`~/.local/bin` was not on PATH on the HP. The file was there and executable; the
shell simply could not find it by name.

On the Titan and the Lenovo it works because **HyDE's** `conf.d/hyde/env.zsh`
puts it there — one more piece of HyDE that was quietly load-bearing. A machine
that never had HyDE never got it, and the failure is silent in a confusing way:
`end4-update` still worked, because the bar invokes it by absolute path.

```bash
zsh -ic 'command -v end4-locker'
```

Step 12b appends it to `.zshrc` when nothing else does. Its guard reads
**non-comment lines only** — oh-my-zsh's stock `.zshrc` ships

```zsh
# export PATH=$HOME/bin:$HOME/.local/bin:/usr/local/bin:$PATH
```

commented out, and matching that reports "already set" on exactly the kind of
fresh install that needs the fix.

---

## Turning the lock off ("home mode")

```bash
end4-locker off      # no lock, no screen blanking, until you say otherwise
end4-locker on
end4-locker status
```

It stops and starts **hypridle**, and never edits `hypridle.conf`. Two reasons:
the file belongs to end-4 and `./setup install` rewrites it, and editing it would
throw away the per-machine tuning step 3 applies — the Titan has no DPMS listener
at all because its display is a TV over HDMI that does not come back on its own.

`off` writes `~/.local/state/end4-locker-off`, and a rule in
`custom/execs.lua` checks for it at session start. Without that the lock returns
at every login and "home mode" expires overnight without saying so.

Current state:

| | lock 5 min | screen off 10 min | suspend 15 min |
|---|---|---|---|
| Titan | yes | **no** — HDMI TV | no |
| nomad | yes | yes | no |
| pavilion | yes | yes | no |

Locking keeps Hyprland, quickshell, wayvnc and hypr-rdp alive behind the lock
surface, so a remote client just sees the lockscreen and types the password.
Suspending drops the machine off the network entirely, and Wake-on-LAN over wifi
generally does not work — which is why step 3 removes that listener.

> **The HP was meant to keep suspending** — it is the only machine without
> autologin and the only one carried on battery. It does not: step 3 strips the
> `timeout = 900` listener **unconditionally**, with no per-machine flag, so
> running the post-install there removed it. Verified 2026-09-15:
> `grep -c 'timeout = 900' ~/.config/hypr/hypridle.conf` returns 0 on all three.
> Deciding whether to add a `KEEP_SUSPEND=1` flag is still open.

---

## Screen goes black and nothing brings it back

An external TV over HDMI may not return from DPMS on its own. hypridle's
10-minute listener turns the output off, and no keypress wakes it — you have to
switch the TV on or re-pick the input by hand. Internal laptop panels don't have
this problem.

Drop that listener where the display is a TV:

```bash
NO_DPMS=1 ~/.local/bin/end4-post-install.sh
```

Check what you're driving with `hyprctl monitors -j`: `eDP-1` is an internal
panel, `HDMI-A-1` or `DP-1` an external display.

> Locking is unaffected — the lock surface keeps the output on, so you still get
> the 5-minute lock without risking a screen you cannot wake.

---

## btrfs: "No space left" with gigabytes free

`df` lies. What matters is **`Device unallocated`**:

```bash
btrfs filesystem usage /
```

If `unallocated` approaches zero, metadata cannot grow even though `Free
(estimated)` reports tens of gigabytes. Usual suspects, all regenerable:

| Path | What it is |
|---|---|
| `~/.cache/paru`, `~/.cache/yay`, `~/.cache/Shelly` | AUR build trees |
| `~/.cache/hyde`, `~/.cache/dots-hyprland` | dotfiles caches |
| `/var/cache/pacman/pkg` | downloaded packages |
| `~/.local/share/Trash` | trash (**your data** — review first) |

```bash
paru -Sc --noconfirm
rm -rf ~/.cache/{paru,yay,Shelly,hyde,dots-hyprland}
sudo paccache -r        # keeps the last 3 versions
sudo btrfs balance start -dusage=50 /
```

The `balance` is what returns space to `unallocated`.

---

## uwsm

**Without uwsm, `graphical-session.target` never activates** and no user service
starts — wayvnc, hypr-rdp and anything with `WantedBy=graphical-session.target`
sits dead with no explanation.

```bash
systemctl --user is-active graphical-session.target   # must say "active"
```

In SDDM you must pick the **"Hyprland (uwsm-managed)"** session, not the plain
one. And `uwsm` is an *optional* dependency of Hyprland: on a clean Arch it is
absent even though `/usr/share/wayland-sessions/hyprland-uwsm.desktop` exists.
That `.desktop` ships with the `hyprland` package and points at a binary that
may not be installed.

### Session environment variables

uwsm **does not read `.d` directories on its own**. What enables them is a loop
inside `~/.config/uwsm/env-hyprland`, which on HyDE machines HyDE itself created:

```sh
for f in "${XDG_CONFIG_HOME:-$HOME/.config}"/uwsm/env-hyprland.d/*.sh; do
  [ -r "$f" ] && source "$f"
done
```

On a machine without HyDE you have to create it. After that, each variable goes
in its own `~/.config/uwsm/env-hyprland.d/NN-whatever.sh`.

---

## SDDM

### Black screen at boot

**Cause:** a theme with no `metadata.desktop`. Without that file SDDM cannot
tell which Qt version to use and falls back to the **Qt5** greeter
(`/usr/bin/sddm-greeter`), which on a modern Arch has no libraries:

```
sddm[566]: Auth: sddm-helper exited with 127
ldd /usr/bin/sddm-greeter | grep "not found"    # libQt5Quick.so.5
```

This happened with HyDE's `Corners` theme. Working themes declare
`QtVersion=6` in their `metadata.desktop`.

**Recovery** (over SSH from another machine):
```bash
ssh -t x@IP "sudo rm /etc/sddm.conf.d/THEME.conf && sudo systemctl restart sddm"
```

> The `-t` is what lets `sudo` prompt for a password over SSH.

### Test a theme BEFORE enabling it

This is **the step that prevents the black screen**:

```bash
QML2_IMPORT_PATH=/usr/share/sddm/themes/THEME/Components/ \
QT_QPA_PLATFORM=wayland \
sddm-greeter-qt6 --test-mode --theme /usr/share/sddm/themes/THEME
```

Both variables matter. `QML2_IMPORT_PATH` is normally injected by SDDM through
`GreeterEnvironment` and **does not exist when launching the greeter by hand** —
without it the theme hangs at "Starting". And `QT_QPA_PLATFORM=wayland` keeps Qt
from trying the `xcb` plugin and aborting with "could not connect to display".

### Several files setting the theme

SDDM reads `/etc/sddm.conf.d/*.conf` in **alphabetical order, and the last one
wins**. On machines that came from HyDE, its `the_hyde_project.conf` carries
`Current=Corners` and is read after an `ii-sddm-theme.conf`. Fix: a `zz-` prefix.

```bash
ls /etc/sddm.conf.d/           # see the real order
grep -h Current= /etc/sddm.conf.d/*.conf
```

### Greeter keyboard layout

The indicator shows `en` because the greeter does not read your layout. `Xsetup`
runs as root before the login and **is in pacman's `backup` array**, so editing
it survives updates:

```bash
echo 'setxkbmap -model pc105 -layout latam -option terminate:ctrl_alt_bksp' \
  | sudo tee -a /usr/share/sddm/scripts/Xsetup
```

The code you'll see afterwards is `es` — the `shortDescription` xkb assigns to
*Spanish (Latin American)* — not `latam`.

---

## Remote access

### VNC: ñ and accents don't work

VNC clients send **keysyms**, and wayvnc translates them with **its own
keymap**, independent of Hyprland's. Without `-k` it uses the built-in default
(US).

```bash
wayvnc -k latam -o eDP-1 0.0.0.0 5900
```

### RDP: the session keyboard switches to US

hypr-rdp creates a virtual keyboard and, with
`keyboard_layout_policy = "client"`, applies **the layout the client reports**.
That virtual keyboard ends up `main=True` and shadows the physical one: the
whole session goes US.

```toml
keyboard_layout_policy = "compositor"   # use this machine's layout
```

Check with:
```bash
hyprctl devices -j | python3 -c "
import json,sys
for k in json.load(sys.stdin)['keyboards']:
    print(k['name'], k['layout'], k['active_keymap'], k['main'])"
```

### RDP: white screen

`egfx_codec = "avc444"` is 4:4:4 chroma, and **Intel's H.264 encoder is 4:2:0
only**. Check what the hardware actually supports:

```bash
vainfo | grep -iE "H264.*Enc"
```

On the HP, VA-API AVC444 fails and falls back cleanly to software libx264; on
the Lenovo the fallback does not work and you get a white screen. Use `avc420`
on Intel — it's also the better performance choice, since it keeps encoding on
QuickSync instead of the CPU.

### Blurry or laggy

Two different levers:

- **wayvnc without `-g`** compresses on the CPU. `-g -f 60` is a large
  improvement.
- **RDP with `egfx_codec = "avc420"`** uses 4:2:0 chroma — color is sampled at
  quarter resolution and **text gets colored fringes**. `avc444` fixes it, but
  only where the encoder supports it (see above).

### …but measure the network first

The culprit is usually the link, not the protocol:

```bash
ping -c 40 -i 0.05 -q IP
```

What matters is not bandwidth but **jitter** (`mdev`). Measured on these
machines:

| | avg latency | peak | mdev |
|---|---|---|---|
| Lenovo | 1.8 ms | 25 ms | 3.9 ms |
| HP | 19.2 ms | **182 ms** | **39.8 ms** |

Both at ~276 Mbit/s of throughput. The HP felt bad because it sits on **a
different access point**, with an extra hop between routers. At 60 fps a frame
must arrive every 16.7 ms; with 182 ms peaks no codec can save you.

Sunshine/Moonlight is the **most** jitter-sensitive of all, because it
synchronises by time and discards frames that arrive late. VNC is cruder and
more tolerant.

Also worth checking: `iwlmvm power_scheme` at 2 (balanced) puts the radio to
sleep — typical signature is a 0.8 ms minimum against a 19 ms average.

---

## HyDE leftovers

After migrating to end-4 some HyDE pieces remain. **Only one is load-bearing**,
and it is the one that keeps producing surprises:

| Path | Verdict |
|---|---|
| `~/.config/zsh/` (+ `~/.zshenv` setting `ZDOTDIR`) | **live on the Titan** — this is the login shell, see below |
| `~/.config/zsh/conf.d/hyde/prompt.zsh` | **do not delete** — it is what sources `~/.config/zsh/prompt.zsh` |
| `~/.local/lib/hyde/wallbash.sh` + `.dcol` templates | inert — nothing calls them since `harmony` replaced wallbash |
| `/usr/share/sddm/themes/{Corners,MacOS,…}` | loose, unowned (`pacman -Qo` doesn't know them). All three machines use ii-sddm now |
| `/etc/sddm.conf.d/the_hyde_project.conf` | still says `Current=Corners`; the `zz-` file outranks it |
| `~/.config/fastfetch/config.jsonc` | removed (`.hyde-layout-bak`) — end-4 ships none |
| `~/.config/fish/conf.d/hyde.fish` | harmless as long as `functions/bind_M_n_history.fish` exists |
| `~/.config/qt6ct.conf`, `~/.config/dunst/` | inert; end-4 uses `kdeglobals` and its own service |

### The zsh framework is still the Titan's shell

`~/.zshenv` sets `ZDOTDIR="$XDG_CONFIG_HOME/zsh"`, so the live startup chain is
`~/.config/zsh/.zshrc` → `conf.d/00-hyde.zsh` → `conf.d/hyde/{env,prompt,terminal}.zsh`,
and **`~/.zshrc` is never sourced** — it is a leftover oh-my-zsh file that reads
as live and isn't. Nearly every "but the config says X" puzzle on the Titan has
come from reading the wrong file.

`conf.d/99-end4.zsh` is ours and loads last. It is the right place for overrides
— but only for things that are still overridable by then: `terminal.zsh` sources
`user.zsh` at its line 192, so anything `user.zsh` *runs* has already happened
(see [fastfetch](#fastfetch)).

### The prompt

HyDE sources `~/.config/zsh/prompt.zsh` and **honours whatever it returns**:
with `return 1` it hands the turn to its own prompt. To let end-4's win:

```bash
sed -i 's|^return 1 # TODO|# return 1 # TODO|' ~/.config/zsh/prompt.zsh
sed -i 's|^# eval "$(starship init zsh)"|eval "$(starship init zsh)"|' ~/.config/zsh/prompt.zsh
```

**Leave `STARSHIP_CONFIG` commented out on purpose** — it points at HyDE's
`.toml` and would hijack the prompt again. Without that variable, starship reads
`~/.config/starship.toml`, which is end-4's.

To tell which one is active: `cmd_duration` only exists in end-4's toml.

---

## kitty

### Doesn't pick up new colors on wallpaper change

end-4's `applycolor.sh` wrote the theme with `>` (truncating) and then ran `sed`
against the already-empty file. [PR #3627](https://github.com/end-4/dots-hyprland/pull/3627)
fixes it with an atomic write.

### The `include` doesn't work

kitty **does not accept comments on the same line** as an `include`: it swallows
the rest of the line as part of the filename.

```
# wrong:  include wallbash-theme.conf   # comment
# right:
# comment on its own line
include wallbash-theme.conf
```

### `sequences.txt` overrides the colors

end-4 emits `sequences.txt` to **every** open `/dev/pts` from `apply_anyterm`,
after kitty has already loaded its config. So the escape sequences, not
`kitty-theme.conf`, are what you end up looking at in an already-open terminal.

While wallbash was still in the chain, `wallbash-kitty.sh` deliberately rewrote
that file with its own palette so the two couldn't disagree. **After removing
wallbash that rewrite is what freezes the old colors**: nothing regenerates
`sequences.txt` until `applycolor.sh` runs again, and `applycolor.sh` only runs
on a wallpaper change. The Lenovo sat on a wallbash palette from 2026-09-08 for
three days that way — `kitty-theme.conf` said `#181B1E`, `sequences.txt` said
`#293952`, and the sequences won.

Tell them apart without guessing: end-4's file carries the 232–255 slots and an
`]1;0;` entry right after `]4;0;`; wallbash's has neither and stops at 15.

```bash
wc -c ~/.local/state/quickshell/user/generated/terminal/sequences.txt
# 726 = end-4's   ·   288 = wallbash's
```

Force one pass without touching the wallpaper:

```bash
bash ~/.config/quickshell/ii/scripts/colors/applycolor.sh
```

---

## fastfetch

### Two colors on a fresh install, HyDE's layout on an old one

**end-4 ships no fastfetch config and prints no banner when a terminal opens.**
The HP — a clean end-4 install with no HyDE zsh — opens straight to the prompt,
and that is the reference the other two should match.

What made them differ was HyDE, in two places, and neither is obvious:

| | what was there | effect |
|---|---|---|
| Titan | `user.zsh` runs `fastfetch --logo-type kitty` | banner on every terminal |
| Lenovo | `config.jsonc`, HyDE's, calling `fastfetch.sh logo` | HyDE layout |
| HP | nothing | end-4's actual behaviour |

Step 17 moves both aside (`.hyde-layout-bak`, `.bak-banner`).

**The alias is a decoy.** `conf.d/hyde/terminal.zsh` does define
`alias fastfetch='fastfetch --logo-type kitty'`, and removing it changes nothing
you can see — the banner you get when a terminal opens is never typed, so it
never goes through an alias. It comes from `$ZDOTDIR/user.zsh`, with the flag
written out literally. And `terminal.zsh` sources `user.zsh` *itself*, at line
192, inside `conf.d/00-hyde.zsh` — long before `conf.d/99-end4.zsh` is reached.
An `unalias` there cannot touch something that already ran. Step 1 still drops
the alias, but only for what you type by hand.

> The Titan's `ZDOTDIR` is `~/.config/zsh` (set in `~/.zshenv`), so **`~/.zshrc`
> is never sourced there** — it's a leftover oh-my-zsh file that reads as live
> and isn't. The live one is `~/.config/zsh/.zshrc`.

### "Only two colors" is not fastfetch

With no config, fastfetch draws its builtin logo and a plain key/value list. If
that looks two-toned, the palette really is two-toned — see the next section.
No fastfetch config can fix it, and writing one to paper over it is the wrong
repair: it hides an end-4 setting that is wrong for every terminal program, not
just this one.

---

## The terminal palette really is two colors

> **Status, 2026-09-19: all three machines run the wallpaper-derived palette**
> (`TERMCOLORS=1`, steps 18/20/21). It was reverted on 09-11 and re-enabled once
> the extractor's two bugs were fixed — hues invented outside the image's range,
> and slots too dark to read.
>
> What finally settled it: three machines with three unrelated wallpapers were
> producing near-identical terminals, because the only thing surviving from each
> image was one accent hue and two of them happened to land 2 degrees apart.
>
> ```
> stock (0.6/100)       termscheme + 0.25    termscheme + harmony 0
>  166 181 190 202 252 267   85 160 180 214 275 344    14  50 109 165 215 302
>  166 179 189 201 249 264  145 159 165 217 274 330     5  80 113 137 222 302
>  189 202 215 278 292 334  219 237 244 260 274 298   212 235 244 265 283 318
> ```

### `harmony` must be 0 once the base comes from the image

This one cost an extra round. `harmony` exists to tie end-4's **foreign**
gruvbox base to the wallpaper, by rotating each hue toward the accent. Once
step 21 fills the base with the image's own colours, rotating again does not
tie anything — it undoes the extraction.

Measured on the Lenovo at `harmony 0.25`:

```
extracted from the wallpaper    1   79  117  144  219  300
arrived in the palette        330  145  159  165  217  274
```

A yellow pulled from the image at 79° reached the terminal as green at 145°.
And because the Titan and the Lenovo had accents 2° apart (213 and 211), three
of six slots converged to within 5° of each other — the exact symptom the
extractor was meant to cure, reappearing one layer down.

At `harmony 0` the extracted hues arrive intact (14≈15, 109≈111, 302≈300; the
drift is the tone/chroma boost, not rotation), and warm slots finally exist:
`color1 #EE693F` orange, `color3 #A39239` yellow.

> The HP stays blue-violet throughout because `Dracula_waves` contains no warm
> hue at all. A palette with oranges there would mean the extractor was
> inventing again.


Not a leftover, not a missing config — **end-4's shipped defaults**. Worth
reading before blaming anything else for washed-out terminal colors.

`generate_colors_material.py` starts from a gruvbox base
(`scripts/colors/terminal/scheme-base.json`, six clearly separate hues) and
rotates every one of them toward the wallpaper accent:

```python
rotation_degrees = min(difference_degrees_ * harmony, threshold)
```

end-4 ships `harmony = 0.6`, `harmonizeThreshold = 100`. That is close to a full
collapse. Measured on the Titan against accent `#A5C9F8` (hue 255) with
[`term-hues.py`](../scripts/term-hues.py):

| | base | shipped `0.6/100` | ours `0.25/30` |
|---|---|---|---|
| red | 26 | **307** | 356 |
| green | 111 | **197** | 141 |
| yellow | 78 | **178** | 108 |
| blue | 201 | **233** | 214 |
| magenta | 354 | **294** | 329 |
| cyan | 149 | **212** | 175 |

Shipped, yellow/green/cyan/blue all land within 55° of each other and
red/magenta land on top of each other: **six hues become two clusters.** That is
the "two colors", and no fastfetch config can fix it — the named ansi colors are
faithfully reporting a palette that really does only have two hues in it.

At `0.25/30` the smallest gap is 27° and every color is still pulled toward the
wallpaper. Both are sliders in end-4's own Settings → Advanced; step 18 writes
them to `~/.config/illogical-impulse/config.json` and regenerates.

Only `term*` is affected. The shell's own material colors come from a different
branch of the script, so the bar and launcher do not change.

```bash
~/.local/state/quickshell/.venv/bin/python scripts/term-hues.py
```

### kitty keeps colours the wallpaper never produced

The palette is right and parts of kitty still look wrong — a near-white active
tab on a dark bar, URLs in a fixed teal, the block cursor's text almost black.
Those are not palette slots. end-4's template themes the **cells** (`color0-15`,
background, foreground, selection) and never touches kitty's own chrome, which
then keeps compiled-in constants:

| option | kitty's default |
|---|---|
| `url_color` | `#0087BD` |
| `active_tab_background` | `#EEEEEE` |
| `inactive_tab_background` | `#999999` |
| `cursor_text_color` | `#111111` |
| `mark1_background` | `#98D3CB` |

Step 20 appends them to the template, mapped to material colours
(`$primary`, `$surfaceContainer`, `$onSurfaceVariant`…).

**`color16`–`color231` are deliberately left alone.** Those indices get picked
for the RGB they *are* — bat themes, btop gradients, image previews — so
remapping them corrupts output instead of theming it. The `232-255` ramp the
template already overrides is a stretch upstream took for starship's sake.

> Checking this needs the real config file. `load_config()` with no argument
> returns **compiled-in defaults**, so it happily prints `#0087BD` whatever your
> config says, and `--debug-config` does not exist in kitty 0.48:
> ```bash
> kitty +runpy 'from kitty.config import load_config
> o = load_config("/home/x/.config/kitty/kitty.conf"); print(o.url_color)'
> ```

### The palette does not change when the wallpaper does

This is the one that took all day, and `harmony` is not the answer to it.

**end-4 reduces the entire wallpaper to one number.** `generate_colors_material.py`
scores the image down to a single `primary_paletteKeyColor`, then builds all 16
terminal slots by rotating a fixed gruvbox base toward that one hue. Every other
colour in the image is discarded before the terminal palette is touched.

Measured on the Titan, swapping an all-blue arctic wallpaper for `Dracula_waves`
— which contains cyan 200, violet 247 and magenta 311:

| | generated hues |
|---|---|
| arctic | 57, 104, 161, 191, 298, 330 |
| dracula | 20, **104**, 164, 196, 313, 337 |

Two unrelated images, nearly the same palette. So:

- **low `harmony`** → the palette keeps gruvbox's hues and ignores the wallpaper
- **high `harmony`** → every slot converges on the one accent hue, monochrome

There is no value that gives colours *from the image*, because the image's
colours never arrive. Raising or lowering `harmony` only trades one wrong answer
for the other, which is why every adjustment felt like it fixed nothing.

[`end4-termscheme`](../scripts/end4-termscheme) fills `scheme-base.json` with the
image's real dominant colours (k-means, 200×200, hue families 25° apart, greys
dropped), and end-4's generator then runs on top unchanged. Step 21 hooks it into
`switchwall.sh` so it fires on every wallpaper change.

```
Code_Garden_transit.jpg -> hues [46, 71, 120, 138, 201, 214]
color1 #B7CA66   color2 #60E0B5   color3 #7FF397
color4 #579ED7   color5 #3F79CA   color6 #61E0BF
```

Three things it has to get right, all learned the hard way:

- **Target a luminance, not an HSV value.** Pinning value made every hue a
  different brightness, because green contributes 0.72 of relative luminance and
  blue 0.07 — at value 0.66 a yellow is bright and a blue is nearly black. On the
  all-blue arctic wallpaper the slots came out at **3.2–4.3:1** against the
  background, under WCAG's 4.5:1 floor, which is what "why is it so dark" was.
  Solving for luminance directly puts every hue at 0.145 in the base and
  **5.5–5.6:1** after end-4's `term_fg_boost` lifts it.

- **Pick families by spread, not by frequency.** Taking the six most-used hue
  families narrows the palette: with fine families they all sit inside the
  image's dominant region. Pick greedily by usage but require 40° of separation,
  relaxing to 25°, 14°, then 0° only when nothing further away is left.
  `Code_Garden_transit.jpg` goes from `[111, 131, 168, 193, 212, 218]` — six
  shades of one region — to `[15, 52, 111, 168, 212, 300]`.

- **Build the base dark.** Saturation ~0.85, value ~0.66, i.e. gruvbox's own
  range. end-4 then applies `boost_chroma_tone(_, 1, 1 + term_fg_boost)` — +35%
  tone — so a base built at value 0.86 comes out near-white and the slot is
  unreadable.
- **Fill in, but only inside the arc the image occupies.** When an image yields
  fewer than six hue families, bisect the widest gap *between consecutive found
  hues* — never around the full circle. Duplicating hues makes two ansi slots
  identical, but bisecting the whole ring is worse: on an all-blue wallpaper the
  widest gap **is** the empty 340°, so it invents orange and magenta that appear
  nowhere in the image. That regression shipped here for ten minutes and looked
  exactly like the original bug.

```
Eternal_Arctic_firewatch.jpg  ->  [212, 221]                        two blues
Crimson_Blade_spiderman.jpg   ->  [193, 219, 239, 274, 298, 331]
Code_Garden_transit.jpg       ->  [46, 71, 120, 138, 202, 216]
Dracula_waves.png             ->  [202, 217, 246, 267, 308, 323]
```

**A monochrome wallpaper gives a monochrome palette, and that is the correct
answer.** The arctic image contains two hues; six colourful slots cannot be
derived from it without inventing colours. If you want a colourful terminal,
that is a wallpaper choice, not a setting.

> This supersedes `wallbash-kitty.sh`, and vindicates why it was written. The
> repo previously claimed wallbash was "no longer needed" because `harmony` had
> solved the problem. It had not — it made the palette colourful, not
> wallpaper-derived. The difference is only visible if you change the wallpaper
> and measure.

### A single-hue `scheme-base.json` beats any harmony value

On 2026-09-11 the Titan's `scheme-base.json` had been replaced by a blue ramp:
six entries, one hue. `harmony` only *rotates* the base hues, so with nothing to
rotate the palette stayed monochrome no matter what step 18 set. The Lenovo's
copy was untouched and restored it.

Counting distinct hex values does not detect this — a ramp has six different
values in one hue. Measure the hue span:

```bash
python3 scripts/scheme-hue-span.py ~/.config/quickshell/ii/scripts/colors/terminal/scheme-base.json
# gruvbox (upstream): 210    ·    the ramp: 3
```

Step 20 warns below 60. What wrote it was never identified, but its values were close to that
wallpaper's dominant colours, so it was almost certainly an earlier attempt at
what `end4-termscheme` now does properly. On an all-blue image, a faithful base
*is* single-hue — which is why the result looked like a bug and was not one.

### Never run `switchwall.sh` over ssh without the venv

```bash
source "$(eval echo $ILLOGICAL_IMPULSE_VIRTUAL_ENV)/bin/activate"
```

Over ssh that variable is unset — Hyprland exports it in `hypr/hyprland/env.lua`,
which an ssh session never reads — so the line becomes `source /bin/activate`,
python runs outside the venv, and `materialyoucolor` is missing. The run does not
abort: it leaves `material_colors.scss` at **zero bytes** and every generated
theme full of literal `$term0 #` placeholders, which kitty then rejects as
"Invalid color name".

```bash
export ILLOGICAL_IMPULSE_VIRTUAL_ENV="$HOME/.local/state/quickshell/.venv"
bash ~/.config/quickshell/ii/scripts/colors/switchwall.sh "$(cat ~/.local/state/quickshell/user/generated/wallpaper/path.txt)"
```

Recovering is just that same command with the variable set. Check afterwards:

```bash
wc -l ~/.local/state/quickshell/user/generated/material_colors.scss   # want 76
grep -c '\$term' ~/.local/state/quickshell/user/generated/terminal/kitty-theme.conf  # want 0
```

The `kde-material-you-colors` / `plasma-apply-colorscheme` errors at the end of
every run are unrelated noise: a matugen post-hook for a Plasma that isn't
installed. The colors are already written by then.

---

## `scp` fails: "Received message too long"

```
scp: Received message too long 1178686529
scp: Ensure the remote shell produces no output for non-interactive sessions.
```

scp and rsync tunnel a binary protocol over the remote shell, so **any** stray
byte it prints corrupts the stream. On these machines the culprit is HyDE's
`~/.zshenv`, which chains into its own tree unguarded:

```zsh
if ! source $ZDOTDIR/.zshenv; then
    echo "FATAL Error: Could not source $ZDOTDIR/.zshenv"
    return 1
fi
```

On a machine without HyDE's zsh tree that file does not exist, so every
non-interactive shell emits the FATAL line. `ssh` tolerates it — you just see the
noise — which is why it can sit there for weeks before a transfer fails. Step 21
guards the source. Check with:

```bash
ssh host 'echo ok'      # must print exactly "ok"
```

---

## The updater stops on one AUR package

Symptom: the bar's updater always halts on the same package, so nothing else
gets upgraded either. On the Titan it was `fsearch`, stuck at `0.3.1-2` while
both laptops were already on `0.3.2-1`.

```
==> Starting prepare()...
Applying patch: 0001-fix_new_window.patch
Hunk #2 FAILED at 498.
patching file src/menus.ui
Reversed (or previously applied) patch detected!  Skipping patch.
==> ERROR: A failure occurred in prepare().
```

**The obvious reading is wrong.** That output says "this AUR package is broken",
and the tempting fix is `IgnorePkg = fsearch` in `pacman.conf`. Don't: it hides a
real update and freezes the machine on the old version for good.

The actual cause is a **stale paru clone**:

```
Titan  HEAD : 590f95f  2026-09-21 05:22  chore: update fsearch
AUR    HEAD : aef88b7  2026-09-21 06:41  0.3.2; drop patch
                                          0001-fix_new_window.patch | 46 ------
```

The AUR maintainer shipped a patch that did not apply, then fixed it **79
minutes later** by deleting the patch. The Titan happened to clone inside that
window. `pkgver` and `pkgrel` are identical across both commits, so paru sees
the version it wants, reuses `~/.cache/paru/clone/<pkg>`, and replays the broken
`prepare()` forever. The laptops only escaped by cloning after the fix.

So the giveaway is comparing machines: if one is stuck and the others upgraded
the same package fine, suspect the clone, not the package.

```bash
cd ~/.cache/paru/clone/<pkg>
git fetch origin && git rev-list --count HEAD..origin/master   # 0 = really up to date
git pull --ff-only && rm -rf src pkg
makepkg --nobuild --nodeps --noconfirm                         # prepare() must pass
```

Then upgrade normally. Nuking the clone (`rm -rf ~/.cache/paru/clone/<pkg>`)
works too, since paru re-clones.

`IgnorePkg` is still the right tool for a package you genuinely want held back —
it just was not the problem here. It lives in `[options]` in `/etc/pacman.conf`
and paru honours it:

```
IgnorePkg = somepackage
```

Worth knowing: our [`end4-update`](../scripts/end4-update) counts pending AUR
packages with `$HELPER -Qua`, which respects `IgnorePkg`, so an ignored package
drops out of the bar's counter as well as out of the upgrade.

---

## "Open destination folder" does nothing (and every other portal launch)

qBittorrent's *Open destination folder* silently does nothing. No error, no
window, nothing in its log. The same applies to anything else that asks the
desktop portal to open a file or folder.

**Everything you would test by hand works**, which is what makes this expensive
to find. All of these open Dolphin fine:

```bash
dolphin /some/path
xdg-open /some/path
gio open /some/path
busctl --user call org.freedesktop.FileManager1 /org/freedesktop/FileManager1 \
    org.freedesktop.FileManager1 ShowItems ass 1 "file:///some/file" ""
```

They work because your shell has the session environment. qBittorrent does not
use any of them: it calls `org.freedesktop.portal.OpenURI.OpenFile` with a
directory **file descriptor**, which is the correct API. Only the portal path is
broken, and nothing you can run from a terminal exercises it.

**The cause is a startup race.** SDDM's session activates
`xdg-desktop-portal` over D-Bus seconds before Hyprland exists:

```
13:01:37  SDDM: uwsm start -e -D Hyprland hyprland.desktop
13:01:37  uwsm: graphical.target is queued for start, waiting for 60s...
13:01:38  xdg-desktop-portal[1425]: Choosing gtk.portal ... as a last-resort fallback   (x5)
13:01:38  xdg-desktop-portal-gtk: cannot open display:  -> FAILURE                      (x5)
13:01:42  Hyprland starts
```

The portal caches an environment with `WAYLAND_DISPLAY`, `XDG_CURRENT_DESKTOP`,
`QT_QPA_PLATFORM` and `XDG_SESSION_TYPE` all **empty**, and never re-reads it.
The five "last-resort fallback" lines are the giveaway: it could not tell which
desktop it was on. Everything it launches for the rest of the session inherits
that. Dolphin then dies instantly:

```
dolphin[347562]: could not connect to display
dolphin[347562]: Could not load the Qt platform plugin "xcb" in ""
systemd-coredump: Process 347562 (dolphin) dumped core
```

And the portal still answers `Response 0` — success — because spawning the
process *did* work. It has no way to know the child aborted 50 ms later.

Note the unit already declares the right ordering:

```
[Unit]
PartOf=graphical-session.target
After=graphical-session.target
[Service]
Type=dbus
BusName=org.freedesktop.portal.Desktop
```

`After=` only orders **inside a systemd transaction**. D-Bus activation bypasses
it entirely, so the declaration buys nothing here.

**The fix** is in [`custom/execs.lua`](../hypr/custom/execs.lua) — restart the portal once the
session has published its environment:

```lua
hl.on("hyprland.start", function()
    hl.exec_cmd("sleep 2; systemctl --user restart xdg-desktop-portal.service xdg-desktop-portal-gtk.service")
end)
```

Blunt, but reliable: we do not control whoever asks for the portal that early.
Check it with

```bash
tr '\0' '\n' < /proc/$(pgrep -f '/usr/lib/xdg-desktop-portal$')/environ | grep -E 'WAYLAND_DISPLAY|XDG_CURRENT_DESKTOP'
```

Empty values mean the race won and the portal needs restarting.

**How to debug this class of bug:** stop guessing which mechanism an app uses and
watch the bus while you click:

```bash
dbus-monitor --session "type='method_call',interface='org.freedesktop.portal.OpenURI'" "type='error'"
```

That showed the real call in one click, after four wrong hypotheses. Beware of
testing GUI launches with `timeout cmd | head` — it kills the app before you can
count windows, and manufactures exactly the "silently does nothing" symptom you
are chasing.

---

## Running Hyprland without uwsm

end-4's installer ends with, in red, `DO NOT SELECT UWSM`. There is no
explanation anywhere in the repo — the warning is a bare `printf` in
`sdata/subcmd-install/3.files.sh:246`, and the only other mention is one line in
`CONTRIBUTING.md`. The reason is in
[end-4/dots-hyprland#1597](https://github.com/end-4/dots-hyprland/issues/1597),
open since 2025-07: under uwsm apps should be launched with `uwsm app --` so they
land in their own systemd slice, and end-4's keybinds and execs do not do that.
Asked about maintaining a uwsm branch, end-4 answered *"if we're being real I'm
just gonna neglect it"*. So it is "unmaintained", not "broken".

**What uwsm was actually doing for us.** Nothing else on this system reaches
`graphical-session.target` — `wayland-session@hyprland.desktop.target` pulls it,
and that unit is uwsm's. Neither binary mentions the target at all:

```bash
strings /usr/bin/Hyprland /usr/bin/start-hyprland | grep -c graphical-session   # 0
```

Drop uwsm and everything with `WantedBy=graphical-session.target` stays dead:
`wayvnc` (VNC), `hypr-rdp` (RDP), `plasma-dolphin` (the FileManager1 provider),
and the XDG autostarts — Enpass, blueman, nm-applet, kdeconnect, remmina and
**alarm-clock-applet, which is what powers this machine off at 05:00**.

`graphical-session.target` cannot be started by hand:

```
Operation refused, unit graphical-session.target may be requested by dependency only
```

It sets `RefuseManualStart=yes`. The fix is a target that pulls it in as a
dependency — the same pattern as `sway-session.target`:

- [`systemd/user/hyprland-session.target`](../systemd/user/hyprland-session.target)
- started from [`hypr/custom/execs.lua`](../hypr/custom/execs.lua)

`BindsTo` + `Before` reaches `graphical-session.target`; a separate
`Wants=xdg-desktop-autostart.target` is needed on top, because the autostart
units hang off *that* target, which uwsm reached through
`wayland-session-xdg-autostart@hyprland.desktop.target`. Getting only the first
one leaves VNC and RDP working while every tray applet stays missing — which is
exactly how this was found.

Both are no-ops under uwsm, so the files are safe on either session.

**What you lose anyway:** `~/.config/uwsm/env-hyprland.d/*.sh` is sourced only by
uwsm. Whatever lives there has to move into `env=` in the Lua config. Check what
survived with `systemctl --user show-environment`.

**What gets better:** `HYPRLAND_NO_SD_VARS=1` lives in one of those uwsm env
files, so without uwsm it is gone and Hyprland resumes doing its own
`systemctl --user import-environment` and
`dbus-update-activation-environment --systemd`. The portal race above narrows
from four seconds to roughly zero — but **it does not disappear**. Measured:

```
18:17:02  Started Portal service                      <- first instance
18:17:02  Hyprland starts
18:17:04  Stopping/Started Portal service             <- the execs.lua restart
18:17:04  Started Portal service (Hyprland implementation)
```

The Hyprland backend appears only after the restart, meaning the first instance
still came up without `XDG_CURRENT_DESKTOP`. Keep the restart.

**To switch**, this machine autologins, so there is no greeter to pick from:

```bash
sudo sed -i 's/^Session=hyprland-uwsm$/Session=hyprland/' /etc/sddm.conf.d/zz-autologin.conf
```

Have the way back ready before rebooting — `sshd` is a system unit and survives a
broken graphical session:

```bash
ssh host 'sudo sed -i "s/^Session=hyprland$/Session=hyprland-uwsm/" /etc/sddm.conf.d/zz-autologin.conf && sudo systemctl reboot'
```

---

## A keybind works locally but not over VNC/RDP

`SUPER+A` opens the left sidebar when you sit at the machine, and does nothing —
or opens the *client's* sidebar — when you reach it over VNC. The server looks
innocent:

```bash
hyprctl -j binds | python3 -c "import json,sys; [print(b) for b in json.load(sys.stdin) if b['key']=='A']"
# modmask=64 key=A desc=Shell: Toggle left sidebar     <- correct, and loaded
```

**The compositor on the client side eats it first.** Global keybinds belong to
whichever Hyprland owns the physical keyboard, so a shortcut that exists on both
machines never reaches the remote session. Both ends having the same bind is
precisely what makes it invisible: it *looks* like it worked, on the wrong
machine.

Fix it in the client, not the server: turn on **keyboard grab** (Remmina:
`Ctrl+Alt+Enter` / the grab button on the connection toolbar). With the keyboard
grabbed the local binds are suspended and everything is forwarded. That also
fixes `SUPER+B`, `SUPER+O` and the workspace keys, which collide the same way.

A bare `SUPER` tap used to be a separate problem: it did not arrive over VNC at
all, so step 7 of [`end4-post-install.sh`](../scripts/end4-post-install.sh) put
the launcher on `SUPER+A`. The tap works now and the step was removed on
2026-11-09.

---

## Laptops that should still suspend

Step 3 drops hypridle's 15-minute suspend listener, because suspending takes the
machine off the network entirely and Wake-on-LAN over wifi generally does not
work — fatal for a box you reach remotely. On a laptop running on battery that
reasoning inverts: never suspending drains it with the lid shut.

```bash
KEEP_SUSPEND=1 KB_LAYOUT=latam TERMCOLORS=1 ~/.local/bin/end4-post-install.sh
```

The flag keeps the listener while still applying everything else. Without it,
one listener was reason enough to skip the whole script on that machine — and
every other fix stayed unapplied for weeks as a result. Note it only *preserves*
a listener that is there; it does not restore one already removed.

---

## Miscellaneous

**Hyprland does not carry `WAYLAND_DISPLAY` in its own environ** (it creates the
display). In scripts and cron, read it from the runtime dir:

```bash
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
WAYLAND_DISPLAY=$(ls "$XDG_RUNTIME_DIR" | grep -E '^wayland-[0-9]+$' | head -1)
```

**The "most recent" Hyprland instance is not always the live one.** Stale
directories linger in `$XDG_RUNTIME_DIR/hypr/`; probe the socket instead:

```bash
for d in "$XDG_RUNTIME_DIR"/hypr/*/; do s=$(basename "$d")
  hyprctl -i "$s" version >/dev/null 2>&1 && SIG="$s" && break
done
```

**Binds in `custom/keybinds.lua` are only loaded when Hyprland STARTS.**
`hyprctl reload` does not pick them up.

**`pkexec` does not pass a terminal** to interactive commands. That's why
end-4's stock `apps.update` doesn't work and has to be swapped for `sudo` or
`yay` inside a kitty.

**The updates indicator doesn't appear** until the count passes
`updates.adviseUpdateThreshold`, which end-4 ships at 75. Set it to 0 in
`~/.config/illogical-impulse/config.json` to see it from the first pending
package. Check with `checkupdates | wc -l` before assuming it's broken. AUR packages count only if Settings → Services has an AUR helper
selected (`updates.aurHelper`).

**The weather widget shows 0, or `--°`, after login.** Quickshell starts before
the network: on the Titan the first fetch ran about a second before the ethernet
link came up, and DHCP took up to 30 s more. Upstream drops the empty response
and waits ten minutes. Step 15b installs a version that retries after 5 s,
doubling up to 6 times, and shows `--°` until data arrives. If it stays at `--°`,
check that the service answers: `curl -4 -m 10 'https://wttr.in/?format=3'`.

**Keyboard backlight:** if `brightnessctl --list` and `/sys/class/leds/` show no
`kbd_backlight`, the firmware doesn't expose it. The Pavilion 13-an1xxx loads
`hp_wmi` correctly (als, display, dock, tablet) but offers no keyboard control.

**Orphaned trash files:** if a file exists in `~/.local/share/Trash/files/` but
its `.trashinfo` does not in `info/`, **the graphical file manager will not list
it** and the space is invisible. Check with `du -sh`, not the UI.
