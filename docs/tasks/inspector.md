---
description: "The inspector: the selected task's checkout and Kibana, its links (PR and issue) and its agents."
---

# The inspector

The inspector, on the right of the Tasks view, shows the selected task's surroundings.

![The inspector: the task's status, checkout and Kibana, its PR and issue, and its two agents](../images/shots/tasks/inspector.png)

- **Task**: its status, its checkout (the worktree, or `~/www/kibana`), the branch, whether Kibana runs and on which
  port, its epic and its note. Then what its Claude agents have cost: the estimated dollars and the tokens sent and
  received. See [What a task costs](#what-a-task-costs).
- **Links**: the task's PR, then its issue. The PR shows its checks bar, its review state, its
  [state](../github/pr-overlay.md#the-state-of-a-pr), and the first green rule holding it back. A merged or closed PR
  keeps its checks as they finished and says it is done. The issue shows its title and whether it is open.
- **Agents**: each agent tab with its state and what it is doing. Under each, the latest states it reported, newest
  first. A turn's working steps show while it runs and fold away once it ends, leaving how it ended.

## What a task costs

Every time a Claude agent of the task ends a turn, Heed counts the tokens in its conversation, including its
subagents and the keep-warm pings. Heed writes the total into the task's note as `cost_usd`, `tokens_in` and
`tokens_out`, at most once a minute, so the note keeps it after a restart. A conversation counts from its start, but
only once it ends a turn in Heed: a task whose agents never run again has no figure.

The dollars are an estimate from Anthropic's list prices, per model. Hover over the line to see the split by model. A
model Heed has no price for counts its tokens but no dollars, and the line says so. Set or correct the prices in the
[`[prices]` section](../configuration/reference.md) of `config.toml`.

## Links

**Click a link** to open it here: the PR in the [PR overlay](../github/pr-overlay.md), the issue in the
[reader](../github/reading.md). **⌘-click** opens its GitHub page as a [web page](web-pages.md) in a new tab. `go`
opens the PR's GitHub page in [the PR panel](../github/pr-page.md).

A task's PR and issue are set by the agent: its `gh pr create` sets the PR, and `heed pr add <url>` or
`heed issue add <url>` set either by hand. See [A task's PR](../github/task-prs.md).

With no PR and no issue yet, the inspector says what comes next. A pushed branch offers **Open a PR on GitHub**, the
compare page for the branch, as a page in a new tab.

### Opening them as web pages

Each opens as a [web page](web-pages.md) in a new tab of the task.

| Key | |
|---|---|
| `gB` | One link opens it. Several open a picker: `1`–`9` opens one, `j` `k` `↩` too, `a` opens all, `⎋` closes. None opens the repo. |
| `gR` | Kibana on GitHub |

![gB on a task with a PR and an issue](../images/shots/tasks/links-picker.png)

In the other views `gB` opens the item under the cursor and `gR` its repo, in Kibana main.

`zi` collapses and expands the inspector. It also gives way first when the window is narrow.
