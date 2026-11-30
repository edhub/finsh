# finsh — Design Document

> Installation: [README.md](README.md) · Modification traps & syntax pitfalls: [AGENTS.md](AGENTS.md)

---

## Completion Flow

```
Tab
 │
 ├─ Show mode active (_FINSH_SHOW_MODE=1)
 │   → fill first candidate, enter cycle mode
 │
 ├─ Cycle mode ((LASTWIDGET==_finsh_complete || LASTWIDGET==_finsh_suffix)
 │              && (LBUFFER==_FINSH_PFX+_FINSH_CANDS[_FINSH_IDX]
 │                  || (SUFFIX_ACTIVE && LBUFFER==expected+"/")))
 │   → advance index (wraps around), restore _FINSH_RBUF
 │
 └─ New round: reset state → clear lingering POSTDISPLAY → compute _FINSH_RBUF → route:
      │
      ├─ $VAR / ${VAR (no /) → ${(@k)parameters} filter → present
      │
      ├─ --flag=<value>     → split on first '=', route value to path or curdir
      │
      ├─ word contains /    → _finsh_try_path (glob + basename filter)
      │
      ├─ _finsh_resolve_segment (split on &&/||/;/|/|&/&/(, skip VAR=val & wrappers/flags)
      │   ├─ no resolved command   → command name completion (commands + public fns + aliases + builtins)
      │   ├─ empty word (non-jump) → _finsh_try_curdir (current directory files)
      │   └─ subcommand / option   → _finsh_collect_subcmd_pool
      │        ├─ cmd ∈ _FINSH_JUMP_CMDS → pool = _FINSH_DIR_HIST (all path components); return
      │        ├─ _comps[$cmd] exists    → zle -C + compadd hook (_finsh_capture / _finsh_compadd_hook)
      │        │   pool empty (_arguments bypasses hook) or (-* without option candidates) ↓
      │        ├─ safe external cmd      → _finsh_run_with_timeout 3 <prefix> --help </dev/null → _finsh_parse_help
      │        │   (destructive POSIX cmds blocked; interpreters truncated to cmd-only)
      │        │   no results ↓
      │        └─ man $cmd (3s timeout)  → _finsh_parse_man
      │             no results:
      │               non-jump non-flag word → _finsh_try_curdir
      │               _registered=1 or jump  → silent exit
      │               _registered=0          → zle complete-word

After collecting pool:
  • Deduplicate → _finsh_filter (Pass 1 → 2a → 2b)
  • 0 results + non-jump non-flag arg → _finsh_try_curdir; else silent exit
  • 1 result → _finsh_present_candidates fills directly (LBUFFER = prefix + candidate, RBUFFER = _FINSH_RBUF)
  • 2+ results → show mode: zle -M displays list; live re-filter on each keystroke
```

---

## Matching Priority

Pre-filter: pool narrowed to candidates whose first letter == `word[1]` (literal match via `${first}*`, no `(b)`).
Then in order; first hit wins:

| Pass | Strategy | Example |
|------|----------|---------|
| 1 | Exact prefix | `pi` → `pi-claude` |
| 2a | Substring (same first letter) | `pi` → `papillon` |
| 2b | Head-anchored subsequence | `piclaud` / `pclaud` → `pi-claude` |

Results written to `_FINSH_FILTERED` (global, avoids subshell).
Glob metacharacters escaped with `${(b)word}` (paired with `${~...}`) inside Pass 1–2b.

---

## Path Completion

`word contains /` → `_finsh_try_path`:

```
dir  = word:h          base = word:t  (basename used for filtering)
xdir = dir with leading ~ / ~/ expanded via _finsh_expand_tilde (preserves ~otheruser)
xdir = ${(Q)xdir}                                  (remove shell quoting for filesystem lookup)
xbase = xdir with trailing / stripped             (avoids //Applications at root)
glob: "${xbase}"/*(DN)                            (D qualifier includes dotfiles in one pass)
filter names by base → 1 match: fill; many: show mode; 0 matches: silent exit (keep input unchanged)
```

