#!/usr/bin/env bash
# Post-install tweaks for end-4 (illogical-impulse), derived from migrating
# the Lenovo on 2026-08-29. Run AFTER `./setup install` and BEFORE restarting
# the session. Idempotent: safe to run repeatedly.
#
# Reverts the things end-4 overwrites that these machines want differently.
set -u

KB_LAYOUT="${KB_LAYOUT:-es}"   # Titan uses "es"; the laptops use "latam"
C="$HOME/.config"

echo "== 1. HYPRLAND_CONFIG: keep HyDE from hijacking startup =="
# HyDE injects it from TWO places: the zsh hook and the uwsm one.
if [ -d "$C/zsh/conf.d" ] && [ ! -f "$C/zsh/conf.d/99-end4.zsh" ]; then
    cat > "$C/zsh/conf.d/99-end4.zsh" <<'ZSH'
# end-4: Hyprland must read ~/.config/hypr/hyprland.lua, not HyDE's hyde.lua.
# (HyDE sets it in conf.d/hyde/env.zsh via ~/.local/lib/hyde/shell/activate)
# To go back to HyDE: delete this file.
typeset -gx HYPRLAND_CONFIG="$HOME/.config/hypr/hyprland.lua"
ZSH
    echo "   [ok] created zsh/conf.d/99-end4.zsh"
else echo "   [skip] zsh override already present (or no conf.d)"; fi

# HyDE's conf.d/hyde/terminal.zsh defines `alias fastfetch='fastfetch
# --logo-type kitty'`, so typing `fastfetch` on a machine that still runs HyDE's
# zsh renders the logo as a kitty image -- not what a clean end-4 install does.
# 99-end4 is sourced after conf.d/hyde/*, so the alias already exists here.
# This only covers what you TYPE; the startup banner is step 17.
if [ -f "$C/zsh/conf.d/99-end4.zsh" ] && ! grep -q 'unalias fastfetch' "$C/zsh/conf.d/99-end4.zsh"; then
    cat >> "$C/zsh/conf.d/99-end4.zsh" <<'ZSH'

# HyDE aliases `fastfetch --logo-type kitty`, overriding logo.type in
# ~/.config/fastfetch/config.jsonc. Sourced after conf.d/hyde/*.
unalias fastfetch 2>/dev/null
ZSH
    echo "   [ok] HyDE's fastfetch alias neutralised"
else echo "   [skip] fastfetch alias already handled (or no HyDE zsh)"; fi

if [ -d "$C/uwsm/env-hyprland.d" ] && [ ! -f "$C/uwsm/env-hyprland.d/99-end4.sh" ]; then
    cat > "$C/uwsm/env-hyprland.d/99-end4.sh" <<'SH'
#!/usr/bin/env sh
# end-4 under uwsm. Loads after 00-hyde.sh and redirects the config.
# IMPORTANT: KEEP uwsm -- without it graphical-session.target never activates
# and user services (wayvnc, hypr-rdp) never start.
export HYPRLAND_CONFIG="$HOME/.config/hypr/hyprland.lua"
SH
    echo "   [ok] created uwsm/env-hyprland.d/99-end4.sh"
else echo "   [skip] uwsm override already present (or no uwsm)"; fi

echo "== 2. Keyboard ($KB_LAYOUT) =="
if [ -f "$C/hypr/custom/general.lua" ] && ! grep -q 'kb_layout' "$C/hypr/custom/general.lua"; then
    cat >> "$C/hypr/custom/general.lua" <<LUA

-- Local keyboard (end-4 ships "us" in hyprland/general.lua, its own file,
-- overwritten on every update; this one persists).
hl.config({
    input = {
        kb_layout = "$KB_LAYOUT",
    },
})
LUA
    echo "   [ok] kb_layout = $KB_LAYOUT"
else echo "   [skip] already set (or custom/general.lua missing)"; fi

echo "== 3. Idle: lock and screen-off, but never suspend =="
# Locking does NOT touch the session: Hyprland, quickshell, wayvnc and hypr-rdp
# keep running behind the lock surface, so a remote client just sees the
# lockscreen and types the password. Suspending drops the machine off the
# network entirely, and Wake-on-LAN over wifi generally does not work -- which
# is why only that listener is removed instead of disabling hypridle wholesale.
#
# Set NO_IDLE=1 to get the old behaviour (no lock at all) on an always-on box.
# Set NO_DPMS=1 where the display is an external TV over HDMI: those often do
# not come back from DPMS on their own, leaving a black screen that no keypress
# recovers. Internal laptop panels (eDP) wake reliably, so this is per-machine.
#
# Set KEEP_SUSPEND=1 to keep the 15-minute suspend listener. Dropping it is the
# right default for a desktop you reach remotely, but it is wrong for a laptop
# on battery: there, never suspending means the battery drains while the lid is
# shut. The HP is the only machine here that wants it, and until this flag
# existed it was the reason that machine could not run this script at all --
# every other fix stayed unapplied because of one listener.
HI="$C/hypr/hypridle.conf"
if [ "${NO_IDLE:-0}" = "1" ]; then
    if [ -f "$C/hypr/custom/execs.lua" ] && ! grep -q 'sleep 3 && pkill -x hypridle' "$C/hypr/custom/execs.lua"; then
        cat >> "$C/hypr/custom/execs.lua" <<'LUA'

-- NO_IDLE: no dim/lock/suspend at all. end-4 launches hypridle in
-- hyprland/execs.lua; this stops it right after startup.
hl.on("hyprland.start", function()
    hl.exec_cmd("sleep 3 && pkill -x hypridle")
end)
LUA
        echo "   [ok] hypridle disabled (NO_IDLE=1)"
    else echo "   [skip] hypridle already disabled"; fi
elif [ -f "$HI" ]; then
    # hypridle.conf belongs to end-4, so `./setup install` restores the suspend
    # listener on every update. This has to run again each time.
    if { [ "${KEEP_SUSPEND:-0}" != "1" ] && grep -q 'timeout = 900' "$HI"; } \
       || grep -q 'on-timeout = loginctl lock-session' "$HI" \
       || { [ "${NO_DPMS:-0}" = "1" ] && grep -q 'timeout = 600' "$HI"; }; then
        cp "$HI" "$HI.bak"
        python3 - "$HI" <<'PYEOF'
import os, re, sys
p = sys.argv[1]
s = open(p).read()
orig = s
# a) Drop the 15-minute suspend listener: suspending takes the machine off the
#    network entirely, and Wake-on-LAN over wifi generally does not work.
#    KEEP_SUSPEND=1 keeps it -- a laptop on battery wants to suspend.
if os.environ.get("KEEP_SUSPEND") != "1":
    s = re.sub(r"listener \{\s*\n\s*timeout = 900.*?\n\}\n?", "", s, flags=re.S)
# b) The 5-minute listener ships as `loginctl lock-session`, which is a no-op
#    here: nothing answers logind's Lock signal, so the timer fires and nothing
#    locks. $lock_cmd uses the quickshell global, which does work. The symptom
#    is a machine that simply never locks, with no error anywhere.
s = s.replace("    timeout = 300 # 5mins\n    on-timeout = loginctl lock-session",
              "    timeout = 300 # 5mins\n    on-timeout = $lock_cmd")
# c) Optional: drop the screen-off listener too. An HDMI TV may not return from
#    DPMS without being switched on by hand.
if os.environ.get("NO_DPMS") == "1":
    s = re.sub(r"listener \{\s*\n\s*timeout = 600.*?\n\}\n?", "", s, flags=re.S)
open(p, "w").write(s)
kept = os.environ.get("KEEP_SUSPEND") == "1"
print(("   [ok] " + ("suspend listener KEPT" if kept else "suspend listener dropped")
       + ", 5-min lock rewired to $lock_cmd"
       + (", DPMS listener dropped" if os.environ.get("NO_DPMS") == "1" else ""))
      if s != orig else "   [FAIL] neither pattern matched - check by hand")
PYEOF
    else echo "   [skip] already adjusted"; fi
    # Undo the old rule if a previous run of this script left it behind.
    # The NO_IDLE block specifically -- step 3b's locker rule also calls
    # `pkill -x hypridle`, and matching that made this report [FAIL] on every
    # run while having nothing to remove.
    if [ -f "$C/hypr/custom/execs.lua" ] && grep -q 'sleep 3 && pkill -x hypridle' "$C/hypr/custom/execs.lua"; then
        cp "$C/hypr/custom/execs.lua" "$C/hypr/custom/execs.lua.bak"
        python3 - "$C/hypr/custom/execs.lua" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s2 = re.sub(r"\n?--[^\n]*\n(--[^\n]*\n)*hl\.on\(\"hyprland\.start\", function\(\)\s*\n\s*hl\.exec_cmd\(\"sleep 3 && pkill -x hypridle\"\)\s*\nend\)\n?", "\n", s)
