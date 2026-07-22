# AGENTS.md — finsh

## Project Overview

A zsh ZLE widget implementing Fish shell-style multi-level fuzzy completion, bypassing zsh's native prefix filtering.

> Architecture & implementation details: [DESIGN.md](DESIGN.md) · Installation & usage: [README.md](README.md)

---

## File Structure

```
finsh/
├── finsh.zsh             # Single implementation file
├── README.md             # Installation, keybindings, completion behaviour
├── DESIGN.md             # Architecture, implementation details, bug history
└── AGENTS.md             # This file
```

Production install path: `~/.zsh/plugins/finsh.zsh`  
Run tests: `zsh tests/test-help-parser.zsh`

---

## Constraints (read before modifying)

Every rule below corresponds to a bug history entry in [DESIGN.md § Bug History](DESIGN.md#bug-history).

### compadd hook → [DESIGN.md § compadd Hook and zle -C](DESIGN.md#compadd-hook-and-zle--c)

- Use `zle -C`, not `zle complete-word` directly — the C layer bypasses the function-level hook
- `_FINSH_POOL` must be `typeset -ga`; `_finsh_capture` must be defined at file top level
- Do **not** call `builtin compadd` from the capture path — triggers "do you wish to see all N possibilities?"; the separate `_finsh_apply_suffix` completion uses ordinary `compadd` with exactly one candidate through its dedicated `zle -C` widget
- Combined flags (e.g. `-qS`): detect arg-taking flag chars with a regex and set `skip_next=1`; otherwise the suffix value (e.g. `=`) enters the candidate pool (Bug 8)

### Path completion → [DESIGN.md § Path Completion](DESIGN.md#path-completion)

- `~` does not expand in double quotes — use `${dir/#\~/$HOME}` (Bug 1)
- Apply `${(Q)xdir}` before globbing so paths previously inserted as `my\ dir` resolve to the real directory (Bug 25)
- Glob qualifiers must include `D` (`*(.DN)`, `*(/DN)`) to match dotfiles (Bug 3)
- Root dir (`xbase=""`): glob as `/*(.DN)` etc. to avoid `//` double slashes (Bug 2)
- Filenames with spaces: `_FINSH_CANDS` stores `${(@q)names}` (shell-quoted for LBUFFER insertion); `_FINSH_SHOW_POOL` stores raw names (for re-filtering); `_FINSH_CANDS_PATH=1` marks path mode; display uses `${(Q)cand}`; pre-redraw refilter re-applies `(q)` when `_FINSH_CANDS_PATH=1` (Bug 22)
- Directory `/` markers are never stored in `_FINSH_CANDS`; `_FINSH_PATH_DIR` supplies the real lookup directory for `-d`
- Selected/unique directories get a native auto-removable slash through `_finsh_suffix` → `_finsh_apply_suffix` → `compadd -U -Q -q -S /`; `_FINSH_SUFFIX_WORD` must contain the full lexical word so `~`, spaces, and `--flag=value` survive
- Auto-removable directory slashes use `zle_highlight`'s `suffix` context; default to the light gray `fg=250` from `_FINSH_DIR_HINT_STYLE` and preserve explicit user `suffix:*` styles and `zle_highlight=(none)`. Remove/replace a suffix style only when `_FINSH_NATIVE_SUFFIX_STYLE_OWNED` reliably proves finsh added that exact style; never infer ownership from values such as `fg=8` or `fg=245`
- The multiline-scroll trigger is changing `POSTDISPLAY`'s row count around a `zle -M` call, not `zle -M` itself: ordinary cycle Tabs may reprint the list because `POSTDISPLAY` stays empty; unique matches skip `zle -M`; never clear unrelated history `POSTDISPLAY` before `zle -M` runs (Bug 28)
- `_finsh_show_candidates` must keep every row **strictly** narrower than `$COLUMNS`: clip each individual candidate and the `(+N more)` hint to at most `COLUMNS - 1` terminal cells, wrap combined rows at `>= cols` (not `> cols`), and put the hint on its own row when it won't fit. Width checks and clipping must use `${(m)#...}` so wide characters count by terminal cells. A full-width row wraps in the terminal while `zle -M` still has one newline for it, so ZLE undercounts the height and overwrites a multiline prompt. Join rows with `(F)`, never `(j:\n:)` (literal `\n`). Before drawing the list, clear a lingering autosuggestion `POSTDISPLAY` and `reset-prompt` so a wrapped suggestion tail leaves no stale rows (Bug 30)
- Do not call `_finsh_show_candidates`/`zle -M` after `_finsh_apply_path_suffix` succeeds in the same outer widget. The nested `_finsh_suffix` completion owns ZLE's status area; redrawing after it corrupts multiline prompts. `_finsh_apply_path_suffix` returns nonzero when no suffix widget ran, so only that path may redraw. Keep path menus unbracketed because directory selections cannot be safely redrawn. Treat `LASTWIDGET=_finsh_suffix` as part of the active completion cycle in both `_finsh_complete` and `_finsh_pre_redraw` (Bug 31)
- A non-empty path basename with no fuzzy match exits silently; never fall back to the full directory pool (`~/sdf<Tab>` must not dump `$HOME`, Bug 29)

### Cycle state → [DESIGN.md § Cycle Mode](DESIGN.md#cycle-mode)

- Cycle condition must verify `LBUFFER == _FINSH_PFX + _FINSH_CANDS[_FINSH_IDX]`; without this, stale state is reused (Bug 9)

### Silent exit vs fallback → [DESIGN.md § Fallback Strategy](DESIGN.md#fallback-strategy)

- Registered fn exists but pool empty → fall back to `--help` first; exit silently only if help also yields nothing
- No registered fn and help yields nothing → `zle complete-word`
- `_arguments`-based fns (e.g. `_hx`) bypass the compadd hook via the `comparguments` C builtin; the `--help` fallback handles this (Bug 15)

### man page parsing → [DESIGN.md § Man Page Parsing](DESIGN.md#man-page-parsing-_finsh_parse_man)

- Final fallback; retrieves text via `man -P cat $cmd | col -bx`; cached under `"man:$cmd"` in `_FINSH_HELP_CACHE`
- `subcmds` state: name must be followed by `" ["` or end-of-line — prevents prose lines from entering the pool
- tmux: commands are in sub-sections, not a top-level `COMMANDS` section — man parsing doesn't work; use `tmux list-commands` instead

### opts-only tool routing → [DESIGN.md § Opts-Only Tool Routing](DESIGN.md#opts-only-tool-routing)

- Subcmds empty but opts non-empty: route to opts pool even if word doesn't start with `-` (Bug 16)
- Prepend `"--"` to word before filtering (`"bu"` → `"--bu"` → matches `--build`); `_FINSH_PFX` is unchanged

### Mid-line completion → `_FINSH_RBUF`

- No early-exit for `CURSOR != ${#BUFFER}`; cursor can be anywhere
- Every fill site must set **both** `LBUFFER` and `RBUFFER="$_FINSH_RBUF"`

### `--flag=<value>` completion

- Detect `--*=*` pattern before general argument completion
- Split on first `=`: prefix = `"${prefix}${flag}="`, word = value part after `=`
- Route to `_finsh_try_path` if value contains `/`, else `_finsh_try_curdir`

### `$VAR` environment variable completion

- Detect `\$*` pattern; strip `$` or `${` to get the variable name prefix
- Pool from `${(k)parameters}` (all shell parameters including env vars)
- `_FINSH_PFX` includes the `$` or `${` so the variable name is correctly inserted

### Prefix command skipping (sudo, env, command, etc.)

- `_finsh_complete` and `_finsh_collect_subcmd_pool` must both use `_finsh_resolve_segment`; do not duplicate command-position parsing
- The resolver skips known prefix commands: `sudo`, `command`, `exec`, `noglob`, `nocorrect`, `nice`, `ionice`, `strace`, `ltrace`, `time`, `doas`, `pkexec`, `env`
- `env`: additionally skips `VAR=val` pairs to find the real command
- After a prefix command, the current word is treated as a command name (not an argument)

### `--help` / man page timeout

- Both `--help` execution and `man -P cat` use a 3-second timeout
- Uses `timeout` if available (Linux), falls back to `perl -e 'alarm 3; exec @ARGV'` (macOS)
- Preserve the complete argv prefix when appending `--help`; never drop an option while retaining its value (`cmd --profile prod` must not become `cmd prod`)
- Apply `${(@Q)words}` before direct execution to remove lexical shell quoting
- Prevents poorly-written commands from freezing the shell

### `zle -M` message starting with `-`

- `zle -M "msg"` with a message starting with `-` causes `bad option` — always write `zle -M -- "msg"` (Bug 17)

### History autosuggestion → [DESIGN.md § History Autosuggestion](DESIGN.md#history-autosuggestion)

- Wrap `accept-line`, not `zle-line-finish` — the latter fires too late (Bug 14)
- Set `_FINSH_SUGGESTION_NEEDLE="$LBUFFER"` (not `""`) after clearing, to prevent pre-redraw from re-searching (Bug 14)
- History cache invalidation must check `HISTCMD`, not only `$#history`; the count stops changing at `HISTSIZE` (Bug 26)
- `_finsh_accept_line` sets `_FINSH_HIST_EVENT=-1` so the next search rebuilds the event list
- Use `zle -A accept-line _finsh_orig_accept_line` **before** defining the wrapper, then call `zle _finsh_orig_accept_line` (not `zle .accept-line`); `.accept-line` hard-codes the built-in and skips every other plugin's wrapper, breaking the chain when load order varies
- Word-level accept (`_finsh_autosuggest_accept_word`): extracts next word (leading spaces + non-spaces) from `POSTDISPLAY`, appends to `LBUFFER`, updates `POSTDISPLAY` with remainder; falls back to `forward-word` when no suggestion is shown

### `j` directory history completion

- Candidate format: `"component → /full/path"` — `→` avoids glob expansion when the candidate sits in LBUFFER (not `[`/`]`)
- Pool-building variables (`_jparts`, `_ji`, `_jpath`) must be declared **outside** the outer loop (Bug 12)
- `_finsh_jump`: search for `→` at **any** argument position (not hardcoded `$# == 3`); join all args after `→` with spaces to reconstruct paths containing spaces

### Syntax pitfalls

- First word of a string: `${${(Az)prefix}[1]}` — **not** `${(z)prefix}[1]` (yields first character, Bug 6)
- History keys in order: `${(Onk)history}` — **not** `"${(@On)${(k)history}}"` (single-element, Bug 13)
- `local`/`typeset` inside a loop body prints its initialisation value on every iteration — declare outside the loop (Bug 12)
- `${(b)str}` escapes glob metacharacters only — ERE-only chars (`.`, `+`, `(`, `)`, `{`, `}`, `|`, `^`, `$`) are not escaped; use `_finsh_re_escape` (result in `_FINSH_RE_ESCAPED`) for `=~` patterns with dynamic content
- `}` in `${var//pat/rep}` replacement closes the outer expansion — use `\}` for a literal `}`: `"${s//\}/\\\}}"` (`\\\}` = one `\\` + `\}`)
- Strip word from LBUFFER with `"${lbuf[1,-${#word}-1]}"` (index-based) — **not** `"${lbuf%${word}}"` (glob chars break it) and **not** `"${lbuf%${(b)word}}"` (`(b)` inserts a literal `\` which `%` treats as part of the pattern, not an escape, Bug 21)

### `_finsh_filter` → [DESIGN.md § Matching Priority](DESIGN.md#matching-priority)

- First-letter pre-filter must not be removed (Bug 10)
- Use `${(b)word}` to escape glob metacharacters in pattern matching inside the filter

---

## Prerequisites

```zsh
source ~/.zsh/plugins/finsh.zsh
```

The script handles `fpath` and `compinit` automatically. If ordering with other plugins requires manual initialisation:

```zsh
fpath=(/opt/homebrew/share/zsh/site-functions $fpath)
autoload -Uz compinit
compinit -d ~/.zcompdump
source ~/.zsh/plugins/finsh.zsh
```
