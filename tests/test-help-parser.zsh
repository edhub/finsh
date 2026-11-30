#!/usr/bin/env zsh
# tests/test-help-parser.zsh
# Unit tests for help parsing, fuzzy filtering, and completion routing.
#
# Usage:
#   zsh tests/test-help-parser.zsh
#
# No external dependencies; runs in plain zsh.

emulate -L zsh
setopt extendedglob

# ── Load functions under test ─────────────────────────────────────────────────
# Load the plugin in library-only mode (skips compinit, widget/hook bindings,
# and reading user dir_hist from disk).
_SCRIPT_DIR="${0:A:h}/.."
_FINSH_LIB_ONLY=1
source "$_SCRIPT_DIR/finsh.plugin.zsh"
typeset -ga region_highlight zle_highlight
typeset -gA _comps

# ── Assertion helpers ─────────────────────────────────────────────────────────
typeset -gi _PASS=0 _FAIL=0

_assert_contains() {
    local -a arr=("${@[1,-3]}")   # all but the last two arguments form the array
    local item="${@[-2]}" msg="${@[-1]}"
    if (( ${arr[(I)${(b)item}]} )); then
        (( _PASS++ ))
        print -Pr "%F{green}  PASS%f  $msg  →  '$item' ∈ results"
    else
        (( _FAIL++ ))
        print -Pr "%F{red}  FAIL%f  $msg"
        print -r  "        expected '${item}' in: ${arr[*]}"
    fi
}

_assert_not_contains() {
    local -a arr=("${@[1,-3]}")
    local item="${@[-2]}" msg="${@[-1]}"
    if (( ! ${arr[(I)${(b)item}]} )); then
        (( _PASS++ ))
        print -Pr "%F{green}  PASS%f  $msg  →  '$item' ∉ results (correct)"
    else
        (( _FAIL++ ))
        print -Pr "%F{red}  FAIL%f  $msg"
        print -r  "        '$item' should NOT be in: ${arr[*]}"
    fi
}

