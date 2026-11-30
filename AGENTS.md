# AGENTS.md — finsh

## Project Overview

A zsh ZLE widget implementing Fish shell-style multi-level fuzzy completion, bypassing zsh's native prefix filtering.

> Architecture & implementation details: [DESIGN.md](DESIGN.md) · Installation & usage: [README.md](README.md)

---

## File Structure

```
finsh/
├── finsh.plugin.zsh      # Single implementation file
├── tests/
│   └── test-help-parser.zsh  # Unit & regression test suite
├── README.md             # Installation, keybindings, completion behaviour
├── DESIGN.md             # Architecture, implementation details, bug history
└── AGENTS.md             # This file
```

Production install path: `~/.zsh/plugins/finsh.plugin.zsh`  
Run tests: `zsh tests/test-help-parser.zsh` (loads the plugin via `_FINSH_LIB_ONLY=1 source finsh.plugin.zsh`; never duplicate function lists with `awk`)

---

## Constraints (read before modifying)

Every rule below corresponds to a bug history entry in [DESIGN.md § Bug History](DESIGN.md#bug-history).

### compadd hook → [DESIGN.md § compadd Hook and zle -C](DESIGN.md#compadd-hook-and-zle--c)

- Use `zle -C`, not `zle complete-word` directly — the C layer bypasses the function-level hook
- `_FINSH_POOL` must be `typeset -ga`; `_finsh_capture` must be defined at file top level
- Do **not** call `builtin compadd` from the capture path — triggers "do you wish to see all N possibilities?"; the separate `_finsh_apply_suffix` completion uses ordinary `compadd` with exactly one candidate through its dedicated `zle -C` widget
- `_finsh_compadd_hook` must parse flags per `compadd` semantics: `-O`/`-D`/`-A` anywhere in a flag cluster skip the call; `-a`/`-k` are boolean switches affecting all positional args (including across `--` and multiple array/hash names, using `${(@P)...}` and `${(@kP)...}`); arg-taking flag chars (`PSpsWdJVXxrRMFtoEIi`) only set `skip_next=1` when at the end of the flag token (inline values like `-S/` or `-qS=` must not swallow the next argument); locals use `_fc_` prefix to avoid dynamic-scope shadowing (Bugs 8, 35)

### Path completion → [DESIGN.md § Path Completion](DESIGN.md#path-completion)

- `~` does not expand in double quotes, and `${dir/#\~/$HOME}` corrupts `~otheruser` — use `_finsh_expand_tilde` (`~` or `~/*` only) (Bug 1)
- Apply `${(Q)xdir}` before globbing so paths previously inserted as `my\ dir` resolve to the real directory (Bug 25)
- Glob qualifiers must include `D` (`*(DN)`) to match dotfiles, files, directories, and symlinks in one pass (Bug 3)
- Root dir (`xbase=""`): glob as `/*(DN)` to avoid `//` double slashes (Bug 2)
- Filenames with spaces: `_FINSH_CANDS` stores `${(@q)names}` (shell-quoted for LBUFFER insertion); `_FINSH_SHOW_POOL` stores raw names (for re-filtering); `_FINSH_CANDS_PATH=1` marks path mode; display uses `${(Q)cand}` ONLY when `_FINSH_CANDS_PATH=1`; pre-redraw refilter unquotes `_sm_cur_word` when `_FINSH_CANDS_PATH=1` before matching and re-applies `(q)` (Bug 22)
- Directory `/` markers are never stored in `_FINSH_CANDS`; `_FINSH_PATH_DIR` supplies the real lookup directory for `-d`
- Selected/unique directories get a native auto-removable slash through `_finsh_suffix` → `_finsh_apply_suffix` → `compadd -U -Q -q -S /`; `_FINSH_SUFFIX_WORD` must contain the full lexical word so `~`, spaces, and `--flag=value` survive
- Auto-removable directory slashes use `zle_highlight`'s `suffix` context; default to the light gray `fg=250` from `_FINSH_DIR_HINT_STYLE` and preserve explicit user `suffix:*` styles and `zle_highlight=(none)`. Remove/replace a suffix style only when `_FINSH_NATIVE_SUFFIX_STYLE_OWNED` reliably proves finsh added that exact style; never infer ownership from values such as `fg=8` or `fg=245`. Never apply `(b)` inside `${zle_highlight:#...}` under `NO_GLOB_SUBST`
- The multiline-scroll trigger is changing `POSTDISPLAY`'s row count around a `zle -M` call, not `zle -M` itself: before drawing a new `zle -M` menu in `_finsh_complete`, clear any lingering autosuggestion `POSTDISPLAY` and run `zle reset-prompt` so a wrapped suggestion tail leaves no stale rows; ordinary cycle Tabs may reprint the list while `POSTDISPLAY` stays empty; unique matches skip `zle -M` (and leave history `POSTDISPLAY` to pre-redraw) (Bugs 28, 30)
- `_finsh_show_candidates` must keep every row **strictly** narrower than `$COLUMNS`: clip each individual candidate and the `(+N more)` hint to at most `COLUMNS - 1` terminal cells, wrap combined rows at `>= cols` (not `> cols`), and put the hint on its own row when it won't fit. Width checks and clipping must use `${(m)#...}` so wide characters count by terminal cells. A full-width row wraps in the terminal while `zle -M` still has one newline for it, so ZLE undercounts the height and overwrites a multiline prompt. Join rows with `(F)`, never `(j:\n:)` (literal `\n`) (Bug 30)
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

- Detect `\$*` **and** `!= */*` so `$HOME/foo/bar<Tab>` routes to path completion instead of `$VAR` (Bug 37)
- Strip `$` or `${` to get the variable name prefix; pool from `${(k)parameters}`
- `_FINSH_PFX` includes the `$` or `${` so the variable name is correctly inserted

### Prefix command skipping (sudo, env, command, etc.)

- `_finsh_complete` and `_finsh_collect_subcmd_pool` must both use `_finsh_resolve_segment`; do not duplicate command-position parsing
- The resolver splits on `&&`, `||`, `;`, `|`, `|&`, `&`, `(`, skips leading inline `VAR=val` assignments, skips known prefix commands (`sudo`, `command`, `exec`, `noglob`, `nocorrect`, `nice`, `ionice`, `strace`, `ltrace`, `time`, `doas`, `pkexec`, `env`) along with their options/option-arguments, and skips `env`'s `VAR=val` pairs
- After a prefix command or inline assignment, the current word is treated as a command name (not an argument)

### `--help` / man page timeout and safety

- Both `--help` execution and `man -P cat` go through `_finsh_run_with_timeout 3` with `</dev/null`
- Uses `timeout` if available (Linux), falls back to `perl -e 'alarm shift; exec @ARGV'` (macOS)
- Gate `--help` execution through `_finsh_help_safe_cmd`: block destructive/filesystem/remote commands (`rm`, `mv`, `cp`, `mkdir`, `ssh`, etc. → fall back to `man`) and strip arguments from interpreters/shells (`python*`, `node`, `sh`, `bash`, etc. → run `<cmd> --help` only) so Tab never mutates files or runs scripts (Bug 33)
- For safe commands, preserve the complete argv prefix when appending `--help` (`cmd --profile prod` must not become `cmd prod`), and verify `${_help_words[1]}` is an external command via `[[ -n "${commands[...]-}" ]]` (never `(( ${+commands[...]} ))` — `/` triggers math errors)
- Apply `${(@Q)words}` before direct execution to remove lexical shell quoting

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
- `j <Tab>` with an empty word skips `_finsh_try_curdir` and proceeds to `_finsh_collect_subcmd_pool` (Bug 36)
- `$HOME` abbreviation must match exact boundary (`"$HOME" || "$HOME/"*`)
- Pool-building variables (`_jparts`, `_ji`, `_jpath`) must be declared **outside** the outer loop (Bug 12)
- `_finsh_jump`: search for `→` at **any** argument position (not hardcoded `$# == 3`); join all args after `→` with spaces to reconstruct paths containing spaces; verify `[[ -d "$_d" ]]` in substring fallback too
- `_finsh_chpwd`: persist via `print -rl --` to a temp file + `mv -f` (no backslash interpretation, atomic across concurrent shells)

### Syntax pitfalls

- First word of a string: `${${(Az)prefix}[1]}` — **not** `${(z)prefix}[1]` (yields first character, Bug 6)
- History keys in order: `${(Onk)history}` — **not** `"${(@On)${(k)history}}"` (single-element, Bug 13)
- `local`/`typeset` inside a loop body prints its initialisation value on every iteration — declare outside the loop (Bug 12)
- `${(b)str}` escapes glob metacharacters only — ERE-only chars (`.`, `+`, `(`, `)`, `{`, `}`, `|`, `^`, `$`) are not escaped; use `_finsh_re_escape` (result in `_FINSH_RE_ESCAPED`) for `=~` patterns with dynamic content
- Never use `${(b)var}` in `${arr:#...}` or `${(M)arr:#...}` without `~` when `GLOB_SUBST` is off (`emulate -L zsh`); `(b)` inserts literal backslashes that break matching on `[id].tsx` etc. (Bug 34)
- `}` in `${var//pat/rep}` replacement closes the outer expansion — use `\}` for a literal `}`: `"${s//\}/\\\}}"` (`\\\}` = one `\\` + `\}`)
- Strip word from LBUFFER with `"${lbuf[1,-${#word}-1]}"` (index-based) — **not** `"${lbuf%${word}}"` (glob chars break it) and **not** `"${lbuf%${(b)word}}"` (`(b)` inserts a literal `\` which `%` treats as part of the pattern, not an escape, Bug 21)

### `_finsh_filter` → [DESIGN.md § Matching Priority](DESIGN.md#matching-priority)

- First-letter pre-filter must not be removed (Bug 10); use literal `pool=( ${(M)pool:#${first}*} )` without `(b)` (Bug 34)
- Use `${(b)word}` with `${~...}` in Pass 1 / Pass 2a / Pass 2b (3 passes total; pure subsequence Pass 2c is unreachable once Pass 2b anchors the first letter)

---

## Prerequisites

```zsh
source ~/.zsh/plugins/finsh.plugin.zsh
```

The script handles `fpath` and `compinit` automatically. If ordering with other plugins requires manual initialisation:

```zsh
fpath=(/opt/homebrew/share/zsh/site-functions $fpath)
autoload -Uz compinit
compinit -d "${ZDOTDIR:-$HOME}/.zcompdump"
source ~/.zsh/plugins/finsh.plugin.zsh
```
