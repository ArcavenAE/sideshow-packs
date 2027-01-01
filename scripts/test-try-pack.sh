#!/usr/bin/env bash
# Scenario tests for try-pack.sh, the clean machine test of a checked pack
# (aae-orc-s5rr5). The packs are the testpack and altered copies of it; no
# network. Run from anywhere:
#
#   bash scripts/test-try-pack.sh
#
# Needs jq, yq and python3 3.11 or newer.
set -uo pipefail
export COPYFILE_DISABLE=1

SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TRY="${SD}/try-pack.sh"
DIR="$(mktemp -d -t try-pack-test-XXXXXX)" || exit 1
trap 'rm -rf "$DIR"' EXIT
DIR="$(cd "${DIR}" && pwd -P)"

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [[ -n "${2:-}" ]] && sed 's/^/    /' <<<"$2" | tail -8; }
check_eq() { if [[ "$2" == "$3" ]]; then ok; else bad "$1: expected '$2', got '$3'"; fi; }
has() { if grep -qF -- "$2" <<<"$3"; then ok; else bad "$1: '$2' not in output" "$3"; fi; }

VERSION=0.0.1 OUT_DIR="${DIR}/good" bash "${SD}/build-testpack.sh" > "${DIR}/build.log" 2>&1 \
    || bad "fixture build testpack" "$(cat "${DIR}/build.log")"
NAME=testpack-0.0.1
A="${NAME}-arcaven.tar.gz"

run_try() { log="$(bash "${TRY}" "$1" 2>&1)"; rc=$?; }

# altered <case> <shell run inside the unpacked pack folder>
altered() {
    local d="${DIR}/alt-$1" tree="${DIR}/tree-$1"
    mkdir -p "$d" "$tree"
    cp "${DIR}/good/"* "$d/"
    tar -C "$tree" -xpzf "$d/$A"
    (cd "$tree/${NAME}" && eval "$2")
    tar -C "$tree" -czf "$d/$A" "${NAME}"
    run_try "$d"
}
# appended <case> <python that adds members to tar t>: for names one disk cannot hold
appended() {
    local d="${DIR}/alt-$1"
    mkdir -p "$d"
    cp "${DIR}/good/"* "$d/"
    python3 -I - "${DIR}/good/$A" "$d/$A" "$2" <<'PY'
import io, sys, tarfile
src, dst, code = sys.argv[1:]
with tarfile.open(src) as s, tarfile.open(dst, "w:gz") as t:
    for m in s:
        t.addfile(m, s.extractfile(m) if m.isreg() else None)
    def add(name, data=b"x\n", mode=0o644):
        m = tarfile.TarInfo(name)
        m.size, m.mode = len(data), mode
        t.addfile(m, io.BytesIO(data))
    exec(code)
PY
    run_try "$d"
}
refused() { # name needle
    check_eq "$1: exit code" 1 "${rc}"
    has "$1: message" "$2" "${log}"
}
refused_line() { # name, a whole line of the output
    check_eq "$1: exit code" 1 "${rc}"
    if grep -qxF -- "$2" <<<"${log}"; then ok; else bad "$1: no line '$2'" "${log}"; fi
}

echo "=== A: an unaltered pack passes ==="
run_try "${DIR}/good"
check_eq "A1 exit code" 0 "${rc}"
has "A2 it says it ran the pack's script" "ran hello.sh" "${log}"

