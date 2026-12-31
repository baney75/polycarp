---
name: polycarp-spaces
description: See and drive what's open on Donovan's Mac through BaneySpaces - the session engine (every terminal split, browser tab and agent app in one list, with the workspace each is on), the agent workspace (list its windows, move a window there) and his Contacts (find a person, open a call, FaceTime, a Messages draft or an email to them). Use to find which terminal or tab holds something, open a URL, type into another Ghostty terminal, flag a terminal as needing him, keep an agent's windows off his workspaces, or set up a call or message he asked for. Faster and safer than screenshots. Also use it to change what Polycarp's surfaces show (top bar, desktop scene and verse, status menu, new tab page, idle screen) through `surfaces get|set|apply|reset`, and to set the wallpaper, new tab background or idle background (a picture, URL, color or scene) through `paper set|get|reset`. Also use it to see or choose which app Polycarp opens for a job (default browser, terminal, AI agent, mail and the rest) through `defaults get|candidates|set|reset`, and to open one with `open <role>`. It does not click or type into apps.
---

# BaneySpaces

BaneySpaces is the workspace manager on Donovan's Mac. It wraps Donovan's terminals, browser and coding apps into one
list. `baneyspaces` is its command (`ghostdeck`, the old Ghostdeck app's name, still works as an alias). It answers in milliseconds and never moves the pointer or
takes focus unless the command is meant to (`focus`).

## Look before you act

```sh
baneyspaces ls            # one row per terminal split, browser tab and agent window
baneyspaces ls --json     # the same with window numbers, folders, ttys, agent state
```

Each row has an ID: `ghostty:<uuid>` (a Ghostty split), `tab:<bundle>:<window>:<tab>` (a browser
or Terminal tab), `win:<CGWindowID>` (any other window). `windowNumber` is the macOS window ID that
`baneyspaces agent windows` and `agent move` use.
`activity` is `working`, `waiting` or `shell`. `workspace` > 0 means the row is on another
BaneySpaces workspace.

## Act

| Want | Command |
| --- | --- |
| Bring something forward | `baneyspaces focus <id or words>` (fuzzy: `baneyspaces focus helium github`) |
| Find a tab or window, or search the web | `baneyspaces search "gmail"` (JSON lines, best first: open tabs and windows that match with their `id`, bang completions, then the web search or bang `url`; ranked as the launcher and the new tab rank it, with `search.engine` and the bangs). `--json` for the envelope; text after `--` is never a flag. Read-only |
| Go to the top search result | `baneyspaces search --open "gmail"` (an open tab or window comes forward as `focus` does; a web result opens in the default browser; bang completions are passed over). Only when Donovan asked to go there |
| Open a page | `baneyspaces open https://…` (default browser, stays in the session engine) |
| Open the app for a job | `baneyspaces open browser` (or any role below; `--new` for a new window, `--in DIR` for a folder in the terminal, agent, editor or file manager). It changes what Donovan sees: only when he asked |
| Type into another Ghostty terminal | `baneyspaces send <id or words> "text"` (pasted, no Return unless you include a newline) |
| Tell Donovan this terminal needs him | `baneyspaces notify "Tests failed, need a decision"` |
| Report your own state (non-Claude agents) | `baneyspaces event --state working\|waiting\|idle\|end --agent <name>` (add `--started` with `working` when a prompt was just submitted in the window in front; `--at <unix seconds>` says when it happened, default now) |

## Rules

- `focus` changes what Donovan sees. Use it only when he asked to be taken somewhere, or when
  you're about to hand him that window. Never `focus` to drive an app.
- `send` types into a live terminal. Never send into a terminal running someone else's agent
  turn (`activity` is `working`) and never send commands that delete, push or spend.
- Read state with `ls`, not screenshots. If `baneyspaces` says BaneySpaces isn't running, say so; there is no
  fallback that raises windows or takes the pointer.
- Claude Code sessions report their own state through hooks (`baneyspaces hooks status`). Don't
  call `notify` for an ordinary end of turn; the hook already marks it.

## Surfaces: what the bar, desktop, menu, new tab and idle screen show

One file, `~/Library/Application Support/Polycarp/surfaces.json`, says what every Polycarp surface shows. Change it
only when Donovan asks for a change to how a surface looks or behaves; a running Polycarp shows it within 150 ms.

```sh
baneyspaces surfaces schema                      # every field, its default and what it takes: read it first
baneyspaces surfaces get bar --json              # what is in force now (the file over the defaults)
baneyspaces surfaces apply --dry-run bar.style=glass bar.height=30 --json
baneyspaces surfaces apply bar.style=glass bar.height=30 --json
baneyspaces surfaces set bar.style glass         # checked, then written whole; a refusal writes nothing
baneyspaces surfaces set bar.modules '{"left":["mark","workspaces"],"center":["hour"],"right":["clock"]}'
baneyspaces surfaces reset bar.style             # back to the default
baneyspaces surfaces validate ./draft.json       # every error with its JSON path
```

Paths are keys joined with dots (`desktop.verseRotation`). Values are JSON (`30`, `true`, `"fixed:Psalm 46:10"`,
`["mark"]`). A refusal names each path and why (`--json`: `error.data.errors`). A bar module goes in one place across
left, center and right, defaults included, so set `bar.modules` whole to move one. `settings` and `quit` can't be
hidden from the menu. Note the old value with `get` before a `set`, so you can put it back. Over MCP, `polycarp mcp`
serves the same as `surfaces_schema`, `surfaces_get` and `surfaces_set`, and `search` as `search` (read-only) and
`search_open`. `search.engine` is the one web engine for the launcher, the new tab and `search`. Colors and fonts are the theme's
(`polycarp theme`), not this file's. `polycarp look save|apply|undo|export|import` keeps and changes all of it at once
(theme, style.css, these settings' looks and the paper; docs/looks.md). Every field: spaces/docs/surfaces.md.

## Tiling: windows side by side

Off until Donovan turns it on. Run a `tile` command only when he asked for that change: it moves his windows.

```sh
baneyspaces tile status --json           # what tiles, its style, and its windows in order
baneyspaces tile on 3                    # tile workspace 3 (no number: the one in use); tile off puts windows back
baneyspaces tile focus left              # also move, grow, balance, flip, promote, float, full, next display
baneyspaces tile style columns           # dwindle, columns or main
baneyspaces surfaces set tiling.gaps.inner 12
```

`baneyspaces tile help` lists every command. Over MCP: `tiling_status` (read-only) and `tiling_run`. Windows on the agent
workspace are never tiled. More: docs/tiling.md.

## Paper: the wallpaper, the new tab and the idle screen

To change the wallpaper (or what lies behind the browser's new tab page and the idle screen), one command does it.
Use it when Donovan asks for a new wallpaper or background; "make my wallpaper this sunset picture" is one call:

```sh
baneyspaces paper set ~/Pictures/sunset.jpg                  # a picture: .png .jpg .heic .webp, up to 25 MB
baneyspaces paper set https://example.com/sunset.jpg         # fetched once; refused unless it is a picture
baneyspaces paper set "#2B2E26" --on newtab,idle             # a color, only on those places
baneyspaces paper set olive --on desktop                     # a scene: field olive water parchment solid
baneyspaces paper get --json                                 # each place's paper and where it comes from
baneyspaces paper reset                                      # the theme's wallpaper and the old looks back
```

`--on` takes `desktop`, `newtab`, `idle` or `all` (the default), joined with commas. A picture is copied into
Polycarp's `Papers/` folder under a name it makes; never write `picture:` values by hand. A paper wins over the
theme's wallpaper, and his own desktop picture is kept and comes back on `reset`. Over MCP, `polycarp mcp` serves the
same as `paper_set`, `paper_get` and `paper_reset`. Docs: spaces/docs/surfaces.md, "Paper".

## Default apps: which app does each job

Roles: agent, browser, terminal, editor, files, mail, messages, calendar, notes, music, video, passwords. Polycarp's keys,
launcher and commands open the app chosen for the role.

```sh
baneyspaces defaults --json                    # every role: the app, and who decided (you, macos, first_installed, none)
baneyspaces defaults candidates terminal       # the installed ones that can
baneyspaces defaults set terminal com.mitchellh.ghostty
baneyspaces defaults reset terminal            # back to macOS's
```

`set` and `reset` only when Donovan asked for that role; note the old value first. They change what Polycarp opens and
never macOS's own default: for the browser and mail the answer's `everywhere` says what he presses in Settings, so tell
him that. Never start an agent with `open agent` on your own: it can cost him money. Over MCP, `polycarp mcp` serves the
same as `defaults_get`, `defaults_candidates`, `defaults_set` and `defaults_reset`. Docs: spaces/docs/default-apps.md.

## People in Contacts

```sh
baneyspaces contacts find anna                 # names and the kinds of handles: phone (mobile), email (work)
baneyspaces contacts find anna --json          # add --full for the numbers and addresses
baneyspaces contacts call "anna smith"         # also facetime and email
baneyspaces contacts message "anna smith" --text "running late"
```

Polycarp never sends a message: `message` opens Messages with the draft in the box and Donovan presses Send; `email`
opens Mail the same way. Each action opens an app on his screen, so use it only when he asked for that call or that
message. It acts on one person only: when two match as well it refuses and names them, so say more of the name. It
picks the number he used last, else a mobile, else the first. Without Contacts access it says so; a command never asks
macOS for it (docs/contacts.md).

## The agent workspace

```sh
baneyspaces agent status          # the agent workspace's number, or off
baneyspaces agent windows --json  # the windows on it: id, pid, app, title
baneyspaces agent move 4127       # send a window there (a window number from ls or windows)
```

`agent on [N]` and `agent off` are Donovan's switch; don't change it unless he asks. `move` takes only a window
Polycarp places; send one of his own windows only when he asked. Errors carry a code: `agent_workspace_off`,
`no_such_window`, `bad_request` (docs/agent-workspace-api.md).

BaneySpaces doesn't read, click or type into apps. Don't drive an app through AppleScript, JXA or Shortcuts
(`osascript`, `shortcuts run`) either: they pick an app by name, not by window, so they can reach Donovan's own
copy of it or start one on his workspace. Never run anything that takes focus or raises a window.