Directory candidates keep their basename unchanged in `_FINSH_CANDS`. `_FINSH_PATH_DIR` records the real lookup directory, and the display layer checks `-d` before appending a normal `/` marker in the `zle -M` candidate list. Once a directory is selected, `_finsh_apply_path_suffix` stages the full lexical word in `_FINSH_SUFFIX_WORD` and invokes the dedicated `_finsh_suffix` completion widget. Its `compadd -U -Q -q -S /` call inserts a native auto-removable slash: Tab can continue cycling while `SUFFIX_ACTIVE=1`, typing `/` confirms it without duplication, and Space removes it before accepting the argument. Because this nested completion widget owns and clears ZLE's status area, the outer widget must not redraw the `zle -M` list after it returns; doing so corrupts multiline prompts (Bug 31).

Both finsh and ordinary zsh completion therefore use the native `suffix` highlight context for an unconfirmed directory slash. `_finsh_enable_native_suffix_highlight` adds `suffix:fg=250`, but preserves an existing user `suffix:*` style and respects `zle_highlight=(none)`. On re-source it removes a previous style only when `_FINSH_NATIVE_SUFFIX_STYLE_OWNED` proves finsh added that exact entry; style values alone are not ownership evidence.

Special cases:
- `word` ends with `/` (base=""): fall back to `zle complete-word` (native handles it)
- Root dir (xbase=""): glob as `/*(DN)` (no prefix concat → no double slash)

---

## Cycle Mode

Cycle condition — all three must hold:
1. `LASTWIDGET == "_finsh_complete" || LASTWIDGET == "_finsh_suffix"`
2. `$#_FINSH_CANDS > 0`
3. `LBUFFER == "${_FINSH_PFX}${_FINSH_CANDS[$_FINSH_IDX]}"` (or `(( SUFFIX_ACTIVE )) && LBUFFER == expected + "/"`)

Condition 3 prevents stale state reuse after manual buffer edits (Bug 9).

The `zle -M` candidate list is printed when entering show mode, when live filtering changes it, and when an ordinary non-path cycle selection changes (to move the `[…]` bracket onto the selected item). Path menus remain unbracketed. Repeated `zle -M` is safe while `POSTDISPLAY`'s row count is unchanged. A directory selection is the exception: `_finsh_suffix` is a nested completion widget and owns ZLE's status area until the outer widget returns, so the caller does not redraw when `_finsh_apply_path_suffix` succeeds. The nested widget becomes `LASTWIDGET`; `_finsh_complete` and `_finsh_pre_redraw` both recognize it so cycle state survives. See Bugs 28 and 31.

---

## Subcommand / Option Completion

### compadd Hook and zle -C

Normal `zle complete-word` → C layer → `compadd` builtin directly (function override bypassed).
`zle -C` establishes a completion context where `function compadd() {...}` takes effect.

```zsh
zle -C _finsh_cap complete-word _finsh_capture
{ LBUFFER="$prefix"; RBUFFER=""; zle _finsh_cap 2>/dev/null } always {
    LBUFFER="$slbuf"; RBUFFER="$srbuf"
    zle -D _finsh_cap; unfunction compadd
}
```

`_finsh_capture` shadows `compadd` via `_finsh_compadd_hook` to collect candidates into `_FINSH_POOL`.
`_finsh_compadd_hook` handles `-O`/`-D`/`-A` (skip), `-a`/`-k` as boolean array/hash-key switches (across `--` and multiple targets via `${(@P)...}` and `${(@kP)...}`), and inline vs separate option arguments (e.g. `-S/`, `-qS=`).
**Do not call `builtin compadd`**: writes to zsh's completion buffer → "do you wish to see all N?"
**Always return 0**: prevents completion functions from taking fallback branches and missing candidates.

### --help Parser (`_finsh_parse_help`)

Single-pass state machine. Initial state: `flat`.

Section header (line ≤40 chars, starts with a letter) switches state:
- `*commands*` / `*subcommands*:` → `subcmds`
- `*options*` / `*flags*:` → `opts`
- All-caps `USAGE:` / `ARGS:` etc. → `other` (skip)

