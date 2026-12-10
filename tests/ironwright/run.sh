#!/usr/bin/env bash
# Run the Ironwright compiler (Aeneas's Veil mode) on case studies, from the Rust crate to the Veil
# module.
#
# A case study is a folder tests/ironwright/<case>/ with a crate in rs/; the script fills:
#   llbc/   <crate>.llbc: Charon's output
#   pure/   <crate>.pure: the input of the Veil lifter, i.e. the methods of the Model impl and their
#           loop functions after all the micro-passes, with the crate's type declarations
#   tsir/   <crate>.tsir: the output of the lifter, the transition system (TS-IR)
#   veil/   Aeneas's output: lakefile.lean, lean-toolchain, <Lean>/{Types,Funs,Veil,...}.lean
# where <crate> is the crate's name and <Lean> its CamelCase (two_phase_commit_mini, TwoPhaseCommitMini).

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: tests/ironwright/run.sh                      choose the case study and the stage in menus
       tests/ironwright/run.sh [-s STAGE] [CASE...]

Run the Ironwright compiler on case studies. A case study is a folder tests/ironwright/<case>/ with
a crate in rs/; CASE is its name (2pc-mini) or its directory (default: every case study).

  -s STAGE  full  rs -> llbc -> veil (default)
            llbc  rs -> llbc: Charon
            veil  llbc -> veil: the Pure dump, then Aeneas in Veil mode (prints the TS-IR)

Needs the pinned Charon (make setup-charon) and a built Aeneas (nix develop --command make build-dev).
EOF
}

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
aeneas="$repo/bin/aeneas"

tmp=""
cursor_hidden=""
cleanup() {
    if [[ -n "$cursor_hidden" ]]; then printf '\e[?25h' >&2; fi
    if [[ -n "$tmp" ]]; then rm -rf "$tmp"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# An inline menu on the terminal: LABEL, then the OPTIONs, the DEFAULT-th one selected. ↑/↓ (or
# k/j) move, Enter chooses, q quits. Sets REPLY to the index of the chosen option.
menu() {
    local label="$1" cur="$2"
    shift 2
    local options=("$@")
    local n=$# i key rest
    cursor_hidden=1
    printf '\e[?25l%s (↑/↓ to move, Enter to choose, q to quit):\n' "$label" >&2
    while true; do
        for i in "${!options[@]}"; do
            if ((i == cur)); then
                printf '\e[2K\e[36m❯ %s\e[0m\n' "${options[i]}" >&2
            else
                printf '\e[2K  %s\n' "${options[i]}" >&2
            fi
        done
        IFS= read -rsn1 key </dev/tty
        case "$key" in
            $'\e')
                # An arrow key: ESC [ A (or ESC O A in application mode)
                IFS= read -rsn2 -t 0.05 rest </dev/tty || rest=""
                case "$rest" in
                    '[A' | 'OA') cur=$(((cur + n - 1) % n)) ;;
                    '[B' | 'OB') cur=$(((cur + 1) % n)) ;;
                esac
                ;;
            k) cur=$(((cur + n - 1) % n)) ;;
            j) cur=$(((cur + 1) % n)) ;;
            '') break ;;
            q) exit 130 ;;
        esac
        printf '\e[%dA' "$n" >&2
    done
    # Collapse the menu into one line: the label and the choice
    printf '\e[%dA\e[J%s: \e[36m%s\e[0m\n\e[?25h' "$((n + 1))" "$label" "${options[cur]}" >&2
    cursor_hidden=""
    REPLY="$cur"
}

