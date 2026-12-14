---
description: Every command and its default keys. Generated from the code.
---

# Key reference

Every command Heed has, with its default keys. Keys in parentheses apply in that mode or view only. Any
command can also be run by name on the command line (`:`), and any key changed in `config.toml`; see
[Customizing keys](customizing.md).

This page is generated from the code (`mise run shots`).

## Move & tasks

| Command | Keys | Does |
|---|---|---|
| `row.next` | `j`, `<Down>`, `j` (VISUAL) | next task / row |
| `row.prev` | `k`, `<Up>`, `k` (VISUAL) | previous task / row |
| `row.first` | `gg`, `gg` (VISUAL) | first task / row |
| `row.last` | `G`, `G` (VISUAL) | last task / row |
| `row.halfpage.down` | `<C-d>` | half a page down (ten rows) |
| `row.halfpage.up` | `<C-u>` | half a page up (ten rows) |
| `group.next` | `}` | first row of the next group (open sidebar section, repo) |
| `group.prev` | `{` | first row of this group, or of the one before |
| `section.toggle` `[pinned|scratch|todo|in progress|blocked|review|done|dropped]` | `za` | collapse / expand a sidebar section: the cursor's, or one by name |
| `task.filter` | `/` | filter the current view (typed in the status bar) |
| `task.tags` `[tag...|clear]` | `t` (tasks) | filter tasks by Obsidian tags (all selected must match; no args opens picker, clear resets) |
| `filter.clear` |  | clear the current view's filter |
| `task.next` | `<D-}>`, `<D-}>` (INSERT) | next task in the sidebar, also while you type (you keep typing in its terminal) |
| `task.prev` | `<D-{>`, `<D-{>` (INSERT) | previous task in the sidebar, also while you type |
| `task.attention` | `ga` | next task needing you |
| `task.pin` | `m` | pin / unpin task (in its note) |
| `task.back` | `''` | back to previous task |
| `task.open` `<words>` |  | go to the task matching these words; a To Do one becomes In Progress |
| `pin.jump` `<1-9>` | `'1`, `'2`, `'3`, `'4`, `'5`, `'6`, `'7`, `'8`, `'9` | jump to pinned task |
| `cache.keepWarm` `[on|off]` |  | keep cache warm: ping the task's agent before its prompt cache expires, until [keepwarm] until (toggle) |
| `scratch.new` `[directory]` | `o`, `<D-n>`, `<D-n>` (INSERT) | new scratch conversation: no title, no note |
| `task.promote` `[title]` |  | promote scratch conversation into a task note in place |
| `scratch.close` |  | close scratch conversation (no note left behind) |
| `task.new` `[title]` | `O` | new task: only a title |
| `task.status` `<done|blocked|in progress|review|todo|dropped>` | `dd`, `db`, `di`, `dr` | set the task's status in its note (done and dropped close its terminals) |
| `task.worktree` | `W` | add a worktree: the agent updates the note, then the worktree, bootstrap and a new agent (again: stop waiting) |
| `task.review` `<number>` |  | review a PR: task, worktree, bootstrap, Kibana, agent; again: next round |
| `tasks.refresh` | `r` (tasks) | read every task from pk again |
| `kibana.run` | `K` | run Kibana for this task in a new tab (pk kbn) |
| `resume` |  | pick up where you left off: the agents to resume, as on launch |

## Panes & tabs