The 40-char limit filters long description sentences (e.g. git's "These are common Git commands...") from being mistaken for headers.

Extraction per state:
- `subcmds`: 1–8 space indent + lowercase name, or uppercase subcommand (AWS `S3`/`EC2`) followed by 2+ spaces or end-of-line; comma-separated aliases split; cobra `prog subcmd` format supported
- `opts`: `--flag` lines with or without `-x,` short prefix (`_FINSH_OPT_RE`); `-[a-zA-Z0-9]+` matches multi-char short options (`-nv`, `-4`)
- `flat`: both subcommands (2–8 space indent + 2+ space gap after name) and `--flag` lines simultaneously

Dynamic content in `=~` patterns is ERE-escaped via `_finsh_re_escape` (writes to `_FINSH_RE_ESCAPED`).
`${(b)str}` escapes glob metacharacters only — ERE-only chars (`.`, `+`, `(`, `)`, `^`, `|`, `$`, `{`, `}`) are handled by this helper.

Safety gating (`_finsh_help_safe_cmd` + `_finsh_run_with_timeout 3`):
- Destructive / filesystem-mutating / remote POSIX tools (`rm`, `mv`, `cp`, `mkdir`, `ssh`, etc.) skip `--help` completely and fall through to `man` (BSD `getopt` stops at the first non-option arg, so `rm -rf dir --help` would delete `dir`).
- Interpreters/shells (`python*`, `node`, `sh`, `bash`, etc.) strip positional arguments and run `<cmd> --help` only so scripts are never executed.
- Safe commands preserve the complete parsed argv prefix (`cmd --profile prod --help`) with lexical quoting removed via `${(@Q)words}` and stdin closed (`</dev/null`).

### Man Page Parsing (`_finsh_parse_man`)

Last resort for BSD/POSIX tools (ssh, cp, find) with no `--help`.
Called via `_finsh_run_with_timeout 3 man -P cat $cmd </dev/null | col -bx`; result cached in `_FINSH_HELP_CACHE["man:$cmd"]`.

Section headers: all-uppercase, no colon, length ≤40 (e.g. `COMMANDS`, `OPTIONS`).

- `subcmds`: 3–12 space indent + identifier + `" ["` or end-of-line (the `" ["` requirement filters prose lines like "target-session is tried as...")
- `opts`: `--flag` lines + single-dash `-x` / `-xy` (3–12 spaces + 1+ spaces)
- `other` (DESCRIPTION etc.): BSD inline options — `3–12 spaces + -x + 1+ spaces` (captures ssh/cp-style options embedded in DESCRIPTION)

Known limitation: tmux commands are spread across sub-sections (`CLIENTS AND SESSIONS` etc.) rather than a `COMMANDS` section → man parsing is ineffective; use `tmux list-commands` instead.

### Opts-Only Tool Routing

Tools with options but no subcommands (node, hx): when word doesn't start with `-`, prepend `--`:
`"bu"` → `"--bu"` → prefix-matches `--build-sea`. `_FINSH_PFX` unchanged; candidate replaces the original word.

### Fallback Strategy

| Situation | Behaviour |
|-----------|-----------|
| Registered completion fn exists, all paths empty | Silent exit |
| No registered fn, all paths empty | `zle complete-word` |

---

## History Autosuggestion

`zle-line-pre-redraw` → `_finsh_update_suggestion` on every keystroke.
`_finsh_search_history` iterates `${(Onk)history}` (most-recent first) for first entry starting with `LBUFFER`.
The sorted event cache is refreshed when either `$#history` or `HISTCMD` changes; checking the event number is necessary once history is capped at `HISTSIZE` and its length stays constant.
Result shown via `POSTDISPLAY` + `region_highlight` (`fg=8`, `memo=finsh-sug`).

`accept-line` is wrapped (`_finsh_accept_line`): clears suggestion and sets `_FINSH_SUGGESTION_NEEDLE="$LBUFFER"`.
Setting needle to `$LBUFFER` (not `""`) prevents pre-redraw from re-searching and restoring the cleared suggestion.

Plugin chaining: `zle -A accept-line _finsh_orig_accept_line` saves whatever `accept-line` currently resolves to (built-in or another plugin's wrapper) before finsh overrides it. The wrapper calls `zle _finsh_orig_accept_line` instead of the hard-coded `zle .accept-line`, so all plugins form a correct chain regardless of load order.

---

## Bug History

| # | Symptom | Key fix |
|---|---------|---------|
| 1 | `~` path glob fails | `${dir/#\~/$HOME}` — `~` doesn't expand in double quotes |
| 2 | Root: `//Applications` | `xbase="${xdir%/}"`, special-case empty xbase |
| 3 | Dotfiles hidden in path completion | Add `D` glob qualifier: `*(.DN)` |
| 4 | `cargo bu` → local file | Parse `--help` when no registered completion fn |
| 5 | `cargo build --rel` fails | Route to opts pool when word starts with `-` |
| 6 | `${(z)prefix}[1]` → first char | Use `${${(Az)prefix}[1]}` |
| 7 | `just <tab>` inserts `=` (surface) | `_registered=1` + empty pool → silent exit |
| 8 | `just <tab>` inserts `=` (root cause) | Combined flag `-qS`: detect arg-taking chars → `skip_next=1` |
| 9 | Cycle reuses stale state | Add `LBUFFER == _FINSH_PFX + _FINSH_CANDS[_FINSH_IDX]` to cycle condition |
| 10 | `picli` matches thousands of candidates | First-letter pre-filter before all filter passes |
| 11 | No match dumps entire pool | word non-empty + no match → silent exit |
| 12 | `npm in` prints `_part=''` garbage | `local` outside loop body; comma list parsing |
| 13 | History suggestion always empty | `${(Onk)history}` without outer quotes |
| 14 | Gray suggestion printed to terminal after Enter | Wrap `accept-line`; set needle to `$LBUFFER` not `""` |
| 15 | `hx <Tab>` → nothing | `_arguments` bypasses compadd hook → fall through to `--help` |
| 16 | `node bu` → nothing | Opts-only routing: prepend `--` to word |
| 17 | 2nd Tab: `bad option: -b` | `zle -M -- "msg"` when message may start with `-` |
| 18 | `cargo bu` shows `but` | Strip description before comma-splitting aliases |
| 19 | `wget --no` misses options | Short option regex: `-[a-zA-Z0-9]+` not `-[a-zA-Z]` |
| 20 | `wget -hel` → nothing | `_arguments` side-effect filenames in pool mask `--help` path |
| 21 | `ls ~/Ap` → `ls ~/Ap~/Applications` | `prefix` used `${lbuf%${word}}` which mishandles `~` in glob context; fixed to `${lbuf[1,-${#word}-1]}` (index-based, no glob) |
| 22 | Path with spaces inserted unquoted | `_finsh_try_path` now stores `${(@q)names}` in `_FINSH_CANDS`; display uses `${(Q)cand}`; `_FINSH_CANDS_PATH` flag triggers re-apply of `(q)` in pre-redraw refilter |
| 23 | `--config=./src` bypasses flag-value completion | Detect `--*=*` before the general path branch |
| 24 | `env FOO=bar gi<Tab>` completes files | Share `_finsh_resolve_segment` between position detection and pool collection |
| 25 | Fuzzy completion fails below `my\ dir/` | Apply `(Q)` to the lookup directory before globbing |
| 26 | Autosuggestions become stale at `HISTSIZE` | Track `HISTCMD` and invalidate the event cache on `accept-line` |
| 27 | Help fallback turns `cmd --profile prod` into `cmd prod` | Preserve the complete argv prefix and remove only lexical quoting |
| 28 | Tab overwrites or scrolls a multiline prompt | The scroll comes from changing `POSTDISPLAY`'s row count around a `zle -M` call, not from `zle -M` itself. Clear any wrapped history `POSTDISPLAY` + `zle reset-prompt` before drawing a new `zle -M` list; ordinary cycle Tabs may reprint while `POSTDISPLAY` stays empty; unique matches skip `zle -M` |
| 29 | `~/sdf<Tab>` dumps every home-directory entry | A non-empty path basename with no fuzzy match exits silently instead of falling back to the full directory pool |
| 30 | Wide candidate list overwrites a multiline prompt (`cd ~/dev/v<Tab>` with ~20 dirs) | Join rows with `(F)` (real newlines), clip every candidate and `(+N more)` hint to `COLUMNS - 1` terminal cells, wrap combined rows at `>= cols`, and clear a wrapped history autosuggestion with `reset-prompt` before drawing. No emitted row may reach terminal width, or ZLE undercounts auto-wrapped rows |
| 31 | `cd ~/d<Tab>v<Tab>` becomes `edcd ~/dev/ (+1 more)v/` | `_finsh_suffix` is a nested completion widget that owns ZLE's status area. Keep path menus unbracketed, do not call `zle -M` after it in the same outer widget, and preserve cycle state when it becomes `LASTWIDGET` |
| 32 | Explicit `suffix:fg=8`/`fg=245` is overwritten | A style value is not ownership evidence. Replace only the exact entry recorded by `_FINSH_NATIVE_SUFFIX_STYLE_OWNED`; otherwise preserve every explicit `suffix:*` style (and avoid `(b)` without `~`) |
| 33 | `rm file -<Tab>` / `sh script -<Tab>` executes destructive or interpreter args | Gate `--help` via `_finsh_help_safe_cmd`: block POSIX/destructive tools (fall back to `man`), truncate interpreters to `<cmd> --help`, and attach `</dev/null` |
| 34 | `[id].tsx` fails to match `[` and Pass 2c is unreachable | Remove `(b)` from `${(M)pool:#${first}*}` (where `GLOB_SUBST` is off) and remove dead Pass 2c |
| 35 | `compadd -Qa`, `-S/`, `-k hash` misparsed | Parse `-a`/`-k` as boolean flags (with `(@kP)` for hashes) and consume inline option values instead of setting `skip_next=1` |
| 36 | `j <Tab>` in a non-empty directory lists files instead of history | Skip `_finsh_try_curdir` empty-word interception when `_FINSH_SEG_CMD` is in `_FINSH_JUMP_CMDS` |
| 37 | `$HOME/path<Tab>` hijacked by `$VAR` branch | Require `word != */*` for `$VAR` completion so `$VAR/path` routes to path completion |

---

## Global Variables Reference

| Variable | Type | Purpose |
|----------|------|---------|
| `_FINSH_POOL` | `typeset -ga` | Staging area for `compadd` hook captures (cleared before/after `zle -C` run) |
| `_FINSH_CANDS` | `typeset -ga` | Current visible candidate list (truncated to `_FINSH_MAX_CANDS`) |
| `_FINSH_CANDS_PATH` | `typeset -gi` | 1 when candidates are shell-quoted path basenames |
| `_FINSH_PATH_DIR` | `typeset -g` | Real lookup directory used to identify directory candidates |
| `_FINSH_SUFFIX_WORD` | `typeset -g` | Full lexical path word staged for the dedicated native suffix completion widget |
| `_FINSH_DIR_HINT_STYLE` | `typeset -g` | Style for native auto-removable directory `/` suffix (default: `fg=250`) |
| `_FINSH_NATIVE_SUFFIX_STYLE_OWNED` | `typeset -g` | Tracks the exact `suffix:` style added by finsh for safe updates on re-source |
| `_FINSH_SUGGEST_STYLE` | `typeset -g` | Highlight style for history autosuggestions (default: `fg=8`) |
| `_FINSH_DISPLAY_TMP` | `typeset -g` | Cell-width-clipped output from `_finsh_clip_display` |
| `_FINSH_IDX` | `typeset -gi` | Current selection index (1-based; 0 = show mode, no selection) |
| `_FINSH_PFX` | `typeset -g` | Fixed LBUFFER prefix before the candidate word (unchanged during show/cycle) |
| `_FINSH_MAX_CANDS` | `typeset -gi` | Max candidates shown/cycled; 0 = unlimited (default: 20) |
| `_FINSH_TOTAL` | `typeset -gi` | Total candidates before truncation (used for "+N more" hint) |
| `_FINSH_SHOW_MODE` | `typeset -gi` | 1 = show-without-fill mode; 0 = normal |
| `_FINSH_SHOW_POOL` | `typeset -ga` | Full deduplicated candidate pool saved for live re-filtering in show mode |
| `_FINSH_SHOW_WORD_PFX` | `typeset -g` | Prefix prepended to word for filtering in show mode (`"--"` for opts-only tools) |
| `_FINSH_RBUF` | `typeset -g` | RBUFFER tail to restore when filling a candidate (mid-line: strips right word part) |
| `_FINSH_FILTERED` | `typeset -ga` | Output of `_finsh_filter`; avoids subshell; empty when word is empty |
| `_FINSH_HELP_CACHE` | `typeset -gA` | `--help` and man-page output cache; key = command words or `"man:$cmd"` |
| `_FINSH_PARSE_SUBCMDS` | `typeset -ga` | Output of `_finsh_parse_help` / `_finsh_parse_man`: subcommand list |
| `_FINSH_PARSE_OPTS` | `typeset -ga` | Output of `_finsh_parse_help` / `_finsh_parse_man`: `--flag` list |
| `_FINSH_OPT_RE` | `typeset -g` | Shared ERE for extracting `--flag` options from help and man output |
| `_FINSH_RE_ESCAPED` | `typeset -g` | Output of `_finsh_re_escape`: ERE-escaped string for use in `=~` patterns |
| `_FINSH_TILDE_TMP` | `typeset -g` | Output of `_finsh_expand_tilde`: path with leading `~` / `~/` expanded |
| `_FINSH_POOL_TMP` | `typeset -ga` | Output of `_finsh_collect_subcmd_pool`: collected candidate pool |
| `_FINSH_REG_TMP` | `typeset -gi` | Output of `_finsh_collect_subcmd_pool`: 1 if a registered completion fn was found |
| `_FINSH_WORD_TMP` | `typeset -g` | Output of `_finsh_collect_subcmd_pool`: word, possibly with `"--"` prepended |
| `_FINSH_SEG_TOKENS` | `typeset -ga` | Lexical tokens for the current shell segment |
| `_FINSH_SEG_START` | `typeset -gi` | Index of the resolved command after operators and wrappers |
| `_FINSH_SEG_CMD` | `typeset -g` | Resolved command name, or empty when the current word is the command |
| `_FINSH_SUGGESTION` | `typeset -g` | Current history suggestion suffix (shown as POSTDISPLAY) |
| `_FINSH_SUGGESTION_NEEDLE` | `typeset -g` | Last LBUFFER searched; avoids re-sorting history on every pre-redraw keystroke |
| `_FINSH_HIST_SIZE` | `typeset -gi` | History size at the last event-number sort |
| `_FINSH_HIST_EVENT` | `typeset -gi` | `HISTCMD` at the last sort; detects replacement at `HISTSIZE` |
| `_FINSH_HIST_NUMS` | `typeset -ga` | Event numbers in descending order (most-recent first) |
| `_FINSH_JUMP_CMDS` | `typeset -ga` | Jump command names (default: `(j)`); set before sourcing to override |
| `_FINSH_DIR_HIST` | `typeset -ga` | Directory visit history (full paths, most-recently-visited first; cap 500) |
| `_FINSH_DIR_HIST_FILE` | `typeset -g` | Persistence path for `_FINSH_DIR_HIST` (`$XDG_DATA_HOME/finsh/dir_hist`) |
| `_FINSH_LIB_ONLY` | env / string | When non-empty before sourcing, loads functions/state only without ZLE/hook side effects (used by tests) |
