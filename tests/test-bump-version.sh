#!/bin/sh
# Tests of scripts/bump-version.sh: sh tests/test-bump-version.sh
#
# They work in a temporary folder with their own home folder and a local bare repository as origin.

set -u

src=$(cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 1
windows=
case $(uname -s) in
    MINGW* | MSYS* | CYGWIN*) windows=1 ;;
esac

# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM CDPATH

T=$(mktemp -d "${TMPDIR:-/tmp}/wtibump.XXXXXX") || exit 1
trap 'cd / && rm -rf -- "$T"' EXIT
trap 'exit 1' HUP INT TERM

HOME=$T
export HOME GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

passed=0 failed=0
equal() {
    if [ "$1" = "$2" ]; then
        passed=$((passed + 1))
    else
        failed=$((failed + 1))
        printf 'FAIL: %s: expected [%s], got [%s]\n' "$3" "$2" "$1"
    fi
}

origin=$T/origin.git
git init -q --bare "$origin"
git -C "$origin" symbolic-ref HEAD refs/heads/main
git init -q "$T/work"
cd "$T/work" || exit 1
git symbolic-ref HEAD refs/heads/main
mkdir scripts
cp "$src/.gitattributes" .
cp "$src"/scripts/bump-version.* scripts/
# A fixed old version, so that the next one depends on the date only.
sed "s/^VERSION='.*'$/VERSION='2000.1.1'/" "$src/worktreeinclude.sh" >worktreeinclude.sh
git add -A
git commit -qm init
git remote add origin "$origin"
git push -q origin main

today=$(date +%Y.%m)
month=${today#*.}
next=${today%.*}.${month#0}

# Everything a release could change, locally and on origin.
state() {
    printf '%s %s [%s] [%s] [%s]' "$(git rev-parse HEAD)" "$(git -C "$origin" rev-parse main)" \
        "$(git tag)" "$(git -C "$origin" tag)" "$(git status --porcelain)"
}

# Runs the script, keeps its output in $out and its exit code in $rc.
release() {
    sh scripts/bump-version.sh "$@" >"$T/out" 2>&1
    rc=$?
    out=$(cat "$T/out")
}

# --- 1: a dry run changes nothing ------------------------------------------------------------------------------------

before=$(state)
release --dry-run
equal "$rc" 0 'dry run'
equal "$(head -n 1 "$T/out")" "2000.1.1 -> $next.1" 'dry run shows the next version'
equal "$(state)" "$before" 'dry run changes nothing'
if [ -n "$windows" ]; then
    cmd //c "$(cygpath -w scripts/bump-version.cmd)" --dry-run >"$T/out" 2>&1
    equal "$(head -n 1 "$T/out")" "2000.1.1 -> $next.1" 'bump-version.cmd starts the script'
fi

# --- 2: tag, commit and VERSION belong together ----------------------------------------------------------------------

release --yes
equal "$rc" 0 'release'
equal "$(git -C "$origin" rev-parse "$next.1^{commit}")" "$(git -C "$origin" rev-parse main)" 'tag on the pushed commit'
equal "$(git -C "$origin" show "$next.1:worktreeinclude.sh" | grep '^VERSION=')" "VERSION='$next.1'" 'VERSION is the tag'
equal "$(git rev-parse HEAD) [$(git status --porcelain)]" "$(git -C "$origin" rev-parse main) []" 'local main follows'

# --- 3: the next release of the month counts up ----------------------------------------------------------------------

release --yes
equal "$(git -C "$origin" tag | tail -n 1)" "$next.2" 'second release of the month'

# --- 4: a refused push leaves nothing behind -------------------------------------------------------------------------

# Origin refuses the tag only: commit and tag must arrive together or not at all.
printf '#!/bin/sh\ncase $1 in refs/tags/*) exit 1 ;; esac\n' >"$origin/hooks/update"
chmod +x "$origin/hooks/update"
before=$(state)
release --yes
equal "$rc" 1 'refused push'
equal "$(state)" "$before" 'nothing left locally or on origin'
rm -- "$origin/hooks/update"

# --- 5: the wrong state is refused -----------------------------------------------------------------------------------

before=$(state)
echo changed >>.gitattributes
release --yes
equal "$rc:$out" '1:bump-version: there are uncommitted changes, commit or discard them first' 'uncommitted changes'
git checkout -q -- .gitattributes
git checkout -q -b other
release --yes
equal "$rc:$out" '1:bump-version: releases are made on main only' 'not on main'
git checkout -q main
equal "$(state)" "$before" 'nothing released'

printf '\n%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
