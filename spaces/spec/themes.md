# Themes and the dock switch

Every platform (macOS, Windows, Linux and Omarchy) draws its UI from the same themes and
palettes, and every one with a dock lets you turn it off. `themes.json` and `palettes.json` are the
contract; this file says how to read them.

## Settings

| Key | Values | Default |
| --- | --- | --- |
| `appearance.theme` | `baneyspaces`, `omarchy`, `minimal` | `omarchy` on Omarchy, `baneyspaces` elsewhere |
| `appearance.palette` | `auto`, or any name in `palettes.json` | `auto` |
| `dock.enabled` | `true`, `false`; refused on macOS | `true`; `false` on macOS (`default_by_platform`) |

They are in Settings on every platform (on macOS only the first two) and apply live: no restart, and the next frame
after the change already shows them (budget: 200 ms). The CLI sets them too:
`baneyspaces set appearance.theme omarchy`, and off macOS `baneyspaces set dock.enabled false`.

### Additional Mac appearance settings

The native app also exposes these preferences through `polycarp-spaces get` and `set` and the agent gateway.
Values are strings. Read the stored choice before editing. To undo, pass exactly that string back to the same key.
A read never changes a display. A refused value leaves all preferences unchanged.

| Key | Values | Default |
| --- | --- | --- |
| `appearance.accent` | `system`, red, orange, yellow, green, teal, blue, purple, pink, graphite or a color | red |
| `appearance.workspace-palette` | rainbow, accent, calm, mono | accent |
| `appearance.workspace-1` through `appearance.workspace-9` | a color, or `inherit` to clear only this workspace’s override | inherit |
| `appearance.panel-style` | glass, tinted, solid | glass |
| `appearance.panel-opacity` | 0.6 through 1 inclusive | 0.88 |
| `appearance.window-borders` | true or false | false |
| `appearance.other-window-borders` | true or false | false |
| `appearance.theme-wallpaper` | true or false | false |

Colors use `#RRGGBB`. A color between byte steps reads as `rgb:r,g,b` with three finite components
from zero to one. Both formats can be written back. A Polycarp theme takes precedence over theme, palette
and accent. A solid panel stays opaque and other window borders need focused borders enabled.
These conditions preserve the underlying preference. The appearance of a surface also depends on its theme and style.

Only change theme wallpaper on a specific request. When a theme is active this changes the desktop picture
on every display. Turning it off asks the existing wallpaper keeper to restore each saved picture. Readback
confirms the preference. Verify the displays separately because macOS can refuse a picture change.

## Themes

A theme is shape, type and motion. A palette is color. Any theme takes any palette.

- **BaneySpaces**: rounded, translucent and blurred, the system font, a soft shadow, dots for
  workspaces. It is the current macOS look.
- **Omarchy**: blocky. Square corners everywhere, a solid 2 px border (the accent color when
  focused), an opaque fill, no blur and no shadow, a monospace font, workspaces as numbered
  blocks, and fades only, with no scaling or lift. It matches Omarchy's own Hyprland look
  (`rounding = 0`, `border_size = 2`, `gaps_in = 5`).
- **Minimal**: flat and small. Thin borders, an opaque fill, bars for workspaces, short fades.

Token meanings (`themes.json`):

- `radius`: corner radius in points: the dock bar, a tile, a list row, and the "+N" list or
  window strip panel.
- `border`: `role` names a palette role. `opacity` applies to it, or `gradient` gives the
  opacity at the top and at the bottom. `focused_*` is for the current workspace, the selected
  row and the hovered tile.
- `fill`: `material` is the platform's blur (`ultra-thin` is macOS's `.ultraThinMaterial`; use
  the nearest on Windows (Acrylic) and Linux (compositor blur), or none). `tint_role` at
  `tint_opacity` is laid over it, and `opacity` applies to the whole panel. `adjustable` means
  Settings may change the opacity, as macOS does today. A `null` material means an opaque fill
  in `tint_role`.
