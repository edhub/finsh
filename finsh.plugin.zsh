# ─────────────────────────────────────────────────────────────────────────────
# finsh.plugin.zsh — Fish-inspired fuzzy tab completion for zsh
#
# Inspired by Fish shell's completion UX + ble.sh's implementation approach.
# Core idea: collect raw candidates at the ZLE layer, bypassing zsh's prefix
# filtering truncation entirely.
#
# Matching priority (descending; first match wins, after first-letter pre-filter):
#   Pass 1  – exact prefix              "pi"      → pi-claude
#   Pass 2a – substring                 "pi"      → papillon
#   Pass 2b – head-anchored subsequence "piclaud" / "pclaud" → pi-claude
#
# Completion behaviour:
#   First Tab   – fuzzy filter → display candidate list via zle -M, no fill (show mode)
#   Type more   – live re-filter candidate list (remains in show mode)
#   Tab again   – fill first candidate, enter cycle mode
#   Cycle Tab   – cycle to next candidate (wraps around)
#   Shift+Tab   – native zsh completion (context-aware behaviour preserved)
#   Other keys  – accept current candidate, list disappears
#
# Completion scenarios:
#   Command name – collected from commands / functions / aliases / builtins
#   Subcommands  – with a registered completion function: use zle -C to establish
#                  a proper completion context, hook compadd to capture candidates
#                – without a registered completion function: parse $cmd --help output (state machine)
#                – final fallback: parse man page via `man -P cat`
#   Paths        – glob current directory level, filter by filename component
# ─────────────────────────────────────────────────────────────────────────────

