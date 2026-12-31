#!/bin/bash
# Installs a built Polycarp.app and starts it:
#   scripts/install-app.sh path/to/Polycarp.app
#   scripts/install-app.sh --in-place path/to/Polycarp.app
# bundle.sh --install runs this on what it just built, and install.sh runs the copy inside the
# downloaded app (Contents/Resources/install-app.sh) on the prebuilt release.
#
# Where it goes: BANEYSPACES_INSTALL_DIR if set (the updater sets it to the folder the running
# app is in), else the folder of the Polycarp.app already installed (~/Applications, then
# /Applications), else ~/Applications. One copy only.
#
# --in-place: the app is already where it should be (dragged there from the disk image). Nothing
# is quit, copied, registered or opened; this only does the rest: AeroSpace steps aside, the
# ~/.local/bin command links (polycarp-spaces, baneyspaces, ghostdeck) point at that app, Ghostdeck goes to the Trash. The app runs it
# once at launch when its command link is missing.
#
# BANEYSPACES_DEST_DIR: test mode. Install into this folder and change nothing else: the running
# copy, AeroSpace, Ghostdeck, Launch Services and ~/.local/bin are left alone and the app isn't
# opened. (With --in-place, test mode leaves AeroSpace and Ghostdeck alone but makes the links
# and refreshes an installed skill.)
# The browser helper was removed from Polycarp and this app no longer carries it. A
# ~/.local/bin/polycarp-browser or ~/.local/bin/tabkyra that links into a Polycarp.app (one an older install made) is removed
# (a tabkyra an earlier install took the name from is put back), and its launchd jobs are retired. Anything else under
# those names (an npm link, Homebrew, a file, another app) is never touched.
# BANEYSPACES_NO_LAUNCH=1: install as usual but don't open the app.
# The app's name, identifier and command names come from product.env, which sits beside this script
# (scripts/ in the repo, Contents/Resources in the app).
source "$(dirname "${BASH_SOURCE[0]}")/product.env"
set -euo pipefail
IN_PLACE=0
if [ "${1:-}" = "--in-place" ]; then IN_PLACE=1; shift; fi
[ $# -eq 1 ] && [ -d "$1" ] || { echo "usage: install-app.sh [--in-place] path/to/$PRODUCT_NAME.app" >&2; exit 1; }
APP=$(cd "$1" && pwd)
TEST="${BANEYSPACES_DEST_DIR:-}"
LSREGISTER="${POLYCARP_LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
LAUNCHCTL="${POLYCARP_LAUNCHCTL:-/bin/launchctl}"
LAUNCHD_DOMAIN="gui/$(id -u)"
# Polycarp's own CLI LaunchAgents (cli/src/sync/auto.rs, cli/src/files/service.rs, cli/src/agent/service.rs).
# Each runs ~/.local/bin/polycarp (which links into Polycarp.app/Contents/Resources/bin/polycarp).
# Leaving a LaunchAgent loaded while replacing the signed app bundle underneath it leaves launchd
# holding stale launch-constraint / CDHash state for the prior build (local signing identity, no
# TeamIdentifier), so the first post-install launchd spawn is killed with SIGKILL / CODESIGNING 4
# (Launch Constraint Violation). Booting out loaded agents before the swap and re-bootstrapping them
# after registers the new binary cleanly before its first launchd run.
POLYCARP_AGENT_LABELS="com.polycarp.sync com.polycarp.files com.polycarp.agent com.polycarp.agent-tunnel"
RELOAD_AGENTS=""
AGENTS_RESTORED=0
STAGE=""

plist_runs_polycarp() {
  local plist=$1
  grep -qF "$HOME/.local/bin/polycarp" "$plist" 2>/dev/null \
    || grep -qF "/.local/bin/polycarp</string>" "$plist" 2>/dev/null \
    || grep -qF "$PRODUCT_NAME.app/Contents/Resources/bin/polycarp" "$plist" 2>/dev/null
}

bootout_polycarp_agents() {
  [ -x "$LAUNCHCTL" ] || return 0
  local label plist
  for label in $POLYCARP_AGENT_LABELS; do
    plist="$HOME/Library/LaunchAgents/$label.plist"
    [ -f "$plist" ] || continue
    plist_runs_polycarp "$plist" || continue
    "$LAUNCHCTL" print "$LAUNCHD_DOMAIN/$label" >/dev/null 2>&1 || continue
    RELOAD_AGENTS="${RELOAD_AGENTS:+$RELOAD_AGENTS }$label"
    "$LAUNCHCTL" bootout "$LAUNCHD_DOMAIN/$label" >/dev/null 2>&1 || true
  done
}

bootstrap_polycarp_agents() {
  [ "$AGENTS_RESTORED" = 0 ] || return 0
  AGENTS_RESTORED=1
  [ -n "$RELOAD_AGENTS" ] || return 0
  [ -x "$LAUNCHCTL" ] || return 0
  local label plist loaded n
  for label in $RELOAD_AGENTS; do
    plist="$HOME/Library/LaunchAgents/$label.plist"
    [ -f "$plist" ] || continue
    loaded=0
    # launchd can still be tearing the booted-out job down for a moment, so try a few times.
    for n in 1 2 3 4 5; do
      [ "$n" = 1 ] || sleep "${POLYCARP_LAUNCHCTL_RETRY_SLEEP:-0.5}"
      if "$LAUNCHCTL" bootstrap "$LAUNCHD_DOMAIN" "$plist" >/dev/null 2>&1; then
        loaded=1
        break
      fi
    done
    if [ "$loaded" = 0 ]; then
      echo "warning: could not reload launch agent $label; run: launchctl bootstrap $LAUNCHD_DOMAIN \"$plist\"" >&2
    fi
  done
}

cleanup_install() {
  if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
    rm -rf "$STAGE" 2>/dev/null || true
  fi
  # If the install stopped after booting out active agents, bring them back against whatever copy is on disk.
  if [ "$AGENTS_RESTORED" = 0 ] && [ -n "$RELOAD_AGENTS" ]; then
    bootstrap_polycarp_agents || true
  fi
}
trap cleanup_install EXIT

# Atomically replace a symlink so readers never observe a missing link during an update.
link_atomic() {
  local target=$1 dest=$2 tmp
  tmp=$(mktemp "$(dirname "$dest")/.$(basename "$dest").link.XXXXXX")
  rm -f "$tmp"
  ln -s "$target" "$tmp"
  mv -f "$tmp" "$dest"
}

if [ "$IN_PLACE" = 1 ]; then
  DEST="$APP"
else
  DEST_DIR="${BANEYSPACES_DEST_DIR:-${BANEYSPACES_INSTALL_DIR:-}}"
  if [ -z "$DEST_DIR" ]; then
    DEST_DIR="$HOME/Applications"
    for dir in "$HOME/Applications" /Applications; do
      if [ -d "$dir/$PRODUCT_NAME.app" ]; then DEST_DIR="$dir"; break; fi
    done
  fi
  DEST="$DEST_DIR/$PRODUCT_NAME.app"
fi

# macOS ties the Accessibility permission to the signature. An ad-hoc (or missing) signature is new
# on every build, so putting one over an installed copy is an update that makes macOS ask again.
# bundle.sh falls back to ad-hoc when the local signing identity fails, so refuse here, before
# anything is quit or replaced. A first install (no copy there yet) is allowed.
if [ "$IN_PLACE" = 0 ] && [ -d "$DEST" ]; then
  SIGNATURE=$(codesign -dvv "$APP" 2>&1 || true)
  if ! grep -q '^Authority=' <<<"$SIGNATURE"; then
    echo "error: this build is signed ad-hoc, so installing it over $DEST would make macOS ask for Accessibility again. Nothing was changed. Check scripts/signing-identity.sh and build again." >&2
    exit 1
  fi
fi

# The app itself, not a helper an older build's quit left waiting to restart the Dock (`--restart-when-safe`), which isn't in
# the way of anything.
app_is_running() { pgrep -fl "$DEST/Contents/MacOS/$EXECUTABLE" 2>/dev/null | grep -vq -- --restart-when-safe; }

if [ "$IN_PLACE" = 0 ] && [ -z "$TEST" ]; then
  # An install swaps the app in place, so Mission Control and the Dock stay as they are: see InstallHandoff.
  defaults write "$BUNDLE_ID" restartingForInstall -int "$(date +%s)" >/dev/null 2>&1 || true
  # Quit by bundle ID so the app brings every hidden window back before it exits.
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do app_is_running || break; sleep 0.2; done
  # Over SSH osascript has no Automation permission and fails silently, so the app never hears the quit. SIGTERM reaches it
  # anyway, and the app takes it as a menu quit (`NSApp.terminate`): every window and the Dock come back first. Only the
  # app's own process, never a `--restart-when-safe` helper.
  if app_is_running; then
    { pgrep -fl "$DEST/Contents/MacOS/$EXECUTABLE" 2>/dev/null || true; } | { grep -v -- --restart-when-safe || true; } \
      | while read -r pid _; do kill -TERM "$pid" 2>/dev/null || true; done
    for _ in $(seq 1 50); do app_is_running || break; sleep 0.2; done
  fi
  # A helper from a build that ran it as the app makes `open` fail with -600 while it waits. Builds since run it as the
  # command-line tool, which doesn't. The new app restarts the Dock itself if that's still owed.
  # pgrep finds nothing in the normal case, and under pipefail that must not end the install with the old app already gone.
  { pgrep -f "MacOS/$EXECUTABLE --restart-when-safe" 2>/dev/null || true; } | while read -r pid; do kill "$pid" 2>/dev/null || true; done
  if app_is_running; then
    echo "$PRODUCT_NAME is still running; quit it from the menu bar and run this again." >&2
    exit 1
  fi
  # Only one copy runs, so a running $LEGACY_NAME would make the new app hand over to it and exit.
  # Quitting is the gentle way out (it puts every window and the Dock back first); nothing of it is
  # removed, and it stays installed until the person removes it.
  if pgrep -f "$LEGACY_NAME.app/Contents/MacOS/$LEGACY_NAME" >/dev/null; then
    osascript -e "tell application id \"$LEGACY_BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 75); do pgrep -f "$LEGACY_NAME.app/Contents/MacOS/$LEGACY_NAME" >/dev/null || break; sleep 0.2; done
    if pgrep -f "$LEGACY_NAME.app/Contents/MacOS/$LEGACY_NAME" >/dev/null; then
      echo "$LEGACY_NAME is still running; quit it from the menu bar and run this again." >&2
      exit 1
    fi
  fi
fi

if [ -z "$TEST" ]; then
  # Two workspace managers on the same keys fight, so AeroSpace steps aside: it quits, it stops
  # opening at login, and its config stops re-adding it. The app itself stays installed.
  # Each change is written down first, so uninstall.sh can put it back.
  STATE="$HOME/Library/Application Support/$SUPPORT_FOLDER"
  mkdir -p "$STATE"
  if [ -f "$HOME/.aerospace.toml" ] && grep -q '^start-at-login *= *true' "$HOME/.aerospace.toml"; then
    touch "$STATE/aerospace-start-at-login"
    sed -i '' 's/^start-at-login *= *true/start-at-login = false/' "$HOME/.aerospace.toml"
  fi
  if pgrep -xq AeroSpace; then
    osascript -e 'tell application id "bobko.aerospace" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 1 50); do pgrep -xq AeroSpace || break; sleep 0.2; done
    if pgrep -xq AeroSpace; then
      echo "AeroSpace is still running; quit it from its menu bar icon and run this again." >&2
      exit 1
    fi
  fi
  aero=$(osascript -e 'tell application "System Events" to get the path of login item "AeroSpace"' 2>/dev/null || true)
  [ -n "$aero" ] && printf '%s' "$aero" > "$STATE/aerospace-login-item"
  osascript -e 'tell application "System Events" to delete login item "AeroSpace"' >/dev/null 2>&1 || true
  if osascript -e 'tell application "System Events" to get the name of every login item' 2>/dev/null | grep -q AeroSpace; then
    echo "warning: AeroSpace is still a login item; remove it in System Settings › General › Login Items." >&2
  fi
fi

if [ "$IN_PLACE" = 0 ]; then
  [ -n "$TEST" ] || bootout_polycarp_agents
  mkdir -p "$DEST_DIR"
  STAGE=$(mktemp -d "$DEST_DIR/.$PRODUCT_NAME.install.XXXXXX")
  STAGED="$STAGE/$PRODUCT_NAME.app"
  # Stage into a sibling folder while $DEST still exists so APFS allocates fresh inodes for every
  # signed binary, $DEST stays intact if the copy fails, and ditto preserves signatures and xattrs.
  if command -v ditto >/dev/null 2>&1; then
    ditto "$APP" "$STAGED"
  else
    cp -R "$APP" "$STAGED"
  fi
  OLD=""
  if [ -e "$DEST" ]; then
    OLD="$STAGE/old.app"
    mv "$DEST" "$OLD"
  fi
  if ! mv "$STAGED" "$DEST"; then
    [ -n "$OLD" ] && [ -e "$OLD" ] && mv "$OLD" "$DEST" || true
    exit 1
  fi
  rm -rf "$STAGE"
  STAGE=""
  if [ -n "$TEST" ]; then
    echo "installed $DEST (test mode: nothing else changed)"
    exit 0
  fi
  "$LSREGISTER" -f "$DEST"
  "$LSREGISTER" -u "$APP" 2>/dev/null || true
fi

if [ -z "$TEST" ]; then
  # The session engine replaces Ghostdeck, its standalone predecessor: two sidebars on the same windows would
  # fight. Ghostdeck quits and goes to the Trash (recoverable), and its command name now runs ours.
  osascript -e 'tell application id "com.baney.ghostdeck" to quit' >/dev/null 2>&1 || true
  if [ -d "$HOME/Applications/Ghostdeck.app" ]; then
    for _ in $(seq 1 25); do pgrep -f "Ghostdeck.app/Contents/MacOS/Ghostdeck" >/dev/null || break; sleep 0.2; done
    mv "$HOME/Applications/Ghostdeck.app" "$HOME/.Trash/Ghostdeck-$(date +%Y%m%d-%H%M%S).app"
    echo "moved Ghostdeck.app to the Trash; the session engine in $PRODUCT_NAME replaces it"
  fi
fi
mkdir -p "$HOME/.local/bin"
if [ "$IN_PLACE" = 1 ] && [ -z "$TEST" ]; then
  bootout_polycarp_agents
fi
# polycarp-spaces is the command; baneyspaces and ghostdeck stay as names for it, because agents and
# hooks on other machines call them.
for name in $CLI_NAME $CLI_ALIASES; do
  link_atomic "$DEST/Contents/Resources/bin/$CLI_NAME" "$HOME/.local/bin/$name"
done
# The `polycarp` command comes with the app.
link_atomic "$DEST/Contents/Resources/bin/polycarp" "$HOME/.local/bin/polycarp"
# The agent browser extension was removed. An older Polycarp left launchd jobs (remote access, hub, link, tunnel) running its
# helper, which this app no longer carries: they are booted out and their plists removed. A job whose program isn't
# Polycarp's is left alone. Never in test mode.
if [ -z "$TEST" ] && [ -x "$DEST/Contents/Resources/bin/polycarp" ]; then
  "$DEST/Contents/Resources/bin/polycarp" update --retire-old-browser </dev/null || true
fi
if [ -z "$TEST" ]; then
  bootstrap_polycarp_agents
fi

# True when $1 is a link to the old browser helper inside some Polycarp.app: one an older install made.
links_to_old_helper() {
  [ -L "$1" ] && case "$(readlink "$1")" in *Polycarp.app/Contents/Resources/browser/polycarp-browser) true ;; *) false ;; esac
}
if links_to_old_helper "$HOME/.local/bin/polycarp-browser"; then rm -f "$HOME/.local/bin/polycarp-browser"; fi
OLD_LINK="$HOME/.local/bin/tabkyra"
if links_to_old_helper "$OLD_LINK"; then
  previous="$HOME/Library/Application Support/$SUPPORT_FOLDER/tabkyra-previous-link"
  rm -f "$OLD_LINK"
  if [ -s "$previous" ]; then ln -s "$(cat "$previous")" "$OLD_LINK" && rm -f "$previous"; fi
