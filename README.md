# finsh

> Pronounced **"finish"** — `fin` (fish fin, a nod to Fish shell) + `sh` (shell), with the `i` intentionally dropped.

Fish shell introduced a "what-you-see-is-what-you-get" completion experience — candidates are always visible, and fuzzy matching lets any substring hit the target.
Once you've used it, going back to zsh's plain Tab feels like something's missing.

[ble.sh](https://github.com/akinomyoga/ble.sh) proved that replicating this experience in Bash is possible.
So **finsh** was born — bringing the same completion philosophy to zsh users on macOS.

---

## Three Things finsh Does

### 🔍 Fuzzy Autocomplete

Bypass zsh's strict prefix matching — type `piclaud`, Tab, and get `pi-claude`.
Commands, paths, subcommands, options — all fuzzy-matched from raw candidates at the ZLE layer.

### 💡 History Autosuggestion

As you type, the most recent matching command appears in gray after the cursor.
Press `→` to accept it instantly — exactly like Fish.

### 📂 `j` — Directory Jump

`cd` into any previously visited directory by typing a fragment of any path component.
`j fin` → `cd ~/dev/shell/finsh`. Tab completion shows all matching paths from your history.

---

## Contributing

This is a side project maintained in spare time. Issues and PRs may receive slow responses.

If you hit a bug or need a feature, the recommended workflow is to fork the repo and let an AI agent make the changes for you — the codebase is small enough that this works very well. [pi-agent](https://github.com/mariozechner/pi) with Claude (Sonnet or Opus) works great.

---

## The Core Problem

Solutions like `fzf-tab` rely on zsh's native completion — which already filtered candidates with **exact prefix** matching:
type `piclaud` hoping to match `pi-claude`, and zsh strips everything that doesn't start with `piclaud`,
leaving fzf with an empty list.

finsh collects raw candidates at the **ZLE layer**, bypassing zsh's prefix truncation entirely.

---

## Features

- **Two-phase completion**: first Tab shows the candidate list (show mode); second Tab fills in and cycles through
- **Live re-filtering**: in show mode, keep typing to filter candidates in real time without pressing Tab again
- **Multi-level fuzzy matching**: prefix → substring → head-anchored subsequence
- **History autosuggestion**: shows the matching history suffix in gray; `→` accepts in one keystroke
- **`j` directory jump**: jump to any visited directory by component name; Tab shows matching history paths
- **Path completion**: includes dotfiles, multi-level glob, supports `~` expansion; pending directory `/` suffixes are gray in both finsh and native zsh completion
- **Subcommand / option completion**: prefers zsh-registered completion functions, falls back to parsing `--help` output

---

## Installation

### Manual

```zsh
mkdir -p ~/.zsh/plugins
curl -fsSL https://raw.githubusercontent.com/edhub/finsh/main/finsh.plugin.zsh \
    -o ~/.zsh/plugins/finsh.plugin.zsh
```

Add to `~/.zshrc`:

```zsh
source ~/.zsh/plugins/finsh.plugin.zsh
```

### zinit

Add to `~/.zshrc`:

```zsh
zinit light edhub/finsh
```

### Oh My Zsh

```zsh
git clone https://github.com/edhub/finsh \
    ${ZSH_CUSTOM:-~/.oh-my-zsh/custom}/plugins/finsh
```

Add `finsh` to the `plugins` list in `~/.zshrc`:

```zsh
plugins=(... finsh)
```

---

Requires **zsh ≥ 5.8** (uses `region_highlight` `memo=` tags). The plugin initializes itself automatically: on macOS it adds the Homebrew completion directory to `fpath` and runs `compinit` if needed.

> **Diagnostics**: if subcommand completion isn't working, run `print $_comps[git]`.
> An empty result means Homebrew isn't installed or completion files are missing (`brew install zsh-completions`).

---

## Key Bindings

| Key | Behavior |
|-----|----------|
| `Tab` (1st press) | Fuzzy filter → show candidate list at the bottom (show mode) |
| Continue typing | Re-filter candidates in real time |
| `Tab` (2nd press) | Fill in first candidate, enter cycle mode |
| `Tab` (in cycle mode) | Cycle to the next candidate |
| `Shift+Tab` | Native zsh completion (preserves context-aware behavior) |
| `→` / `Ctrl+F` | Accept history autosuggestion; falls back to forward-char if none |
| `Ctrl+→` / `Option+→` / `Alt+F` | Accept next word of autosuggestion; falls back to forward-word if none |
| Any other key | Accept current candidate, list disappears |

---

## Tab Completion Behavior

### 1st Tab — Show Mode

After pressing Tab, all candidates are shown at the bottom immediately. The command line **stays unchanged** so you can keep typing to filter:

```
❯ brew li
list  link  linkage  livecheck
```

Continue typing `nk`:

```
❯ brew link
link  linkage
```

### 2nd Tab — Fill and Cycle

Press Tab again to fill in the first candidate and enter cycle mode; keep pressing Tab to cycle. Non-path selections are bracketed in the list so it mirrors what is on the command line. Path lists stay unbracketed because selected directories use zsh's native auto-removable `/` suffix, whose completion widget owns the status area while applying it:

```
❯ brew link
[link]  linkage
```

```
❯ brew linkage
link  [linkage]
```

---

## Match Priority

All passes pre-filter by first letter before running. Passes degrade in order; the first hit wins:

| Pass | Name | Example |
|------|------|---------|
| pre | First-letter pre-filter | `pi…` only runs against candidates starting with `p` |
| 1 | Exact prefix | `pi` → `pi-claude` |
| 2a | Substring | `pi` → `papillon` |
| 2b | Head-anchored subsequence | `piclaud` / `pclaud` → `pi-claude` |

---

## Completion Scenarios

| Scenario | Candidate source |
|----------|-----------------|
| First word (command name) | `commands` + visible functions + aliases + builtins |
| First word after `sudo`/`env`/`command`/`VAR=val`/etc. | Same as above (prefix commands, flags, and inline assignments are skipped) |
| Word containing `/` (path) | Directory glob for the matching level (includes dotfiles), filtered by basename; selected directories receive a gray, native auto-removable `/` suffix |
| `--flag=<value>` | Value part completed as path (if contains `/`) or current-dir files |
| `$VAR` / `${VAR` (without `/`) | Environment/shell variable names from `${(k)parameters}` |
| `j <Tab>` | Directory history components from `_FINSH_DIR_HIST` |
| Subcommand/option with registered completion | `zle -C` + `compadd` hook intercepts zsh native completion |
| Subcommand/option without registered completion | Safely parses `$cmd [subcmd…] --help` output (3s timeout; destructive POSIX tools skip to `man`) |
| `--help` yields nothing | Falls back to `man -P cat $cmd` (3s timeout) |
| Argument position with empty word or unmatched non-flag | Current directory files (including dotfiles) |
| None of the above yield results | Falls back to `zle complete-word` (no registered function); silently exits (registered function exists) |

---

## Files

| File | Description |
|------|-------------|
| `finsh.plugin.zsh` | Single implementation file |
| `DESIGN.md` | Architecture, key mechanisms, bug history |
| `AGENTS.md` | Modification traps and syntax pitfalls (for contributors and AI agents) |
| `tests/test-help-parser.zsh` | Parser/filter tests plus completion-routing regressions |

Run tests: `zsh tests/test-help-parser.zsh`

---

## Directory Jump (`j`)

`j` is a lightweight directory jumper powered by your shell history — no database, no background daemon.

Every time you `cd`, finsh records the path. Type `j` + Tab to fuzzy-complete any component from any level:

```
❯ j fin
finsh → ~/dev/shell/finsh    finsh → ~/other/finsh
```

Direct usage (no Tab needed):

```zsh
j finsh      # exact component match → cd ~/dev/shell/finsh
j shell      # match at any depth    → cd ~/dev/shell
j sh/fin     # substring on path     → cd ~/dev/shell/finsh
j            # no args               → cd ~
```

Resolution order: ① completion candidate (component → path) ② direct path ③ exact component at any depth ④ substring on full path.

### Configure jump command names

```zsh
_FINSH_JUMP_CMDS=(j z)   # register both `j` and `z` as jump commands
source ~/.zsh/plugins/finsh.plugin.zsh
```

---

## Configuration

Set these variables in `~/.zshrc` **before** sourcing `finsh.plugin.zsh`:

```zsh
_FINSH_MAX_CANDS=20          # max candidates to display / cycle through (0 = unlimited)
_FINSH_JUMP_CMDS=(j)         # jump command names (default: j)
_FINSH_DIR_HINT_STYLE=fg=250 # native directory `/` suffix highlight style
_FINSH_SUGGEST_STYLE=fg=8    # history autosuggestion highlight style
source ~/.zsh/plugins/finsh.plugin.zsh
```