# The case studies: the folders with a crate in rs/
all_cases=()
for d in "$here"/*/; do
    if [[ -f "$d/rs/Cargo.toml" ]]; then all_cases+=("$(basename "$d")"); fi
done

stage="full"
cases=()
if [[ $# -eq 0 && -t 0 && -t 2 ]]; then
    if [[ ${#all_cases[@]} -eq 0 ]]; then
        echo "error: no case study in $here (a folder with rs/Cargo.toml)" >&2
        exit 1
    fi
    menu "Case study" 0 "${all_cases[@]}" "all"
    if ((REPLY == ${#all_cases[@]})); then
        cases=("${all_cases[@]}")
    else
        cases=("${all_cases[REPLY]}")
    fi
    stages=(full llbc veil)
    menu "Stage" 0 "full: rs → llbc → veil" "rs → llbc" "llbc → veil"
    stage="${stages[REPLY]}"
    echo >&2
else
    while getopts "s:h" opt; do
        case "$opt" in
            s) stage="$OPTARG" ;;
            h) usage; exit 0 ;;
            *) usage >&2; exit 2 ;;
        esac
    done
    shift $((OPTIND - 1))
    case "$stage" in
        full | llbc | veil) ;;
        *) echo "error: unknown stage '$stage' (expected full, llbc or veil)" >&2; exit 2 ;;
    esac
    if [[ $# -eq 0 ]]; then
        cases=("${all_cases[@]}")
    else
        for arg in "$@"; do cases+=("$(basename "$arg")"); done
    fi
fi

# The tools the stage needs: Charon must be the version Aeneas pins (charon-pin, Aeneas's own check)
if [[ "$stage" != veil ]]; then
    (cd "$repo" && ./scripts/check-charon-install.sh) || exit 1
fi
if [[ "$stage" != llbc && ! -x "$aeneas" ]]; then
    echo "error: no Aeneas binary at $aeneas: run 'nix develop --command make build-dev'" >&2
    exit 1
fi

tmp="$(mktemp -d)"

# The crate's name ([lib] name, or else [package] name) and its CamelCase, as Aeneas computes it
# from the name of the LLBC file (to_camel_case in charon-ml's StringUtils)
crate_names() {
    python3 -I - "$1" <<'EOF'
import sys, tomllib

with open(sys.argv[1], "rb") as f:
    manifest = tomllib.load(f)
name = (manifest.get("lib", {}).get("name") or manifest["package"]["name"]).replace("-", "_")
camel, upper = [], True
for c in name:
    if c == "_":
        upper = True
    else:
        camel.append(c.upper() if upper else c)
        upper = False
print(name, "".join(camel))
EOF
}

# Print a file without its trailing blank lines
trim() { awk 'NF { while (blank-- > 0) print ""; blank = 0; print; next } { blank++ }' "$@"; }

# The case study being run: its directory, crate name, Lean name and LLBC file
dir="" crate="" lean="" llbc=""

load_case() {
    dir="$here/$1"
    if [[ ! -f "$dir/rs/Cargo.toml" ]]; then
        echo "error: $dir/rs/Cargo.toml: no such file" >&2
        return 1
    fi
    crate="" lean=""
    read -r crate lean < <(crate_names "$dir/rs/Cargo.toml") || true
    if [[ -z "$lean" ]]; then
        echo "error: could not read the crate's name from $dir/rs/Cargo.toml" >&2
        return 1
    fi
    llbc="$dir/llbc/$crate.llbc"
}

# rs -> llbc: Charon, with the arguments of Aeneas's test runner (tests/test_runner/run_test.ml)
step_llbc() {
    echo "Charon: rs/ -> llbc/$crate.llbc"
    mkdir -p "$dir/llbc"
    if ! (cd "$dir/rs" && PATH="$repo/charon/bin:$PATH" charon cargo --preset=aeneas \
            --rustc-arg=--allow=unused --dest-file "$llbc") >"$tmp/charon.log" 2>&1; then
        cat "$tmp/charon.log" >&2
        echo "error: Charon failed" >&2
        return 1
    fi
}

# llbc -> veil: the Pure dump, then Aeneas in Veil mode
step_veil() {
    if [[ ! -f "$llbc" ]]; then
        echo "error: no llbc/$crate.llbc: run the rs -> llbc stage first" >&2
        return 1
    fi
    mkdir -p "$dir/pure" "$dir/tsir" "$dir/veil"

    # The input of the Veil lifter: the Pure functions after all the micro-passes
    echo "Pure: llbc/ -> pure/$crate.pure"
    # (from the case's directory, so that the file names the LLBC file by a relative path; its
    # report of Aeneas's errors is dropped, the Veil-mode run below reports the same errors)
    (cd "$dir" && AENEAS="$aeneas" "$here/print-model-pure.sh" -s final -t \
        "llbc/$crate.llbc" >"pure/$crate.pure" 2>/dev/null)

    # Aeneas in Veil mode; it exits with an error when some function fails to translate, but the
    # Lean output is still written
    echo "Aeneas (Veil mode): llbc/ -> veil/, tsir/$crate.tsir"
    rm -rf "$dir/veil/lakefile.lean" "$dir/veil/lean-toolchain" "${dir:?}/veil/$lean" \
        "$dir/tsir/$crate.tsir"
    local log="$tmp/aeneas.log"
    "$aeneas" "$llbc" -backend lean -veil -split-files -dest "$dir/veil" -subdir "$lean" \
        -no-progress-bar -log Ironwright >"$log" 2>&1 || true
    sed -i 's/\x1b\[[0-9;]*m//g' "$log"

    # The TS-IR: the log entry after its title, up to the next log entry
    awk '/^\[(Trace|Debug|Info |Warn |Error)\]/ { grab = 0 }
         grab { print }
         $0 == "TS-IR of the Stateright model:" { grab = 1 }' "$log" | trim >"$tmp/tsir"
    if [[ -s "$tmp/tsir" ]]; then
        cp "$tmp/tsir" "$dir/tsir/$crate.tsir"
        echo "--- TS-IR"
        cat "$dir/tsir/$crate.tsir"
    fi

    # Why there is no Veil module, and Aeneas's errors
    grep -E '^\[Warn \] Veil mode:' "$log" || true
    local errors
    errors="$(grep -A1 '^\[Error\]' "$log" | grep -v '^--$' || true)"
    if [[ -n "$errors" ]]; then
        echo "--- Aeneas errors"
        echo "$errors"
    fi

    echo "--- Files"
    (cd "$dir" && find llbc pure tsir veil -path veil/.lake -prune -o -type f -print | sort)
    if [[ -f "$dir/veil/$lean/Veil.lean" ]]; then
        echo "Veil module: veil/$lean/Veil.lean"
    else
        echo "Veil module: none"
    fi
}

run_case() {
    load_case "$1" || return 1
    echo "=== $1 ($crate) ==="
    local status=0
    case "$stage" in
        full) step_llbc && step_veil || status=1 ;;
        llbc) step_llbc || status=1 ;;
        veil) step_veil || status=1 ;;
    esac
    echo
    return "$status"
}

failed=0
for case in "${cases[@]}"; do
    run_case "$case" || failed=$((failed + 1))
done
if [[ "$failed" -gt 0 ]]; then
    echo "$failed case(s) failed" >&2
    exit 1
fi