echo "=== P: a path from the build machine ==="
altered linux "echo 'cache=/home/runner/work/_temp/out/x' > notes.txt"
refused "P1 the runner's temp folder" "build machine path in notes.txt"
altered mac "echo '/Users/runner/work/sideshow-packs/sideshow-packs/scripts' > notes.txt"
refused "P2 this repository's checkout" "build machine path in notes.txt"
altered mktemp "echo '/var/folders/ab/T/vsdd-pack-XXXXXX.Ab12Cd34/stage' > notes.txt"
refused "P3 a build script's work folder" "build machine path in notes.txt"
altered binary "printf '\\0\\0/tmp/bmad-skills-a1B2c3/src\\0' > blob.bin"
refused "P4 inside a binary file" "build machine path in blob.bin"
altered tempend "echo 'OUT=/home/runner/work/_temp' > notes.txt"
refused "P6 the temp folder with nothing after it" "build machine path in notes.txt"
altered checkoutend "printf '\\0/Users/runner/work/sideshow-packs\\0' > blob.bin"
refused "P7 the checkout folder with nothing after it" "build machine path in blob.bin"
altered workend "printf 'WORK=/tmp/vsdd-pack-Ab12Cd' > notes.txt"
refused "P8 a work folder with nothing after it" "build machine path in notes.txt"
altered pin "echo '/tmp/bmad-pin-Ab12Cd/src' > notes.txt"
refused "P9 the pin work folder" "build machine path in notes.txt"
altered registry "echo '\"/tmp/bmad-registry-Ab12Cd\"' > notes.txt"
refused "P10 the registry work folder" "build machine path in notes.txt"
altered longer "echo '/home/runner/work/_temporary/x /tmp/vsdd-pack-Ab12Cdef/x' > notes.txt"
check_eq "P11 a longer folder name passes" 0 "${rc}"
has "P11 the script ran" "ran hello.sh" "${log}"
altered upstream "printf '\\0/Users/runner/work/vsdd-factory/vsdd-factory/src\\0/home/runner/.cargo/registry\\0' > blob.bin"
check_eq "P5 another project's own build path passes" 0 "${rc}"
has "P5 the script ran" "ran hello.sh" "${log}"

echo "=== X: executable bits ==="
altered lost "chmod 644 hello.sh"
refused "X1 a lost executable bit" "lost its executable bit: hello.sh"
altered gained "chmod 755 pack.yaml"
refused "X2 an executable bit nothing lists" "executable but not listed: pack.yaml"
altered gone "mv hello.sh other"
refused "X3 a listed file that is not there" "listed as executable but missing: hello.sh"

# listed_too <case> <printf format of extra manifest lines> <shell run in the pack>
listed_too() {
    altered "$1" "$3"
    # shellcheck disable=SC2059
    printf "$2" >> "${DIR}/alt-$1/exec-manifest.txt"
    run_try "${DIR}/alt-$1"
}
listed_too nonlf 'a\fb\nc\rd\ncaf\303\251.sh\n' \
    'for f in "$(printf "a\fb")" "$(printf "c\rd")" "$(printf "caf\303\251.sh")"; do echo x > "$f" && chmod 755 "$f"; done'
check_eq "X4 the manifest is read one name per line feed" 0 "${rc}"
has "X4 the script ran" "ran hello.sh" "${log}"

echo "=== C: names that differ only by case or Unicode form ==="
appended case "add('${NAME}/Pack.yaml')"
refused "C1 two files" "differ only by case"
appended casedir "add('${NAME}/Docs/a'); add('${NAME}/docs/b')"
refused "C2 two folders" "differ only by case"
appended form "add('${NAME}/caf\\u00e9'); add('${NAME}/cafe\\u0301')"
refused "C3 two Unicode forms" "differ only by case or Unicode form"

echo "=== O: nothing is left beside the pack's folder ==="
appended stray "add('stray')"
refused "O1 a file beside the pack folder" "entry outside ${NAME}: stray"

echo "=== W: nothing writes into the store ==="
# a script that changes its own folder; the exit code stays 0
planted() { # case shell-line
    altered "$1" "printf '#!/bin/sh\\ncd \"\$(dirname \"\$0\")\" || exit 1\\n%s\\n' '$2' > hello.sh && chmod 755 hello.sh"
}
planted new 'echo x > planted'
refused "W1 a new file" "wrote into the store: planted"
planted change 'echo x >> pack.yaml'
refused "W2 a changed file" "wrote into the store: pack.yaml"
planted mode 'chmod 600 pack.yaml'
refused "W3 a changed mode" "wrote into the store: pack.yaml"
planted moved 'mv pack.yaml gone'
refused "W4 a moved file" "wrote into the store: pack.yaml"
planted failing 'exit 3'
refused "W5 a script that fails" "hello.sh failed"
planted rootmode 'chmod 711 .'
refused_line "W6 the pack folder's mode" "[try-pack] wrote into the store: ."
planted beside 'echo x > ../planted'
refused "W7 a file beside the pack folder" "wrote into the store: ../planted"
planted storemode 'chmod 711 ..'
refused_line "W8 the store's mode" "[try-pack] wrote into the store: .."
planted tabname 'echo x > "$(printf "\\tplanted")"'
refused "W9 a name that starts with a tab" "wrote into the store: '\\tplanted'"
# two folders whose names hold a line feed, renamed by swapping what follows it
cat > "${DIR}/swap.sh" <<'SH'
#!/bin/sh
cd "$(dirname "$0")" || exit 1
mv "$(printf 'p\nq')" "$(printf 'p\ns')"
mv "$(printf 'r\ns')" "$(printf 'r\nq')"
SH
altered linefeed "mkdir \"\$(printf 'p\\nq')\" \"\$(printf 'r\\ns')\" && cp '${DIR}/swap.sh' hello.sh && chmod 755 hello.sh"
refused "W10 names that hold a line feed" "wrote into the store: 'p\\nq'"