| Command | Keys | Does |
|---|---|---|
| `pane.left` | `h`, `<C-w>h` | focus pane left |
| `pane.right` | `l`, `<C-w>l` | focus pane right |
| `pane.up` | `<C-w>k` | focus pane above |
| `pane.down` | `<C-w>j` | focus pane below |
| `pane.split.right` | `<D-d>`, `<C-w>v`, `<D-d>` (INSERT) | new pane on the right, with a shell |
| `pane.split.below` | `<D-D>`, `<C-w>s`, `<D-D>` (INSERT) | new pane below, with a shell |
| `pane.zoom` | `<C-w>z` | zoom pane: it fills the task's area |
| `pane.close` | `<C-w>q` | close the pane: its tabs join the pane beside it |
| `tab.close` | `<D-w>` (INSERT) | close the tab |
| `tab.next` | `gt`, `<C-Tab>`, `<C-Tab>` (INSERT) | next tab in this pane |
| `tab.prev` | `gT`, `<C-S-Tab>`, `<C-S-Tab>` (INSERT) | previous tab in this pane |
| `tab.new` | `gn` | new tab with a shell, in this pane |
| `tab.open` | `<D-t>`, `<D-t>` (INSERT) | new tab in this pane: pick a terminal or a web page |
| `tab.agent` | `gc` | the task's agent: its tab, else the agent closed last (resumed), else a new one |
| `tab.go` `<n>` |  | go to tab n of this pane |
| `tab.diff` | `gd` | the task's Diff tab: its changes file by file, opened in its work pane |
| `tab.files` `[path[:line]]` |  | the task's Files tab; with a path, that file (at :line) |
| `files.pick` `[words]` | `gf`, `p` (files) | find a file of the task by name and open it in its Files tab |
| `note.pick` `[words]` | `gN` | pick a note from the vault and open it in a tab (gN) |
| `note.obsidian` | `e` (note) | note tab: open the note in Obsidian |
| `note.copy` | `y` (note) | note tab: copy the note's absolute path |
| `note.reload` | `r` (note) | note tab: read the note again |
| `note.scroll.down` | `<C-d>` (note) | note tab: scroll half a page down |
| `note.scroll.up` | `<C-u>` (note) | note tab: scroll half a page up |
| `note.line.down` | `j` (note), `<Down>` (note) | note tab: scroll a few lines down |
| `note.line.up` | `k` (note), `<Up>` (note) | note tab: scroll a few lines up |
| `note.scroll.top` | `gg` (note) | note tab: scroll to the top |
| `note.scroll.bottom` | `G` (note) | note tab: scroll to the bottom |
| `viewer.open` | `e` (viewer) | viewer tab: open the file in its macOS app (Preview for an image) |
| `viewer.copy` | `y` (viewer) | viewer tab: copy the file's absolute path |
| `viewer.reload` | `r` (viewer) | viewer tab: read the file again |
| `browser.new` `[url]` |  | new tab in this pane with a web page (no address: type one) |
| `browser.back` | `<D-[>` (browser) | web page: back |
| `browser.forward` | `<D-]>` (browser) | web page: forward |
| `browser.reload` | `<D-r>` (browser) | web page: reload, or stop loading |
| `browser.location` | `<D-l>` (browser) | web page: type an address |
| `browser.zoom.in` | `<D-=>` (browser), `<D-+>` (browser) | web page: zoom in |
| `browser.zoom.out` | `<D-->` (browser) | web page: zoom out |
| `browser.zoom.reset` |  | web page: actual size |
| `browser.external` |  | web page: open it in your default browser |

## Views & overlays

| Command | Keys | Does |
|---|---|---|
| `view` `<tasks|inbox|issues|prs>` |  | switch view |
| `view.tasks` | `gs` | tasks |
| `view.inbox` | `gm` | inbox |
| `view.issues` | `gi` | issues |
| `view.prs` | `gp` | pull requests |
| `overlay.pr` |  | the task's PR read in Heed: open threads, failing checks, green rules (toggle) |
| `overlay.item` | `go` | open the PR or issue under the cursor; in Tasks, the task's PR page in the panel (toggle) |
| `pr.page` |  | the task's PR as GitHub shows it, in a panel over the task (toggle) |
| `overlay.help` | `?`, `<D-/>`, `?` (VISUAL), `<D-/>` (VISUAL), `<D-/>` (INSERT), `<D-/>` (COMMAND) | keys & states |
| `overlay.close` | `<Esc>`, `<Esc>` (issue), `<Esc>` (pr) | close overlay |
| `pr.task` | `gS` | jump from a PR to its task |
| `jump.back` | `<C-o>` | back |
| `open.browser` | `gB` | open as a web page in a tab: the item under the cursor; in Tasks its PR or issue (a picker when there are both, Kibana when there are none) |
| `open.repo` | `gR` | open the repo under the cursor on GitHub, as a web page in a tab |
| `links.pick` |  | pick the task's PR or issue to open in the browser |
| `open.reader` | `<CR>` | read inbox item, issue or PR |
| `inspector.toggle` | `zi` | collapse / expand the inspector |
| `sidebar.toggle` | `zs` | collapse / expand the tasks sidebar |
| `theme.toggle` `[light|dark]` | `zt` | light / dark theme: the other one, or the one named (window, terminals, pages) |
| `config.edit` |  | open config.toml in $EDITOR |
| `agents.stop` |  | stop every agent and shell in every pane (with [sessions] persist = "zmx") |
| `tools.detect` |  | find git and gh again (login shell PATH, usual places, [tools]) |
| `app.quit` |  | quit Heed |
| `settings.open` `[section]` | `<D-,>` | open Settings, on a section (general, agents, keys) |
| `app.activate` |  | bring Heed's window to the front, as the global shortcut does |
| `welcome` |  | show the getting-started checks again |

## Modes