open(p, "w").write(s2)
print("   [ok] removed the old rule that killed hypridle"
      if s2 != s else "   [FAIL] could not remove it - check by hand")
PY
    fi
else echo "   [skip] no hypridle.conf"; fi

echo "== 3b. end4-locker: switch the idle lock off without editing configs =="
# hypridle.conf belongs to end-4 and step 3 tunes it per machine (the Titan has
# no DPMS listener because its display is a TV over HDMI that will not come back
# on its own). So "home mode" stops the daemon instead of touching the file --
# nothing to undo, and the per-machine tuning survives.
if [ ! -x "$HOME/.local/bin/end4-locker" ]; then
    echo "   [WARN] ~/.local/bin/end4-locker missing: copy it from the repo"
else
    echo "   [ok] end4-locker present"
fi
# The choice has to survive a login: end-4 starts hypridle from its own
# hyprland/execs.lua, so without this "off" quietly expires overnight.
EX="$C/hypr/custom/execs.lua"
if [ ! -f "$EX" ]; then
    echo "   [skip] custom/execs.lua missing"
elif grep -q 'end4-locker-off' "$EX"; then
    echo "   [skip] startup rule already present"
else
    cat >> "$EX" <<'LUA'

-- Honour `end4-locker off` across restarts. end-4 launches hypridle from its
-- own hyprland/execs.lua, so without this the lock comes back on every login.
-- Deliberately NOT the string step 3 removes, so the two do not fight.
hl.on("hyprland.start", function()
    hl.exec_cmd("sleep 3; [ -f \"${XDG_STATE_HOME:-$HOME/.local/state}/end4-locker-off\" ] && pkill -x hypridle")
end)
LUA
    echo "   [ok] startup rule added to custom/execs.lua"
fi

echo "== 4. Cheatsheet shortcut (SUPER+Slash is unreachable on es/latam) =="
if [ -f "$C/hypr/custom/keybinds.lua" ] && ! grep -q 'cheatsheetToggle' "$C/hypr/custom/keybinds.lua"; then
    cat >> "$C/hypr/custom/keybinds.lua" <<'LUA'

-- Shortcut cheatsheet on SUPER+H.
-- SUPER+Slash (end-4's own) is unreachable on es/latam: "/" needs Shift.
-- Uses hl.dsp.global like the native binds so the panel takes keyboard focus
-- and Esc closes it.
hl.bind("SUPER + H", hl.dsp.global("quickshell:cheatsheetToggle"),
    { description = "Shell: Toggle cheatsheet" })
LUA
    echo "   [ok] SUPER+H opens the cheatsheet"
else echo "   [skip] already set"; fi

echo "== 5. kitty: do not force fish (end-4 imposes it and you lose history) =="
# 'shell .' = the shell from /etc/passwd. Preferred over a bare "zsh":
# on a machine without zsh installed (a clean Arch with no HyDE) kitty would
# fail to open any terminal. This way it follows the user after a chsh.
if [ -f "$C/kitty/kitty.conf" ] && grep -qE '^shell (fish|zsh)$' "$C/kitty/kitty.conf"; then
    cp "$C/kitty/kitty.conf" "$C/kitty/kitty.conf.end4-bak"
    sed -i -E 's/^shell (fish|zsh)$/shell ./' "$C/kitty/kitty.conf"
    echo "   [ok] kitty -> login shell ($(getent passwd "$USER" | cut -d: -f7)); backup in kitty.conf.end4-bak"
else echo "   [skip] kitty already uses the login shell (or is not configured)"; fi

echo "== 5b. kitty: stop replaying the last window state =="
# kitty's remember_window_size defaults to yes: it saves "window-state" into
# ~/.cache/kitty/main.json every time a window closes and replays it on the next
# NEW os-window. Maximize one kitty (SUPER+D) and from then on anything that
# opens its own window -- apps.update, step 11 -- is born maximized and stops
# tiling. It self-perpetuates, because the state a window dies in is the state
# it saves.
#
# `kitty --start-as=normal` is NOT a fix: measured 1 of 3 launches still came up
# maximized, since it races the state file instead of removing it. Turning the
# option off is deterministic -- 5 of 5 normal, including one deliberately
# maximized before closing. On a tiling WM the geometry is Hyprland's call
# anyway, so there is nothing worth remembering.
if [ -f "$C/kitty/kitty.conf" ]; then
    if grep -qE '^remember_window_size' "$C/kitty/kitty.conf"; then
        sed -i -E 's/^remember_window_size.*/remember_window_size no/' "$C/kitty/kitty.conf"
        echo "   [ok] remember_window_size -> no (was already present)"
    else
        printf '\n# Never replay the last window state: it leaks a maximized window into\n# every new one and breaks tiling. See step 5b of end4-post-install.sh.\nremember_window_size no\n' >> "$C/kitty/kitty.conf"
        echo "   [ok] remember_window_size no appended"
    fi
    rm -f "$HOME/.cache/kitty/main.json"
else echo "   [skip] kitty.conf is not there"; fi

QS="$C/quickshell/ii"

echo "== 6. Notification popups expanded (not collapsed to one line) =="
NG="$QS/modules/common/widgets/NotificationGroup.qml"
if [ -f "$NG" ] && ! grep -q 'expanded: popup' "$NG"; then
    sed -i 's/^\( *\)property bool expanded: false$/\1property bool expanded: popup \/\/ Popups start expanded; the notification centre stays collapsed/' "$NG"
    grep -q 'expanded: popup' "$NG" \
        && echo "   [ok] popups expanded (the centre stays compact)" \
        || echo "   [FAIL] 'property bool expanded: false' not found -- check by hand"
else echo "   [skip] already applied (or NotificationGroup.qml missing)"; fi

echo "== 7. SUPER+A opens the launcher (REMOVED) =="
# Removed 2026-11-09. It existed because a bare SUPER tap did not reach the
# compositor over VNC, so SUPER+A stood in for it. The bare tap now works, so
# SUPER+A goes back to upstream's left sidebar. Nothing to clean up: updating
# the dots restores keybinds.lua from upstream.

echo "== 8. kitty colors =="
# end-4 generates the terminal palette itself (scripts/colors/), and that is what
# these machines use. There used to be a wallbash pipeline here -- HyDE's k-means
# extractor writing a second theme file that kitty included AFTER end-4's so it
# would win. It worked, but it was a parallel pipeline fighting the built-in one,
# and it kept a HyDE dependency alive long after the migration.
#
# Set WALLBASH=1 to reinstate it (the scripts must already be in
# ~/.local/bin/wallbash-kitty.sh and ~/.local/lib/wallbash/).
if [ "${WALLBASH:-0}" = "1" ]; then
    if [ -f "$C/kitty/kitty.conf" ] && ! grep -q 'wallbash-theme.conf' "$C/kitty/kitty.conf"; then
        sed -i '/user\/generated\/terminal\/kitty-theme.conf/a # wallbash: goes AFTER end-4\x27s so it wins. No trailing comment:\n# kitty takes the rest of the line as part of the filename.\ninclude wallbash-theme.conf' "$C/kitty/kitty.conf"
        echo "   [ok] wallbash include added (WALLBASH=1)"
    else echo "   [skip] include already present"; fi
    AC="$QS/scripts/colors/applycolor.sh"
    if [ -f "$AC" ] && ! grep -q 'wallbash-kitty' "$AC"; then
        printf '\n# wallbash palette, hooked to the wallpaper change.\nif [ -x "$HOME/.local/bin/wallbash-kitty.sh" ]; then\n  "$HOME/.local/bin/wallbash-kitty.sh" >/dev/null 2>&1 &\nfi\n' >> "$AC"
        echo "   [ok] wallbash hook added"
    else echo "   [skip] hook already present"; fi
else
    # Default: make sure no wallbash leftovers override end-4's own palette.
    removed=0
    if grep -q 'wallbash-theme.conf' "$C/kitty/kitty.conf" 2>/dev/null; then
        cp "$C/kitty/kitty.conf" "$C/kitty/kitty.conf.bak-wallbash"
        python3 - <<'PYEOF'
import os, re
p = os.path.expanduser("~/.config/kitty/kitty.conf")
s = open(p).read()
s = re.sub(r"(?m)^# wallbash:.*\n(^# kitty takes.*\n)?", "", s)
s = re.sub(r"(?m)^include wallbash-theme\.conf\n", "", s)
open(p, "w").write(s)
PYEOF
        removed=1
    fi
    AC="$QS/scripts/colors/applycolor.sh"
    if grep -q 'wallbash-kitty' "$AC" 2>/dev/null; then
        cp "$AC" "$AC.bak-wallbash"
        python3 - "$AC" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p).read()