# a script that changes a mode, then edits the first snapshot to match
cat > "${DIR}/edit.sh" <<'SH'
#!/bin/sh
cd "$(dirname "$0")" || exit 1
chmod 600 pack.yaml
first=../../../../../../before
sed 's/\(pack\.yaml": \[\)[0-9]*/\133152/' "$first" > "$first.new" && cat "$first.new" > "$first"
SH
altered snapshot "cp '${DIR}/edit.sh' hello.sh && chmod 755 hello.sh"
refused "W11 the first snapshot is checked before the comparison" "the first snapshot of the store was changed"

echo "=== F: a check that cannot finish refuses the pack ==="
# sort, when handed a file, fails
mkdir -p "${DIR}/nosort"
printf '#!/bin/sh\ncase $# in 0) exec "%s" ;; esac\n[ "$1" = -u ] && exec "%s" "$@"\nexit 2\n' \
    "$(command -v sort)" "$(command -v sort)" > "${DIR}/nosort/sort"
chmod 755 "${DIR}/nosort/sort"
PATH="${DIR}/nosort:${PATH}" run_try "${DIR}/alt-new"
refused "F1 a write is found when sort fails" "wrote into the store: planted"
# python that cannot list any folder named unlisted
mkdir -p "${DIR}/nolist"
cat > "${DIR}/nolist/inject.py" <<'INJECT'
import os
_scandir = os.scandir
def _injected(path="."):
    if os.path.basename(os.fspath(path)) == "unlisted":
        raise PermissionError(13, "injected listing failure", os.fspath(path))
    return _scandir(path)
os.scandir = _injected
INJECT
printf '#!/bin/sh\n{ cat "%s"; cat; } | "%s" "$@"\n' \
    "${DIR}/nolist/inject.py" "$(command -v python3)" > "${DIR}/nolist/python3"
chmod 755 "${DIR}/nolist/python3"
altered unlisted "mkdir unlisted && echo x > unlisted/file"
PATH="${DIR}/nolist:${PATH}" run_try "${DIR}/alt-unlisted"
refused "F2 a folder of the pack cannot be listed" "injected listing failure"
planted unlistedafter 'mkdir unlisted'
PATH="${DIR}/nolist:${PATH}" run_try "${DIR}/alt-unlistedafter"
refused "F3 a folder cannot be listed after the script" "injected listing failure"

echo "=== H: the script runs in an empty home with a space in its path ==="
planted home 'case "$HOME" in *" "*) [ -z "$(ls -A "$HOME")" ] || exit 4 ;; *) exit 5 ;; esac'
check_eq "H1 exit code" 0 "${rc}"
has "H1 the script ran" "ran hello.sh" "${log}"
planted env '[ -z "${TRY_PACK_SECRET:-}" ] || exit 6'
TRY_PACK_SECRET=1 run_try "${DIR}/alt-env"
check_eq "H2 the caller's environment is not passed on" 0 "${rc}"
has "H2 the script ran" "ran hello.sh" "${log}"
planted input 'if read -r line; then exit 7; fi'
run_try "${DIR}/alt-input" <<<"a line on the caller's input"
check_eq "H3 the caller's input is not passed on" 0 "${rc}"
has "H3 the script ran" "ran hello.sh" "${log}"

echo
echo "passed=$pass failed=$fail"
[[ "$fail" == 0 ]]
