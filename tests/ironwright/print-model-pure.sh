#!/usr/bin/env bash
# Print the Pure AST of the methods of a Stateright `Model` impl, as Aeneas sees them.
#
# Runs Aeneas with a trace logger and cuts the methods out of the trace, so it needs no change to
# Aeneas. Each method is printed by Aeneas's own `PrintPure.fun_decl_to_string`.

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: tests/ironwright/print-model-pure.sh [-s STAGE] [-m METHODS] [-a ARGS] [-t] [-r] FILE.llbc...

Print the Pure AST of the `stateright::Model` methods in each LLBC file.

  -s STAGE    pre-loops  after the micro-passes, just before `decompose_loops` (default)
              final      after all the micro-passes, including the loop decomposition; each
                         method is followed by its loop functions (`^loopN`) and loop body
                         functions (`^loopN^body`). Only the type annotations (`TypeAnnot`)
                         added for extraction are missing
              raw        right after symbolic-to-pure, before any micro-pass
  -m METHODS  comma-separated method names (default: init_states,actions,next_state)
  -a ARGS     extra Aeneas arguments, as one string (e.g. -a -loops-no-rec)
  -t          also print the type declarations of the model's crate, before the methods. Aeneas
              does not log Pure type declarations, so these come from the LLBC declarations it
              traces just before translating them; without borrows, translation keeps their
              fields and variants as they are
  -r          keep Aeneas's raw output: crate prefixes, de Bruijn suffixes `^(scope,id)`, and
              the `[@mplace=...]` naming metadata on patterns

Set AENEAS to use another Aeneas binary (default: bin/aeneas in this repository).

Examples:
  tests/ironwright/print-model-pure.sh tests/ironwright/*/llbc/*.llbc
  tests/ironwright/print-model-pure.sh -s final -a -loops-no-rec -t \
    tests/ironwright/2pc-mini/llbc/two_phase_commit_mini.llbc
EOF
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
aeneas="${AENEAS:-$repo_root/bin/aeneas}"
stage="pre-loops"
methods="init_states,actions,next_state"
extra_args=""
raw=0
types=0

while getopts "s:m:a:trh" opt; do
    case "$opt" in
        s) stage="$OPTARG" ;;
        m) methods="$OPTARG" ;;
        a) extra_args="$OPTARG" ;;
        t) types=1 ;;
        r) raw=1 ;;
        h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
if [[ $# -eq 0 ]]; then usage >&2; exit 2; fi

case "$stage" in
    pre-loops) logger="PureMicroPasses"; marker="About to apply: 'decompose_loops':" ;;
    final)     logger="PureMicroPasses"; marker="After decomposing loops:" ;;
    raw)       logger="SymbolicToPure";  marker="translated:" ;;
    *) echo "error: unknown stage '$stage' (expected pre-loops, final or raw)" >&2; exit 2 ;;
esac
if [[ "$types" -eq 1 ]]; then logger="$logger,SymbolicToPureTypes"; fi

if [[ ! -x "$aeneas" ]]; then
    echo "error: Aeneas binary not found at $aeneas (build it, or set AENEAS)" >&2
    exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for llbc in "$@"; do
    if [[ ! -f "$llbc" ]]; then
        echo "error: $llbc: no such file" >&2
        continue
    fi
    name="$(basename "$llbc" .llbc)"
    log="$tmp/$name.log"

    # Aeneas exits with an error when some function fails to translate; the trace is still usable.
    # $extra_args is split into words on purpose (several Aeneas arguments in one string).
    # shellcheck disable=SC2086
    "$aeneas" "$llbc" -backend lean -dest "$tmp/out-$name" -sequential -no-progress-bar \
        $extra_args -log "$logger" >"$log" 2>&1 || true
    sed -i 's/\x1b\[[0-9;]*m//g' "$log"

    # The model's crate, from the first method name: `let <crate>::{impl stateright::Model<...`.
    crate="$(grep -m1 -oE '^(let|val) [A-Za-z0-9_]+::\{impl stateright::Model<' "$log" \
        | sed -E 's/^(let|val) //; s/::.*//' || true)"

    # A trace entry starts with a `[Trace]` (or other log level) line. The entry we want is the
    # marker line, followed by the function, whose first line is `let <name> :` or `val <name> :`
    # (for the final stage: a blank line, then the method, then its loop functions).
    # A type declaration entry (-t) holds attributes `#[...]`, then the declaration, e.g.
    # `struct <crate>::<name> {`; we keep the declarations of the model's crate.
    awk -v marker="$marker" -v methods="$methods" -v file="$llbc" -v stage="$stage" \
        -v types="$types" -v crate="$crate" '
        BEGIN { n = split(methods, ms, ",") }
        /^\[(Trace|Debug|Info |Warn |Error)\]/ {
            grab = 0; keep = 0; keep_type = 0
            in_type = types && index($0, ".translate_type_decl,") > 0
            next
        }
        in_type && /^(pub )?(struct|enum|opaque type) / {
            in_type = 0
            if (crate != "" && match($0, "^(pub )?(struct|enum|opaque type) " crate "::")) {
                keep_type = 1
                if (ntypes++ == 0) printf "=== %s :: types ===\n", file
            }
        }
        keep_type { print; next }
        $0 == marker { grab = 1; next }
        grab == 1 && $0 == "" { next }
        grab == 1 {
            grab = 0; keep = 0
            if (index($0, "{impl stateright::Model<") == 0) next
            for (i = 1; i <= n; i++) {
                suffix = "}::" ms[i] " :"
                if (substr($0, length($0) - length(suffix) + 1) == suffix) {
                    keep = 1; found[ms[i]] = 1
                    printf "=== %s :: %s (%s) ===\n", file, ms[i], stage
                }
            }
        }
        keep { print }
        END {
            if (types && ntypes == 0) printf "=== %s :: types: not found ===\n\n", file
            for (i = 1; i <= n; i++)
                if (!(ms[i] in found))
                    printf "=== %s :: %s (%s): not found ===\n\n", file, ms[i], stage
        }
    ' "$log" >"$tmp/$name.out"

    if [[ "$raw" -eq 0 ]]; then
        # Drop the crate prefix, the de Bruijn suffixes, and the naming metadata on patterns.
        sed -i -E 's/\^\([0-9]+,[0-9]+\)//g; s/ \[@mplace=[^]]*\]//g' "$tmp/$name.out"
        if [[ -n "$crate" ]]; then
            # Constructors print as `Mk<crate>::...`, hence the `Mk` alternative.
            sed -i -E "s/(^|[^A-Za-z0-9_]|Mk)${crate}::/\1/g" "$tmp/$name.out"
        fi
    fi
    cat "$tmp/$name.out"

    # Report translation errors: a method that failed has no meaningful body above.
    errors="$(grep -A1 '^\[Error\]' "$log" | grep -v '^--$' || true)"
    if [[ -n "$errors" ]]; then
        echo "--- Aeneas errors for $llbc ---" >&2
        echo "$errors" >&2
        echo >&2
    fi
done