| Command | Keys | Does |
|---|---|---|
| `mode.normal` | `<Esc>` (VISUAL), `<C-\\>` (INSERT), `<S-Esc>` (INSERT), `<Esc>` (COMMAND) | back to NORMAL |
| `mode.insert` | `i` | INSERT into the focused pane |
| `mode.visual` | `v`, `V` | VISUAL: select, then act |
| `mode.command` | `:` | COMMAND line |
| `mode.hint` | `f` | HINT: jump to anything |
| `hint.insert` | `F` | jump and enter INSERT |
| `command.submit` | `<CR>` (COMMAND) | run the command line |
| `command.complete` | `<Tab>` (COMMAND) | complete |

## Selection

| Command | Keys | Does |
|---|---|---|
| `select.toggle` | `<Space>` (VISUAL), `<Space>` (inbox), `<Space>` (issues), `<Space>` (prs) | toggle row |
| `github.sync` | `r` (inbox), `r` (issues), `r` (pr), `r` (prs) | sync GitHub now |
| `items.start` | `s` (VISUAL), `s` (inbox), `s` (issue), `s` (issues) | start one task from the picked items |
| `items.read` | `x` (VISUAL), `x` (inbox) | mark read |
| `items.filter` | `t` (inbox), `t` (issues) | cycle the filter chips |
| `issues.repo.next` | `<Tab>` (issues) | next repo in the Issues repo column |
| `issues.repo.prev` | `<S-Tab>` (issues) | previous repo in the Issues repo column |
| `issues.repo` `[name]` |  | show one repo's issues (no name: every repo) |
| `pr.start` | `S` (pr) | start a new task from this PR |
| `diff.hunk.next` | `n` (diff) | Diff tab: next hunk (past the last, the next file's first) |
| `diff.hunk.prev` | `N` (diff) | Diff tab: previous hunk |
| `diff.file.next` | `]f` (diff), `j` (diff), `<Down>` (diff) | Diff tab: next file |
| `diff.file.prev` | `[f` (diff), `k` (diff), `<Up>` (diff) | Diff tab: previous file |
| `diff.page.down` | `<C-d>` (diff) | Diff tab: scroll half a page down |
| `diff.page.up` | `<C-u>` (diff) | Diff tab: scroll half a page up |
| `diff.scope.next` | `<Tab>` (diff) | Diff tab: next scope (uncommitted, all, committed, staged, unstaged) |
| `diff.scope.prev` | `<S-Tab>` (diff) | Diff tab: previous scope |
| `diff.commit` | `c` (diff) | Diff tab: show one commit (cycles, newest first) |
| `diff.base` `[branch|auto]` | `b` (diff) | Diff tab: pick the base branch for All / Committed (no arg opens picker, auto resets) |
| `diff.split` | `t` (diff) | Diff tab: side by side / unified |
| `diff.reviewed.toggle` | `x` (diff) | Diff tab: mark the current file reviewed / unreviewed (jumps to next unreviewed) |
| `diff.tests.toggle` | `T` (diff) | Diff tab: hide / show test files |
| `diff.reviewed.hide` | `H` (diff) | Diff tab: hide / show reviewed files |
| `diff.reviewed.folder` `<path>` |  | Diff tab: mark every file in a folder reviewed (or unmark when all are) |
| `diff.reviewed.clear` |  | Diff tab: clear all reviewed marks for this task |
| `diff.ask` | `a` (diff) | Diff tab: ask the agent about this line (typed into its pane, unsent) |
| `diff.copy` | `y` (diff) | Diff tab: copy path:line |
| `diff.edit` | `e` (diff) | Diff tab: open the file in the Files tab, at that line |
| `diff.refresh` | `r` (diff) | Diff tab: read the diff again |
| `files.down` | `j` (files), `<Down>` (files) | Files tab: next row of the tree or the results |
| `files.up` | `k` (files), `<Up>` (files) | Files tab: previous row of the tree or the results |
| `files.open` | `l` (files), `<CR>` (files) | Files tab: open the file or match, or unfold the folder |
| `files.fold` | `h` (files) | Files tab: fold the folder, or go up to the one you are in |
| `files.page.down` | `<C-d>` (files) | Files tab: scroll the file half a page down |
| `files.page.up` | `<C-u>` (files) | Files tab: scroll the file half a page up |
| `files.top` | `gg` (files) | Files tab: the top of the file |
| `files.bottom` | `G` (files) | Files tab: the end of the file |
| `files.search` | `/` (files) | Files tab: find in files (type the words; ripgrep, literal) |
| `files.mode` | `<Tab>` (files) | Files tab: switch the left side between the tree and the search results |
| `files.match.next` | `n` (files) | Files tab: next search match, across files |
| `files.match.prev` | `N` (files) | Files tab: previous search match |
| `files.ask` | `a` (files) | Files tab: ask the agent about this line (typed into its pane, unsent) |
| `files.copy` | `y` (files) | Files tab: copy path:line |
| `files.refresh` | `r` (files) | Files tab: read the file list and the file again |