# ── Auto-initialise the completion system ────────────────────────────────────
# If compinit hasn't run yet ($_comps is empty), initialise automatically.
# On macOS, the Homebrew completion directory (_docker, _gh, etc.) is added to
# fpath automatically.  Skipped when _FINSH_LIB_ONLY=1 (used by unit tests).
if [[ -z "${_FINSH_LIB_ONLY-}" ]]; then
    () {
        emulate -L zsh
        (( $#_comps )) && return   # compinit already ran, skip
        if [[ "$OSTYPE" == darwin* ]]; then
            local _site="${HOMEBREW_PREFIX:-/opt/homebrew}/share/zsh/site-functions"
            [[ -d "$_site" ]] && (( ! ${fpath[(I)$_site]} )) && fpath=("$_site" $fpath)
        fi
        autoload -Uz compinit
        compinit -d "${ZDOTDIR:-$HOME}/.zcompdump"
    }
fi

# Global staging area for the compadd hook.
# (Functions called inside a completion context cannot access local variables
# from the outer widget.)
typeset -ga _FINSH_POOL

# Completion state (persists across widget invocations).
# First Tab: show mode — display list without filling; continue typing → live
# filter; Tab again → fill first candidate (cycle mode).
typeset -ga _FINSH_CANDS   # current candidate list (truncated to _FINSH_MAX_CANDS)
typeset -gi _FINSH_CANDS_PATH=0  # 1 = candidates are path basenames stored shell-quoted (${(q)})
typeset -g  _FINSH_PATH_DIR=""  # real directory used to identify directory candidates for / suffixes
typeset -g  _FINSH_SUFFIX_WORD=""  # full lexical word staged for native auto-removable / insertion
typeset -gi _FINSH_IDX=0   # current selection index (1-based; 0 in show mode)
typeset -g  _FINSH_PFX=""  # content before the candidate word (fixed LBUFFER prefix during show mode)
: ${_FINSH_MAX_CANDS:=20}; typeset -gi _FINSH_MAX_CANDS  # max candidates; 0 = unlimited; set before sourcing to override
typeset -ga _FINSH_JUMP_CMDS; (( $#_FINSH_JUMP_CMDS )) || _FINSH_JUMP_CMDS=( j )  # jump command names; set before sourcing to override (e.g. _FINSH_JUMP_CMDS=(j z))
typeset -gi _FINSH_TOTAL=0       # total candidates before truncation (used for "+N more" hint)

# Show-mode state (entered on first Tab, exited and filled on second Tab).
typeset -gi _FINSH_SHOW_MODE=0      # 1 = show-without-fill mode
typeset -ga _FINSH_SHOW_POOL=()     # full candidate pool in show mode (for live re-filtering as user types)
typeset -g  _FINSH_SHOW_WORD_PFX="" # filter prefix (opts-only tools need "--" prepended to the current word)
typeset -g  _FINSH_RBUF=""          # RBUFFER to restore after filling a candidate (mid-line: strips right word part)

# Native zsh marks an automatically appended directory slash as the `suffix`
# highlight context until the user confirms it. Use the same light gray for finsh
# without overriding an explicit user suffix style or `zle_highlight=(none)`.
: ${_FINSH_DIR_HINT_STYLE:=fg=250}; typeset -g _FINSH_DIR_HINT_STYLE
# Highlight style for history autosuggestions (customisable before sourcing).
: ${_FINSH_SUGGEST_STYLE:=fg=8}; typeset -g _FINSH_SUGGEST_STYLE
# Tracks the suffix style finsh itself added so re-sourcing can update it without
# mistaking it for an explicit user style.
typeset -g _FINSH_NATIVE_SUFFIX_STYLE_OWNED="${_FINSH_NATIVE_SUFFIX_STYLE_OWNED-}"
_finsh_enable_native_suffix_highlight() {
    emulate -L zsh
    typeset -ga zle_highlight
    local _owned="$_FINSH_NATIVE_SUFFIX_STYLE_OWNED"
    local _owned_entry="suffix:${_owned}" _desired="suffix:${_FINSH_DIR_HINT_STYLE}"

    # Only remove a style when this process has a reliable marker proving that
    # finsh added it. An unowned suffix:fg=8/fg=245 may be explicit user config.
    # Under NO_GLOB_SUBST, do NOT apply (b) to _owned_entry — plain literal match.
    if [[ -n "$_owned" ]]; then
        zle_highlight=( ${zle_highlight:#${_owned_entry}} )
    fi

    _FINSH_NATIVE_SUFFIX_STYLE_OWNED=""
    (( ${zle_highlight[(I)none]} || ${zle_highlight[(I)suffix:*]} )) && return
    zle_highlight+=( "$_desired" )
    _FINSH_NATIVE_SUFFIX_STYLE_OWNED="$_FINSH_DIR_HINT_STYLE"
}
[[ -z "${_FINSH_LIB_ONLY-}" ]] && _finsh_enable_native_suffix_highlight

# Output array for _finsh_filter (avoids subshell; results written directly to global array).
typeset -ga _FINSH_FILTERED

# --help output cache (key=joined command words, value=help text; parsed at most once per session).
typeset -gA _FINSH_HELP_CACHE

# Output arrays for _finsh_parse_help (avoids subshell).
typeset -ga _FINSH_PARSE_SUBCMDS   # parsed subcommand list
typeset -ga _FINSH_PARSE_OPTS      # parsed --flag list

# Shared ERE for long options (with optional short option prefix) in help/man output.
typeset -g _FINSH_OPT_RE='^[[:space:]]+((-[a-zA-Z0-9]+,?[[:space:]]+)?)(--([a-zA-Z][a-zA-Z0-9-]*))'

# History autosuggestion state.
typeset -g _FINSH_SUGGESTION=""         # current suggestion suffix (POSTDISPLAY content)
typeset -g _FINSH_SUGGESTION_NEEDLE=""  # last searched needle (avoids redundant searches)
typeset -gi _FINSH_HIST_SIZE=0          # history size at last sort (0 triggers initial sort on first search)
typeset -gi _FINSH_HIST_EVENT=-1        # HISTCMD at last sort; catches replacement when history is at HISTSIZE
typeset -ga _FINSH_HIST_NUMS=()         # event numbers in descending order; rebuilt when history changes

# Output variables for shell-segment command resolution.
typeset -ga _FINSH_SEG_TOKENS=()
typeset -gi _FINSH_SEG_START=1
typeset -g  _FINSH_SEG_CMD=""

# Output variables for _finsh_collect_subcmd_pool (avoids subshell).
typeset -ga _FINSH_POOL_TMP=()   # collected candidate pool
typeset -gi _FINSH_REG_TMP=0     # whether a registered completion function exists (0/1)
typeset -g  _FINSH_WORD_TMP=""   # word possibly modified by the collector (opts-only tools prepend "--")

# Output variables for _finsh_re_escape and _finsh_expand_tilde (avoids subshell).
typeset -g  _FINSH_RE_ESCAPED=""
typeset -g  _FINSH_TILDE_TMP=""

# Directory history for `j` completion (full paths, most-recently-visited first).
typeset -ga _FINSH_DIR_HIST=()
typeset -g  _FINSH_DIR_HIST_FILE="${XDG_DATA_HOME:-$HOME/.local/share}/finsh/dir_hist"
if [[ -z "${_FINSH_LIB_ONLY-}" && -f "$_FINSH_DIR_HIST_FILE" ]]; then
    _FINSH_DIR_HIST=( ${(f)"$(<$_FINSH_DIR_HIST_FILE)"} )
fi

# ── Shared state & display helpers ────────────────────────────────────────────
_finsh_clear_sug_highlight() {
    region_highlight=( ${region_highlight:#*memo=finsh-sug} )
}

_finsh_reset_state() {
    _FINSH_SHOW_MODE=0
    _FINSH_SHOW_POOL=()
    _FINSH_SHOW_WORD_PFX=""
    _FINSH_CANDS=()
    _FINSH_IDX=0
    _FINSH_TOTAL=0
    _FINSH_PFX=""
    _FINSH_RBUF=""
    _FINSH_CANDS_PATH=0
    _FINSH_PATH_DIR=""
}

# Expand a leading "~" or "~/" to $HOME without affecting "~otheruser".
_finsh_expand_tilde() {
    emulate -L zsh
    local _p="$1"
    if [[ "$_p" == "~" || "$_p" == "~/"* ]]; then
        _FINSH_TILDE_TMP="${HOME}${_p#\~}"
    else
        _FINSH_TILDE_TMP="$_p"
    fi
}

# Run an external command with a hard timeout and /dev/null stdin.
# Usage: _finsh_run_with_timeout <seconds> <cmd> [args...]
_finsh_run_with_timeout() {
    emulate -L zsh
    local _secs="$1"; shift
    if (( ${+commands[timeout]} )); then
        command timeout "$_secs" "$@" </dev/null
    else
        command perl -e 'alarm shift; exec @ARGV' "$_secs" "$@" </dev/null
    fi
}

# ── Comma-list helper ─────────────────────────────────────────────────────────
# Parse one comma-separated alias line from --help output and append valid
# subcommand tokens to _FINSH_PARSE_SUBCMDS.
# "    build, b  Compile the project" → appends "build" and "b"
# Called from _finsh_parse_help (subcmds + flat states) to avoid duplicating logic.
_finsh_parse_comma_list() {
    emulate -L zsh
    setopt extendedglob
    local _line="$1" _part
    local _trimmed="${_line##[[:space:]]#}"
    local _aliases_part="${_trimmed%%  *}"
    for _part in "${(s:,:)_aliases_part[@]}"; do
        _part="${_part##[[:space:]]#}"
        _part="${_part%%[[:space:]]*}"
        [[ "$_part" =~ '^[a-zA-Z][-a-zA-Z0-9]*$' ]] && _FINSH_PARSE_SUBCMDS+=("$_part")
    done
}

# ── ERE escape helper ────────────────────────────────────────────────────────
# Escape a string for literal use in POSIX ERE (=~ operator).
# Result written to _FINSH_RE_ESCAPED (avoids subshell).
#
# Why not ${(b)str}?  (b) escapes glob metacharacters only (* ? [ ] \).
# ERE additionally treats . + ( ) { } | ^ $ as metacharacters — these are
# NOT escaped by (b).  Use this helper wherever =~ patterns include dynamic
# content (e.g. a command name that might contain a dot: "node.js").
_finsh_re_escape() {
    emulate -L zsh   # no extendedglob: ( ) ^ { } | are literal in glob patterns
    local _s="$1"
    _s="${_s//\\/\\\\}"    # \ → \\ (must be first to avoid double-escaping)
    _s="${_s//./\\.}"      # .  literal in glob; ERE special
    _s="${_s//+/\\+}"      # +  literal in standalone glob; ERE special
    _s="${_s//\*/\\*}"     # *  glob special
    _s="${_s//\?/\\?}"     # ?  glob special
    _s="${_s//\(/\\(}"     # (  extendedglob special; \( = literal ( in all glob modes
    _s="${_s//\)/\\)}"     # )  extendedglob special; \) = literal )
    _s="${_s//\[/\\[}"     # [  glob special
    _s="${_s//\]/\\]}"     # ]  glob special
    _s="${_s//\^/\\^}"     # ^  extendedglob special; \^ = literal ^
    _s="${_s//$/\\$}"      # $  literal in glob; ERE special
    _s="${_s//|/\\|}"      # |  extendedglob in groups; ERE special
    _s="${_s//\{/\\{}"     # {  literal in glob; ERE quantifier
    _s="${_s//\}/\\\}}"    # }  literal in glob; ERE quantifier  (\\\} = \\ + \} where \} = literal })
    _FINSH_RE_ESCAPED="$_s"
}

# ── --help output parser ──────────────────────────────────────────────────────
# Input:  $1 = raw --help output text
# Output: results written to global arrays _FINSH_PARSE_SUBCMDS (subcommands)
#         and _FINSH_PARSE_OPTS (--flag options)
#
# Parsing strategy: single-pass state machine — classify section, then extract.
#
#   Initial state: flat (heuristic, suitable for tools without sections, e.g. git)
#
#   State transitions on section headers (line length ≤ 40 chars, starts with a letter):
#     *commands* / *subcommands* → subcmds (extract indented subcommands)
#     *options*  / *flags*       → opts    (extract --flags)
#     all-caps USAGE: / ARGS: …  → other   (skip entire section)
#
#   The line-length limit of 40 filters out long descriptive sentences (e.g. git's
#   "These are common Git commands used in various situations:"), preventing the
#   word "commands" inside a sentence from being mistaken for a section header.
#
#   Per-state extraction rules:
#     subcmds – 1-8 space indent + lowercase first word (section already scopes it;
#               simple rule suffices)
#               comma lists ("build, b  compile" style from npm/cargo) are also supported
#     opts    – --flag lines (with or without a -x, short-option prefix)
#     other   – skip all lines
#     flat    – extract both --flags and subcommands simultaneously
#               subcommands require 2-8 space indent + 2+ space gap after the name,
#               to filter out "  hx [FLAGS]..." USAGE lines (only 1 space after name)
#
#   Verified tools:
#     section-based: zig(2sp)  cargo(4sp,comma)  npm(comma)
#                    docker(multi-section)  hx(FLAGS:/USAGE:)
#                    pi/cobra (each line prefixed with program name: "  pi install <args>")
#     flat:          git(3sp, no section headers)
#
#   cobra/urfave style ($2 = command basename):
#     Commands section lines have the format "  <progname> <subcmd> [args...]".
#     When the first word equals $_cmdname, take the second word as the subcommand;
#     skip "<placeholder>" format (e.g. "pi <command> --help").
_finsh_parse_help() {
    emulate -L zsh
    setopt extendedglob
    local _help_out="$1"
    local _cmdname="${2:t}"  # command basename, used to recognise cobra-style "  pi subcmd" lines
    _finsh_re_escape "$_cmdname"
    local _cmdname_re="$_FINSH_RE_ESCAPED"   # ERE-escaped version for =~ patterns
    _FINSH_PARSE_SUBCMDS=()
    _FINSH_PARSE_OPTS=()
    [[ -z "$_help_out" ]] && return

    local _section="flat"
    local _line _lc
    while IFS= read -r _line; do

        # ── Section header detection ─────────────────────────────────────────
        # Condition: line length ≤ 40 (filter out long sentences) and starts with a letter
        if (( ${#_line} <= 40 )) && [[ "$_line" =~ '^[[:alpha:]]' ]]; then
            _lc="${_line:l}"   # lowercase for case-insensitive matching
            if   [[ "$_lc" =~ '(sub)?commands?[[:space:]]*:' ]]; then
                _section="subcmds"; continue
            elif [[ "$_lc" =~ '(options?|flags?)[[:space:]]*:' ]]; then
                _section="opts";    continue
            elif [[ "$_line" =~ '^[A-Z][A-Z -]*:' ]]; then
                # All-caps header (USAGE: ARGS: EXAMPLES: etc.)
                _section="other";   continue
            fi
        fi

        # ── Per-section extraction ───────────────────────────────────────────
        case "$_section" in

        subcmds)
            # Comma list (npm/cargo style: "  build, b  Compile...")
            if [[ "$_line" =~ '^[[:space:]]{1,8}[a-zA-Z][-a-zA-Z0-9]*,' ]]; then
                _finsh_parse_comma_list "$_line"
            # cobra style: first word is the program name; consume the whole line.
            # If the second word is a valid subcommand, extract it; otherwise (e.g.
            # "<placeholder>" format like "pi <command> --help") silently skip.
            elif [[ -n "$_cmdname" && "$_line" =~ '^[[:space:]]{1,8}'"${_cmdname_re}"'[[:space:]]' ]]; then
                [[ "$_line" =~ '^[[:space:]]{1,8}'"${_cmdname_re}"'[[:space:]]+([a-zA-Z][-a-zA-Z0-9]*)' ]] && \
                    _FINSH_PARSE_SUBCMDS+=("$match[1]")
            # Plain line: lowercase first word, or uppercase subcommand (e.g. AWS S3/EC2)
            # followed by 2+ spaces or end-of-line (filters out wrapped uppercase prose).
            elif [[ "$_line" =~ '^[[:space:]]{1,8}([a-z][-a-zA-Z0-9]*|[A-Z][-a-zA-Z0-9]*)([[:space:]]{2,}|$)' ]] \
              || [[ "$_line" =~ '^[[:space:]]{1,8}([a-z][-a-zA-Z0-9]*)' ]]; then
                _FINSH_PARSE_SUBCMDS+=("$match[1]")
            fi
            ;;

        opts)
            # --flag lines, with or without a -x, short-option prefix
            # (-[a-zA-Z0-9]+ supports multi-char short options like -nv, -nc, -4)
            if [[ "$_line" =~ "$_FINSH_OPT_RE" ]]; then
                _FINSH_PARSE_OPTS+=("--$match[4]")
            fi
            ;;

        other) ;;   # USAGE: / ARGS: and other irrelevant sections — skip entirely

        flat)
            # Heuristic parsing (tools without sections, e.g. git)
            # --flag lines
            if [[ "$_line" =~ "$_FINSH_OPT_RE" ]]; then
                _FINSH_PARSE_OPTS+=("--$match[4]")
            # Comma list
            elif [[ "$_line" =~ '^[[:space:]]{2,8}[a-zA-Z][-a-zA-Z0-9]*,' ]]; then
                _finsh_parse_comma_list "$_line"
            # cobra style: first word is the program name; if second word is a valid
            # subcommand (followed by 2+ spaces) extract it
            elif [[ -n "$_cmdname" && "$_line" =~ '^[[:space:]]{2,8}'"${_cmdname_re}"'[[:space:]]' ]]; then
                [[ "$_line" =~ '^[[:space:]]{2,8}'"${_cmdname_re}"'[[:space:]]+([a-zA-Z][-a-zA-Z0-9]*)[^[:space:]]*[[:space:]]{2,}' ]] && \
                    _FINSH_PARSE_SUBCMDS+=("$match[1]")
            # Plain line: 2-8 space indent + 2+ space gap after the name.
            # The 2+ space gap filters out "  cmd [ARG]..." USAGE lines (only 1 space after name).
            elif [[ "$_line" =~ '^[[:space:]]{2,8}([a-zA-Z][-a-zA-Z0-9]*)[^[:space:]]*[[:space:]]{2,}' ]]; then
                _FINSH_PARSE_SUBCMDS+=("$match[1]")
            fi
            ;;

        esac
    done <<< "$_help_out"
}

# ── Man page parser ───────────────────────────────────────────────────────────
# Last-resort fallback when --help is absent or yields no results;
# called by _finsh_collect_subcmd_pool.
# Output is written to global _FINSH_PARSE_SUBCMDS / _FINSH_PARSE_OPTS
# (shared with _finsh_parse_help).
#
# Key differences from the --help parser:
#   Section headers: all-uppercase without a colon (COMMANDS, OPTIONS,
#                    CLIENTS AND SESSIONS, etc.)
#   Subcommand extraction: name followed by " [" or end-of-line, to filter
#                          out descriptive lines like "target-session is tried as..."
#   Option extraction: double-dash --flag (when an OPTIONS section exists)
#                      + single-dash -x (detected in any section)
#
# BSD/macOS tools (ssh, cp, find, etc.) have no dedicated OPTIONS section;
# options are embedded in DESCRIPTION:
#   Format: 5-space indent + -x + 1+ spaces + description
#           (e.g. "     -4      Forces ssh to use IPv4")
#   Detecting this pattern in the "other" state is sufficient to collect them.
#
# Verified tools:
#   With OPTIONS section: grep (GNU), less
#   Without OPTIONS section: ssh (-4,-6,-A,...)  cp (-H,-L,-P,-R,...)
#   With COMMANDS section: custom CLIs that have a dedicated COMMANDS section
#   Not applicable (commands spread across sub-sections): tmux —
#     use `tmux list-commands` instead
_finsh_parse_man() {
    emulate -L zsh
    setopt extendedglob
    local _man_out="$1"
    _FINSH_PARSE_SUBCMDS=()
    _FINSH_PARSE_OPTS=()
    [[ -z "$_man_out" ]] && return

    local _section="other"
    local _line _lc

    while IFS= read -r _line; do

        # ── Section header: all-uppercase, no colon, line length ≤ 40 ────────
        # e.g. COMMANDS, OPTIONS, CLIENTS AND SESSIONS (length 20 ≤ 40)
        if [[ "$_line" =~ '^[A-Z][A-Z0-9 -]*$' ]] && (( ${#_line} <= 40 )); then
            _lc="${_line:l}"
            if   [[ "$_lc" =~ '(sub)?commands?' ]]; then _section="subcmds"
            elif [[ "$_lc" =~ '(options?|flags?)' ]]; then _section="opts"
            else _section="other"
            fi
            continue
        fi

        case "$_section" in

        subcmds)
            # 3-12 space indent + lowercase-hyphen name + " [" or end-of-line.
            # Requiring " [": filters out descriptive lines like
            # "     target-session is tried as, in order:".
            # Real tmux man page command entries look like:
            # "     attach-session [-dErx] ..."
            if [[ "$_line" =~ '^[[:space:]]{3,12}([a-zA-Z][-a-zA-Z0-9]*)( \[|$)' ]]; then
                _FINSH_PARSE_SUBCMDS+=("$match[1]")
            fi
            ;;

        opts)
            # Long options (with or without a -x, short-option prefix)
            if [[ "$_line" =~ "$_FINSH_OPT_RE" ]]; then
                _FINSH_PARSE_OPTS+=("--$match[4]")
            # Single-dash short options (1-2 chars, followed by 1+ spaces)
            elif [[ "$_line" =~ '^[[:space:]]{3,12}(-[a-zA-Z0-9][a-zA-Z0-9]?)[[:space:]]+' ]]; then
                _FINSH_PARSE_OPTS+=("$match[1]")
            fi
            ;;

        other)
            # BSD tools embed options in DESCRIPTION (ssh, cp, etc. have no OPTIONS section).
            # Pattern: 3-12 space indent + -x or -xy (1-2 chars) + 1+ spaces.
            # e.g. ssh "     -4      Forces..."  cp "     -H    If the -R option..."
            # Note: -b bind_address (1 space) is also captured (option + argument-name format).
            if [[ "$_line" =~ '^[[:space:]]{3,12}(-[a-zA-Z0-9][a-zA-Z0-9]?)[[:space:]]+' ]]; then
                _FINSH_PARSE_OPTS+=("$match[1]")
            fi
            ;;

        esac
    done <<< "$_man_out"
}

# ── Multi-pass filter ─────────────────────────────────────────────────────────
# Results are written to global _FINSH_FILTERED to avoid $(...) subshell overhead.
# When word is empty, _FINSH_FILTERED is cleared; the caller should use the raw pool directly.
_finsh_filter() {
    emulate -L zsh
    local word="$1"; shift
    local -a pool=("$@")
    _FINSH_FILTERED=()

    [[ -z "$word" ]] && return

    # First-letter pre-filter: all passes require the candidate's first letter to
    # match word[1], preventing pure subsequence from matching large unrelated pools
    # (e.g. *p*i*c*l*i* hitting the entire command list).
    # Note: do NOT apply (b) here — GLOB_SUBST is off, so literal ${first}*
    # avoids double-escaping leading '[', '*', '?' etc.
    local first="${word[1]}"
    pool=( ${(M)pool:#${first}*} )
    (( $#pool )) || return

    local w="${(b)word}"   # escape glob metacharacters for literal matching
    local -a r

    # Pass 1 ── exact prefix
    r=( ${(M)pool:#${~w}*} )
    if (( $#r )); then _FINSH_FILTERED=( "${r[@]}" ); return; fi

    # Pass 2a ── substring (same first letter)
    r=( ${(M)pool:#*${~w}*} )
    if (( $#r )); then _FINSH_FILTERED=( "${r[@]}" ); return; fi

    # Pass 2b ── head-anchored subsequence (first letter literal, rest as subsequence glob)
    # Build "p*i*c*l*a*u*d*" for "piclaud"; zsh glob runs in C, avoiding per-element zsh loops.
    local head_pat="${(b)word[1]}" i
    for (( i = 2; i <= $#word; i++ )); do head_pat+="*${(b)word[i]}"; done
    head_pat+="*"
    _FINSH_FILTERED=( ${(M)pool:#${~head_pat}} )
}

# Return success when a path candidate resolves to a directory.  Candidates are
# basenames; _FINSH_PATH_DIR keeps filesystem lookup separate from display and
# insertion so the trailing slash remains only a visual hint.
_finsh_path_candidate_is_dir() {
    emulate -L zsh
    (( _FINSH_CANDS_PATH )) && [[ -n "$_FINSH_PATH_DIR" ]] || return 1
    local _name="${(Q)1}" _root="${_FINSH_PATH_DIR%/}"
    [[ -d "${_root}/${_name}" ]]
}

# Dedicated completion function for inserting a native auto-removable directory
# suffix. `-U` bypasses prefix matching, `-Q` preserves finsh's lexical quoting,
# and `-qS /` gives the slash normal zsh suffix confirmation semantics.
_finsh_apply_suffix() {
    emulate -L zsh
    compadd -U -Q -q -S / -- "$_FINSH_SUFFIX_WORD"
}

# Apply the native suffix to a path candidate already placed in LBUFFER. Returns
# success only when the completion widget was invoked. The widget owns ZLE's
# status area while applying the suffix, so callers must not issue zle -M again
# in the same outer widget invocation (Bug 31).
_finsh_apply_path_suffix() {
    emulate -L zsh
    _finsh_path_candidate_is_dir "$1" || return 1
    local -a _parts=( ${(z)LBUFFER} )
    _FINSH_SUFFIX_WORD="${_parts[-1]-}"
    [[ -n "$_FINSH_SUFFIX_WORD" ]] || return 1
    zle _finsh_suffix
}

# Clip display text to a maximum terminal-cell width and append an ellipsis when
# possible. Written to a global to avoid command-substitution subshells.
typeset -g _FINSH_DISPLAY_TMP=""
_finsh_clip_display() {
    emulate -L zsh
    local text="$1" ellipsis="…" char=""
    local -i max_width=$2 text_width=0 ellipsis_width=0
    local -i budget used=0 i char_width=0
    _FINSH_DISPLAY_TMP=""
    text_width=${(m)#text}
    ellipsis_width=${(m)#ellipsis}

    (( max_width > 0 )) || return 0
    if (( text_width <= max_width )); then
        _FINSH_DISPLAY_TMP="$text"
        return 0
    fi

    if (( ellipsis_width <= max_width )); then
        budget=$(( max_width - ellipsis_width ))
    else
        ellipsis=""
        budget=$max_width
    fi

    for (( i = 1; i <= ${#text}; i++ )); do
        char="${text[$i]}"
        char_width=${(m)#char}
        (( used + char_width > budget )) && break
        _FINSH_DISPLAY_TMP+="$char"
        (( used += char_width ))
    done
    _FINSH_DISPLAY_TMP+="$ellipsis"
}

# ── Candidate list display ────────────────────────────────────────────────────
# Shows candidates below the prompt using zle -M. Directory slashes in the list
# are ordinary display markers. Non-path cycle selections are bracketed as
# [cand]; path menus remain unbracketed because native suffix completion cannot
# safely be followed by a zle -M redraw. Long lines wrap at terminal width.
# Do not call this after invoking _finsh_suffix in the same outer widget: that
# nested completion owns ZLE's status area until the outer widget returns, and a
# subsequent zle -M corrupts multiline prompts (Bug 31).
_finsh_show_candidates() {
    emulate -L zsh
    local -i cols=${COLUMNS:-80} max_row_width=0
    (( cols > 1 )) && max_row_width=$(( cols - 1 ))
    local -a out=()
    local line="" item="" _cand_disp="" _more=""
    local -i line_vis_len=0 i item_vis_len=0 is_dir=0

    for (( i = 1; i <= $#_FINSH_CANDS; i++ )); do
        # Only path candidates are stored shell-quoted; non-path items (such as
        # j entries or compadd words) must not have quotes/backslashes stripped.
        if (( _FINSH_CANDS_PATH )); then
            _cand_disp="${(Q)_FINSH_CANDS[$i]}"
        else
            _cand_disp="${_FINSH_CANDS[$i]}"
        fi
        is_dir=0
        _finsh_path_candidate_is_dir "${_FINSH_CANDS[$i]}" && is_dir=1
        item_vis_len=${(m)#_cand_disp}
        (( is_dir )) && (( item_vis_len++ ))

        # Bracket ordinary cycle selections. Keep path menus unbracketed: a
        # directory may invoke the nested native suffix widget, after which a
        # zle -M update would corrupt multiline prompts (Bug 31).
        if (( i == _FINSH_IDX && !_FINSH_CANDS_PATH )); then
            item="[${_cand_disp}"
            (( is_dir )) && item+="/"
            item+="]"
            (( item_vis_len += 2 ))   # two brackets each occupy 1 column
        else
            item="${_cand_disp}"
            (( is_dir )) && item+="/"
        fi

        # A single item can itself reach or exceed the terminal width. Clip it
        # before row packing; wrapping logic alone cannot make that row safe.
        if (( item_vis_len > max_row_width )); then
            _finsh_clip_display "$item" "$max_row_width"
            item="$_FINSH_DISPLAY_TMP"
            item_vis_len=${(m)#item}
        fi
        [[ -n "$item" ]] || continue

        # Wrap at `>= cols`, not `> cols`: a row whose width reaches the full
        # terminal width wraps in the terminal, but the zle -M message still
        # carries only one newline for it. ZLE then undercounts the message
        # height and overwrites a multiline prompt (Bug 30). Keeping every row
        # strictly narrower than the terminal avoids the wrap entirely.
        if [[ -z "$line" ]]; then
            line="$item"
            line_vis_len=$item_vis_len
        elif (( line_vis_len + item_vis_len + 2 >= cols )); then
            out+=("$line")
            line="$item"
            line_vis_len=$item_vis_len
        else
            line+="  $item"
            (( line_vis_len += item_vis_len + 2 ))
        fi
    done
    [[ -n "$line" ]] && out+=("$line")

    # Append a truncation hint. Keep it on the last row only if the row stays
    # strictly narrower than the terminal; otherwise give it its own row (same
    # full-width wrap hazard as above).
    if (( _FINSH_TOTAL > $#_FINSH_CANDS )); then
        _more="(+$(( _FINSH_TOTAL - $#_FINSH_CANDS )) more)"
        _finsh_clip_display "$_more" "$max_row_width"
        _more="$_FINSH_DISPLAY_TMP"
        if [[ -n "$_more" ]]; then
            if (( $#out )) && (( ${(m)#out[-1]} + ${(m)#_more} + 2 < cols )); then
                out[-1]+="  $_more"
            else
                out+=("$_more")
            fi
        fi
    fi

    zle -M -- "${(F)out}"   # (F) joins with real newlines; (j:\n:) would emit literal \n
}

# Present filtered candidates: fill immediately on a single match, or enter show
# mode and render the candidate list on multiple matches.
# Usage: _finsh_present_candidates <pfx> <is_path:0|1> <path_dir> <word_pfx> <show_arr> <pool_arr>
# All locals use _fp_ prefix so zsh dynamic scoping cannot shadow caller arrays.
_finsh_present_candidates() {
    emulate -L zsh
    local _fp_pfx="$1" _fp_path_dir="$3" _fp_word_pfx="$4"
    local -i _fp_is_path=$2
    local -a _fp_show=( "${(@P)5}" )
    local -a _fp_pool=( "${(@P)6}" )

    _FINSH_CANDS_PATH=$_fp_is_path
    _FINSH_PATH_DIR="$_fp_path_dir"

    if (( $#_fp_show == 1 )); then
        local _fp_fill="${_fp_show[1]}"
        (( _fp_is_path )) && _fp_fill="${(q)_fp_fill}"
        LBUFFER="${_fp_pfx}${_fp_fill}"
        RBUFFER="$_FINSH_RBUF"
        (( _fp_is_path )) && _finsh_apply_path_suffix "$_fp_fill"
        zle reset-prompt
        return 0
    fi

    _FINSH_TOTAL=$#_fp_show
    (( _FINSH_MAX_CANDS > 0 && $#_fp_show > _FINSH_MAX_CANDS )) && _fp_show=( "${(@)_fp_show[1,$_FINSH_MAX_CANDS]}" )
    if (( _fp_is_path )); then
        _FINSH_CANDS=( "${(@q)_fp_show}" )
    else
        _FINSH_CANDS=( "${_fp_show[@]}" )
    fi
    _FINSH_PFX="$_fp_pfx"
    _FINSH_IDX=0
    _FINSH_SHOW_MODE=1
    _FINSH_SHOW_POOL=( "${_fp_pool[@]}" )
    _FINSH_SHOW_WORD_PFX="$_fp_word_pfx"
    _finsh_show_candidates
}

# ── compadd capture implementation ───────────────────────────────────────────
# Parse compadd arguments per zsh manual semantics:
#   - -O/-D/-A anywhere in a flag cluster: internal array filtering, skip call
#   - -a/-k: boolean mode switches affecting all positional args (including after --)
#   - arg-taking flags (-P -S -p -s -W -d -J -V -X -x -r -R -M -F -E -I -i -t -o):
#     consume the remainder of the current flag token if inline (e.g. -S/, -qS=),
#     or skip the next token only when the flag sits at the end of the token.
# Locals use _fc_ prefix so dynamic scoping cannot shadow caller arrays passed to -a/-k.
_finsh_compadd_hook() {
    emulate -L zsh
    local -i _fc_i=1 _fc_j _fc_skip=0 _fc_end_opts=0
    local _fc_mode="" _fc_arg _fc_ch _fc_w
    local -a _fc_words=()

    while (( _fc_i <= $# )); do
        _fc_arg="${@[$_fc_i]}"
        if (( _fc_skip )); then
            _fc_skip=0; (( _fc_i++ )); continue
        fi
        if (( _fc_end_opts )); then
            _fc_words+=( "$_fc_arg" )
            (( _fc_i++ )); continue
        fi
        if [[ "$_fc_arg" == "--" ]]; then
            _fc_end_opts=1
        elif [[ "$_fc_arg" == -?* ]]; then
            for (( _fc_j = 2; _fc_j <= ${#_fc_arg}; _fc_j++ )); do
                _fc_ch="${_fc_arg[$_fc_j]}"
                case "$_fc_ch" in
                    O|A|D) return 0 ;;
                    a) _fc_mode="a" ;;
                    k) _fc_mode="k" ;;
                    P|S|p|s|W|d|J|V|X|x|r|R|M|F|t|o|E|I|i)
                        (( _fc_j == ${#_fc_arg} )) && _fc_skip=1
                        break
                        ;;
                esac
            done
        else
            _fc_words+=( "$_fc_arg" )
        fi
        (( _fc_i++ ))
    done

    case "$_fc_mode" in
        a)
            for _fc_w in "${_fc_words[@]}"; do
                [[ -n "$_fc_w" ]] && (( ${(P)#_fc_w} )) && _FINSH_POOL+=( "${(@P)_fc_w}" )
            done
            ;;
        k)
            for _fc_w in "${_fc_words[@]}"; do
                [[ -n "$_fc_w" ]] && (( ${(P)#_fc_w} )) && _FINSH_POOL+=( "${(@kP)_fc_w}" )
            done
            ;;
        *)
            _FINSH_POOL+=( "${_fc_words[@]}" )
            ;;
    esac
    return 0
}

# Must be defined at the top level (global scope) so that the completion widget
# created by zle -C can call it.
#
# Key point: compadd can only be overridden by a function inside a completion
# context established with zle -C. Calling `zle complete-word` directly from a
# normal widget goes through the C layer and skips function lookup.
_finsh_capture() {
    emulate -L zsh
    # Override compadd inside the completion context to capture candidates into
    # the global staging area. We do NOT call builtin compadd — doing so would
    # write candidates into zsh's completion buffer, causing zsh to prompt
    # "do you wish to see all N possibilities?" after the context exits.
    # Always return 0 (simulate success) so completion functions don't fall
    # back to alternative branches and miss candidates.
    function compadd() { _finsh_compadd_hook "$@"; }

    # Trigger completion in priority order
    if   (( ${+functions[_main_complete]} )); then _main_complete
    elif (( ${+functions[_complete]}      )); then _complete
    else
        # Call the command's completion function directly (bypass dispatcher)
        local _cmd="${words[1]-}" _cfunc="${_comps[${words[1]-}]-}"
        [[ -n "$_cfunc" ]] && "$_cfunc"
    fi
    # unfunction compadd is handled by the widget's always block; no need to repeat here
}

# ── Path completion ───────────────────────────────────────────────────────────
# Called when word contains /. Returns 0 if handled (widget should return),
# or 1 if the word is not a path (caller continues).
# Reads:  $1=word, $2=prefix (unchanged portion before the cursor)
# Writes: _FINSH_CANDS / _FINSH_PFX / _FINSH_IDX / LBUFFER (ZLE state)
_finsh_try_path() {
    emulate -L zsh
    setopt extendedglob nullglob
    local _word="$1" _prefix="$2"
    [[ "$_word" == */* ]] || return 1

    local dir base
    if [[ "$_word" == */ ]]; then
        dir="${_word%/}"
        base=""
    else
        dir="${_word:h}"
        base="${_word:t}"
    fi
    # When base is empty (trailing slash), fall back to native completion.
    # When base is less than 1 character, do nothing.
    (( ${#base} >= 1 )) || { [[ "$_word" == */ ]] && zle complete-word; return 0; }

    _finsh_expand_tilde "$dir"
    local xdir="${(Q)_FINSH_TILDE_TMP}"   # remove shell quoting (e.g. "my\ dir") for filesystem lookup
    local sep="${dir%/}/"                  # normalise separator: strip trailing / then add it back,
                                           # avoiding double slashes when dir="/"
    local xbase="${xdir%/}"                # strip trailing / to prevent "//" in path concatenation
    local path_dir="${xbase:-/}"
    local -a names
    if [[ -z "$xbase" ]]; then
        names=( /*(DN) )     # root dir: glob directly, results are /Applications etc.
    else
        names=( "${xbase}"/*(DN) )
    fi
    names=( "${names[@]#${xbase}/}" )  # strip directory prefix, keep only filenames

    if (( $#names == 0 )); then zle complete-word; return 0; fi

    _finsh_filter "$base" "${names[@]}"
    # The basename has already gone through every fuzzy-match pass. If none
    # matched, keep the user's input unchanged instead of dumping the directory.
    (( $#_FINSH_FILTERED )) || return 0
    local -a show=( "${_FINSH_FILTERED[@]}" )

    _finsh_present_candidates "${_prefix}${sep}" 1 "$path_dir" "" show names
    return 0
}

# ── Current directory file completion ──────────────────────────────────────────
# Lists files/dirs/symlinks in the current directory (including dotfiles via D
# qualifier).  Used as a fallback when subcommand/option completion produces no
# results and the word doesn't look like a flag.
# Returns 0 on success (candidates shown or single match filled), 1 on failure.
_finsh_try_curdir() {
    emulate -L zsh
    setopt extendedglob nullglob
    local _word="$1" _prefix="$2"
    local -a names=( *(DN) )
    (( $#names )) || return 1

    _finsh_filter "$_word" "${names[@]}"
    local -a show
    if (( $#_FINSH_FILTERED )); then
        show=("${_FINSH_FILTERED[@]}")
    elif [[ -z "$_word" ]]; then
        show=("${names[@]}")
    else
        return 1
    fi

    _finsh_present_candidates "$_prefix" 1 "$PWD" "" show names
    return 0
}

# ── Shell-segment command resolution ─────────────────────────────────────────
# Resolve the command in the current segment and skip wrapper commands, wrapper
# flags, and inline shell variable assignments. Keeping this in one helper
# ensures command-position detection and subcommand collection agree for
# prefixes such as "env -i FOO=bar" or "RUSTC_WRAPPER='' cargo".
_finsh_resolve_segment() {
    emulate -L zsh
    local _prefix="$1"
    _FINSH_SEG_TOKENS=( ${(Az)_prefix} )
    _FINSH_SEG_START=1
    _FINSH_SEG_CMD=""

    local _ti
    for (( _ti = 1; _ti <= ${#_FINSH_SEG_TOKENS}; _ti++ )); do
        case "${_FINSH_SEG_TOKENS[$_ti]}" in
            '&&'|'||'|';'|'|'|'|&'|'&'|'(') _FINSH_SEG_START=$(( _ti + 1 )) ;;
        esac
    done

    local _tok _flag_takes_arg
    while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
        _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
        # Skip inline shell variable assignments (e.g. FOO=bar cmd)
        if [[ "$_tok" =~ '^[A-Za-z_][A-Za-z0-9_]*=' ]]; then
            (( _FINSH_SEG_START++ ))
            continue
        fi
        case "$_tok" in
            sudo|doas)
                (( _FINSH_SEG_START++ ))
                while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
                    _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
                    [[ "$_tok" == "--" ]] && { (( _FINSH_SEG_START++ )); break; }
                    [[ "$_tok" == -* ]] || break
                    _flag_takes_arg=0
                    [[ "$_tok" =~ '^-[ugCDhprtUacL]$' ]] && _flag_takes_arg=1
                    (( _FINSH_SEG_START++ ))
                    (( _flag_takes_arg )) && (( _FINSH_SEG_START++ ))
                done
                ;;
            nice)
                (( _FINSH_SEG_START++ ))
                while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
                    _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
                    [[ "$_tok" == "--" ]] && { (( _FINSH_SEG_START++ )); break; }
                    [[ "$_tok" == -* ]] || break
                    _flag_takes_arg=0
                    [[ "$_tok" == "-n" ]] && _flag_takes_arg=1
                    (( _FINSH_SEG_START++ ))
                    (( _flag_takes_arg )) && (( _FINSH_SEG_START++ ))
                done
                ;;
            ionice)
                (( _FINSH_SEG_START++ ))
                while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
                    _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
                    [[ "$_tok" == "--" ]] && { (( _FINSH_SEG_START++ )); break; }
                    [[ "$_tok" == -* ]] || break
                    _flag_takes_arg=0
                    [[ "$_tok" =~ '^-[cnpPu]$' ]] && _flag_takes_arg=1
                    (( _FINSH_SEG_START++ ))
                    (( _flag_takes_arg )) && (( _FINSH_SEG_START++ ))
                done
                ;;
            strace|ltrace)
                (( _FINSH_SEG_START++ ))
                while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
                    _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
                    [[ "$_tok" == "--" ]] && { (( _FINSH_SEG_START++ )); break; }
                    [[ "$_tok" == -* ]] || break
                    _flag_takes_arg=0
                    [[ "$_tok" =~ '^-[eopsuESO]$' ]] && _flag_takes_arg=1
                    (( _FINSH_SEG_START++ ))
                    (( _flag_takes_arg )) && (( _FINSH_SEG_START++ ))
                done
                ;;
            exec)
                (( _FINSH_SEG_START++ ))
                while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
                    _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
                    [[ "$_tok" == "--" ]] && { (( _FINSH_SEG_START++ )); break; }
                    [[ "$_tok" == -* ]] || break
                    _flag_takes_arg=0
                    [[ "$_tok" == "-a" ]] && _flag_takes_arg=1
                    (( _FINSH_SEG_START++ ))
                    (( _flag_takes_arg )) && (( _FINSH_SEG_START++ ))
                done
                ;;
            command|noglob|nocorrect|time|pkexec)
                (( _FINSH_SEG_START++ ))
                while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
                    _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
                    [[ "$_tok" == "--" ]] && { (( _FINSH_SEG_START++ )); break; }
                    [[ "$_tok" == -* ]] || break
                    (( _FINSH_SEG_START++ ))
                done
                ;;
            env)
                (( _FINSH_SEG_START++ ))
                while (( _FINSH_SEG_START <= $#_FINSH_SEG_TOKENS )); do
                    _tok="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
                    if [[ "$_tok" == "--" ]]; then
                        (( _FINSH_SEG_START++ )); break
                    elif [[ "$_tok" == -* ]]; then
                        _flag_takes_arg=0
                        [[ "$_tok" =~ '^-[uCSP]$' ]] && _flag_takes_arg=1
                        (( _FINSH_SEG_START++ ))
                        (( _flag_takes_arg )) && (( _FINSH_SEG_START++ ))
                    elif [[ "$_tok" == *=* ]]; then
                        (( _FINSH_SEG_START++ ))
                    else
                        break
                    fi
                done
                ;;
            *) break ;;
        esac
    done
    _FINSH_SEG_CMD="${(Q)_FINSH_SEG_TOKENS[$_FINSH_SEG_START]-}"
}

# Classify whether executing `<argv...> --help` is safe during Tab completion.
# On BSD/macOS, tools like rm/mv/mkdir/cp stop option parsing at the first
# positional argument, so `rm -rf dir --help` would delete `dir` on Tab!
# Interpreters (python, node, sh, ...) would execute a script argument.
# Return codes:
#   0 – safe to execute full prefix + --help
#   1 – unsafe/destructive/POSIX tool: skip --help completely (let man fallback handle)
#   2 – interpreter/shell: strip arguments and execute only `<cmd> --help`
_finsh_help_safe_cmd() {
    emulate -L zsh
    case "$1" in
        rm|rmdir|mv|cp|ln|mkdir|mkfifo|mknod|touch|chmod|chown|chgrp|chflags|\
        dd|truncate|shred|unlink|tee|ssh|scp|sftp|kill|killall|pkill|\
        reboot|shutdown|halt|poweroff|open|xdg-open|osascript|diskutil|\
        mount|umount|fsck|crontab|lp|lpr)
            return 1
            ;;
        sh|bash|zsh|dash|ksh|fish|csh|tcsh|python|python2|python3|perl|ruby|\
        node|deno|bun|php|lua|awk|gawk|sed|xargs)
            return 2
            ;;
        *)
            return 0
            ;;
    esac
}

# ── Subcommand / option candidate collection ──────────────────────────────────
# Input:  $1=word, $2=prefix (portion before the cursor)
# Output written to global variables (avoids subshell):
#   _FINSH_POOL_TMP  – collected candidate pool
#   _FINSH_REG_TMP   – whether a registered completion function exists (0/1)
#   _FINSH_WORD_TMP  – word possibly modified (opts-only tools get "--" prepended)
#
# The --help path is attempted in three situations:
#   ① No registered completion function (e.g. zig, hx before installation)
#   ② Registered function exists but the hook captured nothing — _arguments-based
#      functions (e.g. _hx) use the comparguments C builtin, which bypasses the
#      function-level compadd hook, leaving the pool permanently empty
#   ③ word starts with - but all hooked candidates are non-option values
#      (e.g. _wget's _urls → _files)
_finsh_collect_subcmd_pool() {
    emulate -L zsh
    local _word="$1" _prefix="$2"
    _FINSH_POOL_TMP=()
    _FINSH_REG_TMP=0
    _FINSH_WORD_TMP="$_word"

    # Find the command of the current shell segment and skip wrappers such as
    # sudo/env.  The same helper is used by _finsh_complete for position detection.
    _finsh_resolve_segment "$_prefix"
    local -a _pfx_tokens=( "${_FINSH_SEG_TOKENS[@]}" )
    local _seg_start=$_FINSH_SEG_START
    local _cmd="$_FINSH_SEG_CMD"

    # ── j: complete from directory history ───────────────────────────────────
    # Expand every recorded path into all its components so that any level can
    # be matched: history has /Users/edh/dev/shell/finsh → pool includes
    # "Users", "edh", "dev", "shell", "finsh" (empty leading segment filtered).
    # Pool format: "component → /path/prefix" for every (component, ancestor)
    # pair derived from _FINSH_DIR_HIST.  The component is at the front so the
    # first-letter pre-filter and prefix matching work normally.  After the user
    # selects a candidate, _finsh_jump() extracts the path after → and cds there.
    if (( ${_FINSH_JUMP_CMDS[(I)$_cmd]} )); then
        if (( $#_FINSH_DIR_HIST == 0 )); then
            zle -M -- "${_cmd}: no directory history"
            return
        fi
        local -a _j_pool=() _jparts=()
        local _jd _jseg _jpath _ji
        for _jd in "${_FINSH_DIR_HIST[@]}"; do
            _jparts=( ${(s:/:)_jd} )
            for (( _ji = 1; _ji <= ${#_jparts}; _ji++ )); do
                _jseg="${_jparts[$_ji]}"
                [[ -z "$_jseg" ]] && continue
                _jpath="/${(j:/:)_jparts[1,$_ji]}"
                if [[ "$_jpath" == "$HOME" || "$_jpath" == "$HOME/"* ]]; then
                    _jpath="~${_jpath#$HOME}"
                fi
                _j_pool+=( "${_jseg} → ${_jpath}" )
            done
        done
        _FINSH_POOL_TMP=( ${(u)_j_pool} )
        return
    fi

    if (( ${+_comps} )) && [[ "${(t)_comps}" == association* && -n "${_comps[$_cmd]-}" ]]; then
        # ── Registered completion function: use the zle -C capture path ──────
        _FINSH_REG_TMP=1
        # Use zle -C to establish a proper completion context; inside this
        # context, compadd can be overridden by a function.
        _FINSH_POOL=()
        zle -C _finsh_cap complete-word _finsh_capture
        local slbuf=$LBUFFER srbuf=$RBUFFER
        {
            # Remove the current word so zsh generates a full candidate list
            # from context with an empty word
            LBUFFER="$_prefix"
            RBUFFER=""
            CURSOR=${#LBUFFER}
            zle _finsh_cap 2>/dev/null
        } always {
            LBUFFER="$slbuf"
            RBUFFER="$srbuf"
            zle -D _finsh_cap 2>/dev/null
            unfunction compadd 2>/dev/null   # clean up in case of abnormal exit
        }
        _FINSH_POOL_TMP=( "${_FINSH_POOL[@]}" )
        _FINSH_POOL=()
    fi

    # ── compadd captured nothing, or no registered function: parse $cmd --help ─
    if [[ -n "$_cmd" ]] && {
        (( $#_FINSH_POOL_TMP == 0 )) ||
        { [[ "$_word" == -* ]] && (( ${#${(M)_FINSH_POOL_TMP:#-*}} == 0 )) }
    }; then
        _FINSH_POOL_TMP=()   # discard irrelevant candidates (e.g. filenames); use --help results instead
        # Preserve the complete argv prefix when safe.  Dropping option tokens
        # while retaining their values turns "cmd --profile prod" into "cmd prod".
        # (Q) removes the lexical quoting retained by ${(z)} before direct execution.
        local -a _help_words=( "${(@Q)_pfx_tokens[$_seg_start,-1]}" )
        local -i _help_safety=0
        _finsh_help_safe_cmd "${_help_words[1]:t}"
        _help_safety=$?
        (( _help_safety == 2 )) && _help_words=( "${_help_words[1]}" )

        if (( _help_safety != 1 )) && {
            [[ -n "${commands[${_help_words[1]}]-}" ]] || [[ "${_help_words[1]}" == */* && -x "${_help_words[1]}" ]]
        }; then
            # Cache key = joined command words; same subcommand path is only forked once per session
            local _cache_key="${(j: :)_help_words}"
            local _help_out=""
            if [[ -n "${_FINSH_HELP_CACHE[$_cache_key]+x}" ]]; then
                _help_out="${_FINSH_HELP_CACHE[$_cache_key]}"
            else
                _help_out="$(_finsh_run_with_timeout 3 "${_help_words[@]}" --help 2>&1)"
                _FINSH_HELP_CACHE[$_cache_key]="$_help_out"
            fi

            if [[ -n "$_help_out" ]]; then
                _finsh_parse_help "$_help_out" "${_help_words[1]}"
                if [[ "$_word" == -* ]]; then
                    _FINSH_POOL_TMP=( "${_FINSH_PARSE_OPTS[@]}" )
                elif (( $#_FINSH_PARSE_SUBCMDS )); then
                    _FINSH_POOL_TMP=( "${_FINSH_PARSE_SUBCMDS[@]}" )
                elif (( $#_FINSH_PARSE_OPTS )); then
                    # No subcommands but options exist (e.g. node, hx).
                    # Route to the opts pool; prepend "--" to a non-empty word so
                    # that "bu" can match "--build-sea".
                    _FINSH_POOL_TMP=( "${_FINSH_PARSE_OPTS[@]}" )
                    [[ -n "$_word" ]] && _FINSH_WORD_TMP="--${_word}"
                fi
            fi
        fi
    fi

    # ── --help yielded nothing: try parsing the man page ─────────────────────
    # Applicable when: --help is absent (BSD/POSIX tools like ssh, cp, find)
    # or --help only outputs a usage line with nothing parseable.
    # Man page options are typically single-dash -x; the user must explicitly
    # type "-" to route to the options pool (the "--" prefix trick is not applied).
    # Note: tmux commands are spread across sub-sections (CLIENTS AND SESSIONS, etc.)
    # rather than a COMMANDS section — man parsing is ineffective for tmux;
    # use `tmux list-commands` instead.
    #
    # Shared globals note: _finsh_parse_man writes to the same _FINSH_PARSE_SUBCMDS
    # and _FINSH_PARSE_OPTS arrays as _finsh_parse_help (both clear them at the
    # start).  This is safe here because we only reach this path when
    # _FINSH_POOL_TMP is empty — the parse_help results (if any) were already
    # consumed into _FINSH_POOL_TMP above.  Do NOT call both parsers and expect
    # both sets of results to coexist in those globals simultaneously.
    if [[ -n "$_cmd" ]] && (( $#_FINSH_POOL_TMP == 0 )); then
        local _man_cache_key="man:${_cmd}"
        local _man_out
        if [[ -n "${_FINSH_HELP_CACHE[$_man_cache_key]+x}" ]]; then
            _man_out="${_FINSH_HELP_CACHE[$_man_cache_key]}"
        else
            _man_out="$(_finsh_run_with_timeout 3 man -P cat "$_cmd" 2>/dev/null | col -bx)"
            _FINSH_HELP_CACHE[$_man_cache_key]="$_man_out"
        fi
        if [[ -n "$_man_out" ]]; then
            _finsh_parse_man "$_man_out"
            if [[ "$_word" == -* ]]; then
                _FINSH_POOL_TMP=( "${_FINSH_PARSE_OPTS[@]}" )
            elif (( $#_FINSH_PARSE_SUBCMDS )); then
                _FINSH_POOL_TMP=( "${_FINSH_PARSE_SUBCMDS[@]}" )
            # Man page options are single-dash -x; no "--" prefix routing
            # (user must type "-" explicitly to complete options)
            fi
        fi
    fi
}

# ── ZLE widget ────────────────────────────────────────────────────────────────
_finsh_complete() {
    emulate -L zsh
    setopt extendedglob nullglob

    # ── Tab in show mode: fill first candidate, enter cycle mode ─────────────
    # Does not rely on LASTWIDGET (the user may have typed characters during show mode)
    if (( _FINSH_SHOW_MODE )) && (( $#_FINSH_CANDS )); then
        _FINSH_SHOW_MODE=0
        _FINSH_SHOW_POOL=()
        _FINSH_SHOW_WORD_PFX=""
        _FINSH_IDX=1
        LBUFFER="${_FINSH_PFX}${_FINSH_CANDS[1]}"
        RBUFFER="$_FINSH_RBUF"
        # A nested completion widget clears/owns the status area while applying
        # a native suffix. Redrawing it with zle -M here corrupts multiline
        # prompts; only redraw when no suffix widget ran (Bug 31).
        _finsh_apply_path_suffix "${_FINSH_CANDS[1]}" || _finsh_show_candidates
        return
    fi

    # ── Tab in cycle mode: advance to the next candidate ─────────────────────
    # A directory candidate may include an active native `/` suffix. It remains
    # part of the cycle only while SUFFIX_ACTIVE is set; typing `/` confirms it,
    # so the next Tab starts completion inside that directory instead.
    local _cycle_expected="${_FINSH_PFX}${_FINSH_CANDS[$_FINSH_IDX]-}" _cycle_matches=0
    if [[ "$LBUFFER" == "$_cycle_expected" ]]; then
        _cycle_matches=1
    elif (( SUFFIX_ACTIVE )) && [[ "$LBUFFER" == "${_cycle_expected}/" ]]; then
        _cycle_matches=1
    fi
    # Invoking the dedicated completion widget makes it LASTWIDGET even though
    # it was called from this widget. Treat it as part of the same completion
    # cycle while its native suffix is active.
    if [[ "$LASTWIDGET" == "_finsh_complete" || "$LASTWIDGET" == "_finsh_suffix" ]] \
        && (( $#_FINSH_CANDS && _cycle_matches )); then
        _FINSH_IDX=$(( (_FINSH_IDX % $#_FINSH_CANDS) + 1 ))
        LBUFFER="${_FINSH_PFX}${_FINSH_CANDS[$_FINSH_IDX]}"
        RBUFFER="$_FINSH_RBUF"
        _finsh_apply_path_suffix "${_FINSH_CANDS[$_FINSH_IDX]}" || _finsh_show_candidates
        return
    fi

    # ── New completion round: reset all state ─────────────────────────────────
    _finsh_reset_state

    # A history autosuggestion still occupies POSTDISPLAY when Tab is pressed. A
    # long suggestion can wrap the command-line row; clearing it without a redraw
    # leaves that wrapped tail on screen. Clear it and reset-prompt before drawing
    # the candidate list so the display starts from a clean, correctly-counted
    # layout (Bug 30).
    if [[ -n "$POSTDISPLAY" ]]; then
        POSTDISPLAY=""
        _finsh_clear_sug_highlight
        zle reset-prompt
    fi

    local lbuf=$LBUFFER

    # ── Compute the right part of the current word in RBUFFER (mid-line) ─────
    # When the cursor is inside a word (e.g. "--dr|y-run"), RBUFFER starts with
    # the remainder of that word ("y-run ...").  Strip those leading non-space
    # characters so that after filling a candidate the buffer is clean.
    # When the cursor is already at a word boundary (space or end-of-line) this
    # simply sets _FINSH_RBUF equal to the full RBUFFER.
    local _rword=""
    [[ "$RBUFFER" =~ '^([^[:space:]]*)' ]] && _rword="$match[1]"
    _FINSH_RBUF="${RBUFFER[${#_rword}+1,-1]}"

    local word prefix

    # Trailing whitespace → cursor is at the start of a new word; current word is empty
    if [[ "$lbuf" =~ '[[:space:]]$' ]] || [[ -z "$lbuf" ]]; then
        word=""; prefix="$lbuf"
    else
        local words=(${(z)lbuf})
        word="${words[-1]-}"
        prefix="${lbuf[1,-${#word}-1]}"   # index-based: avoids glob matching (~ and other metacharacters)
    fi

    # ── Environment variable completion ($VAR, ${VAR) ──────────────────────────
    # Only match bare $VAR / ${VAR without '/'; paths like $HOME/dev/... fall through
    # (or remain unexpanded if native completion handles them).
    if [[ "$word" == \$* && "$word" != */* ]]; then
        local _var_prefix_char="\$"
        local _var_word="${word#\$}"
        _var_word="${_var_word#\{}"   # strip ${ opening
        if [[ "$word" == \$\{* ]]; then
            _var_prefix_char='${'
        fi
        local -a _var_pool=( ${(k)parameters} )
        _finsh_filter "$_var_word" "${_var_pool[@]}"
        local -a _var_show
        if (( $#_FINSH_FILTERED )); then
            _var_show=("${_FINSH_FILTERED[@]}")
        elif [[ -z "$_var_word" ]]; then
            _var_show=("${_var_pool[@]}")
        else
            return
        fi
        _finsh_present_candidates "${prefix}${_var_prefix_char}" 0 "" "" _var_show _var_pool
        return
    fi

    # ── --flag=<value> completion ──────────────────────────────────────────────
    # When word is "--config=./src" or "--config=val", split on the first '='
    # and treat the value part as a path if it contains '/', otherwise
    # complete current-dir files.
    if [[ "$word" == --*=* ]]; then
        local _eq_flag="${word%%=*}="    # e.g. "--config="
        local _eq_val="${word#*=}"       # e.g. "./src" or "foo"
        local _eq_prefix="${prefix}${_eq_flag}"
        if [[ "$_eq_val" == */* ]]; then
            _finsh_try_path "$_eq_val" "$_eq_prefix"
        else
            _finsh_try_curdir "$_eq_val" "$_eq_prefix"
        fi
        return
    fi

    # ── Path completion ────────────────────────────────────────────────────────
    # This must follow --flag=<value>; otherwise "--config=./src" is treated as
    # a path whose directory is literally "--config=.".
    if [[ "$word" == */* ]]; then
        _finsh_try_path "$word" "$prefix"
        return
    fi

    # ── Detect position: command-name vs argument ─────────────────────────────
    # No resolved command means the current word is still the command name.  This
    # also handles "env FOO=bar gi<Tab>" and operators ending a shell segment.
    _finsh_resolve_segment "$prefix"
    local _is_arg=1 _is_jump=0
    [[ -z "$_FINSH_SEG_CMD" ]] && _is_arg=0
    (( _is_arg && ${_FINSH_JUMP_CMDS[(I)$_FINSH_SEG_CMD]} )) && _is_jump=1

    # Argument position with empty word: list current directory files
    # (e.g. "ls <tab>" shows files; "git <tab>" shows files; type a letter for subcommands).
    # Jump commands (j <tab>) skip curdir so they list directory history instead.
    if (( _is_arg && ! _is_jump )) && (( ${#word} < 1 )); then
        _finsh_try_curdir "" "$prefix" && return
    fi

    # Command name completion (and non-jump commands): don't trigger on < 1 char
    (( _is_jump || ${#word} >= 1 )) || return

    local -a pool=()
    local _registered=0
    local raw_word="$word"   # save the original word before _finsh_collect_subcmd_pool may modify it

    # ── Command name completion ───────────────────────────────────────────────
    if (( ! _is_arg )); then
        pool=(
            ${(k)commands}
            ${(k)functions[(I)[^_]*]}
            ${(k)aliases}
            ${(k)builtins}
        )

    # ── Subcommand / option completion ───────────────────────────────────────
    else
        _finsh_collect_subcmd_pool "$word" "$prefix"
        pool=( "${_FINSH_POOL_TMP[@]}" )
        _registered=$_FINSH_REG_TMP
        word="$_FINSH_WORD_TMP"
    fi

    # opts-only tools prepend "--" to word (e.g. "bu" → "--bu");
    # record the prefix for show-mode re-filtering
    _FINSH_SHOW_WORD_PFX=""
    (( ${#word} > ${#raw_word} )) && _FINSH_SHOW_WORD_PFX="${word[1,${#word}-${#raw_word}]}"

    pool=( ${(u)pool} )   # deduplicate

    if (( $#pool == 0 )); then
        # Jump commands already displayed a "no directory history" message if empty;
        # do not overwrite it with curdir or native completion.
        (( _is_jump )) && return
        # Argument position with non-flag word: try current directory files
        if (( _is_arg )) && [[ "$raw_word" != -* ]]; then
            _finsh_try_curdir "$raw_word" "$prefix" && return
        fi
        # Registered completion function but pool is empty: the function ran and
        # produced no results (e.g. just in a directory without a justfile).
        #   → exit silently; do not fall back to zle complete-word to avoid
        #     producing incorrect completions.
        # No registered function and --help also yielded nothing: fall back to
        # native completion (usually file completion).
        (( _registered )) || zle complete-word
        return
    fi

    # ── Multi-pass filtering ──────────────────────────────────────────────────
    _finsh_filter "$word" "${pool[@]}"
    local -a show
    if (( $#_FINSH_FILTERED )); then
        show=("${_FINSH_FILTERED[@]}")
    elif [[ -z "$word" ]]; then
        show=("${pool[@]}")   # show everything when word is empty (e.g. j <tab>)
    elif (( _is_arg && ! _is_jump )) && [[ "$raw_word" != -* ]]; then
        # Subcommand/option match failed; try current directory files
        # (e.g. "ls .<tab>" → list dotfiles)
        _finsh_try_curdir "$raw_word" "$prefix" && return
        return
    else
        return   # input present but no match — exit silently, let the user keep typing
    fi

    _finsh_present_candidates "$prefix" 0 "" "$_FINSH_SHOW_WORD_PFX" show pool
}

# ── History autosuggestion ────────────────────────────────────────────────────
# Searches $history from the most recent entry backwards for the first command
# that starts with needle and is longer than needle.
# Result is written to global _FINSH_SUGGESTION (avoids subshell overhead).
_finsh_search_history() {
    emulate -L zsh
    local needle="$1"
    _FINSH_SUGGESTION=""
    [[ -z "$needle" ]] && return

    # Rebuild only when history changes, not on every pre-redraw keystroke.
    # The event check is required once history reaches HISTSIZE: a new event then
    # replaces an old one without changing $#history.
    if (( $#history != _FINSH_HIST_SIZE || HISTCMD != _FINSH_HIST_EVENT )); then
        _FINSH_HIST_NUMS=( ${(Onk)history} )   # no outer quotes — see AGENTS.md Bug 13
        _FINSH_HIST_SIZE=$#history
        _FINSH_HIST_EVENT=$HISTCMD
    fi

    local num entry
    for num in "${_FINSH_HIST_NUMS[@]}"; do
        entry="${history[$num]}"
        if [[ "$entry" == "${needle}"* ]] && [[ "$entry" != "$needle" ]]; then
            _FINSH_SUGGESTION="${entry#$needle}"
            return
        fi
    done
}

# Refresh POSTDISPLAY + region_highlight.
# Not updated during the completion cycle (zeroed by _finsh_pre_redraw);
# hidden when cursor is not at end of line.
# When LBUFFER is unchanged, reuse the cache to avoid re-sorting $history on every pre-redraw.
_finsh_update_suggestion() {
    emulate -L zsh
    # Clear old autosuggestion highlights owned by this plugin.
    _finsh_clear_sug_highlight

    if (( $#_FINSH_CANDS )) || (( CURSOR != ${#BUFFER} )); then
        POSTDISPLAY=""
        return
    fi

    # LBUFFER unchanged: reuse cached suggestion
    if [[ "$LBUFFER" != "$_FINSH_SUGGESTION_NEEDLE" ]]; then
        _finsh_search_history "$LBUFFER"
        _FINSH_SUGGESTION_NEEDLE="$LBUFFER"
    fi

    POSTDISPLAY="$_FINSH_SUGGESTION"
    if [[ -n "$_FINSH_SUGGESTION" ]]; then
        local p=${#BUFFER}
        region_highlight+=( "${p} $((p + ${#_FINSH_SUGGESTION})) ${_FINSH_SUGGEST_STYLE} memo=finsh-sug" )
    fi
}

# Right arrow: accept the full suggestion when one is shown; otherwise fall
# back to ordinary forward-char.
_finsh_autosuggest_accept() {
    emulate -L zsh
    if [[ -n "$_FINSH_SUGGESTION" && "$POSTDISPLAY" == "$_FINSH_SUGGESTION" ]]; then
        LBUFFER="${LBUFFER}${POSTDISPLAY}"
        POSTDISPLAY=""
        _finsh_clear_sug_highlight
        _FINSH_SUGGESTION=""
        _FINSH_SUGGESTION_NEEDLE="$LBUFFER"
    else
        zle forward-char
    fi
}

# Ctrl+Right / Option+Right / Alt+F: accept just the next word of the suggestion.
# Mimics Fish's partial-word acceptance.
_finsh_autosuggest_accept_word() {
    emulate -L zsh
    if [[ -n "$_FINSH_SUGGESTION" && "$POSTDISPLAY" == "$_FINSH_SUGGESTION" ]]; then
        # Extract the next word from the suggestion (leading spaces + non-spaces)
        local rest="$POSTDISPLAY"
        local accepted
        if [[ "$rest" =~ '^[[:space:]]*[^[:space:]]+' ]]; then
            accepted="$MATCH"
        else
            accepted="$rest"  # only whitespace left: accept all
        fi
        LBUFFER="${LBUFFER}${accepted}"
        POSTDISPLAY="${rest:${#accepted}}"
        if [[ -z "$POSTDISPLAY" ]]; then
            _finsh_clear_sug_highlight
            _FINSH_SUGGESTION=""
            _FINSH_SUGGESTION_NEEDLE="$LBUFFER"
        else
            _FINSH_SUGGESTION="$POSTDISPLAY"
            _FINSH_SUGGESTION_NEEDLE="$LBUFFER"
            # Update region_highlight for the new POSTDISPLAY range
            _finsh_clear_sug_highlight
            local p=${#BUFFER}
            region_highlight+=( "${p} $((p + ${#POSTDISPLAY})) ${_FINSH_SUGGEST_STYLE} memo=finsh-sug" )
        fi
    else
        zle forward-word
    fi
}

# ── Wrap accept-line: clear suggestion before final render ────────────────────
# zle-line-finish fires after ZLE has finished the final render, so clearing
# POSTDISPLAY there is too late. We must clear it the moment accept-line is
# called to prevent the grey suggestion text from being printed to the terminal
# along with the accepted line.
#
# Root cause: zle-line-pre-redraw fires once more after accept-line, triggering
# _finsh_update_suggestion again. If _FINSH_SUGGESTION_NEEDLE were reset to "",
# update-sug would see LBUFFER != needle, re-search history, write the suggestion
# back to POSTDISPLAY, and the grey text would appear in the final render.
# Fix: set needle to the current LBUFFER (not ""), so update-sug hits the cache
# and reuses the already-cleared _FINSH_SUGGESTION="", keeping POSTDISPLAY empty.
#
# Plugin chaining: save whatever accept-line currently resolves to (built-in or
# another plugin's wrapper) before we override it.  Our wrapper calls the saved
# widget via `zle _finsh_orig_accept_line`, forming a correct chain regardless
# of load order:
#   other-plugin-before → _finsh_accept_line → _finsh_orig_accept_line(=other-before)
#   other-plugin-after  → other-after → _finsh_orig_accept_line(=_finsh_accept_line) → built-in
# Using `.accept-line` (the hard-coded built-in) would bypass every other
# plugin's wrapper and break the chain.
# Guard: only capture the real accept-line once; re-sourcing would otherwise
# make _finsh_orig_accept_line point back to _finsh_accept_line → infinite loop.
_finsh_accept_line() {
    emulate -L zsh
    _finsh_reset_state
    POSTDISPLAY=""
    _finsh_clear_sug_highlight
    _FINSH_SUGGESTION=""
    _FINSH_SUGGESTION_NEEDLE="$LBUFFER"   # lock needle to prevent pre-redraw from re-searching history
    _FINSH_HIST_EVENT=-1                   # force refresh even when history is already at HISTSIZE
    zle _finsh_orig_accept_line
}

# ── Show-mode exit helper ─────────────────────────────────────────────────────
# Resets all show-mode state and clears the candidate menu.
# Called from _finsh_pre_redraw in three exit paths: backspace into prefix
# region, word too short, and no filter match.
_finsh_exit_show_mode() {
    emulate -L zsh
    _finsh_reset_state
    POSTDISPLAY=""
    zle -M -- ""
    _finsh_update_suggestion
}

# ── Auto-clear candidate menu ─────────────────────────────────────────────────
# zle-line-pre-redraw fires before every redraw. If the last widget was not this
# one, the user performed some other action (Backspace, typing, arrow keys, etc.),
# so we clear the menu and cycle state.
_finsh_pre_redraw() {
    emulate -L zsh
    if [[ "$LASTWIDGET" == "_finsh_complete" || "$LASTWIDGET" == "_finsh_suffix" ]]; then
        # _finsh_suffix is nested inside _finsh_complete but becomes LASTWIDGET.
        # Preserve cycle state in both cases. Keep POSTDISPLAY empty while cycling
        # (any lingering autosuggestion was already cleared + reset-prompt on Tab).
        POSTDISPLAY=""
        _finsh_clear_sug_highlight
        return
    fi

    # ── Show mode: live re-filter candidate list as the user types ────────────
    if (( _FINSH_SHOW_MODE )) && (( $#_FINSH_SHOW_POOL )); then
        # Extract the current word by stripping the fixed _FINSH_PFX portion
        local _sm_cur_word=""
        if [[ "${LBUFFER[1,${#_FINSH_PFX}]}" == "$_FINSH_PFX" ]]; then
            _sm_cur_word="${LBUFFER[${#_FINSH_PFX}+1,-1]}"
        else
            # User backspaced into the prefix region: exit show mode
            _finsh_exit_show_mode
            return
        fi

        # Current word shorter than 1 character: exit show mode (user backspaced)
        if (( ${#_sm_cur_word} < 1 )); then
            _finsh_exit_show_mode
            return
        fi

        # Path pool stores raw unquoted filenames, whereas LBUFFER has lexical
        # quoting (e.g. `my\ dir`). Unquote before filtering.
        (( _FINSH_CANDS_PATH )) && _sm_cur_word="${(Q)_sm_cur_word}"

        # Apply the "--" prefix for opts-only tools (so "bu" can match "--build")
        local _sm_filter_word="${_FINSH_SHOW_WORD_PFX}${_sm_cur_word}"

        _finsh_filter "$_sm_filter_word" "${_FINSH_SHOW_POOL[@]}"
        local -a _sm_show
        if (( $#_FINSH_FILTERED )); then
            _sm_show=("${_FINSH_FILTERED[@]}")
        elif [[ -z "$_sm_filter_word" ]]; then
            _sm_show=("${_FINSH_SHOW_POOL[@]}")
        else
            # No match: exit show mode and clear the candidate list
            _finsh_exit_show_mode
            return
        fi

        # Update and display the candidate list
        # (_FINSH_IDX=0 → no bracket highlight; no selection in show mode)
        _FINSH_TOTAL=$#_sm_show
        (( _FINSH_MAX_CANDS > 0 && $#_sm_show > _FINSH_MAX_CANDS )) && _sm_show=( "${(@)_sm_show[1,$_FINSH_MAX_CANDS]}" )
        # Path candidates are stored shell-quoted in _FINSH_CANDS so that cycle/fill can use them directly
        if (( _FINSH_CANDS_PATH )); then
            _FINSH_CANDS=( "${(@q)_sm_show}" )
        else
            _FINSH_CANDS=( "${_sm_show[@]}" )
        fi
        _FINSH_IDX=0
        POSTDISPLAY=""
        _finsh_clear_sug_highlight
        _finsh_show_candidates
        return
    fi

    if (( $#_FINSH_CANDS )); then
        _finsh_reset_state
        POSTDISPLAY=""
        zle -M -- ""
    fi
    _finsh_update_suggestion
}

# ── Directory history hook ────────────────────────────────────────────────────
# Prepend the full path of the new directory to _FINSH_DIR_HIST on every `cd`.
# Deduplicates (most-recently-visited first); capped at 500 entries; persisted atomically.
_finsh_chpwd() {
    emulate -L zsh
    [[ "$PWD" == "/" ]] && return
    _FINSH_DIR_HIST=( "$PWD" ${_FINSH_DIR_HIST:#$PWD} )
    (( $#_FINSH_DIR_HIST > 500 )) && _FINSH_DIR_HIST=( "${_FINSH_DIR_HIST[1,500]}" )
    [[ -d "${_FINSH_DIR_HIST_FILE:h}" ]] || mkdir -p "${_FINSH_DIR_HIST_FILE:h}" 2>/dev/null
    local _tmp_hist="${_FINSH_DIR_HIST_FILE}.tmp.$$"
    print -rl -- "${_FINSH_DIR_HIST[@]}" >| "$_tmp_hist" 2>/dev/null && \
        command mv -f "$_tmp_hist" "$_FINSH_DIR_HIST_FILE" 2>/dev/null
}

# ── Directory jump implementation ─────────────────────────────────────────────
# Called by every command listed in _FINSH_JUMP_CMDS (default: j).
# Usage: <cmd> [term]
#   no args  → cd ~
#   term     → resolution order:
#               1. completion candidate "component → /full/path" → cd to path
#               2. direct path (absolute or ~-prefixed)
#               3. exact component match at any path level, deepest first
#                  (j finsh → /Users/edh/dev/shell/finsh)
#                  (j shell → /Users/edh/dev/shell)
#               4. substring match on full path (fallback, skips missing dirs)
#              Most-recently-visited wins when multiple paths match.
_finsh_jump() {
    emulate -L zsh
    local _jname="j"
    [[ -n "${funcstack[2]-}" ]] && (( ${_FINSH_JUMP_CMDS[(I)${funcstack[2]}]} )) && _jname="${funcstack[2]}"
    if (( $# == 0 )); then
        cd ~
        return
    fi
    local _q="$1"
    # Candidate filled by completion: "component → /full/path"
    # Search for → at any argument position so that paths containing spaces
    # (which the shell splits into multiple words) are correctly reassembled.
    local _arrow_idx=0 _ai
    for (( _ai = 2; _ai <= $#; _ai++ )); do
        [[ "${@[$_ai]}" == "→" ]] && { _arrow_idx=$_ai; break; }
    done
    if (( _arrow_idx > 0 && _arrow_idx < $# )); then
        local _d3="${(j: :)@[$_arrow_idx+1,-1]}"
        _finsh_expand_tilde "$_d3"
        _d3="$_FINSH_TILDE_TMP"
        [[ -d "$_d3" ]] && { cd -- "$_d3"; return; }
    fi
    # Direct path (absolute or ~-prefixed)
    _finsh_expand_tilde "$_q"
    local _qexp="$_FINSH_TILDE_TMP"
    if [[ -d "$_qexp" ]]; then
        cd -- "$_qexp"
        return
    fi
    # Exact component match at any depth (deepest component wins within a path;
    # most-recently-visited path wins across paths).
    local _d _i _target
    local -a _parts
    for _d in "${_FINSH_DIR_HIST[@]}"; do
        _parts=( ${(s:/:)_d} )
        for (( _i = ${#_parts}; _i >= 1; _i-- )); do
            if [[ "${_parts[$_i]}" == "$_q" ]]; then
                _target="/${(j:/:)_parts[1,$_i]}"
                [[ -d "$_target" ]] && { cd -- "$_target"; return; }
                break
            fi
        done
    done
    # Substring match on full path
    for _d in "${_FINSH_DIR_HIST[@]}"; do
        [[ "$_d" == *"$_q"* && -d "$_d" ]] && { cd -- "$_d"; return; }
    done
    print -u2 "${_jname}: no match for '$_q'"
    return 1
}

# ── Runtime registrations (skipped when _FINSH_LIB_ONLY=1) ────────────────────
if [[ -z "${_FINSH_LIB_ONLY-}" ]]; then
    # Register one shell function per configured jump command name.
    () {
        local _finsh_jcmd
        for _finsh_jcmd in "${_FINSH_JUMP_CMDS[@]}"; do
            functions[$_finsh_jcmd]='_finsh_jump "$@"'
        done
    }

    autoload -Uz add-zle-hook-widget add-zsh-hook
    [[ -d "${_FINSH_DIR_HIST_FILE:h}" ]] || mkdir -p "${_FINSH_DIR_HIST_FILE:h}" 2>/dev/null
    add-zle-hook-widget zle-line-pre-redraw _finsh_pre_redraw
    add-zsh-hook chpwd _finsh_chpwd

    (( ${+widgets[_finsh_orig_accept_line]} )) || zle -A accept-line _finsh_orig_accept_line
    zle -N accept-line _finsh_accept_line
    zle -N _finsh_autosuggest_accept
    zle -N _finsh_autosuggest_accept_word
    zle -C _finsh_suffix complete-word _finsh_apply_suffix
    zle -N _finsh_complete

    bindkey '^I'   _finsh_complete   # Tab
    bindkey '^[[Z' complete-word       # Shift+Tab — keep native completion
    bindkey '^[[C' _finsh_autosuggest_accept   # Right arrow (most terminals)
    bindkey '^[OC' _finsh_autosuggest_accept   # Right arrow (some terminals)
    bindkey '^F'   _finsh_autosuggest_accept   # Ctrl+F (emacs forward-char, semantically equivalent)
    bindkey '^[[1;5C' _finsh_autosuggest_accept_word  # Ctrl+Right (xterm/most terminals)
    bindkey '^[[1;3C' _finsh_autosuggest_accept_word  # Option+Right (macOS/iTerm2/Terminal.app)
    bindkey '^[f'     _finsh_autosuggest_accept_word  # Alt+F (emacs forward-word)
fi