- `shadow`: blur radius, y offset and opacity of black, or `null` for none.
- Three roles aren't palette entries: `light` is plain white, `dark` is plain black (shadows and
  dimming, in every palette), and `workspace` is the workspace's own tint color (each workspace
  has one).

- `font.family`: a key into `fonts`. Use the first family that is installed.
- `space`: gap between tiles, panel padding, and tile size.
- `indicator`: how a workspace shows in the dock, the bar module and the overview: `dot`,
  `bar` or `number-block` (its number in a square).
- `motion`: durations in ms. `scale_from` and `lift` of 1.0 mean no scaling, and a theme whose
  `scale_from` is 1.0 does not slide the dock in either (a fade only). Under Reduce Motion (or its
  platform equivalent), every duration is 0.

The BaneySpaces theme is exactly what macOS draws today. Its tokens are the shipped values, and
macOS's conformance test holds them, so picking it changes nothing on screen. Where a surface
draws text at several sizes (macOS does: 10.5 to 13 pt), `font.size` is the base size, 12: other
sizes scale by `font.size / 12`, and a theme whose `font.weight` is `regular` draws medium and
semibold text regular (bold stays bold).

On macOS `auto` is a built-in palette over the BaneySpaces defaults: `background` is near-black
(white 0.07), `foreground` and `light` white, `sunken` black, and `accent` is the accent chosen in
Settings (or the system's). Its panels are dark in light mode too, as they have always been.

## Palettes

`palettes.json` holds Omarchy's bundled themes (MIT), mapped to BaneySpaces' roles:
background, surface, sunken, foreground, strong, muted, border, accent, selection, urgent,
working and done. Regenerate it with `scripts/gen-palettes.py`; never edit it by hand.

`auto` means:

- **Omarchy**: the live Omarchy theme. Read `colors.toml` from the current theme (bundled under
  `/usr/share/omarchy/themes`, or your own under `~/.config/omarchy/themes`) with the same role
  mapping, and follow theme changes without a restart.
- **macOS**: the built-in dark palette below, with the accent from Settings.
- **Windows**: the system's light or dark mode and its accent color, over the `baneyspaces`
  defaults.

## Polycarp themes

`polycarp theme set <name>` (the Polycarp command, see `themes/README.md`) writes
`<config>/current/theme.json`. `<config>` is `POLYCARP_CONFIG_DIR` if set and absolute, else
`$XDG_CONFIG_HOME/polycarp` if absolute, else `~/.config/polycarp`; on Windows `%APPDATA%\Polycarp`.
macOS reads `surfaces.spaces` and the top-level `mode` (`auto` follows Dark Mode).

A Mac app opened from Finder or at login does not see variables exported in a shell profile. So
`POLYCARP_CONFIG_DIR` or `XDG_CONFIG_HOME` may be set for `polycarp` in a terminal and missing for
BaneySpaces, and then BaneySpaces reads the default `~/.config/polycarp` while the command wrote somewhere
else. BaneySpaces reads the default path unless the variable reaches it (set it for the app with
`launchctl setenv`, or leave it unset for both). `polycarp theme current` prints `folder:`, the folder the
command writes; BaneySpaces reads `<folder>/current/theme.json`.

The browser extension gets `surfaces.browser` and `mode` of the same file from the new tab host (docs/newtab.md), read by the
rules under Reading for that surface, with one more: the file itself may not be a symbolic link. Spaces' own text pairs
(`Look.textPairs`) are not asked of it. A file that fails is no theme there either.

**Precedence.** While the file holds a valid theme it is the theme in force. It draws every surface
instead of `appearance.theme`, `appearance.palette` and the accent, and it takes the next frame like
any Settings change. It never rewrites those stored values: delete the file (or write one that is
invalid) and the person's own choice is back, as they left it. `baneyspaces set appearance.theme ...`
still stores its value while a Polycarp theme is in force; it draws once the file is gone. The answer says
so: a `note` line, "saved, but not drawn until the Polycarp theme is removed ...".

**Reading.** Strictly, from one file handle: a regular file of at most 256 KB; `schema` 1 (a newer one is refused with a line that says to update the app); colors `#rrggbb`;
numbers in range and really numbers; known enums; font stacks without CSS; and the pairs the UI
draws text on at 4.5:1 in both modes: every pair `polycarp theme` checks (foreground, strong and muted
on background, surface and sunken; foreground and strong on selection; urgent, working, done and
accent on background and surface; `on_accent` on accent; the status colors on sunken at 3:1), and
every text pair Spaces draws (`Look.textPairs`: tooltips, tiles, the overview and the accent badge). Anything else, including a directory, a pipe, a symlink loop
or an unreadable file or folder, means no Polycarp theme and one log line in `trace.log`
(`polycarp theme: ignored ...`, once until the reason changes); the app never fails on it. A missing
file is not a problem and logs nothing (unless a theme was in force: `file removed`).

**Following.** A kqueue watch on the file, `current/` and the config folder (or the nearest folder that exists)
wakes a background queue the moment any of them changes; the queue stats the file, reads a change and applies it on
the main queue. The command renames a temp file into place, so every event re-arms the watch; a watch goes live a moment after it is armed, so when it does it arms again if a folder appeared or went meanwhile (the first set makes `current/`), and otherwise looks once. A burst of events (the
command writes five files) is one or two looks, queued behind the events already in, with no timer. A file that reads bad on an event is looked at again 150 ms later and drops the theme only if it is unchanged and still bad, so an edit in place never flashes your own look mid-write. A stat every 30 s is only a safety net. A file that
changed while it was read is read again on the next event or look, and one whose read failed for now (out of file
handles, an I/O error) is read again after 1 s: the theme in force stays and one line says so. A change of mode
(`chmod`) counts as a change. Budget: `polycarp theme set` to the first frame of an open panel or the top bar in the new theme under 200 ms
(`BANEYSPACES_RENDER_THEME_RELOAD=20 Polycarp --render <folder>` measures it; `PolycarpThemeReloadTests` holds the
watcher to it).

**Mapping.** The look is the `minimal` look (palette colors everywhere, the theme's own widths)
with these values:

| Polycarp | Spaces |
| --- | --- |
| `light` / `dark` colors | the twelve roles, by `mode` (`on_accent` is checked against the accent but not drawn: the badge text is black or white, whichever reads) |
| `radius_large`, `radius`, `radius_small` | bar and panels, tiles and list, rows |
| `border_width` | rest; the focused width is 1.5 times it (0 stays 0); border `border`, focused `accent` |
| `blur` | on or off: above 0 is the platform blur at 0.92 opacity, else an opaque fill |
| `shadow` | opacity of BaneySpaces' own shadow (24 radius, 10 down); 0 is none |
| `density` | gap, padding, tile: compact 6/8/56, regular 8/10/64, spacious 10/12/72 |
| `indicator` | `dot`, `bar`, `number-block` |
| `type.ui`, `size`, `weight` | family (the system font when the stack starts with a system or sans name, the monospace font when it starts with a monospace one, else the first installed name, matched without regard to case as in CSS; when none is installed, the system serif or the monospaced system font if the first generic name in the stack asks for one, so a stack of only `serif` draws the system serif and `Missing Font, monospace` draws monospace); base size is `size` x 0.75 (16 draws 12); `weight` 500 and up draws medium and semibold as asked, below that regular |
| `motion.normal`, `fast` | panel and list in, and out, row hover |
| `motion.scale_from` | dock and list scale; 1.0 means fades only and no lift |
| `motion.reduced` | every duration 0 and no scaling |

No field in `themes.json` for: `radius` and `radius_large` stand in for four radii (there are no
separate list and tile values), `blur` is a switch and not a radius, `type.display` and `type.mono`
(`mono` draws the top bar and the terminal, `display` the idle screen's `theme` style), `type.line_height`, `motion.slow` and `motion.easing` (checked, not used: panels
ease out), and the panel opacity setting (a Polycarp panel is not adjustable).

`baneyspaces doctor` prints `polycarp_theme:` as `none ...` or `in force: <title> (<name>, mode <m>)`.
Settings > Appearance names the theme in force and how to change it.

**Looks** (Settings > Appearance, first group; `docs/looks.md`). A row of the shipped look and the saved ones, each with its
light and dark colors, its name and a check on the one in force. A click picks one and changes nothing; Apply, Save
Current Look, Import, Export and Undo each run one `polycarp look` command off the main thread, one at a time, and show
its own words. One of the person's looks is replaced only after they say so. Import saves and doesn't apply. The group is
absent where the app has no `polycarp` command.

**Desktop picture** (macOS, opt-in: Settings > Appearance > "Theme sets the desktop picture", off by default).
While it is on and a Polycarp theme is in force, every display shows the theme's picture: `surfaces.spaces.wallpaper`
when the theme names one (`solid:<role>`, `gradient:<role>,<role>` top to bottom, or `image:<file>` for a picture that
ships in the app's `Wallpapers` folder), else a gradient from the mode's `background` to `sunken`. The theme reader
ignores the key, so a file with it is a theme to every build. It is set through NSWorkspace's public desktop picture
calls, which set the Space in front, so each Space takes it when you go there. Before covering a picture Polycarp
records it for that display and Space and copies the file to `Application Support/Polycarp/Wallpaper/Kept`; a picture
it can't copy (gone, or a folder of rotating pictures) is never covered. Turn it off or take the theme off and each
Space gets its own picture back as you visit it, from the copy if the original is gone. Off with nothing covered, it
reads nothing. `trace.log` says `theme wallpaper: set on N display(s)`, `your own picture back on N display(s)`, or
`left display <key> alone: <why>`.

A paper (`desktop.paper`, else `paper` in surfaces.json, set with `polycarp-spaces paper set`; docs/surfaces.md) wins
over all of this, with the switch on or off and with or without a theme: the desktop shows the paper, kept and put back
the same way (a picture from `Papers/` is Polycarp's own and is never recorded as the person's). `paper reset` brings
back the theme's picture while the switch is on, else each Space's own.

## Every surface uses the theme

Where the platform has a dock, the dock, its "+N" list and window strip; everywhere, the window switcher (⌘Tab or Alt+Tab), the launcher,
the overview, the workspace indicator (menu bar, Omarchy bar module or tray) and Settings all
take radius, border, fill, font, spacing, indicator and motion from the theme, and color from the
palette. No surface hard-codes a color, radius or duration. The agent cursor and the agent
workspace's tint are the exception: they keep their own colors so agent activity is never
mistaken for yours.

Each platform has a check that fails when a surface ignores the theme: it renders every surface
in all three themes and compares the tokens it used with `themes.json`.

On macOS a source lint backs it (`ThemeLiteralLintTests`): a color or animation duration written
as a literal in `Sources`, outside the theme module and the agent cursor, fails unless
`spec/theme-literals-allow.txt` lists it with a reason. A line there that no longer matches fails
too, so the list only shrinks.

## The icons

Polycarp.app's icon and Polycarp Browser's are drawn by `ThemeIcon` (BaneySpacesCore), one drawing for both: the olive
branch of `brand/mark.svg` (`brand/mark-small.svg` below 48 px) on the rounded square of `brand/icon-macos.svg`.

1. The square and the mark take the first pair of the theme's colors, for the mode in force, that has a contrast of 3:1
   or more: `accent` with `on_accent`, then `surface` with `accent`, then `surface` with `foreground`.
2. With no theme, or no pair that reads, the icon is the brand's own: Cream `#F6F3E8` on Vine green `#59693F`.
3. `ThemeIcon.icns` writes every size an app's `.icns` holds, 16 to 1024 pixels, as PNGs.
4. `scripts/render-icons.sh <folder>` draws the icon for every theme in `themes/`, light and dark, and prints each pair's
   contrast; `BANEYSPACES_RENDER_ICONS=<folder of theme.json> Polycarp --render <out>` is what it runs.

5. Polycarp shows the icon for the theme in force at launch and after every change of theme or Dark Mode
   (`AppIconKeeper`): the Dock at once, as the app's icon image.
6. Polycarp.app's own bundle on disk is never replaced while the app is running. Swapping a running bundle with
   `renamex_np(RENAME_SWAP)` and deleting the replacement directory unlinks the running executable, which causes
   `tccd`'s `proc_pidpath_audittoken()` to fail with `ENOENT` and WindowServer to drop every mouse click and keystroke
   passing through Polycarp's active event taps (`Sender is prohibited from synthesizing events`). The bundle file on
   disk keeps the icon the app shipped with.
7. Finder's custom icon (`NSWorkspace.setIcon`) is never used: its resource fork and Finder info fail `codesign --strict`.
8. `AppIconSwap.replace` works only on non-running bundles: it refuses any bundle with a live process (`"the app is
   running"`), signs a copy on the same disk keeping its identifier, entitlements and designated requirement, checks
   `codesign --verify --deep --strict`, and swaps atomically only when the app is still stopped and unchanged.

9. Polycarp Browser's icon is the same drawing, in the theme's colors outside Dark Mode: the browser carries one icon,
   so a Dark Mode flip alone does not build it again. While a theme is in force Polycarp keeps it in `browser-theme/icon.icns`
   (gone with the theme), and when it changes starts the run the daily update makes, `polycarp browser update --when-quit`,
   which builds it in and signs it with the rest; the build goes in when the browser quits. Only while updates are
   automatic, one run at a time. A change during a run, or while Polycarp installs its own update, is kept (across a
   relaunch too) and gets one more run as soon as it can, so the icon built in is the last one asked for
   (`BrowserUpdate.Rebuild`). With updates off the browser takes the icon at the person's next `polycarp browser update`.

Pinned by `ThemeIconTests`, which reads every file in `themes/`, `BrowserUpdateTests` (rule 9), and `AppIconSwapTests`, which swaps the icon of a signed
temp bundle and checks it with `codesign --strict`.

## Window borders

On macOS, Polycarp can draw a border around the focused window in the theme's `accent`, and
optionally one around every other window in its `border` color. It is off until you turn it on
(Settings > Appearance > Window borders) and holds no watcher, timer or window while off.

- Width is the theme's focused width (`border_width` x 1.5), else its border width, else 2 pt,
  held to 1 to 8 pt. The radius is `radius_large`, so a square theme draws square borders.
- The border sits wholly outside the window, in Polycarp's own click-through windows. Polycarp
  never draws into another app's window and never moves one for a border.
- Only ordinary windows mostly on a display get one: not menus, panels, clear overlays, slivers
  under 50 pt, full-screen windows or Polycarp's own. At most 32 at once.
- While a window moves, its border follows it. The budget is at most one frame behind at 120 Hz,
  measured by `BANEYSPACES_RENDER_BORDER_LAG`. Following the window server's list does not meet it
  yet (median about one frame, p99 several under load), which is one more reason it starts off.

This section is macOS only: on Linux the compositor draws window borders itself (Hyprland's own
border settings).

## The dock switch

`themes.json` keeps `default` a plain bool (`true`) and lists the exceptions under
`default_by_platform`. The Mac app's Workspace Dock was removed on 2026-11-23: there `dock.enabled` is refused with
where its features went. Elsewhere the dock starts on.

With `dock.enabled` false:

- No dock window exists. Nothing reveals at the screen edge, and the "+N" list and window strip
  never open.
- Dragging a window to the bottom edge does nothing special. Dragging to the top still works where
  the platform has it.
- Everything else keeps working: workspace keys, the window switcher, the launcher, the overview,
  the agent workspace and the workspace indicator.
- Turning it back on brings the dock back on the next edge reveal, with no restart.