s = re.sub(r"\n# (kitty palette, wallbash style|wallbash palette|Paleta de kitty).*?\nfi\n", "\n", s, flags=re.S)
open(p, "w").write(s)
PYEOF
        removed=1
    fi
    rm -f "$C/kitty/wallbash-theme.conf"
    [ "$removed" = "1" ] && echo "   [ok] wallbash removed; end-4's palette wins" \
                         || echo "   [skip] already using end-4's palette"
fi

echo "== 9. Updates and Claude usage indicators, from the fork =="
# end-4's ii bar has no updates indicator and its settings section is commented
# out. The fork ALi3naTEd0/dots-hyprland carries both, plus optional AUR and
# Flatpak sources and a re-count after every transaction (fork PRs #1-#4).
# Updating the dots puts upstream's files back, so this fetches them again.
#
# They come from the branch feat/ii-claude-usage, which stacks the Claude usage
# robot on the updates branches (feat/ii-updates-indicator, feat/updates-sources,
# feat/updates-refresh): both add an entry to BarContent.qml. Nothing is read from
# the fork's main.
#
# A file is replaced only while it is still exactly the upstream version the
# fork was built on (FORK_BASE), or the fork's version from before the robot
# (FORK_PREV), which is what machines set up earlier have. If upstream changed one since, copying the
# fork's over it would drop that change, so nothing is installed and the fork
# needs rebasing first. All or nothing: the service reads config options that
# only exist in the fork's Config.qml.
#
# Replaces the old steps 9 and 10, which patched in a simpler local version.
FORK_RAW="https://raw.githubusercontent.com/ALi3naTEd0/dots-hyprland"
FORK_REF="feat/ii-claude-usage"
FORK_PREV="c9d37706a63da4c9b5bf2bdc14efd0c9261352d2"
FORK_BASE="2f2a376fdb2ad738bf55f693dd0b474b64bb0ab8"
FORK_PATH="dots/.config/quickshell/ii"
# These do not exist upstream, so there is nothing to protect
FORK_NEW="modules/ii/bar/UpdatesIndicator.qml services/ClaudeUsage.qml modules/ii/bar/ClaudeUsageIndicator.qml modules/ii/bar/ClaudeUsagePopup.qml scripts/ai/claude-usage.py"
FORK_FILES="services/Updates.qml modules/ii/bar/BarContent.qml modules/settings/ServicesConfig.qml modules/common/Config.qml modules/waffle/bar/UpdatesButton.qml $FORK_NEW"
FORK_TMP=$(mktemp -d)
fork_ok=1
fork_todo=""
for f in $FORK_FILES; do
    mkdir -p "$FORK_TMP/new/$(dirname "$f")"
    if ! curl -fsS -m 30 -o "$FORK_TMP/new/$f" "$FORK_RAW/$FORK_REF/$FORK_PATH/$f"; then
        echo "   [FAIL] could not download $f (offline?)"; fork_ok=0; break
    fi
    dst="$QS/$f"
    if [ -f "$dst" ] && cmp -s "$FORK_TMP/new/$f" "$dst"; then continue; fi
    fork_todo="$fork_todo $f"
    case " $FORK_NEW " in *" $f "*) continue ;; esac
    [ -f "$dst" ] || continue
    known=0
    for ref in "$FORK_BASE" "$FORK_PREV"; do
        if curl -fsS -m 30 -o "$FORK_TMP/base" "$FORK_RAW/$ref/$FORK_PATH/$f" && cmp -s "$FORK_TMP/base" "$dst"; then
            known=1; break
        fi
    done
    if [ "$known" != 1 ]; then
        echo "   [WARN] $f is not the upstream version the fork is based on -- upstream changed it?"
        fork_ok=0
    fi
done
if [ "$fork_ok" != 1 ]; then
    echo "   [skip] nothing installed; rebase the fork on upstream and update FORK_BASE"
elif [ -z "$fork_todo" ]; then
    echo "   [skip] already from the fork"
else
    for f in $fork_todo; do mkdir -p "$QS/$(dirname "$f")"; cp "$FORK_TMP/new/$f" "$QS/$f"; done
    echo "   [ok] installed from the fork:$fork_todo"
    echo "        set updates.aurHelper / includeFlatpak in Settings > Services"
fi
rm -rf "$FORK_TMP"

echo "== 10. The updates counter ignores the AUR (REMOVED) =="
# Removed 2026-11-09: folded into step 9. The fork's service counts the AUR
# through updates.aurHelper instead of a hard-coded `yay -Qua`.

echo "== 11. Prompt: use end-4's, not HyDE's =="
# HyDE sources ~/.config/zsh/prompt.zsh and honours what it returns: with
# 'return 1' it hands the turn to its own prompt. Commenting it out lets this
# file win.
# NOTE: the STARSHIP_CONFIG line is left commented on purpose -- it points at
# HyDE's toml and would hijack the prompt again.
P="$C/zsh/prompt.zsh"
if [ -f "$P" ] && grep -q '^return 1' "$P"; then
    cp "$P" "$P.bak"
    sed -i 's|^return 1 # TODO|# return 1 # DISABLED so end-4's prompt is used # TODO|' "$P"
    sed -i 's|^# eval "$(starship init zsh)"|eval "$(starship init zsh)"|' "$P"
    echo "   [ok] end-4 prompt enabled (backup in prompt.zsh.bak)"
else echo "   [skip] already applied (or prompt.zsh missing)"; fi

echo "== 12. .zshrc on machines without HyDE =="
# HyDE ships its own zsh startup chain. On a clean Arch there is nothing:
# zsh starts with the bare stock prompt.
if [ -f "$HOME/.zshrc" ] || [ -f "$C/zsh/.zshrc" ]; then
    echo "   [skip] a .zshrc already exists"
elif ! command -v zsh >/dev/null; then
    echo "   [skip] zsh is not installed"
else
    cat > "$HOME/.zshrc" <<'ZRC'
# Generated by end4-post-install.sh (machine without HyDE).
HISTFILE=~/.local/state/zsh/history
HISTSIZE=50000
SAVEHIST=50000
mkdir -p "${HISTFILE:h}"
setopt HIST_IGNORE_ALL_DUPS HIST_IGNORE_SPACE HIST_VERIFY SHARE_HISTORY EXTENDED_HISTORY
setopt AUTO_CD AUTO_PUSHD PUSHD_IGNORE_DUPS

autoload -Uz compinit
compinit -d "${XDG_CACHE_HOME:-$HOME/.cache}/zcompdump"
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}'
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"

autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
bindkey '^[[A' up-line-or-beginning-search
bindkey '^[[B' down-line-or-beginning-search
bindkey '^[[H' beginning-of-line
bindkey '^[[F' end-of-line
bindkey '^[[3~' delete-char

# end-4 pieces, one by one. auto-Hypr.sh is LEFT OUT: it runs
# 'exec start-hyprland' if you log in on tty1, which under SDDM starts a
# second session on top of the one you already have.
[ -f ~/.config/zshrc.d/dots-hyprland.zsh ] && source ~/.config/zshrc.d/dots-hyprland.zsh
[ -f ~/.config/zshrc.d/shortcuts.zsh ] && source ~/.config/zshrc.d/shortcuts.zsh

# starship reads ~/.config/starship.toml, which is end-4's. STARSHIP_CONFIG is
# deliberately left unset: pointing it elsewhere hijacks the prompt.
command -v starship >/dev/null && eval "$(starship init zsh)"

[ -f /usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh ] && \
    source /usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh
[ -f /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ] && \
    source /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
ZRC
    echo "   [ok] ~/.zshrc created"
fi

echo "== 12b. ~/.local/bin on PATH =="
# On the machines that came from HyDE this is done by conf.d/hyde/env.zsh --
# one more thing of HyDE's that was quietly load-bearing. A machine that never
# had HyDE has every script in ~/.local/bin installed and none of them runnable
# by name: `end4-locker` came back "command not found" on the HP while the file
# sat right there, executable. Only end4-update escaped it, because the bar
# calls it by absolute path.
for RC in "$HOME/.zshrc" "$C/zsh/.zshrc"; do
    [ -f "$RC" ] || continue
    # Non-comment lines only. oh-my-zsh's stock .zshrc ships
    #   # export PATH=$HOME/bin:$HOME/.local/bin:/usr/local/bin:$PATH
    # commented out, and matching that reports "already set" on exactly the
    # kind of fresh install that needs this most.
    if grep -vE '^\s*#' "$RC" | grep -q 'HOME/.local/bin'; then
        echo "   [skip] $(basename "$RC") already sets it"
        continue
    fi
    # Skip the HyDE tree: env.zsh already does it, and appending here would put
    # a second copy in PATH on every shell.
    if [ -f "$C/zsh/conf.d/hyde/env.zsh" ] && grep -q 'HOME/.local/bin' "$C/zsh/conf.d/hyde/env.zsh"; then
        echo "   [skip] HyDE's env.zsh already sets it"
        break
    fi
    cat >> "$RC" <<'ZSH'

