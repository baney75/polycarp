# Launcher rules

What the launcher finds for what you type, and in what order. The macOS app's implementation is the
`LauncherMatch` module (`Sources/LauncherMatch/LauncherMatch.swift`), which prepares Unicode names with Foundation.
Apple silicon releases link the Blood one-edit matcher in `launcher-blood/launcher`. From `spaces/`, run
`scripts/build-launcher.sh && POLYCARP_LAUNCHER_BLOOD=1 swift test --filter LauncherMatchTests` on Apple silicon.
The script verifies the compiler archive and builds into `.build/launcher`. Intel and plain
`swift test` use the Swift implementation of the same rule and run the same parity tests. Another platform either builds that module or ports it to these rules, then
passes the same ranking table (`Tests/LauncherMatchTests/RankingTableTests.swift`): every query
there must put its listed entry first.

Terms. **Entry**: one thing the launcher can find from memory: an app, a window (or tab or
terminal), a command, a workspace or a menu. **Name**: a string an entry answers to; an entry can
have several, each with a **cost** taken off its score. **Query**: what was typed. **Word** (of a
query): a run of non-space characters.

## Matching

### R-L1 Letters in order
A query word matches a name when each of its letters appears in the name in the same order, not
necessarily together ("sfr" matches "Safari"). Every query word must match the name, each on its
own and in any order ("set sys" matches "System Settings"). An empty query matches every entry with
score 0.

### R-L2 Case and accents never matter
Both sides are folded before matching: lowercase, accents dropped ("CAFÉ" matches "café notes").
Folding happens per character; ASCII needs no library call.

### R-L3 One typo in a long word
A query word of 4 letters or more that does not match by R-L1 still matches when it is at most one
edit from the start of some word of the name, counting a letter changed, added, dropped, or two
neighbors swapped (optimal string alignment distance 1 against a prefix of that word, the prefix
1 shorter to 1 longer than the query word). "safaru", "chorme", "slakc", "termimal" match.
Words of 3 letters or fewer are never forgiven.

## Scoring

Higher is better. These numbers are the contract; a port must use them as written.

### R-L4 A letter's bonus
Each letter of a name gets a bonus from the character before it:

| Before it | Bonus |
| --- | --- |
| Start of the name, or whitespace | 10 |
| A delimiter: `/ - _ . : , ; \| \ + &` | 9 |
| Any other non-letter, non-digit | 8 |
| lowercase then Uppercase, or a letter then a digit, or a digit then a letter | 7 |
| anything else | 0 |

A non-word character (whitespace, delimiter, symbol) itself has bonus 8. A word starts at each letter
or digit whose bonus is 7 or more; typos (R-L3) compare against these word starts.

### R-L5 A query word's score
The best placement of the word's letters in the name, found by dynamic programming over every
placement (not the first one found):

- Each matched letter scores 16 plus a bonus.
- The first matched letter's bonus counts twice, minus `min(position, 16) / 4` (integer division),
  so a match that starts later scores a little less.
- A letter right after the previous matched letter is in a run. Its bonus is the larger of its own
  bonus and the bonus of the letter that started the run, and at least 4.
- A letter after a gap gets its own bonus, and the gap costs 3 for its first skipped character
  plus 1 for each more.
- A word matched only by a typo (R-L3) scores `16 × (letters − 1) − 8`.

### R-L6 A name's score
The sum of its query words' scores, plus 40 when the whole folded name equals the folded query
(words joined by single spaces), minus `min(name length, 40) / 2`, so of two names matched alike the
shorter wins.

### R-L7 An entry's score
The best of its names' scores, each less that name's cost, plus the entry's boost (R-L10) when the
query is not empty.

### R-L8 Entries and their names

| Kind | Names (cost) |
| --- | --- |
| App | its display name (0) |
| Window | its title (0); app name, a space, then the title (0); its detail line, such as a path (20) |
| Command | its title (0) |
| Workspace n | "Workspace n" (0); "n" (0); each app with a window on it (25) |
| Menu | its title (0) |

### R-L9 Order
Highest score first. Ties go by kind (app, window, workspace, command, menu, the order of the
launcher's sections), then by the order the entries were added.

### R-L10 Boost
A platform may add a boost per entry (what you pick often). It applies only once something is typed;
with an empty query the launcher shows its own fixed list.

## Showing results

### R-L11 Top Hit
With something typed, the launcher's first row is the best entry by R-L9 across every kind,
under the section "Top Hit", and Return runs it, unless R-L14 puts a typed website first. The other sections follow in their usual order, each
ranked by R-L9 and without the Top Hit row.

### R-L14 A typed website
A query that is one web address (a host with a dot and a web ending, such as `x.com`, `claude.ai` or
`x.com/home`, with no spaces) gets one row, "Open <query>", that opens it in a new tab of the main
(default) browser and names that browser. When the ending is only a web ending, the row comes first,
ahead of the Top Hit. When the ending is also a file type (`notes.md`, `Xcode.app`, `install.sh`), apps
and files come first and the row sits just above the web searches. Search the Web offers the row too.

### R-L12 From memory, every keystroke
Apps, windows, commands, workspaces and menus are found from names prepared ahead (folded, bonuses
worked out) whenever the list changes, never per keystroke. The budget for scoring is 8 ms at p90 for
200 queries against 2,000 entries, built optimized as it ships (`LatencyTests`).

### R-L13 Timing, without the query
Each keystroke logs `launcher key->paint=<ms> results=<n>` to `timing.log`: from the key event to the
end of the frame that draws its list, and the number of rows. The query text, titles and names are
never logged.

### R-L15 Find a workspace by its contents
In the main launcher, a leading `ws` followed by whitespace searches only workspaces. The
Workspaces menu uses the same search without needing the prefix. An empty search lists every
workspace in number order. A workspace number alone or after "Workspace" picks just that
workspace, even if another app or window has the same number in its name.

Match the remaining words against each workspace's name, each app on it, each window title
and each app paired with its own window title, using R-L1 through R-L6. Show each matching
workspace once, best score first with ties by workspace number. If a window title wins,
show its app and title. An app match shows one of its titles and a count of other windows
when available. Otherwise list the distinct apps or "Empty". Use the last window scan
without asking apps for titles as the person types. Return switches to the workspace.

### Settings and late results on Mac

Type `settings` followed by a pane name or a prefix, such as `settings perm`, to
put matching panes first. Terms like `setup`, `accessibility`, `web agent` and
`theme` also find panes among other results. Opening a pane changes no setting.
The web agent chooser opens Launcher settings. An ordinary open still guides a
new user to Permissions or General. In Install, changing the search immediately
retires the old App Store rows, even when a previous query repeats.