fi
# The Polycarp theme, unless a look was already chosen (install.sh does the same; a person who came by the disk image
# never ran it, and the app runs this script on its first launch).
if { [ -z "$TEST" ] || [ "$IN_PLACE" = 1 ]; } && [ -x "$DEST/Contents/Resources/bin/polycarp" ] \
   && [ ! -e "${POLYCARP_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/polycarp}/config.toml" ]; then
  "$DEST/Contents/Resources/bin/polycarp" theme set polycarp </dev/null >/dev/null 2>&1 || true
fi
# An installed agent skill is the app's, so it is brought up to this build before the check below compares it.
if [ -f "$HOME/.claude/skills/polycarp-spaces/SKILL.md" ] || [ -f "$HOME/.claude/skills/baneyspaces/SKILL.md" ]; then
  "$DEST/Contents/Resources/bin/$CLI_NAME" skill install </dev/null || echo "warning: the installed agent skill was not refreshed" >&2
fi
if [ "$IN_PLACE" = 0 ] && [ "${BANEYSPACES_NO_LAUNCH:-}" != 1 ]; then open "$DEST"; fi
echo "installed $DEST and ~/.local/bin/$CLI_NAME"
# Compare installed commands, app and skill. A stale browser extension is no longer a part.
# Only exit 1 establishes a mismatch. Older commands can still return 75 for no answer.
if [ -z "$TEST" ] && [ "$IN_PLACE" = 0 ] && [ "${BANEYSPACES_NO_LAUNCH:-}" != 1 ] && [ -x "$DEST/Contents/Resources/bin/polycarp" ]; then
  set +e
  "$DEST/Contents/Resources/bin/polycarp" version --check --wait 30 </dev/null
  same=$?
  set -e
  if [ "$same" = 75 ]; then
    echo "note: a part gave no answer in time, so not every commit was compared (polycarp version --check)" >&2
  elif [ "$same" = 1 ]; then
    echo "install: the installed parts don't all report one commit (above); polycarp update brings the odd one up" >&2
    exit 1
  elif [ "$same" != 0 ]; then
    printf 'install: version check failed (exit %s). Retry with %q version --check --wait 30\n' "$same" "$DEST/Contents/Resources/bin/polycarp" >&2
    exit "$same"
  fi
fi