# ~/.local/bin on PATH. On HyDE machines conf.d/hyde/env.zsh does this; a
# machine without HyDE has the scripts installed but not runnable by name.
[[ ":$PATH:" != *":$HOME/.local/bin:"* ]] && export PATH="$HOME/.local/bin:$PATH"
ZSH
    echo "   [ok] added to $RC"
done

echo "== 13. Browser: Zen instead of Chrome =="
V="$C/hypr/custom/variables.lua"
if [ -f "$V" ] && grep -q '^browser' "$V"; then
    echo "   [skip] custom/variables.lua already defines browser"
elif [ -d "$C/hypr/custom" ]; then
    cat >> "$V" <<'LUA'

-- Browser: Zen instead of Chrome (end-4 prioritises google-chrome-stable in
-- hyprland/variables.lua, its own file, overwritten on updates).
browser = "~/.config/hypr/hyprland/scripts/launch_first_available.sh 'zen-browser' 'google-chrome-stable' 'firefox' 'brave' 'chromium'"
LUA
    echo "   [ok] SUPER+W -> zen-browser"
else echo "   [skip] hypr/custom missing"; fi

# $BROWSER for command-line tools. uwsm does NOT read .d directories on its
# own: a loop inside env-hyprland enables them, and on HyDE machines HyDE
# created that file. Without HyDE it has to be created here.
mkdir -p "$C/uwsm/env-hyprland.d"
if [ ! -f "$C/uwsm/env-hyprland" ]; then
    cat > "$C/uwsm/env-hyprland" <<'EOF'