_assert_empty() {
    local -a arr=("${@[1,-2]}")
    local msg="${@[-1]}"
    if (( $#arr == 0 )); then
        (( _PASS++ ))
        print -Pr "%F{green}  PASS%f  $msg  →  empty (correct)"
    else
        (( _FAIL++ ))
        print -Pr "%F{red}  FAIL%f  $msg"
        print -r  "        expected empty, got: ${arr[*]}"
    fi
}

_assert_equal() {
    local actual="$1" expected="$2" msg="$3"
    if [[ "$actual" == "$expected" ]]; then
        (( _PASS++ ))
        print -Pr "%F{green}  PASS%f  $msg  →  '$actual'"
    else
        (( _FAIL++ ))
        print -Pr "%F{red}  FAIL%f  $msg"
        print -r  "        expected: '$expected'"
        print -r  "        actual:   '$actual'"
    fi
}

# ── Native completion suffix highlighting ─────────────────────────────────────
print "\n── native directory suffix highlighting"
zle_highlight=( 'default:none' )
_finsh_enable_native_suffix_highlight
_assert_contains "${zle_highlight[@]}" 'suffix:fg=250' \
    "native suffix: add light gray style when the user has no suffix style"
_finsh_enable_native_suffix_highlight
local -a _suffix_styles=( ${(M)zle_highlight:#suffix:*} )
_assert_equal "${#_suffix_styles}" "1" "native suffix: initialization is idempotent"

zle_highlight=( 'default:none' 'suffix:bold' )
_finsh_enable_native_suffix_highlight
_assert_equal "${(j: :)zle_highlight}" 'default:none suffix:bold' \
    "native suffix: preserve an explicit user style"

zle_highlight=( 'none' )
_finsh_enable_native_suffix_highlight
_assert_equal "${(j: :)zle_highlight}" 'none' \
    "native suffix: respect disabled ZLE highlighting"

_FINSH_NATIVE_SUFFIX_STYLE_OWNED=""
zle_highlight=( 'suffix:fg=8' )
_finsh_enable_native_suffix_highlight
_assert_equal "${(j: :)zle_highlight}" 'suffix:fg=8' \
    "native suffix: preserve an unowned explicit fg=8 style"

_FINSH_NATIVE_SUFFIX_STYLE_OWNED=""
zle_highlight=( 'suffix:fg=245' )
_finsh_enable_native_suffix_highlight
_assert_equal "${(j: :)zle_highlight}" 'suffix:fg=245' \
    "native suffix: preserve an unowned explicit fg=245 style"

_FINSH_NATIVE_SUFFIX_STYLE_OWNED="fg=8"
zle_highlight=( 'suffix:fg=8' )
_finsh_enable_native_suffix_highlight
_assert_equal "${(j: :)zle_highlight}" 'suffix:fg=250' \
    "native suffix: replace a style only with a reliable ownership marker"
zle_highlight=()
_FINSH_NATIVE_SUFFIX_STYLE_OWNED=""

# ── Fixture helper ────────────────────────────────────────────────────────────
# Each fixture is an abbreviated excerpt of real --help output (format preserved).
run_test() {
    local name="$1" help_text="$2"
    print "\n── $name"
    _finsh_parse_help "$help_text"
}

# ─────────────────────────────────────────────────────────────────────────────
# TEST 1: zig --help (2-space indent)
# ─────────────────────────────────────────────────────────────────────────────
run_test "zig  (2-space indent)" \
'Usage: zig [command] [options]

Commands:

  build            Build project from build.zig
  fetch            Copy a package into global cache and print its hash
  init             Initialize a Zig package in the current directory

  build-exe        Create executable from source or object files
  build-lib        Create library from source or object files
  build-obj        Create object from source or object files
  test             Perform unit testing
  run              Create executable and run immediately

  ast-check        Look for simple compile errors in any set of files
  fmt              Reformat Zig source into canonical form

  cc               Use Zig as a drop-in C compiler
  env              Print lib path, std path, cache directory, and version
  help             Print this help and exit
  version          Print version number and exit

General Options:

  -h, --help       Print command-specific usage
  --color [auto|off|on]    Enable or disable colored error messages'

_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "build"     "zig: build"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "run"       "zig: run"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "build-exe" "zig: build-exe (hyphenated)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "ast-check" "zig: ast-check (hyphenated)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "fmt"       "zig: fmt"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "cc"        "zig: cc (two letters)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "version"   "zig: version"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--help"    "zig: --help option"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--color"   "zig: --color option"
# Description words (uppercase first letter) must not be matched ([a-z] excludes them)
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "Build"   "zig: description word 'Build' must not enter pool"
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "Print"   "zig: description word 'Print' must not enter pool"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 2: git --help (3-space indent, section header lines inserted)
# ─────────────────────────────────────────────────────────────────────────────
run_test "git  (3-space indent, section headers)" \
'usage: git [-v | --version] [-h | --help] <command> [<args>]

These are common Git commands used in various situations:

start a working area (see also: git help tutorial)
   clone      Clone a repository into a new directory
   init       Create an empty Git repository or reinitialize an existing one

work on the current change (see also: git help everyday)
   add        Add file contents to the index
   mv         Move or rename a file, a directory, or a symlink
   restore    Restore working tree files
   rm         Remove files from the working tree and from the index

grow, mark and tweak your common history
   branch     List, create, or delete branches
   commit     Record changes to the repository
   merge      Join two or more development histories together
   rebase     Reapply commits on top of another base tip
   switch     Switch branches
   tag        Create, list, delete or verify a tag object signed with GPG

collaborate (see also: git help workflows)
   fetch      Download objects and refs from another repository
   pull       Fetch from and integrate with another repository or a local branch
   push       Update remote refs along with associated objects'

_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "clone"   "git: clone"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "init"    "git: init"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "add"     "git: add"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "commit"  "git: commit"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "push"    "git: push"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "switch"  "git: switch"
# Section header lines (no indent) must not be matched
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "start"       "git: section header 'start' must not enter pool"
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "collaborate" "git: section header 'collaborate' must not enter pool"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 3: cargo --help (4-space indent, comma aliases "build, b")
# ─────────────────────────────────────────────────────────────────────────────
run_test "cargo  (4-space indent, comma aliases)" \
'Rust'\''s package manager

Usage: cargo [+toolchain] [OPTIONS] [COMMAND]

Options:
  -V, --version                  Print version info and exit
      --list                     List installed commands
      --explain <CODE>           Provide a detailed explanation of a rustc error message
  -v, --verbose...               Use verbose output (-vv very verbose/build.rs output)
  -q, --quiet                    Do not print cargo log messages
      --color <WHEN>             Coloring [possible values: auto, always, never]
      --locked                   Assert that `Cargo.lock` will remain unchanged
      --offline                  Run without accessing the network
  -h, --help                     Print help

Commands:
    build, b    Compile the current package
    check, c    Analyze the current package and report errors, but don'\''t build object files
    clean       Remove the target directory
    doc, d      Build this package'\''s and its dependencies'\'' documentation
    new         Create a new cargo package
    add         Add dependencies to a manifest file
    run, r      Run a binary or example of the local package
    test, t     Run the tests
    install     Install a Rust binary
    uninstall   Uninstall a Rust binary
    ...         See all commands with --list'

_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "build"     "cargo: build"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "b"         "cargo: b (alias for build)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "check"     "cargo: check"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "c"         "cargo: c (alias for check)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "clean"     "cargo: clean"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "install"   "cargo: install"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--version" "cargo: --version option"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--list"    "cargo: --list option (no short form)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--quiet"   "cargo: --quiet option"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--offline" "cargo: --offline option"
# "..." must not enter the pool (does not match [a-z][-a-z0-9]*)
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "..."  "cargo: '...' must not enter pool"
# Bug 18: commas inside the description must not produce spurious tokens
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "but"  "cargo Bug18: 'but' from description must not enter pool"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 4: npm --help (4-space indent, multi-line comma list)
# ─────────────────────────────────────────────────────────────────────────────
run_test "npm  (4-space, multi-line comma list)" \
'npm <command>

All commands:

    access, adduser, audit, bugs, cache, ci, completion,
    config, dedupe, deprecate, diff, dist-tag, docs, doctor,
    edit, exec, explain, explore, fund, get, help,
    init, install, link, ls, org, outdated, owner, pack,
    ping, publish, query, rebuild, run, search,
    test, token, uninstall, update, version, view, whoami'

_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "access"    "npm: access"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "install"   "npm: install"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "publish"   "npm: publish"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "test"      "npm: test"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "whoami"    "npm: whoami (last word on line)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "dist-tag"  "npm: dist-tag (hyphenated)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "run"       "npm: run"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 5: docker --help (2-space indent, trailing * on buildx)
# ─────────────────────────────────────────────────────────────────────────────
run_test "docker  (2-space indent, trailing * on buildx)" \
'Usage:  docker [OPTIONS] COMMAND

Common Commands:
  run         Create and run a new container from an image
  exec        Execute a command in a running container
  ps          List containers
  build       Build an image from a Dockerfile
  pull        Download an image from a registry
  push        Upload an image to a registry

Management Commands:
  builder     Manage builds
  buildx*     Docker Buildx (plugin)
  container   Manage containers
  image       Manage images
  network     Manage networks
  volume      Manage volumes

Commands:
  attach      Attach local standard input, output, and error streams
  commit      Create a new image from a container'\''s changes
  logs        Fetch the logs of a container

Global Options:
      --config string      Location of client config files
  -D, --debug              Enable debug mode
  -H, --host list          Daemon socket to connect to
      --log-level string   Set the logging level
  -v, --version            Print version information and quit'

_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "run"       "docker: run"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "build"     "docker: build"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "ps"        "docker: ps (two letters)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "buildx"    "docker: buildx (trailing * should be stripped)"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "container" "docker: container"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "logs"      "docker: logs"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--config"  "docker: --config option"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--debug"   "docker: --debug option"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--version" "docker: --version option"
# "buildx*" must not enter the pool as a literal string
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "buildx*" "docker: 'buildx*' must not enter pool as-is"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 6: hx --help (clap style: USAGE:/ARGS:/FLAGS: all-caps sections, no subcommands)
# ─────────────────────────────────────────────────────────────────────────────
# State machine path:
#   USAGE: → other  (skip "    hx [FLAGS]..." to prevent 'hx' from entering subcmds)
#   ARGS:  → other  (skip "<files>..." lines)
#   FLAGS: → opts   (extract all --flags)
#   Continuation lines (35+ space alignment) contain no --, so they are skipped naturally
run_test "hx  (clap style: USAGE:/FLAGS: sections, no subcommands)" \
'helix-term 25.07.1 (a05c151b)
A post-modern text editor.

USAGE:
    hx [FLAGS] [files]...

ARGS:
    <files>...    Sets the input file to use

FLAGS:
    -h, --help                     Prints help information
    --tutor                        Loads the tutorial
    --health [CATEGORY]            Checks for potential errors in editor setup
                                   CATEGORY can be a language or one of all
                                   or all. all is the default if not specified.
    -g, --grammar {fetch|build}    Fetches or builds tree-sitter grammars
    -c, --config <file>            Specifies a file to use for configuration
    -v                             Increases logging verbosity each use
    --log <file>                   Specifies a file to use for logging
    -V, --version                  Prints version information
    --vsplit                       Splits all given files vertically
    --hsplit                       Splits all given files horizontally
    -w, --working-dir <path>       Specify an initial working directory
    +N                             Open the first given file at line number N'

# All options must be captured
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--help"        "hx: --help"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--tutor"       "hx: --tutor"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--health"      "hx: --health"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--grammar"     "hx: --grammar"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--config"      "hx: --config"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--log"         "hx: --log"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--version"     "hx: --version"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--vsplit"      "hx: --vsplit"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--hsplit"      "hx: --hsplit"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--working-dir" "hx: --working-dir"
# hx has no subcommands
_assert_empty "${_FINSH_PARSE_SUBCMDS[@]}"    "hx: no subcommands"
# USAGE: section content must not enter the subcmds pool (false positive in old implementation)
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "hx" "hx: 'hx' from USAGE line must not enter pool"
# 'or' from a 35+-space continuation line must not enter the subcmds pool
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "or" "hx: 'or' from continuation line must not enter pool"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 7: node --help (options only, no subcommands; non-dash word should match --flags)
# ─────────────────────────────────────────────────────────────────────────────
# node option format: multi-line descriptions, "  --flag" followed by many spaces or a newline
# "Options:" section header → opts state
run_test "node  (opts-only, non-dash word should match --flags)" \
'Usage: node [options] [ script.js ] [arguments]

Options:
  --abort-on-uncaught-exception
                              aborting instead of exiting causes a core file
  --allow-addons              allow use of addons when any permissions are set
  --build-sea=...             Build a Node.js single executable application
  --build-snapshot            Generate a snapshot blob when the process exits.
  --build-snapshot-config=... Generate a snapshot blob when the process exits
  -c, --check                 syntax check script without executing
  --completion-bash           print source-able bash completion script
  --inspect                   Activate inspector on 127.0.0.1:9229
  --inspect-brk               Activate inspector, break before user code starts
  --no-warnings               silence all process warnings
  --version                   print Node.js version'

_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--build-sea"       "node: --build-sea"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--build-snapshot"  "node: --build-snapshot"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--inspect"         "node: --inspect"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--check"           "node: --check (has short form -c,)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--version"         "node: --version"
_assert_empty    "${_FINSH_PARSE_SUBCMDS[@]}"                     "node: no subcommands"

# Simulate widget routing: word="bu" → prepend "--" → should match --build-*
local _word="bu" _pool=()
if [[ "$_word" == -* ]]; then
    _pool=( "${_FINSH_PARSE_OPTS[@]}" )
elif (( $#_FINSH_PARSE_SUBCMDS )); then
    _pool=( "${_FINSH_PARSE_SUBCMDS[@]}" )
elif (( $#_FINSH_PARSE_OPTS )); then
    _pool=( "${_FINSH_PARSE_OPTS[@]}" )
    [[ -n "$_word" ]] && _word="--${_word}"
fi
_finsh_filter "$_word" "${_pool[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "--build-sea"      "node routing: 'bu' matches --build-sea"
_assert_contains "${_FINSH_FILTERED[@]}" "--build-snapshot" "node routing: 'bu' matches --build-snapshot"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 8: wget --help (multi-char short options -nv, -nc, -4, -6 — Bug 19)
# ─────────────────────────────────────────────────────────────────────────────
run_test "wget  (multi-char short options: -nv, -nc, -4, -6 — Bug 19)" \
'GNU Wget 1.21.4, a non-interactive network retriever.
Usage: wget [OPTION]... [URL]...

Startup:
  -V,  --version           display the version of Wget and exit
  -h,  --help              print this help
  -b,  --background        go to background after startup
  -e,  --execute=COMMAND   execute a .wgetrc-style command

Logging and input file:
  -o,  --output-file=FILE  log messages to FILE
  -a,  --append-output=FILE  append messages to FILE
  -nv, --no-verbose        turn off verboseness, without being quiet
  -nc, --no-clobber        skip downloads that would download to existing files
  -4,  --inet4-only        connect only to IPv4 addresses
  -6,  --inet6-only        connect only to IPv6 addresses
  -q,  --quiet             quiet (no output)
  -v,  --verbose           be verbose (this is the default)
       --no-dns-cache      Disable caching DNS lookups.'

_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--version"      "wget Bug19: --version (single-char short option)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--help"         "wget Bug19: --help"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--no-verbose"   "wget Bug19: --no-verbose (multi-char short option -nv,)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--no-clobber"   "wget Bug19: --no-clobber (multi-char short option -nc,)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--inet4-only"   "wget Bug19: --inet4-only (digit short option -4,)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--inet6-only"   "wget Bug19: --inet6-only (digit short option -6,)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--quiet"        "wget Bug19: --quiet"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--verbose"      "wget Bug19: --verbose"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--no-dns-cache" "wget Bug19: --no-dns-cache (no short form)"
_assert_empty    "${_FINSH_PARSE_SUBCMDS[@]}"               "wget: no subcommands"

run_test "edge: empty input" ""

_assert_empty "${_FINSH_PARSE_SUBCMDS[@]}" "empty input: subcmds should be empty"
_assert_empty "${_FINSH_PARSE_OPTS[@]}"    "empty input: opts should be empty"

run_test "edge: unindented lines should not match" \
'build    compile the project
run      run the project
--help   show help'

_assert_empty "${_FINSH_PARSE_SUBCMDS[@]}" "no indent: subcmds should be empty (indent < 2 spaces)"

run_test "edge: options only (no subcommands)" \
'Options:
  -v, --verbose    Verbose output
  -q, --quiet      Quiet output
      --dry-run    Dry run mode
  -o, --output <file>  Output file'

_assert_empty "${_FINSH_PARSE_SUBCMDS[@]}"    "opts-only: subcmds should be empty"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--verbose"  "opts-only: --verbose"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--quiet"    "opts-only: --quiet"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--dry-run"  "opts-only: --dry-run"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "--output"   "opts-only: --output"

run_test "edge: -- inside description must not be matched as an option" \
'  build    compile (use --release for optimized build)
  test     run tests'

_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "build"     "desc-with-dash: build enters pool normally"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "test"      "desc-with-dash: test enters pool normally"
_assert_not_contains "${_FINSH_PARSE_OPTS[@]}"    "--release" "desc-with-dash: --release inside description must not enter opts pool"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 9: cobra standard format ("Available Commands:" section, no program prefix)
# ─────────────────────────────────────────────────────────────────────────────
run_test "cobra  (Available Commands, standard format without program prefix)" \
'A CLI tool built with cobra

Usage:
  mytool [command]

Available Commands:
  completion  Generate autocompletion script for the specified shell
  help        Help about any command
  install     Install a package
  remove      Remove a package
  update      Update packages

Flags:
  -h, --help      help for mytool
  -v, --verbose   verbose output
      --version   Print version'

_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "completion" "cobra std: completion"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "help"       "cobra std: help"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "install"    "cobra std: install"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "remove"     "cobra std: remove"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "update"     "cobra std: update"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--help"     "cobra std: --help flag"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--verbose"  "cobra std: --verbose flag"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--version"  "cobra std: --version flag"
# Description words must not enter the pool
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "Generate" "cobra std: description word must not enter pool"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 10: cobra pi-style ("  pi subcmd" lines with program name prefix)
# ─────────────────────────────────────────────────────────────────────────────
print "\n── cobra/pi-style  (Available Commands, program name prefix)"
_finsh_parse_help \
'pi is a coding agent

Usage:
  pi [command]

Available Commands:
  pi install    Install packages
  pi update     Update packages
  pi remove     Remove a package
  pi list       List installed packages
  pi <command>  Run arbitrary command (placeholder — must be skipped)

Flags:
  -h, --help      help for pi
  -v, --verbose   verbose output' "pi"

_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "install"    "pi cobra: install"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "update"     "pi cobra: update"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "remove"     "pi cobra: remove"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "list"       "pi cobra: list"
_assert_contains     "${_FINSH_PARSE_OPTS[@]}"    "--help"     "pi cobra: --help flag"
_assert_contains     "${_FINSH_PARSE_OPTS[@]}"    "--verbose"  "pi cobra: --verbose flag"
# "<command>" placeholder must not enter the pool (does not match [a-z][-a-z0-9]*)
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "<command>"  "pi cobra: '<command>' placeholder must not enter pool"

# ─────────────────────────────────────────────────────────────────────────────
# TEST 11: uppercase subcommands (AWS CLI, Azure CLI style)
# ─────────────────────────────────────────────────────────────────────────────
run_test "aws-cli  (uppercase subcommands: S3, EC2)" \
'aws <command>

Commands:
  S3       Amazon S3 commands
  EC2      Amazon EC2 commands
  Lambda   Lambda functions
  iam      Identity and Access Management
  configure  Configure AWS CLI

Options:
  --help     Show help
  --profile  Use specific profile'

_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "S3"        "aws: S3 (uppercase)"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "EC2"       "aws: EC2 (uppercase)"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "Lambda"    "aws: Lambda (mixed case)"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "iam"       "aws: iam (lowercase)"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "configure" "aws: configure"
_assert_contains     "${_FINSH_PARSE_OPTS[@]}"    "--help"    "aws: --help"
_assert_contains     "${_FINSH_PARSE_OPTS[@]}"    "--profile" "aws: --profile"

# ─────────────────────────────────────────────────────────────────────────────
# _finsh_parse_comma_list unit tests
# ─────────────────────────────────────────────────────────────────────────────

print "\n── _finsh_parse_comma_list: direct unit tests"

_FINSH_PARSE_SUBCMDS=()
_finsh_parse_comma_list "    build, b  Compile the project"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "build"   "_finsh_parse_comma_list: build"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "b"       "_finsh_parse_comma_list: b (alias)"
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "Compile" "_finsh_parse_comma_list: description word 'Compile' must not enter pool"

_FINSH_PARSE_SUBCMDS=()
_finsh_parse_comma_list "    check, c    Analyze the package for errors, but don't build"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "check" "_finsh_parse_comma_list: check"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "c"     "_finsh_parse_comma_list: c (alias)"
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "but"   "_finsh_parse_comma_list: Bug18 'but' from description must not enter pool"
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "don"   "_finsh_parse_comma_list: 'don' from description must not enter pool"

_FINSH_PARSE_SUBCMDS=()
_finsh_parse_comma_list "    run, r  Run a binary"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "run" "_finsh_parse_comma_list: run"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "r"   "_finsh_parse_comma_list: r (single-char alias)"

# ─────────────────────────────────────────────────────────────────────────────
# _finsh_parse_man unit tests
# ─────────────────────────────────────────────────────────────────────────────

run_man_test() {
    local name="$1" man_text="$2"
    print "\n── [man] $name"
    _finsh_parse_man "$man_text"
}

# TEST M1: BSD tool options embedded in DESCRIPTION (ssh / cp style)
# DESCRIPTION has no colon and is all-uppercase → other state;
# options with -x + 1+ spaces should be captured
run_man_test "ssh-style  (options in DESCRIPTION, no OPTIONS section)" \
'NAME
     ssh -- OpenSSH remote login client

SYNOPSIS
     ssh [-46AaCfGgKkMNnqsTtVvXxYy] [-b bind_address] [-c cipher_spec]
         user@hostname

DESCRIPTION
     ssh (SSH client) is a program for logging into a remote machine.

     The options are as follows:

     -4      Forces ssh to use IPv4 addresses only.

     -6      Forces ssh to use IPv6 addresses only.

     -A      Enables forwarding of connections from an authentication agent.

     -a      Disables forwarding of the authentication agent connection.

     -b bind_address
             Use bind_address on the local machine as the source address.

     -C      Requests compression of all data.

     -f      Requests ssh to go to background before command execution.

     -N      Do not execute a remote command.

     -v      Verbose mode.

FILES
     ~/.ssh/config    User configuration file'

_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-4" "ssh-man: -4"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-6" "ssh-man: -6"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-A" "ssh-man: -A"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-a" "ssh-man: -a"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-b" "ssh-man: -b (option with argument)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-C" "ssh-man: -C"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-f" "ssh-man: -f"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-N" "ssh-man: -N"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-v" "ssh-man: -v"
_assert_empty    "${_FINSH_PARSE_SUBCMDS[@]}"    "ssh-man: no subcommands"
# FILES section content must not produce false positives in the opts pool
_assert_not_contains "${_FINSH_PARSE_OPTS[@]}" "-s" "ssh-man: no false positive -s from FILES path"

# TEST M2: cp-style (5-space + -x + 4-space gap between flag and description)
run_man_test "cp-style  (4-space gap between flag and description)" \
'NAME
     cp -- copy files

DESCRIPTION
     The following options are available:

     -H    If the -R option is specified, symbolic links on the command line
           are followed.

     -L    If the -R option is specified, all symbolic links are followed.

     -P    No symbolic links are followed.  This is the default.

     -R    If source_file designates a directory, cp copies recursively.

     -f    For each existing destination pathname, remove it and create new.

     -i    Cause cp to write a prompt before copying to existing file.

     -n    Do not overwrite an existing file.

     -v    Cause cp to be verbose, showing files as they are copied.

SEE ALSO
     mv(1), ln(1)'

_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-H" "cp-man: -H"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-L" "cp-man: -L"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-P" "cp-man: -P"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-R" "cp-man: -R"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-f" "cp-man: -f"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-i" "cp-man: -i"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-n" "cp-man: -n"
_assert_contains "${_FINSH_PARSE_OPTS[@]}" "-v" "cp-man: -v"
_assert_empty    "${_FINSH_PARSE_SUBCMDS[@]}"    "cp-man: no subcommands"
# SEE ALSO section (mv(1), ln(1)) must not produce false positives
_assert_not_contains "${_FINSH_PARSE_OPTS[@]}" "-m" "cp-man: no false positive from SEE ALSO"

# TEST M3: tool with an explicit COMMANDS section (simple CLI man page)
run_man_test "custom-cli  (explicit COMMANDS section, all-caps no-colon)" \
'NAME
     mycli -- a simple CLI tool

COMMANDS
     init [-f] [-q]
           Initialize a new project.

     build [--release] [--target arch]
           Build the project.

     test [-v] [-r pattern]
           Run test suite.

     deploy
           Deploy the project.

OPTIONS
     -h      Show help and exit.
     -v      Enable verbose output.
     --version
             Print version and exit.'

_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "init"   "custom-man COMMANDS: init"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "build"  "custom-man COMMANDS: build"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "test"   "custom-man COMMANDS: test"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "deploy" "custom-man COMMANDS: deploy (no flags)"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "-h"     "custom-man OPTIONS: -h"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "-v"     "custom-man OPTIONS: -v"
_assert_contains "${_FINSH_PARSE_OPTS[@]}"    "--version" "custom-man OPTIONS: --version"
# Description lines in the COMMANDS section must not enter the subcmds pool
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "Initialize" "custom-man: description word must not enter pool"
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "Build"      "custom-man: description word must not enter pool"

# TEST M4: tmux-style (commands under non-COMMANDS sub-sections; verify no crash)
# Expected: subcmds is empty (tmux commands spread across CLIENTS AND SESSIONS etc.)
run_man_test "tmux-style  (commands under non-COMMANDS sections, expected empty subcmds)" \
'NAME
     tmux -- terminal multiplexer

COMMANDS
     This section describes the commands supported by tmux.  Most commands
     accept the optional -t argument with one of target-client, target-session,
     target-window, or target-pane.

     target-session is tried as, in order:

           1.   A session ID prefixed with a $.

CLIENTS AND SESSIONS
     The following commands are available to manage clients and sessions:

     attach-session [-dErx] [-c working-directory] [-f flags] [-t target-session]
           (alias: attach)
           If run from outside tmux, attach to target-session.'

# tmux commands are in CLIENTS AND SESSIONS (other state), so they are not
# collected → subcmds is empty. Should return gracefully without crashing.
_assert_empty "${_FINSH_PARSE_SUBCMDS[@]}" "tmux-man: subcmds empty (commands in sub-sections — known limitation)"
# Prose lines in the COMMANDS section must not enter the pool ("target-session is tried...")
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "target-session" "tmux-man: prose line 'target-session is tried' must not enter pool"

# TEST M5: empty input for man page parser
run_man_test "man: empty input" ""
_assert_empty "${_FINSH_PARSE_SUBCMDS[@]}" "man empty input: subcmds should be empty"
_assert_empty "${_FINSH_PARSE_OPTS[@]}"    "man empty input: opts should be empty"

# ─────────────────────────────────────────────────────────────────────────────
# _finsh_filter unit tests
# ─────────────────────────────────────────────────────────────────────────────

print "\n── _finsh_filter: Pass 1 (exact prefix)"
local -a _p=("pi-claude" "pi-cat" "python" "pi" "perl")
_finsh_filter "pi" "${_p[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "pi-claude" "Pass1: pi → pi-claude"
_assert_contains     "${_FINSH_FILTERED[@]}" "pi-cat"    "Pass1: pi → pi-cat"
_assert_contains     "${_FINSH_FILTERED[@]}" "pi"        "Pass1: pi → pi (exact match)"
_assert_not_contains "${_FINSH_FILTERED[@]}" "python"    "Pass1: prefix 'pi' does not include python"
_assert_not_contains "${_FINSH_FILTERED[@]}" "perl"      "Pass1: prefix 'pi' does not include perl"

print "\n── _finsh_filter: Pass 2a (substring)"
# "claude" is a substring of pi-claude, but the first-letter pre-filter requires
# candidates to start with 'c' when needle starts with 'c'.
# pi-claude does not start with 'c' → Pass 2a is blocked by the first-letter pre-filter.
# Correct test case: needle's first letter must match the candidate's first letter.
local -a _p2a=("pi-claude" "pi-cat" "cp-claude" "curl")
_finsh_filter "cl" "${_p2a[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "cp-claude"  "Pass2a: cl (first letter c) substring → cp-claude"
_assert_not_contains "${_FINSH_FILTERED[@]}" "pi-claude"  "Pass2a: pi-claude starts with p ≠ c, pre-filtered out"

print "\n── _finsh_filter: Pass 2a (non-prefix substring, same first letter)"
local -a _p2a_real=("papillon" "pi-claude" "apple")
_finsh_filter "pi" "${_p2a_real[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "pi-claude"  "Pass2a: pi → pi-claude (Pass 1 wins when prefix exists)"
_finsh_filter "pi" "papillon" "apple"
_assert_contains     "${_FINSH_FILTERED[@]}" "papillon"   "Pass2a: pi → papillon (substring after p)"

print "\n── _finsh_filter: Pass 2b (head-anchored subsequence)"
local -a _p2b=("pi-claude" "pi-cat" "python" "pi-clude")
_finsh_filter "piclaud" "${_p2b[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "pi-claude"  "Pass2b: piclaud → pi-claude"
_assert_not_contains "${_FINSH_FILTERED[@]}" "pi-cat"     "Pass2b: piclaud does not match pi-cat (no 'laud')"
_assert_not_contains "${_FINSH_FILTERED[@]}" "python"     "Pass2b: piclaud does not match python"

print "\n── _finsh_filter: Pass 2b (head-anchored subsequence with gaps)"
local -a _p2c=("pi-claude" "python" "perlclude")
_finsh_filter "pclaud" "${_p2c[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "pi-claude"  "Pass2b: pclaud → pi-claude (p*c*l*a*u*d*)"
_assert_not_contains "${_FINSH_FILTERED[@]}" "python"     "Pass2b: pclaud does not match python (no 'claud')"

print "\n── _finsh_filter: first-letter pre-filter"
local -a _p_pre=("python" "pi-claude" "apply" "pep")
_finsh_filter "py" "${_p_pre[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "python"    "first-letter filter: py → python"
_assert_not_contains "${_FINSH_FILTERED[@]}" "apply"     "first-letter filter: 'apply' starts with 'a', excluded"
_assert_not_contains "${_FINSH_FILTERED[@]}" "pi-claude" "first-letter filter: pi-claude does not have 'py' prefix"

print "\n── _finsh_filter: empty word → FILTERED is empty (caller uses raw pool directly)"
local -a _p_empty=("foo" "bar")
_finsh_filter "" "${_p_empty[@]}"
_assert_empty "${_FINSH_FILTERED[@]}" "_finsh_filter: word='' → FILTERED is empty"

print "\n── _finsh_filter: no match → FILTERED is empty"
local -a _p_nm=("foo" "bar" "baz")
_finsh_filter "px" "${_p_nm[@]}"
_assert_empty "${_FINSH_FILTERED[@]}" "_finsh_filter: no match (first letter p but no candidate starts with p)"

print "\n── _finsh_filter: glob metacharacter escaping (--release contains hyphens)"
local -a _p_glob=("--release" "--debug" "--output")
_finsh_filter "--rel" "${_p_glob[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "--release" "glob escape: --rel → --release"
_assert_not_contains "${_FINSH_FILTERED[@]}" "--debug"   "glob escape: --rel does not include --debug"

print "\n── _finsh_filter: path basename filtering (simulated path completion)"
local -a _p_path=("finsh.plugin.zsh" "README.md" "DESIGN.md" "fzf-complete.sh")
_finsh_filter "fi" "${_p_path[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "finsh.plugin.zsh" "path: fi → finsh.plugin.zsh"
_assert_not_contains "${_FINSH_FILTERED[@]}" "README.md"            "path: fi does not include README.md"
_assert_not_contains "${_FINSH_FILTERED[@]}" "fzf-complete.sh"      "path: fi does not include fzf-complete.sh (same first letter f but 'fi' is not a substring)"

# ─────────────────────────────────────────────────────────────────────────────
# _finsh_filter: glob metacharacters in candidates
# ─────────────────────────────────────────────────────────────────────────────
print "\n── _finsh_filter: glob metacharacters (star, question, brackets)"
local -a _p_globchars=("file*.txt" "file?.txt" "file[1].txt" "normal.txt")
_finsh_filter "file*" "${_p_globchars[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "file*.txt"  "glob chars: file* → file*.txt (literal star)"

_FINSH_FILTERED=()
_finsh_filter "file?" "${_p_globchars[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "file?.txt"  "glob chars: file? → file?.txt (literal question)"

_FINSH_FILTERED=()
_finsh_filter "file[1]" "${_p_globchars[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "file[1].txt"  "glob chars: file[1] → file[1].txt (literal brackets)"

_FINSH_FILTERED=()
_finsh_filter "normal" "${_p_globchars[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" "normal.txt"  "glob chars: normal → normal.txt"

# Verify that file* doesn't match file?.txt (glob pattern should be escaped)
_FINSH_FILTERED=()
_finsh_filter "file*" "${_p_globchars[@]}"
_assert_not_contains "${_FINSH_FILTERED[@]}" "file?.txt"  "glob chars: file* should NOT glob-match file?.txt"
_assert_not_contains "${_FINSH_FILTERED[@]}" "file[1].txt"  "glob chars: file* should NOT glob-match file[1].txt"
# ─────────────────────────────────────────────────────────────────────────────
# _finsh_filter: dotfile filtering (Bug: "ls .<tab>" produced no results)
# Verifies that "." as word matches dotfile names — the core logic behind
# _finsh_try_curdir which lists current-directory files.
# ─────────────────────────────────────────────────────────────────────────────
print "\n── _finsh_filter: dotfile filtering (ls .<tab>)"
local -a _p_dotfiles=(".git" ".gitignore" ".env" "README.md" "src" "Makefile")
_finsh_filter "." "${_p_dotfiles[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" ".git"       "dotfile: . → .git"
_assert_contains     "${_FINSH_FILTERED[@]}" ".gitignore" "dotfile: . → .gitignore"
_assert_contains     "${_FINSH_FILTERED[@]}" ".env"       "dotfile: . → .env"
_assert_not_contains "${_FINSH_FILTERED[@]}" "README.md"  "dotfile: . does not include README.md"
_assert_not_contains "${_FINSH_FILTERED[@]}" "src"        "dotfile: . does not include src"

_FINSH_FILTERED=()
_finsh_filter ".git" "${_p_dotfiles[@]}"
_assert_contains     "${_FINSH_FILTERED[@]}" ".git"       "dotfile: .git → .git (prefix match)"
_assert_contains     "${_FINSH_FILTERED[@]}" ".gitignore" "dotfile: .git → .gitignore (prefix match)"
_assert_not_contains "${_FINSH_FILTERED[@]}" ".env"       "dotfile: .git does not include .env"

# ─────────────────────────────────────────────────────────────────────────────
# _finsh_filter: empty word returns nothing (pool shown by caller)
# When word is empty, _finsh_filter returns early with _FINSH_FILTERED empty;
# the caller (_finsh_try_curdir) then shows the full pool.  This test verifies
# the filter's contract.
# ─────────────────────────────────────────────────────────────────────────────
print "\n── _finsh_filter: empty word (ls <tab>)"
local -a _p_lsfiles=("README.md" ".gitignore" "src" "tests")
_FINSH_FILTERED=()
_finsh_filter "" "${_p_lsfiles[@]}"
_assert_empty "${_FINSH_FILTERED[@]}" "empty word: _FINSH_FILTERED is empty (caller shows full pool)"

# ─────────────────────────────────────────────────────────────────────────────
# TEST: _finsh_parse_help for commands invoked via sudo/prefix commands
# This tests the parser itself (not the prefix-skipping logic which is in ZLE)
# ─────────────────────────────────────────────────────────────────────────────
print "\n── _finsh_parse_help: apt-style (sudo target)"
_finsh_parse_help 'Usage: apt [options] command

Most used commands:
  list           - list packages
  search         - search in package descriptions
  show           - show package details
  install        - install packages
  remove         - remove packages
  update         - update list of available packages
  upgrade        - upgrade the system
  full-upgrade   - upgrade the system, removing packages if needed
  autoremove     - remove automatically installed packages
' "apt"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "install" "apt: install found"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "update" "apt: update found"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "remove" "apt: remove found"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "upgrade" "apt: upgrade found"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "full-upgrade" "apt: full-upgrade found"
_assert_contains "${_FINSH_PARSE_SUBCMDS[@]}" "autoremove" "apt: autoremove found"

# ─────────────────────────────────────────────────────────────────────────────
# TEST: _finsh_filter with subsequence matching edge cases
# ─────────────────────────────────────────────────────────────────────────────
print "\n── _finsh_filter: head-anchored subsequence"
local -a _ha_pool=("pi-claude" "pi-coding-agent" "pip" "ping" "picotool")
_finsh_filter "piclaud" "${_ha_pool[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "pi-claude" "head-anchored: piclaud → pi-claude"
_assert_not_contains "${_FINSH_FILTERED[@]}" "pi-coding-agent" "head-anchored: piclaud does not match pi-coding-agent"

_finsh_filter "picag" "${_ha_pool[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "pi-coding-agent" "head-anchored: picag → pi-coding-agent"

# ─────────────────────────────────────────────────────────────────────────────
# TEST: _finsh_filter for environment variable completion ($VAR)
# ─────────────────────────────────────────────────────────────────────────────
print "\n── _finsh_filter: environment variable names"
local -a _var_pool=("HOME" "HOMEBREW_PREFIX" "HOST" "HISTFILE" "HISTSIZE" "PATH" "PWD")
_finsh_filter "HO" "${_var_pool[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "HOME" "envvar: HO → HOME"
_assert_contains "${_FINSH_FILTERED[@]}" "HOMEBREW_PREFIX" "envvar: HO → HOMEBREW_PREFIX"
_assert_contains "${_FINSH_FILTERED[@]}" "HOST" "envvar: HO → HOST"
_assert_not_contains "${_FINSH_FILTERED[@]}" "HISTFILE" "envvar: HO does not match HISTFILE"
_assert_not_contains "${_FINSH_FILTERED[@]}" "PATH" "envvar: HO does not match PATH"

_finsh_filter "HIST" "${_var_pool[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "HISTFILE" "envvar: HIST → HISTFILE"
_assert_contains "${_FINSH_FILTERED[@]}" "HISTSIZE" "envvar: HIST → HISTSIZE"

# ─────────────────────────────────────────────────────────────────────────────
# Command-position routing regressions
# ─────────────────────────────────────────────────────────────────────────────
print "\n── command-position routing"
_finsh_resolve_segment "env FOO=bar "
_assert_equal "$_FINSH_SEG_CMD" "" "env assignment: current word is still a command"
_assert_equal "$_FINSH_SEG_START" "3" "env assignment: command starts after VAR=value"

_finsh_resolve_segment "env FOO=bar git "
_assert_equal "$_FINSH_SEG_CMD" "git" "env assignment: resolve the real command"

_finsh_resolve_segment "proxy_on && sudo apt "
_assert_equal "$_FINSH_SEG_CMD" "apt" "compound segment: resolve command after operator and sudo"

# ─────────────────────────────────────────────────────────────────────────────
# --flag=<path> must route before generic path handling, and escaped directory
# names must be unquoted for filesystem lookup.
# ─────────────────────────────────────────────────────────────────────────────
print "\n── --flag=<path> and escaped directory routing"
local _tmp_root="${TMPDIR:-/tmp}/finsh-test-$$"
command rm -rf "$_tmp_root"
command mkdir -p "$_tmp_root/my dir"
: > "$_tmp_root/my dir/file-one"
: > "$_tmp_root/plain-file"

typeset -g _ZLE_CALL="" _ZLE_MESSAGE=""
function zle() {
    _ZLE_CALL="$*"
    if [[ "$1" == "-M" ]]; then
        _ZLE_MESSAGE="${@[-1]}"
    elif [[ "$1" == "_finsh_suffix" ]]; then
        # Simulate the dedicated completion widget's `compadd -qS /` insertion.
        LBUFFER+="/"
        BUFFER="${LBUFFER}${RBUFFER}"
    fi
    return 0
}

print "\n── path no-match behavior"
LBUFFER="cd ${_tmp_root}/sdf"
RBUFFER=""
_FINSH_RBUF=""
_FINSH_CANDS=()
_FINSH_CANDS_PATH=0
_FINSH_SHOW_MODE=0
_ZLE_CALL=""
_finsh_try_path "${_tmp_root}/sdf" "cd "
_assert_equal "$LBUFFER" "cd ${_tmp_root}/sdf" \
    "path no-match: keep the user's input unchanged"
_assert_empty "${_FINSH_CANDS[@]}" "path no-match: do not populate candidates"
_assert_equal "$_ZLE_CALL" "" "path no-match: do not display a fallback menu"

print "\n── directory display hint"
_FINSH_CANDS_PATH=1
_FINSH_PATH_DIR="$_tmp_root"
_FINSH_CANDS=( 'my\ dir' 'plain-file' )
_FINSH_TOTAL=2
_FINSH_IDX=0
COLUMNS=80
LBUFFER="tool my\\ dir"
RBUFFER=""
BUFFER="$LBUFFER"
POSTDISPLAY=""
_FINSH_SUGGESTION_NEEDLE="tool my"
region_highlight=()
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" 'my dir/  plain-file' \
    "directory display: show mode lists a normal slash, no bracket"
_assert_equal "$POSTDISPLAY" "" \
    "directory display: no POSTDISPLAY hint before a candidate is selected"

# Path menus stay unbracketed in cycle mode. Directory suffix insertion uses a
# nested completion widget, and safely updating zle -M after it is not possible.
_FINSH_IDX=1
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" 'my dir/  plain-file' \
    "cycle display: keep path menu unbracketed for a selected directory"
_FINSH_IDX=2
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" 'my dir/  plain-file' \
    "cycle display: keep path menu unbracketed for a selected file"

# _finsh_apply_path_suffix only stages/inserts the native slash; redrawing the
# list is the caller's job, so this must not touch the zle -M message.
_FINSH_IDX=1
LBUFFER="tool my\\ dir"
RBUFFER=""
BUFFER="$LBUFFER"
_ZLE_CALL=""
_ZLE_MESSAGE="SENTINEL"
_finsh_apply_path_suffix "${_FINSH_CANDS[1]}"
_assert_equal "$_ZLE_CALL" "_finsh_suffix" \
    "directory selection: use the dedicated native suffix widget"
_assert_equal "$_FINSH_SUFFIX_WORD" 'my\ dir' \
    "directory selection: preserve lexical quoting for compadd"
_assert_equal "$LBUFFER" 'tool my\ dir/' \
    "directory selection: append a real auto-removable slash"
_assert_equal "$_ZLE_MESSAGE" "SENTINEL" \
    "directory selection: apply_path_suffix does not redraw the list itself"
_assert_equal "${_FINSH_CANDS[1]}" 'my\ dir' \
    "directory display: slash is not stored in the candidate"

# Selecting a directory from show mode invokes a nested completion widget. A
# zle -M redraw after that call corrupts multiline prompts, so the outer widget
# must leave the status area alone. The real completion widget clears it as it
# returns; SENTINEL lets this unit test detect an accidental redraw.
_FINSH_SHOW_MODE=1
_FINSH_PFX="tool "
_FINSH_IDX=0
LBUFFER="tool my"
RBUFFER=""
_ZLE_CALL=""
_ZLE_MESSAGE="SENTINEL"
_finsh_complete
_assert_equal "$LBUFFER" 'tool my\ dir/' \
    "show-mode directory: fill candidate and apply native slash"
_assert_equal "$_ZLE_MESSAGE" "SENTINEL" \
    "show-mode directory: do not call zle -M after the suffix widget"

# The nested widget becomes LASTWIDGET. Its active suffix must still remain part
# of the same cycle, and pre-redraw must preserve that cycle state. Cycling from
# the directory to a file can safely redraw the unbracketed path candidate list
# because no nested suffix widget runs for the file.
_FINSH_SHOW_MODE=0
_FINSH_SHOW_POOL=()
_FINSH_PFX="tool "
_FINSH_IDX=1
LBUFFER='tool my\ dir/'
RBUFFER=""
LASTWIDGET="_finsh_suffix"
SUFFIX_ACTIVE=1
_ZLE_MESSAGE=""
_finsh_pre_redraw
_assert_equal "${#_FINSH_CANDS}" "2" \
    "cycle suffix: pre-redraw preserves candidates after nested suffix widget"
_finsh_complete
_assert_equal "$_FINSH_IDX" "2" "cycle suffix: active slash still allows cycling"
# The file candidate gets no trailing slash, which also proves the suffix widget
# was not invoked (the zle() mock would have appended one).
_assert_equal "$LBUFFER" "tool plain-file" "cycle suffix: advance from directory to file, no slash"
_assert_equal "$_ZLE_MESSAGE" 'my dir/  plain-file' \
    "cycle suffix: non-directory selection safely redraws the path list"
SUFFIX_ACTIVE=0

LBUFFER="tool my\\ dir"
RBUFFER=""
POSTDISPLAY="history-tail"
_ZLE_CALL=""
_finsh_apply_path_suffix 'my\ dir'
_assert_equal "$_ZLE_CALL" "_finsh_suffix" \
    "unique directory: apply native suffix without calling zle -M"
_assert_equal "$LBUFFER" 'tool my\ dir/' "unique directory: insert the native slash"
_assert_equal "$POSTDISPLAY" "history-tail" \
    "unique directory: leave history POSTDISPLAY untouched until pre-redraw"

LBUFFER="tool plain-file"
_ZLE_CALL=""
_finsh_apply_path_suffix 'plain-file'
_assert_equal "$_ZLE_CALL" "" "unique file: do not invoke the suffix widget"
_assert_equal "$LBUFFER" "tool plain-file" "unique file: leave the candidate unchanged"

# A candidate list that wraps to multiple rows must be joined with real
# newlines; (j:\n:) would render a literal backslash-n between rows.
print "\n── multiline candidate list"
_FINSH_CANDS_PATH=0
_FINSH_PATH_DIR=""
_FINSH_CANDS=( 'aaaa' 'bbbb' )
_FINSH_TOTAL=2
_FINSH_IDX=0
COLUMNS=9
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" $'aaaa\nbbbb' \
    "multiline list: wrapped rows join with real newlines, not literal backslash-n"

_FINSH_CANDS=( 'abcdefgh' )
_FINSH_TOTAL=1
COLUMNS=6
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" 'abcd…' \
    "multiline list: clip a single candidate to COLUMNS - 1 cells"
_assert_equal "${(m)#_ZLE_MESSAGE}" "5" \
    "multiline list: clipped candidate stays strictly narrower than COLUMNS"

_FINSH_CANDS=( '界界界' )
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" '界界…' \
    "multiline list: clip using terminal-cell width for wide characters"
_assert_equal "${(m)#_ZLE_MESSAGE}" "5" \
    "multiline list: wide candidate stays strictly narrower than COLUMNS"

_FINSH_CANDS=( 'a' )
_FINSH_TOTAL=123
COLUMNS=5
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" $'a\n(+1…' \
    "multiline list: clip an oversized truncation hint on a narrow terminal"
COLUMNS=80

# Existing escaped-path routing regression.
POSTDISPLAY=""
region_highlight=()
LBUFFER="tool --config=${_tmp_root}/my\\ dir/fone"
RBUFFER=""
BUFFER="$LBUFFER"
CURSOR=${#LBUFFER}
LASTWIDGET=""
_FINSH_SHOW_MODE=0
_FINSH_CANDS=()
_finsh_complete
_assert_equal "$LBUFFER" "tool --config=${_tmp_root}/my\\ dir/file-one" \
    "flag path: fuzzy-complete inside an escaped directory"
unfunction zle

# ─────────────────────────────────────────────────────────────────────────────
# --help execution must preserve options together with their values.
# ─────────────────────────────────────────────────────────────────────────────
print "\n── --help argv preservation"
local _fake_cmd="$_tmp_root/fake-help"
local _arg_log="$_tmp_root/args"
cat > "$_fake_cmd" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$FINSH_ARG_LOG"
printf 'Options:\n  --foo  Foo\n'
EOF
command chmod +x "$_fake_cmd"
export FINSH_ARG_LOG="$_arg_log"
_FINSH_HELP_CACHE=()
_comps=()
_finsh_collect_subcmd_pool "fo" "${_fake_cmd} --profile prod "
local -a _logged_args=( ${(f)"$(<$_arg_log)"} )
_assert_equal "${(j: :)_logged_args}" "--profile prod --help" \
    "help argv: keep --profile paired with prod"

# accept-line invalidates the history event cache even when $#history is capped.
print "\n── history cache invalidation"
function zle() { return 0 }
_FINSH_HIST_EVENT=42
LBUFFER="echo test"
POSTDISPLAY="suggestion"
_finsh_accept_line
_assert_equal "$_FINSH_HIST_EVENT" "-1" "accept-line: invalidate history cache at HISTSIZE"
unfunction zle

command rm -rf "$_tmp_root"
unset FINSH_ARG_LOG

# ─────────────────────────────────────────────────────────────────────────────
# Additional unit & regression tests for review fixes
# ─────────────────────────────────────────────────────────────────────────────
local _saved_pwd="$PWD"
local _tmp_base="${TMPDIR:-/tmp}"
_tmp_base="${_tmp_base%/}"
local _tmp_extra="${_tmp_base}/finsh-extra-$$"
command rm -rf "$_tmp_extra"
command mkdir -p "$_tmp_extra/sub dir" "$_tmp_extra/other"
: > "$_tmp_extra/plain.txt"

print "\n── _finsh_filter: leading glob metacharacters"
local -a _p_lead=("[id].tsx" "*star.txt" "?query.txt" "\\escaped" "(group)" "normal.txt")
_finsh_filter "[" "${_p_lead[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "[id].tsx" "leading '[' matches [id].tsx"
_finsh_filter "*" "${_p_lead[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "*star.txt" "leading '*' matches *star.txt"
_assert_not_contains "${_FINSH_FILTERED[@]}" "normal.txt" "leading '*' does not glob-match normal.txt"
_finsh_filter "?" "${_p_lead[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "?query.txt" "leading '?' matches ?query.txt"
_finsh_filter "\\" "${_p_lead[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "\\escaped" "leading '\\' matches \\escaped"
_finsh_filter "(" "${_p_lead[@]}"
_assert_contains "${_FINSH_FILTERED[@]}" "(group)" "leading '(' matches (group)"

print "\n── _finsh_re_escape"
_finsh_re_escape 'a.b+c*(d)?[e]{f}|^g$h\i'
local _re_target='a.b+c*(d)?[e]{f}|^g$h\i'
local _re_false='axb+c*(d)?[e]{f}|^g$h\i'
[[ "$_re_target" =~ "^${_FINSH_RE_ESCAPED}$" ]]
_assert_equal "$?" "0" "re_escape: literal string with all ERE metachars matches itself"
[[ "$_re_false" =~ "^${_FINSH_RE_ESCAPED}$" ]]
_assert_equal "$?" "1" "re_escape: '.' does not match 'x'"

print "\n── _finsh_parse_help: uppercase subcommands vs wrapped prose"
_finsh_parse_help 'Commands:
  S3       Amazon S3
  EC2      Amazon EC2
  Lambda   AWS Lambda
  This is wrapped prose in uppercase' "aws"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "S3"     "uppercase subcmd: S3 kept"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "EC2"    "uppercase subcmd: EC2 kept"
_assert_contains     "${_FINSH_PARSE_SUBCMDS[@]}" "Lambda" "uppercase subcmd: Lambda kept"
_assert_not_contains "${_FINSH_PARSE_SUBCMDS[@]}" "This"   "uppercase prose: 'This' rejected"

print "\n── _finsh_compadd_hook"
_FINSH_POOL=()
() {
    local -a arr1=(one two) arr2=(three) i=(caller_i)
    local -A myhash=(k1 v1 k2 v2)
    function compadd() { _finsh_compadd_hook "$@"; }
    compadd -Qa -M 'r:|=' -- arr1 arr2
    compadd -a i
    compadd -k myhash
    compadd -S/ -qS= inline_val
    compadd -qS "=" sep_val
    compadd -qO ignored_arr never_added
    unfunction compadd
}
_assert_contains     "${_FINSH_POOL[@]}" "one"        "compadd -Qa -- arr1: one"
_assert_contains     "${_FINSH_POOL[@]}" "two"        "compadd -Qa -- arr1: two"
_assert_contains     "${_FINSH_POOL[@]}" "three"      "compadd -Qa -- arr1 arr2: three"
_assert_contains     "${_FINSH_POOL[@]}" "caller_i"   "compadd -a i: dynamic scope safe"
_assert_contains     "${_FINSH_POOL[@]}" "k1"         "compadd -k: k1 split as element"
_assert_contains     "${_FINSH_POOL[@]}" "k2"         "compadd -k: k2 split as element"
_assert_not_contains "${_FINSH_POOL[@]}" "k1 k2"      "compadd -k: hash keys not joined"
_assert_contains     "${_FINSH_POOL[@]}" "inline_val" "compadd -S/ -qS=: inline_val not eaten"
_assert_contains     "${_FINSH_POOL[@]}" "sep_val"    "compadd -qS =: sep_val not eaten"
_assert_not_contains "${_FINSH_POOL[@]}" "never_added" "compadd -qO: skipped"

print "\n── --help safety (block destructive cmds and interpreter args)"
_finsh_help_safe_cmd "rm"; _assert_equal "$?" "1" "help_safe: rm is blocked (1)"
_finsh_help_safe_cmd "mkdir"; _assert_equal "$?" "1" "help_safe: mkdir is blocked (1)"
_finsh_help_safe_cmd "ssh"; _assert_equal "$?" "1" "help_safe: ssh is blocked (1)"
_finsh_help_safe_cmd "python3"; _assert_equal "$?" "2" "help_safe: python3 is interpreter (2)"
_finsh_help_safe_cmd "node"; _assert_equal "$?" "2" "help_safe: node is interpreter (2)"
_finsh_help_safe_cmd "cargo"; _assert_equal "$?" "0" "help_safe: cargo is safe (0)"

local _victim="$_tmp_extra/victim.txt"
: > "$_victim"
_FINSH_HELP_CACHE=()
_comps=()
_finsh_collect_subcmd_pool "-" "rm $_victim "
local _victim_exists=0
[[ -f "$_victim" ]] && _victim_exists=1
_assert_equal "$_victim_exists" "1" "help safety: rm <file> - does not delete file"

local _marker="$_tmp_extra/executed"
local _evil_script="$_tmp_extra/evil.sh"
print -r -- "#!/bin/sh" "touch '$_marker'" > "$_evil_script"
_FINSH_HELP_CACHE=()
_finsh_collect_subcmd_pool "-" "sh $_evil_script "
local _marker_exists=0
[[ -f "$_marker" ]] && _marker_exists=1
_assert_equal "$_marker_exists" "0" "help safety: sh <script> - does not execute script"

print "\n── _finsh_resolve_segment (inline vars, wrapper flags, operators)"
_finsh_resolve_segment 'RUSTC_WRAPPER="" cargo '
_assert_equal "$_FINSH_SEG_CMD" "cargo" "inline env var: resolves cargo"
_finsh_resolve_segment 'FOO=bar '
_assert_equal "$_FINSH_SEG_CMD" "" "inline env var only: still at command position"
_finsh_resolve_segment 'sudo -u root -E apt '
_assert_equal "$_FINSH_SEG_CMD" "apt" "sudo flags: skips -u root -E to find apt"
_finsh_resolve_segment 'env -i -u OLD FOO=1 git '
_assert_equal "$_FINSH_SEG_CMD" "git" "env flags: skips -i -u OLD FOO=1 to find git"
_finsh_resolve_segment 'nice -n 10 make '
_assert_equal "$_FINSH_SEG_CMD" "make" "nice -n 10: resolves make"
_finsh_resolve_segment 'cmd1 |& sudo time ls '
_assert_equal "$_FINSH_SEG_CMD" "ls" "operator |& + wrappers: resolves ls"

print "\n── _finsh_expand_tilde"
_finsh_expand_tilde "~"
_assert_equal "$_FINSH_TILDE_TMP" "$HOME" "expand_tilde: ~ -> HOME"
_finsh_expand_tilde "~/dev"
_assert_equal "$_FINSH_TILDE_TMP" "$HOME/dev" "expand_tilde: ~/dev -> HOME/dev"
_finsh_expand_tilde "~otheruser/dev"
_assert_equal "$_FINSH_TILDE_TMP" "~otheruser/dev" "expand_tilde: ~otheruser untouched"

print "\n── \$VAR vs \$HOME/path routing"
function zle() { _ZLE_CALL="$*"; [[ "$1" == "-M" ]] && _ZLE_MESSAGE="${@[-1]}"; return 0; }
typeset -g FINSH_TEST_ENV_VAR_ALPHA="1" FINSH_TEST_ENV_VAR_BETA="2"
POSTDISPLAY=""; region_highlight=(); RBUFFER=""; LASTWIDGET=""
_FINSH_SHOW_MODE=0; _FINSH_CANDS=()
LBUFFER='echo $FINSH_TEST_ENV_VAR_'
BUFFER="$LBUFFER"; CURSOR=${#LBUFFER}
_ZLE_MESSAGE=""
_finsh_complete
_assert_contains "${_FINSH_CANDS[@]}" "FINSH_TEST_ENV_VAR_ALPHA" "\$VAR: includes FINSH_TEST_ENV_VAR_ALPHA"
_assert_contains "${_FINSH_CANDS[@]}" "FINSH_TEST_ENV_VAR_BETA" "\$VAR: includes FINSH_TEST_ENV_VAR_BETA"

_FINSH_SHOW_MODE=0; _FINSH_CANDS=(); LASTWIDGET=""
LBUFFER='echo ${FINSH_TEST_ENV_VAR_AL'
BUFFER="$LBUFFER"; CURSOR=${#LBUFFER}
_finsh_complete
_assert_equal "$LBUFFER" 'echo ${FINSH_TEST_ENV_VAR_ALPHA' "\${VAR: fills unique variable keeping \${"

# $HOME/path must NOT be routed to $VAR
_FINSH_SHOW_MODE=0; _FINSH_CANDS=(); LASTWIDGET=""
_ZLE_CALL=""
LBUFFER='ls $HOME/definitely_nonexistent_finsh_dir/foo'
BUFFER="$LBUFFER"; CURSOR=${#LBUFFER}
_finsh_complete
_assert_equal "$_ZLE_CALL" "complete-word" "\$HOME/path: routes to path branch, not \$VAR"
unset FINSH_TEST_ENV_VAR_ALPHA FINSH_TEST_ENV_VAR_BETA

print "\n── j completion, _finsh_jump, and _finsh_chpwd"
builtin cd "$_tmp_extra"
# Empty dir history with j <Tab> in non-empty directory must NOT show curdir files
_FINSH_DIR_HIST=()
_FINSH_SHOW_MODE=0; _FINSH_CANDS=(); LASTWIDGET=""
_ZLE_MESSAGE=""
LBUFFER="j "; RBUFFER=""; BUFFER="$LBUFFER"; CURSOR=${#LBUFFER}
_finsh_complete
_assert_equal "$_ZLE_MESSAGE" "j: no directory history" "j <Tab> empty hist: shows message, skips curdir"
_assert_empty "${_FINSH_CANDS[@]}" "j <Tab> empty hist: leaves candidates empty"

# Non-empty dir history with j <Tab> in non-empty directory lists history
_FINSH_DIR_HIST=( "$_tmp_extra/sub dir" )
_FINSH_SHOW_MODE=0; _FINSH_CANDS=(); LASTWIDGET=""
LBUFFER="j "; RBUFFER=""; BUFFER="$LBUFFER"; CURSOR=${#LBUFFER}
_finsh_complete
_assert_contains "${_FINSH_CANDS[@]}" "sub dir → $_tmp_extra/sub dir" "j <Tab>: lists dir history in non-empty cwd"

# $HOME prefix boundary check in j pool
local _saved_home="$HOME"
HOME="/tmp/u"
_FINSH_DIR_HIST=( "/tmp/user/proj" "/tmp/u/docs" )
_finsh_collect_subcmd_pool "" "j "
_assert_not_contains "${_FINSH_POOL_TMP[@]}" "proj → ~ser/proj" "j pool: /tmp/user not mis-abbreviated for HOME=/tmp/u"
_assert_contains     "${_FINSH_POOL_TMP[@]}" "docs → ~/docs"    "j pool: /tmp/u/docs abbreviated to ~/docs"
HOME="$_saved_home"

# _finsh_jump resolution modes & deleted dir skip
_FINSH_DIR_HIST=( "$_tmp_extra/deleted_sub" "$_tmp_extra/sub dir" "$_tmp_extra/other" )
_finsh_jump "sub dir" "→" "$_tmp_extra/sub" "dir"
_assert_equal "${PWD:A}" "${${:-$_tmp_extra/sub dir}:A}" "_finsh_jump: arrow format with spaces"
builtin cd "$_tmp_extra"
_finsh_jump "$_tmp_extra/other"
_assert_equal "${PWD:A}" "${${:-$_tmp_extra/other}:A}" "_finsh_jump: direct path"
builtin cd "$_tmp_extra"
_finsh_jump "sub dir"
_assert_equal "${PWD:A}" "${${:-$_tmp_extra/sub dir}:A}" "_finsh_jump: exact component"
builtin cd "$_tmp_extra"
_finsh_jump "deleted" 2>/dev/null
_assert_equal "$?" "1" "_finsh_jump: deleted dir in substring fallback returns 1"
_FINSH_DIR_HIST=( "$_tmp_extra/deleted_sub" "$_tmp_extra/sub dir" )
_finsh_jump "ub"
_assert_equal "${PWD:A}" "${${:-$_tmp_extra/sub dir}:A}" "_finsh_jump: substring skips deleted dir"

# _finsh_chpwd atomic persistence (including spaces & backslashes)
local _saved_hist_file="$_FINSH_DIR_HIST_FILE"
_FINSH_DIR_HIST_FILE="$_tmp_extra/data/dir_hist"
_FINSH_DIR_HIST=()
command mkdir -p "$_tmp_extra/bs\\dir"
builtin cd "$_tmp_extra/bs\\dir"
_finsh_chpwd
builtin cd "$_tmp_extra/other"
_finsh_chpwd
builtin cd "$_tmp_extra/bs\\dir"
_finsh_chpwd
local -a _persisted=( ${(f)"$(<$_FINSH_DIR_HIST_FILE)"} )
_assert_equal "${#_persisted}" "2" "_finsh_chpwd: deduplicates entries on disk"
_assert_equal "${_persisted[1]}" "$PWD" "_finsh_chpwd: preserves backslash literally via print -rl"
_FINSH_DIR_HIST_FILE="$_saved_hist_file"

print "\n── history autosuggestion (search, accept, accept_word, accept-line)"
fc -p /dev/null 100 100
print -s "git status --short"
print -s "git checkout main"
print -s "echo trailing"
_FINSH_HIST_SIZE=0; _FINSH_HIST_EVENT=-1
_FINSH_SUGGEST_STYLE="fg=244"
_FINSH_CANDS=(); _FINSH_SHOW_MODE=0
LBUFFER="git "; RBUFFER=""; BUFFER="$LBUFFER"; CURSOR=${#LBUFFER}
_FINSH_SUGGESTION=""; _FINSH_SUGGESTION_NEEDLE=""; region_highlight=()
_finsh_update_suggestion
_assert_equal "$POSTDISPLAY" "checkout main" "autosuggest: picks most recent match"
_assert_contains "${region_highlight[@]}" "4 17 fg=244 memo=finsh-sug" "autosuggest: uses _FINSH_SUGGEST_STYLE"

_finsh_autosuggest_accept_word
_assert_equal "$LBUFFER" "git checkout" "autosuggest accept_word: accepts first word"
_assert_equal "$POSTDISPLAY" " main" "autosuggest accept_word: keeps remaining tail"

_finsh_autosuggest_accept_word
_assert_equal "$LBUFFER" "git checkout main" "autosuggest accept_word: accepts final word"
_assert_equal "$POSTDISPLAY" "" "autosuggest accept_word: clears POSTDISPLAY at end"

LBUFFER="git "; RBUFFER=""; BUFFER="$LBUFFER"; CURSOR=${#LBUFFER}
_FINSH_SUGGESTION_NEEDLE=""
_finsh_update_suggestion
_finsh_autosuggest_accept
_assert_equal "$LBUFFER" "git checkout main" "autosuggest accept: accepts full suggestion"
_assert_equal "$POSTDISPLAY" "" "autosuggest accept: clears POSTDISPLAY"

_FINSH_SHOW_MODE=1; _FINSH_CANDS=( "a" "b" )
_finsh_accept_line
_assert_equal "$_FINSH_SHOW_MODE" "0" "accept-line: resets show mode state"
_assert_empty "${_FINSH_CANDS[@]}" "accept-line: clears candidates"
fc -P

print "\n── show mode live refilter & mid-line RBUFFER preservation"
_FINSH_CANDS_PATH=1
_FINSH_PATH_DIR="$_tmp_extra"
_FINSH_SHOW_MODE=1
_FINSH_SHOW_POOL=( "sub dir" "plain.txt" "other" )
_FINSH_CANDS=( 'sub\ dir' 'plain.txt' 'other' )
_FINSH_SHOW_WORD_PFX=""
_FINSH_PFX="cat "
_FINSH_RBUF=" | grep x"
LBUFFER='cat sub\ '
RBUFFER=" | grep x"
LASTWIDGET="self-insert"
_ZLE_MESSAGE=""
_finsh_pre_redraw
_assert_equal "$_ZLE_MESSAGE" "sub dir/" "show-mode refilter: unquotes escaped space in path mode"
_assert_equal "${_FINSH_CANDS[1]}" 'sub\ dir' "show-mode refilter: keeps quoted candidate"

# Backspace past prefix exits show mode cleanly
LBUFFER="ca"
_finsh_pre_redraw
_assert_equal "$_FINSH_SHOW_MODE" "0" "show-mode exit: backspacing into prefix exits show mode"
_assert_empty "${_FINSH_CANDS[@]}" "show-mode exit: clears candidates"

# Mid-line completion keeps _FINSH_RBUF through show -> cycle -> advance
_FINSH_SHOW_MODE=0; _FINSH_CANDS=(); LASTWIDGET=""
LBUFFER="git ch"; RBUFFER="eck --stat"
BUFFER="${LBUFFER}${RBUFFER}"; CURSOR=${#LBUFFER}
_FINSH_SHOW_MODE=1
_FINSH_PFX="git "
_FINSH_RBUF=" --stat"
_FINSH_CANDS=( "checkout" "cherry-pick" )
_FINSH_CANDS_PATH=0
_FINSH_IDX=0
_finsh_complete
_assert_equal "${LBUFFER}${RBUFFER}" "git checkout --stat" "mid-line show->cycle: preserves _FINSH_RBUF"
LASTWIDGET="_finsh_complete"
_finsh_complete
_assert_equal "${LBUFFER}${RBUFFER}" "git cherry-pick --stat" "mid-line cycle advance: preserves _FINSH_RBUF"

print "\n── _finsh_show_candidates: non-path quotes preserved"
_FINSH_CANDS_PATH=0
_FINSH_PATH_DIR=""
_FINSH_CANDS=( 'foo\bar' '"quoted"' )
_FINSH_TOTAL=2
_FINSH_IDX=0
COLUMNS=80
_finsh_show_candidates
_assert_equal "$_ZLE_MESSAGE" 'foo\bar  "quoted"' "show_candidates: non-path items keep backslashes and quotes"

unfunction zle
builtin cd "$_saved_pwd"
command rm -rf "$_tmp_extra"

# Summary
# ─────────────────────────────────────────────────────────────────────────────
print ""
print "────────────────────────────────────────"
if (( _FAIL == 0 )); then
    print -P "%F{green}All $_PASS tests passed.%f"
else
    print -P "%F{red}$_FAIL FAILED%f, $_PASS passed  (total $(( _PASS + _FAIL )))"
fi
print "────────────────────────────────────────"
(( _FAIL == 0 ))