# Sourced by uwsm. This loop is what enables the .d directory.
for f in "${XDG_CONFIG_HOME:-$HOME/.config}"/uwsm/env-hyprland.d/*.sh; do
  [ -r "$f" ] && source "$f"
done
EOF
    echo "   [ok] created uwsm/env-hyprland with the .d loop"
fi
if [ ! -f "$C/uwsm/env-hyprland.d/70-browser.sh" ]; then
    printf '#!/usr/bin/env sh\n# Browser for CLI tools (git web--browse, python webbrowser). GUI apps use\n# mimeapps.list.\nexport BROWSER=zen-browser\n' > "$C/uwsm/env-hyprland.d/70-browser.sh"
    echo "   [ok] BROWSER=zen-browser"
else echo "   [skip] 70-browser.sh already exists"; fi

echo "== 14. Update command, check interval and night light (config.json) =="
python3 - <<'PY'
import json, os, shutil
p = os.path.expanduser("~/.config/illogical-impulse/config.json")
if not os.path.isfile(p):
    print("   [skip] config.json missing"); raise SystemExit
d = json.load(open(p))
# The stock command is `pkexec pacman -Syu` inside fish and does NOT work:
# pkexec does not pass a terminal to an interactive command, so it can never
# prompt for a password. It also ignores the AUR entirely.
#
# end4-update replaces it: a coloured summary per source before anything is
# touched, then the upgrade. No --hold needed, the script holds itself.
# UpdatesIndicator runs this through `bash -c`, so ~ expands.
#
# --start-as=normal is load-bearing. Upstream's command uses `kitty -1`, which
# reuses the running instance; dropping -1 (needed so the script gets its own
# window instead of a tab) means every launch creates a NEW os-window -- and
# kitty's `remember_window_size` defaults to yes, so it restores whatever state
# it last saved in ~/.cache/kitty/main.json. Maximize any kitty window once
# (SUPER+D) and that file records `"window-state": "maximized"`, after which the
# updater opens maximized and stops tiling. Measured: fullscreen=1,
# size 1908x1028 without the flag, fullscreen=0, size 949x1028 with it.
cmd = 'kitty --start-as=normal ~/.local/bin/end4-update'
changed = []
if d.get("apps", {}).get("update") != cmd:
    d.setdefault("apps", {})["update"] = cmd; changed.append("apps.update")
# 120 min leaves the counter so stale it looks broken.
if d.get("updates", {}).get("checkInterval") != 30:
    d.setdefault("updates", {})["checkInterval"] = 30; changed.append("checkInterval")
# Night light. end-4 ships light.night.automatic = true (5000 K, 19:00-06:30),
# so every evening the whole screen turns yellow, and on a TV that reads as
# "the TV's colours are off" rather than as a shell feature. It cost a detour
# into the LG's picture settings on 2026-12-01. Off; the sidebar toggle still
# turns it on by hand.
if d.get("light", {}).get("night", {}).get("automatic") is not False:
    d.setdefault("light", {}).setdefault("night", {})["automatic"] = False
    changed.append("light.night.automatic=false")
if changed:
    shutil.copy(p, p + ".bak-updates")
    json.dump(d, open(p, "w"), indent=2)
    print("   [ok] " + ", ".join(changed))
else:
    print("   [skip] already set")
PY
if [ ! -x "$HOME/.local/bin/end4-update" ]; then
    echo "   [WARN] ~/.local/bin/end4-update is missing: copy it from the repo"
    echo "           (scripts/end4-update), or the indicator will do nothing"
fi
command -v checkupdates >/dev/null || {
    echo "   [WARN] pacman-contrib is not installed, so there is no checkupdates."
    echo "           end4-update falls back to the AUR helper, which is slower."
    echo "           pacman -S pacman-contrib"; }

echo "== 15. Concurrency limit for the thumbnail generator =="
# THE IMPORTANT ONE. end-4 spawns one `magick` per file with no cap; with a few
# hundred wallpapers that exhausts RAM, the OOM killer takes out `qs`
# (oom_score_adj=200) and the whole session falls in a loop. Happened on the HP
# on 2026-09-07: five logins and a spontaneous reboot.
python3 - <<'PY'
import os, shutil
p = os.path.expanduser(
    "~/.config/quickshell/ii/scripts/thumbnails/generate-thumbnails-magick.sh")
if not os.path.isfile(p):
    print("   [skip] script missing"); raise SystemExit
s = open(p).read()
if "MAGICK_MEMORY_LIMIT" in s:
    print("   [skip] already patched"); raise SystemExit
old = """        for f in "$TARGET"/*; do
            [ -f "$f" ] || continue
            generate_thumbnail "$f" &
        done
        wait"""
new = """        # One job per core. With no cap, N wallpapers = N `magick` processes,
        # and since ImageMagick configures itself to be allowed ALL of RAM, the
        # OOM killer takes quickshell down and the session with it.
        export MAGICK_MEMORY_LIMIT="${MAGICK_MEMORY_LIMIT:-256MiB}"
        export MAGICK_MAP_LIMIT="${MAGICK_MAP_LIMIT:-512MiB}"
        jobs_max="$(nproc 2>/dev/null || echo 4)"
        for f in "$TARGET"/*; do
            [ -f "$f" ] || continue
            while [ "$(jobs -rp | wc -l)" -ge "$jobs_max" ]; do
                wait -n || true
            done
            generate_thumbnail "$f" &
        done
        wait"""
if old not in s:
    print("   [FAIL] pattern not found - check by hand")
else:
    shutil.copy(p, p + ".bak-oom")
    open(p, "w").write(s.replace(old, new, 1))
    print("   [ok] concurrency capped at nproc (backup .bak-oom)")
PY

echo "== 15b. Weather widget: retry instead of sitting at 0 =="
# Restored 2026-12-22 (it had been removed 2026-11-09).
# Quickshell starts before the network is up: on Titan the first fetch runs a
# second before the ethernet link and up to 30s before DHCP answers. Upstream
# drops the empty response and waits a full fetchInterval (10 min) showing 0.
#
# The change lives in the branch fix/weather-startup of the dots fork, not here.
# It is fetched apart from step 9 so that upstream touching one of the updates
# files does not hold this one back. Same rule as there: the installed file is
# replaced only while it is still the upstream version the branch started from.
WEATHER_REF="fix/weather-startup"
WEATHER_F="services/Weather.qml"
WEATHER_TMP=$(mktemp -d)
if [ ! -f "$QS/$WEATHER_F" ]; then
    echo "   [skip] Weather.qml missing"
elif ! curl -fsS -m 30 -o "$WEATHER_TMP/new" "$FORK_RAW/$WEATHER_REF/$FORK_PATH/$WEATHER_F" \
  || ! curl -fsS -m 30 -o "$WEATHER_TMP/base" "$FORK_RAW/$FORK_BASE/$FORK_PATH/$WEATHER_F"; then
    echo "   [FAIL] could not download $WEATHER_F (offline?)"
elif cmp -s "$WEATHER_TMP/new" "$QS/$WEATHER_F"; then
    echo "   [skip] already from the fork"
elif ! cmp -s "$WEATHER_TMP/base" "$QS/$WEATHER_F"; then
    echo "   [WARN] $WEATHER_F is not the upstream version the branch is based on -- upstream changed it?"
    echo "   [skip] nothing installed; rebase $WEATHER_REF on upstream and update FORK_BASE"
else
    cp "$QS/$WEATHER_F" "$QS/$WEATHER_F.bak-weather"
    cp "$WEATHER_TMP/new" "$QS/$WEATHER_F"
    echo "   [ok] failed fetches are retried (backup .bak-weather)"
fi
rm -rf "$WEATHER_TMP"

echo "== 16. AI agent usage indicator (REMOVED) =="
# Removed 2026-09-15. The quota it existed to show never worked here.
#
# The collector reads the OAuth token from ~/.claude/.credentials.json, and on
# this setup that file is not maintained: it expired 2026-09-09 22:10 and was
# still the same six days later, through daily use. Upstream's design assumes
# the Claude Code CLI refreshes it, which is what I kept saying would happen.
# It did not, so the probe 401s and there is no quota to show -- the widget
# could only ever report prompt counts it scraped from local transcripts.
#
# What is left is cleanup, so a machine that still carries the files loses them.
QS="$C/quickshell/ii"
for f in "$QS/services/AgentUsage.qml" \
         "$QS/modules/ii/bar/AgentUsageIndicator.qml" \
         "$QS/modules/ii/bar/AgentUsagePopup.qml" \
         "$HOME/.local/bin/agent-usage-claude" \
         "$HOME/.local/bin/agent-usage-codex"; do
    [ -e "$f" ] && rm -f "$f" && echo "   [ok] removed $(basename "$f")"
done
[ -d "$HOME/.cache/agent-usage" ] && rm -rf "$HOME/.cache/agent-usage" \
    && echo "   [ok] removed ~/.cache/agent-usage"
if [ -f "$QS/modules/ii/bar/BarContent.qml" ] && grep -q AgentUsage "$QS/modules/ii/bar/BarContent.qml"; then
    # Brace-match, do NOT regex. The first attempt matched from any `Revealer {`
    # non-greedily up to `AgentUsageIndicator {`; where the updates Revealer sits
    # immediately above, the earliest match starts THERE, so it removed both and
    # the Lenovo silently lost its updates indicator. Walk back to the enclosing
    # Revealer, forward to its matching brace, and refuse if the result would
    # drop UpdatesIndicator.
    python3 - "$QS/modules/ii/bar/BarContent.qml" <<'PYEOF'
import shutil, sys
p = sys.argv[1]
lines = open(p).read().split("\n")
idx = next((i for i, l in enumerate(lines) if "AgentUsageIndicator {" in l), None)
if idx is None:
    print("   [skip] nothing to remove"); raise SystemExit
start = next(i for i in range(idx, -1, -1) if lines[i].strip() == "Revealer {")
depth, end = 0, None
for i in range(start, len(lines)):
    depth += lines[i].count("{") - lines[i].count("}")
    if depth == 0:
        end = i; break
if end is None:
    print("   [WARN] unbalanced braces, left alone"); raise SystemExit
text = "\n".join(lines[:start] + lines[end + 1:])
if "AgentUsage" in text:
    print("   [WARN] AgentUsage still referenced, left alone"); raise SystemExit
if "UpdatesIndicator" in "\n".join(lines) and "UpdatesIndicator" not in text:
    print("   [WARN] that would take UpdatesIndicator with it, left alone"); raise SystemExit
shutil.copy(p, p + ".bak-agentusage")
open(p, "w").write(text)
print("   [ok] removed the bar entry (backup .bak-agentusage)")
PYEOF
else
    echo "   [skip] nothing left to remove"
fi

echo "== 17. fastfetch: end-4 behaviour, not HyDE's =="
# end-4 ships NO fastfetch config and prints no banner when a terminal opens.
# The HP -- a clean end-4 install with no HyDE zsh -- does exactly that, and the
# other two should match it. What made them differ was HyDE, in two places:
#
#   a) ~/.config/fastfetch/config.jsonc, HyDE's layout, which also called
#      `fastfetch.sh logo` (a HyDE script).
#   b) $ZDOTDIR/user.zsh, which runs fastfetch at every interactive startup.
#      conf.d/hyde/terminal.zsh sources user.zsh itself at line 192, inside
#      conf.d/00-hyde.zsh -- long before conf.d/99-end4.zsh, so no override
#      placed there can reach it.
#
# Both are moved aside, not deleted: the .bak files hold HyDE's versions.
# The colours themselves are step 18; they are a separate problem entirely.
FF="$C/fastfetch/config.jsonc"
if [ -f "$FF" ]; then
    mv "$FF" "$FF.hyde-layout-bak"
    echo "   [ok] config.jsonc moved aside -> $(basename "$FF").hyde-layout-bak"
else echo "   [skip] no fastfetch config (this is end-4's default)"; fi

UZ="$C/zsh/user.zsh"
if [ -f "$UZ" ] && grep -qE '^[[:space:]]*fastfetch( |$)|fastfetch --logo-type' "$UZ"; then
    cp "$UZ" "$UZ.bak-banner"
    python3 - "$UZ" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p).read()
# The whole `elif command -v fastfetch ...` branch, including its do_render guard.
new = re.sub(
    r"[ \t]*elif command -v fastfetch >/dev/null; then\n(?:.*?\n)*?[ \t]*fi\n(?=[ \t]*fi\n)",
    "    # No fastfetch banner: end-4 opens straight to the prompt. This was HyDE's.\n"
    "    # To restore:  elif command -v fastfetch >/dev/null; then\n"
    "    #                  if do_render \"image\"; then fastfetch; fi\n",
    s, count=1)
if new == s:
    print("   [WARN] could not find the fastfetch branch in user.zsh - check by hand")
else:
    open(p, "w").write(new)
    print("   [ok] startup banner removed from user.zsh (backup .bak-banner)")
PYEOF
else echo "   [skip] no startup banner (or no HyDE zsh)"; fi


# The palette only exists once applycolor.sh has run. On a machine where the
# wallpaper has not been changed since the install it never has, and the
# generated files sit there stale -- which is why the Lenovo still showed
# wallbash colours weeks later. Force one pass.
if [ -f "$C/quickshell/ii/scripts/colors/applycolor.sh" ]; then
    if bash "$C/quickshell/ii/scripts/colors/applycolor.sh" 2>/dev/null; then
        echo "   [ok] palette reapplied"
    else
        echo "   [WARN] applycolor.sh failed: no material_colors.scss yet?"
        echo "           change the wallpaper once and rerun this step"
    fi
fi

# Steps 18, 20 and 21 are the terminal-colour work, and they are OPT-IN.
# Restored to end-4's defaults on 2026-09-11 after a long day of churn: the
# machines now use the shipped gruvbox base, harmony 0.6/100, and the stock
# kitty template. Set TERMCOLORS=1 to put the whole stack back.
#
# What each one does, if you ever want it again:
#   18  harmony 0.25/30 -- six distinguishable hues, but they are gruvbox's
#   20  kitty's own UI colours (tab bar, urls, cursor text)
#   21  end4-termscheme -- the palette actually derived from the wallpaper
# 18 and 21 are alternatives, not a pair: 21 makes 18 pointless.
echo "== 18. Terminal palette: keep the six ansi hues apart =="
if [ "${TERMCOLORS:-0}" != "1" ]; then
    echo "   [skip] opt-in (TERMCOLORS=1)"
else
# This is what "fastfetch only uses two colours" actually was. Not a missing
# config -- end-4's own defaults.
#
# generate_colors_material.py starts from a gruvbox base (scripts/colors/
# terminal/scheme-base.json, six clearly separate hues) and rotates every one of
# them toward the wallpaper accent:
#
#     rotation = min(hue_difference * harmony, harmonize_threshold)
#
# harmony exists to tie end-4's FOREIGN gruvbox base to the wallpaper. Step 21
# replaces that base with the image's own colours, at which point rotating again
# is not just redundant, it undoes the extraction: on 2026-09-19 a yellow pulled
# from the Lenovo's wallpaper at 79 degrees arrived in the palette at 145, green,
# and the Titan and the Lenovo converged to within 5 degrees on three of six
# slots because their accents were 2 degrees apart. Hence 0 here, not 0.25.
#
# end-4 ships harmony=0.6 and threshold=100, which is nearly a full collapse.
# Measured on the Titan against accent #A5C9F8 (hue 255):
#
#   base hue ->  shipped (0.6/100)   this (0.25/30)
#   red      26         307                356
#   green   111         197                141
#   yellow   78         178                108
#   blue    201         233                214
#   magenta 354         294                329
#   cyan    149         212                175
#
# Shipped: yellow/green/cyan/blue all land inside 55 degrees of each other and
# red/magenta land on top of each other -- six hues become two clusters, which
# is exactly what you see. At 0.25/30 the smallest gap is 27 degrees and every
# colour is still pulled toward the wallpaper.
#
# Only the term* colours are affected. The shell's own material colours come
# from a different branch of the script and do not change.
SC="$C/illogical-impulse/config.json"
if [ -f "$SC" ] && command -v jq >/dev/null; then
    cur=$(jq -r '.appearance.wallpaperTheming.terminalGenerationProps.harmony' "$SC")
    if [ "$cur" = "0" ]; then
        echo "   [skip] harmony already 0"
    else
        cp "$SC" "$SC.bak-harmony"
        if jq '.appearance.wallpaperTheming.terminalGenerationProps.harmony = 0
             | .appearance.wallpaperTheming.terminalGenerationProps.harmonizeThreshold = 0' \
             "$SC" > "$SC.tmp"; then
            mv "$SC.tmp" "$SC"
            echo "   [ok] harmony 0 / threshold 0 (backup .bak-harmony)"
        else
            rm -f "$SC.tmp"; echo "   [FAIL] jq could not rewrite config.json"
        fi
    fi

    # The new values only reach the palette on the next colour generation, and
    # switchwall.sh reads config.json from disk each time -- no quickshell
    # reload needed for this. But it DOES need the venv: over ssh
    # ILLOGICAL_IMPULSE_VIRTUAL_ENV is unset, `source "$(eval echo
    # $ILLOGICAL_IMPULSE_VIRTUAL_ENV)/bin/activate"` becomes /bin/activate, and
    # the run leaves material_colors.scss at zero bytes and every theme file
    # full of "$term0 #" placeholders. Set it explicitly.
    export ILLOGICAL_IMPULSE_VIRTUAL_ENV="${ILLOGICAL_IMPULSE_VIRTUAL_ENV:-$HOME/.local/state/quickshell/.venv}"
    WALL=$(cat "$HOME/.local/state/quickshell/user/generated/wallpaper/path.txt" 2>/dev/null || true)
    if [ ! -d "$ILLOGICAL_IMPULSE_VIRTUAL_ENV" ]; then
        echo "   [WARN] venv not found, skipping regeneration"
    elif [ -z "$WALL" ] || [ ! -f "$WALL" ]; then
        echo "   [WARN] no current wallpaper, skipping regeneration"
    else
        bash "$C/quickshell/ii/scripts/colors/switchwall.sh" "$WALL" >/dev/null 2>&1 || true
        # Not a [FAIL]: steps 20 and 21 regenerate the theme again, so what this
        # sees is an intermediate state. Reporting a failure here is misleading --
        # on the Titan step 18 said FAIL and step 20 then produced a perfectly
        # good palette. The real verdict is the final check at the end.
        if grep -q '\$term' "$HOME/.local/state/quickshell/user/generated/terminal/kitty-theme.conf" 2>/dev/null; then
            echo "   [WARN] placeholders after this step; 20/21 will regenerate"
        else
            echo "   [ok] palette regenerated"
        fi
    fi
else echo "   [skip] no config.json or no jq"; fi

fi

echo "== 19. Atomic writes in the colour scripts (PR #3627) =="
# Both files belong to end-4, so `./setup install` reverts them every time.
# While https://github.com/end-4/dots-hyprland/pull/3627 is open, reapply here.
#
# Without this the failure is silent and permanent: any interrupted or failed
# generation leaves material_colors.scss empty and every theme file full of
# literal "$term0 #", which kitty rejects as "Invalid color name". Reproduced on
# the Lenovo on 2026-09-11 by running switchwall.sh over ssh without the venv.
python3 - "$C/quickshell/ii/scripts/colors" <<'PYEOF'
import os, shutil, sys
d = sys.argv[1]
ac, sw = os.path.join(d, "applycolor.sh"), os.path.join(d, "switchwall.sh")

def patch(path, pairs, marker):
    if not os.path.isfile(path):
        print(f"   [skip] {os.path.basename(path)} missing"); return
    s = open(path).read()
    if marker in s:
        print(f"   [skip] {os.path.basename(path)} already patched"); return
    out = s
    for old, new in pairs:
        if old not in out:
            print(f"   [FAIL] {os.path.basename(path)}: upstream changed, patch by hand")
            return
        out = out.replace(old, new, 1)
    shutil.copy(path, path + ".pre-pr3627")
    open(path, "w").write(out)
    print(f"   [ok] {os.path.basename(path)} patched (backup .pre-pr3627)")

patch(ac, [
    # a) bail out instead of writing templates verbatim
    ("colorvalues=($colorstrings) # Array of color values\n",
     "colorvalues=($colorstrings) # Array of color values\n\n"
     "# Without colors every sed substitution below is a no-op and the templates get\n"
     "# copied verbatim, leaving literal \"$term0 #\" placeholders in the generated theme\n"
     "# files (kitty then errors out with \"Invalid color name\"). Bail out instead.\n"
     "if [ ${#colorlist[@]} -eq 0 ]; then\n"
     "  echo \"applycolor: no colors in $STATE_DIR/user/generated/material_colors.scss; keeping existing themes\" >&2\n"
     "  exit 1\n"
     "fi\n"),
    # b) build the theme in a temp file, then mv
    ('  # Copy template\n  mkdir -p "$STATE_DIR"/user/generated/terminal\n'
     '  cp "$SCRIPT_DIR/terminal/kitty-theme.conf" "$STATE_DIR"/user/generated/terminal/kitty-theme.conf\n',
     '  # Build in a temp file, then move into place, so a reader never sees a\n'
     '  # half-substituted theme -- and an interrupted run cannot leave one behind.\n'
     '  mkdir -p "$STATE_DIR"/user/generated/terminal\n'
     '  local target="$STATE_DIR/user/generated/terminal/kitty-theme.conf"\n'
     '  local tmp="$target.tmp.$$"\n'
     '  cp "$SCRIPT_DIR/terminal/kitty-theme.conf" "$tmp"\n'),
    ('    sed -i "s/${colorlist[$i]} #/${colorvalues[$i]#\\#}/g" "$STATE_DIR"/user/generated/terminal/kitty-theme.conf\n  done\n',
     '    sed -i "s/${colorlist[$i]} #/${colorvalues[$i]#\\#}/g" "$tmp"\n  done\n  mv "$tmp" "$target"\n'),
    # c) the guard and the signal must agree on how they match
    ('  # Reload\n  if ! pgrep -f kitty >/dev/null; then\n    return\n  fi\n  kill -SIGUSR1 $(pidof kitty)\n',
     "  # Reload. Match on the process name only: 'pgrep -f kitty' also matches any\n"
     "  # command line that merely mentions kitty, and then 'pidof' comes back empty\n"
     "  # and kill runs with no arguments.\n"
     '  local pids\n  pids=$(pgrep -x kitty) || return\n  [ -n "$pids" ] && kill -SIGUSR1 $pids\n'),
], marker="pgrep -x kitty")

patch(sw, [
    ('    python3 "$SCRIPT_DIR/generate_colors_material.py" "${generate_colors_material_args[@]}" \\\n'
     '        > "$STATE_DIR"/user/generated/material_colors.scss\n',
     '    # Generate into a temp file first: redirecting straight into material_colors.scss\n'
     '    # truncates it to 0 bytes *before* python runs, so any failure leaves an empty file\n'
     '    # and applycolor.sh then writes theme files full of unsubstituted placeholders.\n'
     '    if python3 "$SCRIPT_DIR/generate_colors_material.py" "${generate_colors_material_args[@]}" \\\n'
     '        > "$STATE_DIR"/user/generated/material_colors.scss.tmp \\\n'
     '        && [ -s "$STATE_DIR"/user/generated/material_colors.scss.tmp ]; then\n'
     '        mv "$STATE_DIR"/user/generated/material_colors.scss.tmp \\\n'
     '           "$STATE_DIR"/user/generated/material_colors.scss\n'
     '    else\n'
     '        rm -f "$STATE_DIR"/user/generated/material_colors.scss.tmp\n'
     '        echo "switchwall: generate_colors_material.py produced no output; keeping previous colors" >&2\n'
     '    fi\n'),
], marker="material_colors.scss.tmp")
PYEOF

echo "== 20. kitty's own UI colours (tab bar, urls, cursor text) =="
if [ "${TERMCOLORS:-0}" != "1" ]; then
    echo "   [skip] opt-in (TERMCOLORS=1)"
else
# end-4's kitty template themes the *cells* -- the 16 ansi slots, background,
# foreground, selection. It never touches kitty's chrome, so those keep
# compiled-in constants that no wallpaper can move:
#
#   url_color               #0087BD    every highlighted URL
#   active_tab_background   #EEEEEE    near-white tab, on a dark bar
#   inactive_tab_background #999999
#   cursor_text_color       #111111
#   mark1_background        #98D3CB
#
# That is what "kitty still has colours that aren't the generated ones" was.
# The template is end-4's file, so `./setup install` drops the addition.
#
# Deliberately NOT extended to color16-color231, the 6x6x6 cube: those indices
# are chosen for the RGB they *are* (bat themes, btop gradients, image
# previews). Remapping them corrupts output rather than theming it.
KT="$C/quickshell/ii/scripts/colors/terminal/kitty-theme.conf"
if [ ! -f "$KT" ]; then
    echo "   [skip] kitty template missing"
elif grep -q 'kitty.s own UI' "$KT"; then
    echo "   [skip] already extended"
else
    cp "$KT" "$KT.pre-uicolors"
    cat >> "$KT" <<'KTEOF'

# --- kitty's own UI, which the block above never touched -------------------
# Without these kitty falls back to compiled-in constants unrelated to the
# wallpaper: url_color #0087BD, active_tab_background #EEEEEE,
# inactive_tab_background #999999, cursor_text_color #111111.
#
# Deliberately absent: color16-color231, the 6x6x6 cube. Those indices are
# computed RGB, not names -- remapping them corrupts output rather than
# theming it.

url_color               #$primary #

cursor_text_color       #$term0 #

active_tab_background   #$primary #
active_tab_foreground   #$onPrimary #
inactive_tab_background #$surfaceContainerHigh #
inactive_tab_foreground #$onSurfaceVariant #
tab_bar_background      #$surfaceContainer #
tab_bar_margin_color    #$surfaceContainer #

mark1_foreground        #$onPrimaryContainer #
mark1_background        #$primaryContainer #
mark2_foreground        #$onSecondaryContainer #
mark2_background        #$secondaryContainer #
mark3_foreground        #$onTertiaryContainer #
mark3_background        #$tertiaryContainer #

visual_bell_color       #$errorContainer #
bell_border_color       #$error #
KTEOF
    echo "   [ok] template extended (backup .pre-uicolors)"
    bash "$C/quickshell/ii/scripts/colors/applycolor.sh" >/dev/null 2>&1 \
        && echo "   [ok] reapplied" || echo "   [WARN] applycolor failed"
fi

# The base scheme decides how many hues there are to begin with; harmony (step
# 18) only rotates them. On 2026-09-11 the Titan's had been replaced by a
# single-hue ramp, and no harmony value can recover colour that is not in the
# input. Cheap sanity check: count distinct leading hex digits of term1..term6.
SB="$C/quickshell/ii/scripts/colors/terminal/scheme-base.json"
if [ -f "$SB" ]; then
    python3 - "$SB" <<'PYEOF'
import colorsys, json, sys
# Circular span occupied by term1..term6. Upstream's gruvbox base measures 210
# degrees; the ramp that replaced it on the Titan measured 3. Counting distinct
# hex values does not work -- a ramp has six different values in one hue.
d = json.load(open(sys.argv[1]))["dark"]
hs = []
for k in ("term1", "term2", "term3", "term4", "term5", "term6"):
    h = d[k].lstrip("#")
    r, g, b = (int(h[i:i+2], 16) / 255 for i in (0, 2, 4))
    hue, _, s = colorsys.rgb_to_hsv(r, g, b)
    if s > 0.05:
        hs.append(hue * 360)
span = 0
if len(hs) > 1:
    hs.sort()
    gaps = [hs[i+1] - hs[i] for i in range(len(hs) - 1)] + [360 - hs[-1] + hs[0]]
    span = round(360 - max(gaps))
if span < 60:
    print(f"   [WARN] scheme-base.json spans only {span} degrees of hue.")
    print( "           Upstream's gruvbox base spans 210. No harmony value can")
    print( "           put back colour that is not in the input -- the palette")
    print( "           will stay monochrome. Restore the file from another")
    print( "           machine or from end-4.")
PYEOF
fi

fi

echo "== 21. Terminal palette from the wallpaper's own colours =="
if [ "${TERMCOLORS:-0}" != "1" ]; then
    echo "   [skip] opt-in (TERMCOLORS=1)"
else
# Step 18 (harmony) makes the six ansi hues distinguishable, but they are still
# GRUVBOX's hues, barely tinted -- they are not the wallpaper's. end-4 reduces
# the whole image to one number, primary_paletteKeyColor, and rotates a fixed
# base toward that single hue. The image's other hues never enter the maths.
#
# Measured on the Titan, 2026-09-11: swapping an all-blue arctic wallpaper for
# Dracula_waves (cyan 200, violet 247, magenta 311) moved the generated hues
# from [57,104,161,191,298,330] to [20,104,164,196,313,337]. Almost nothing.
# Low harmony ignores the wallpaper; high harmony collapses to one hue. No value
# gives "colours from the background", because the colours never arrive.
#
# end4-termscheme fills scheme-base.json with the image's real dominant colours,
# then end-4's generator runs on top unchanged -- no second pipeline, which is
# what made wallbash-kitty.sh fight the built-in one over include order and
# sequences.txt.
if [ ! -x "$HOME/.local/bin/end4-termscheme" ]; then
    echo "   [WARN] ~/.local/bin/end4-termscheme missing: copy it from the repo"
else
    echo "   [ok] end4-termscheme present"
fi

# The hook lives in switchwall.sh, an end-4 file, so `./setup install` drops it.
SWF="$C/quickshell/ii/scripts/colors/switchwall.sh"
if [ ! -f "$SWF" ]; then
    echo "   [skip] switchwall.sh missing"
elif grep -q 'end4-termscheme' "$SWF"; then
    echo "   [skip] hook already in switchwall.sh"
else
    python3 - "$SWF" <<'PYEOF'
import shutil, sys
p = sys.argv[1]
s = open(p).read()
anchor = '    matugen "${matugen_args[@]}"'
if anchor not in s:
    print("   [FAIL] matugen call not found - hook by hand"); raise SystemExit
block = '''    # Rebuild the terminal base from THIS wallpaper's own dominant colours
    # before generating. Without it the 16 slots are gruvbox rotated toward a
    # single accent, so they barely move when the wallpaper changes.
    # Failure here is not fatal: the previous base is left in place.
    if [ -x "$HOME/.local/bin/end4-termscheme" ] && [ -n "${imgpath:-}" ]; then
        "$HOME/.local/bin/end4-termscheme" "$imgpath" >/dev/null 2>&1 || true
    fi

''' + anchor
shutil.copy(p, p + ".pre-termscheme")
open(p, "w").write(s.replace(anchor, block, 1))
print("   [ok] hooked into switchwall.sh (backup .pre-termscheme)")
PYEOF
fi

fi

# ~/.zshenv from HyDE sources $ZDOTDIR/.zshenv unguarded and echoes FATAL when
# it is absent -- which is the case on any machine without HyDE's zsh tree. That
# line goes out on EVERY non-interactive shell, and scp and rsync both require
# the remote shell to stay silent: they fail with "Received message too long".
ZE="$HOME/.zshenv"
if [ -f "$ZE" ] && grep -q 'FATAL Error: Could not source' "$ZE" \
   && [ ! -r "${ZDOTDIR:-$C/zsh}/.zshenv" ]; then
    cp "$ZE" "$ZE.bak-fatal"
    python3 - "$ZE" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p).read()
new = re.sub(
    r'if ! source \$ZDOTDIR/\.zshenv; then\n\s*echo "FATAL Error: Could not source \$ZDOTDIR/\.zshenv"\n\s*return 1\nfi',
    'if [ -r "$ZDOTDIR/.zshenv" ]; then\n    source "$ZDOTDIR/.zshenv"\nfi', s, count=1)
if new == s:
    print("   [WARN] could not rewrite ~/.zshenv - check by hand")
else:
    open(p, "w").write(new)
    print("   [ok] ~/.zshenv no longer breaks scp (backup .bak-fatal)")
PYEOF
fi

echo "== 22. Notification icons sent as a file:// path =="
# The Desktop Notifications spec says app_icon may be EITHER a name in the icon
# theme OR a URI, and that file:// is the one scheme that must be supported.
# end-4 only ever treats it as a name:
#
#     source: Quickshell.iconPath(root.appIcon, "image-missing")
#
# iconPath() resolves theme names. Handed a URI it finds nothing and falls back
# to the image-missing glyph, so the notification arrives with a broken icon.
# It looks like a rendering failure; it is the fallback path doing its job.
#
# Any Electron app that ships its icon inside its own prefix instead of
# installing it into the theme hits this. Claude Desktop sends
# file:///usr/lib/claude-desktop/resources/icon.png. Captured with:
#     dbus-monitor --session \
#       "interface='org.freedesktop.Notifications',member='Notify'"
#
# The second branch below (a bare absolute path, no scheme) goes past what the
# spec requires, but some senders do it and tolerating it costs one line.
#
# Note: Qt caches icon lookups per process, failures included. Installing an
# icon that quickshell has already failed to resolve changes nothing until the
# process restarts -- qs -c ii kill, then relaunch.
python3 - <<'NOTIFICONEOF'
import os
p = os.path.expanduser("~/.config/quickshell/ii/modules/common/widgets/NotificationAppIcon.qml")
if not os.path.isfile(p):
    print("   [skip] NotificationAppIcon.qml missing"); raise SystemExit
s = open(p).read()
if "resolvedAppIcon" in s:
    print("   [skip] already patched"); raise SystemExit

anchor = "    property real smallAppIconSize: implicitSize * smallAppIconScale\n"
old = 'Quickshell.iconPath(root.appIcon, "image-missing")'
if s.count(anchor) != 1 or s.count(old) != 2:
    print("   [FAIL] upstream shape changed -- patch by hand"); raise SystemExit

s = s.replace(anchor, anchor + """
    // app_icon may be a freedesktop icon name or a file:// URI; iconPath() only resolves names
    readonly property string resolvedAppIcon: {
        const icon = String(root.appIcon ?? "")
        if (icon.startsWith("file:/")) return icon
        if (icon.startsWith("/")) return `file://${icon}`
        return Quickshell.iconPath(icon, "image-missing")
    }
""")
s = s.replace(old, "root.resolvedAppIcon")
open(p, "w").write(s)
print("   [ok] app_icon file:// URIs and absolute paths now render")
NOTIFICONEOF

echo "== 23. Shadow render_power out of range on Hyprland 0.57 =="
# Hyprland 0.57 turned the config ranges into hard limits. end-4 ships
# decoration.shadow.render_power = 10; the valid range is [1,4]. Hyprland now
# refuses the value, keeps its own default, and paints a red error banner across
# the top of the screen, over the bar:
#
#   /home/x/.config/hypr/hyprland/general.lua:39: error setting
#   'decoration.shadow.render_power': value 10 is more than the maximum of 4
#
# The reported line number points at an hl.config() call, not at the offending
# key, which sends you looking in the wrong place. Confirm with
# `hyprctl getoption decoration:shadow:render_power`: "set: false" means the
# value was rejected.
#
# Upstream PR end-4/dots-hyprland#3723 does exactly this change and is still
# open; #3727 was a duplicate, closed. Drop this step once either lands.
GEN="$C/hypr/hyprland/general.lua"
if [ ! -f "$GEN" ]; then
    echo "   [skip] general.lua missing"
elif ! grep -q 'render_power = 10,' "$GEN"; then
    echo "   [skip] already applied (or upstream fixed it)"
else
    sed -i 's/^\( *\)render_power = 10,$/\1render_power = 4,/' "$GEN"
    grep -q 'render_power = 4,' "$GEN" \
        && echo "   [ok] render_power 10 -> 4 (reload Hyprland to clear the banner)" \
        || echo "   [FAIL] substitution did not apply -- check by hand"
fi

echo "== 24. Super+<key> combos also toggle search on release =="
# Since the Lua port (upstream commit 010f070e), any Super combo -- Super+1,
# Super+Tab, Super+A, Super+drag, Super+scroll -- also toggles search when Super
# is released. Two visible symptoms:
#
#   - Super+1 switches workspace, then search pops open and stays there.
#   - Super+A opens search, then the release toggles it shut: it looks dead.
#
# quickshell's searchToggleRelease toggles on release unless
# searchToggleReleaseInterrupt fired first. The old .conf drove that interrupt
# with a catchall bind; catchall is rejected outside submaps, so the Lua port
# dropped it and nothing replaced it. Nothing in Hyprland calls the interrupt.
#
# This applies upstream PR end-4/dots-hyprland#3725: toggle search from a native
# Hyprland release bind instead. Hyprland already skips release binds when
# another key or mouse button was pressed while Super was held; scrolling does
# not count, so two non-consuming wheel binds clear the flag.
#
# #3724 is the competing PR. It listens to the keyboard only, so Super+drag and
# Super+scroll -- both bound here -- would still pop search. Issue #3728.
# Drop this step once either lands upstream.
python3 - <<'SUPERTAPEOF'
import os
p = os.path.expanduser("~/.config/hypr/hyprland/keybinds.lua")
if not os.path.isfile(p):
    print("   [skip] keybinds.lua missing"); raise SystemExit
s = open(p).read()
if "superTapOnly" in s:
    print("   [skip] already applied"); raise SystemExit
if '" search toggle' in s and "release = true" in s:
    print("   [skip] upstream fixed it (#3726) -- check that Super+scroll does not open search")
    raise SystemExit

old = """hl.bind("SUPER + SUPER_L", hl.dsp.global("quickshell:searchToggleRelease"), { description = "Shell: Toggle search" })
hl.bind("SUPER + SUPER_R", hl.dsp.global("quickshell:searchToggleRelease"))
hl.bind("SUPER + SUPER_L", hl.dsp.exec_cmd(qsIsAlive .. " || pkill fuzzel || fuzzel"))
hl.bind("SUPER + SUPER_R", hl.dsp.exec_cmd(qsIsAlive .. " || pkill fuzzel || fuzzel"))
"""
new = """-- Toggle search on a lone Super tap. Release binds are skipped by Hyprland if another key
-- was pressed while Super was held; scrolling doesn't count, so track that here
local superTapOnly = false
local function toggleSearchOnSuperRelease()
    if not superTapOnly then return end
    hl.exec_cmd(qsIpcCall .. " search toggle || pkill fuzzel || fuzzel")
end
hl.bind("SUPER + SUPER_L", function() superTapOnly = true end)
hl.bind("SUPER + SUPER_R", function() superTapOnly = true end)
hl.bind("SUPER + SUPER_L", toggleSearchOnSuperRelease, { release = true, description = "Shell: Toggle search" })
hl.bind("SUPER + SUPER_R", toggleSearchOnSuperRelease, { release = true })
hl.bind("mouse_up", function() superTapOnly = false end, { ignore_mods = true, non_consuming = true })
hl.bind("mouse_down", function() superTapOnly = false end, { ignore_mods = true, non_consuming = true })
"""
if s.count(old) != 1:
    print("   [FAIL] upstream shape changed -- patch by hand"); raise SystemExit
open(p, "w").write(s.replace(old, new))
print("   [ok] lone Super tap only; reload Hyprland")
SUPERTAPEOF

echo "== 25. Screenshot editor (swappy) floats =="
# Up to 1.8.0 swappy's window had a fixed size, and Hyprland floats those on its
# own. 1.9.0 made it resizable, so it tiles like any other window; its release
# notes ask for a rule. custom/ survives end-4 updates, so once is enough.
R="$C/hypr/custom/rules.lua"
if [ ! -d "$C/hypr/custom" ]; then
    echo "   [skip] no hypr/custom"
elif grep -qs 'swappy' "$R"; then
    echo "   [skip] custom/rules.lua already mentions swappy"
else
    cat >> "$R" <<'LUA'
-- swappy >= 1.9.0 opens resizable, so Hyprland tiles it; keep the screenshot editor floating
hl.window_rule({match = {class = "^(swappy)$" }, float = true})
hl.window_rule({match = {class = "^(swappy)$" }, center = true})
LUA
    echo "   [ok] rule added to custom/rules.lua; reload Hyprland"
fi

echo
echo "== Final check: terminal palette =="
# The real verdict, after every step that writes the theme has run. Step 18
# reports an intermediate state and 20/21 regenerate after it, so only this is
# worth acting on.
KT="$HOME/.local/state/quickshell/user/generated/terminal/kitty-theme.conf"
# The palette is regenerated in the background; give it up to 15s to land
for _ in $(seq 30); do [ -f "$KT" ] && ! grep -q '\$' "$KT" && break; sleep 0.5; done
if [ ! -f "$KT" ]; then
    echo "   [WARN] $KT does not exist"
elif grep -q '\$' "$KT" 2>/dev/null; then
    echo "   [FAIL] unresolved placeholders in kitty-theme.conf."
    echo "          Rerun from a graphical session, not over ssh -- the generator"
    echo "          needs ILLOGICAL_IMPULSE_VIRTUAL_ENV and a current wallpaper."
else
    BAD=$(awk '/^[a-z_0-9]+ +#/ {if ($2 !~ /^#[0-9A-Fa-f]{6}$/) n++} END{print n+0}' "$KT")
    OKN=$(grep -cE '^[a-z_0-9]+ +#[0-9A-Fa-f]{6}$' "$KT")
    if [ "$BAD" -gt 0 ]; then echo "   [FAIL] $BAD malformed colour entries"
    else echo "   [ok] $OKN colour entries, all valid hex"; fi
fi

echo
echo "== Reminders =="
echo "  - Binds in custom/keybinds.lua are ONLY loaded when Hyprland STARTS."
echo "    'hyprctl reload' does not pick them up: restart the session."
echo "  - Session: all three machines now run the plain 'Hyprland' session."
echo "    graphical-session.target then depends on hyprland-session.target being"
echo "    started from custom/execs.lua -- see docs/06-troubleshooting.md."
echo "  - Clean ~/.cache/yay after installing: the build leaves tens of GB."
echo "  - Two-line prompt: adjust in ~/.config/starship.toml if it bothers you."
echo "Done."
