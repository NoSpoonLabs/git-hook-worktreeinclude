#!/bin/sh
# Tests of git-hook-worktreeinclude: sh tests/test.sh
#
# They work in a temporary folder with their own home folder and Git config, and need Git 2.54 or newer.
# Without the right to create symlinks, the link tests are skipped.

set -u

src=$(cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 1
tool=$src/worktreeinclude.sh
version=$(sed -n "s/^VERSION='\(.*\)'$/\1/p" "$tool")

windows=
case $(uname -s) in
    MINGW* | MSYS* | CYGWIN*) windows=1 ;;
esac

# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
unset XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM CDPATH
# Set by some shells; the install.cmd tests need the default lookup of Windows.
unset NoDefaultCurrentDirectoryInExePath

T=$(mktemp -d "${TMPDIR:-/tmp}/wti.XXXXXX") || exit 1
T=$(cd -- "$T" && pwd -P) || exit 1
cleanup() {
    cd / && rm -rf -- "$T"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# A space and a quote in the home folder: the Git config holds the quoted path of the installed script.
HOME="$T/user's home"
mkdir -p "$HOME" "$T/plain"
export HOME GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$T"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

git config --global test.probe 1
[ -f "$HOME/.gitconfig" ] || { echo 'the test home is not isolated, stopping'; exit 1; }
rm -f -- "$HOME/.gitconfig"

git_found=$(git version)
git_found=${git_found#git version }
git_minor=${git_found#*.}
if [ "${git_found%%.*}" -lt 2 ] || { [ "${git_found%%.*}" -eq 2 ] && [ "${git_minor%%[!0-9]*}" -lt 54 ]; }; then
    echo "the tests need Git 2.54 or newer, found $git_found"
    exit 1
fi

realgit=$(command -v git)
realsh=$(command -v sh)
installed="$HOME/.config/git/worktreeinclude/worktreeinclude.sh"
download="$T/down load's"
mkdir "$download"
outside="$T/outside"
marker="$T/pwned"
nl='
'

# --- Helpers ---------------------------------------------------------------------------------------------------------

passed=0 failed=0 skipped=0 part=

section() { part=$1; printf '== %s\n' "$1"; }
pass() { passed=$((passed + 1)); }
fail() { failed=$((failed + 1)); printf 'FAIL (%s): %s\n' "$part" "$1"; }
skip() { skipped=$((skipped + 1)); printf 'SKIP (%s): %s\n' "$part" "$1"; }

equal() { if [ "$1" = "$2" ]; then pass; else fail "$3: expected [$2], got [$1]"; fi; }
contains() { case $1 in *"$2"*) pass ;; *) fail "$3: [$2] missing in [$1]" ;; esac }
lacks() { case $1 in *"$2"*) fail "$3: [$2] found in [$1]" ;; *) pass ;; esac }
exists() { if [ -e "$1" ]; then pass; else fail "missing: ${1#"$T"/}"; fi; }
absent() { if [ -e "$1" ] || [ -L "$1" ]; then fail "must not exist: ${1#"$T"/}"; else pass; fi; }
content() { equal "$(cat -- "$1" 2>/dev/null)" "$2" "content of ${1#"$T"/}"; }
lines() { printf '%s\n' "$1" | grep -c -- "$2"; }

# A path as Git prints it when it got it as an argument.
native() {
    if [ -n "$windows" ] && [ -n "$1" ]; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

# make_link <target> <link>, make_junction likewise for a folder
make_link() { MSYS=winsymlinks:nativestrict ln -s "$1" "$2"; }
make_junction() { cmd //c mklink //J "$(cygpath -w "$2")" "$(cygpath -w "$1")" >/dev/null; }

# Set if symlinks can be created, which needs a right on Windows.
can_link=
if make_link "$T/plain" "$T/probe" 2>/dev/null; then
    can_link=1
    rm -f -- "$T/probe"
fi

# No program of the repository wrote into the marker file.
nothing_ran() { equal "$(cat -- "$marker" 2>/dev/null)" '' "$1: committed programs ran"; rm -f -- "$marker"; }

# Runs a command and keeps its exit code (rc), output (out) and errors (err).
run() {
    "$@" >"$T/out" 2>"$T/err"
    rc=$?
    out=$(cat "$T/out")
    err=$(cat "$T/err")
}

# Puts the line $2 before the last line of the script $1, the call of main.
inject() {
    { sed '$d' "$1"; printf '%s\n' "$2" 'main "$@"; exit'; } >"$T/marked" && cp "$T/marked" "$1"
}

# run in the folder $1.
run_in() {
    cd -- "$1" || exit 1
    shift
    run "$@"
    cd -- "$T" || exit 1
}

# run of the tool outside a repository.
run_plain() { run_in "$T/plain" sh "$tool" "$@"; }

# ignore_and_list <folder> <pattern>...: writes the patterns to .gitignore and to .worktreeinclude.
ignore_and_list() {
    lists=$1
    shift
    printf '%s\n' "$@" >"$lists/.gitignore"
    printf '%s\n' "$@" >"$lists/.worktreeinclude"
}

# Creates a repository $repo below $base with a listed and ignored file and folder.
new_repo() {
    base="$T/my repos/$1"
    repo="$base/main"
    mkdir -p "$repo"
    git init -q "$repo"
    git -C "$repo" symbolic-ref HEAD refs/heads/main
    ignore_and_list "$repo" .env secrets/
    commit_all "$repo"
    printf 'A=1\n' >"$repo/.env"
    mkdir "$repo/secrets"
    echo key >"$repo/secrets/key"
}

commit_all() {
    git -C "$1" add -A
    git -C "$1" commit -q --allow-empty -m commit
}

# add_worktree <name> [options of git worktree add]
add_worktree() {
    name=$1
    shift
    run git -C "$repo" worktree add -q "$@" "$base/$name"
}

# add_worktree_of <name> <commit>
add_worktree_of() {
    run git -C "$repo" worktree add -q --detach "$base/$1" "$2"
}

# --- Usage -----------------------------------------------------------------------------------------------------------

section 'usage'
for args in '' help -h; do
    # shellcheck disable=SC2086
    run_plain $args
    equal "$rc" 0 "exit of [$args]"
    contains "$out" 'usage: git worktreeinclude' "[$args]"
    lacks "$out" 'hook "' "[$args] lists no internal command"
done
for args in version --version; do
    run_plain "$args"
    equal "$rc:$out" "0:git-hook-worktreeinclude $version" "[$args]"
done
for args in bogus --help 'help me' 'version x' 'status x' 'disable x' 'enable --local' 'install --bogus' \
    'install extra' 'install --global --local' 'uninstall --local --global' 'apply a b' 'apply x --all' 'apply --bogus'; do
    # shellcheck disable=SC2086
    run_plain $args
    equal "$rc" 2 "exit of [$args]"
    contains "$err" 'usage: git worktreeinclude' "[$args]"
    equal "$out" '' "stdout of [$args]"
done

section 'outside a repository'
run_plain status
equal "$rc" 0 'status'
equal "$out" "git: $git_found${nl}global: not installed" 'status'
for args in apply disable enable 'install --local' 'uninstall --local'; do
    # shellcheck disable=SC2086
    run_plain $args
    equal "$rc:$err" '1:worktreeinclude: not a git repository' "[$args]"
done
run_plain uninstall
equal "$rc:$out" '0:worktreeinclude: not installed (global)' 'uninstall without installation'

# --- Installation ----------------------------------------------------------------------------------------------------

section 'Git older than 2.54'
if [ -n "$windows" ]; then
    skip 'Git for Windows puts its own programs first in PATH, no stand-in possible'
else
    mkdir "$T/oldgit"
    printf '#!/bin/sh\n[ "$1" != version ] || { echo "git version 2.53.1"; exit 0; }\nexec "%s" "$@"\n' \
        "$realgit" >"$T/oldgit/git"
    chmod +x "$T/oldgit/git"
    run_in "$T/plain" env PATH="$T/oldgit:$PATH" sh "$tool" install
    equal "$rc:$err" '1:worktreeinclude: Git 2.54 or newer is required, found 2.53.1' 'install'
    absent "$installed"
    absent "$HOME/.gitconfig"
    run_in "$T/plain" env PATH="$T/oldgit:$PATH" sh "$tool" status
    contains "$err" 'warning: Git 2.54 or newer is required, found 2.53.1' 'status warns'
fi

section 'foreign entries'
git config --global hook.worktreeinclude.command 'echo other'
git config --global hook.worktreeinclude.event post-checkout
run_plain install
equal "$rc" 1 'install over a foreign hook'
contains "$err" 'hook.worktreeinclude.command is already set in the global config, nothing changed' 'message'
absent "$installed"
equal "$(git config --global alias.worktreeinclude)" '' 'no alias written'
run_plain uninstall
equal "$rc" 0 'uninstall with a foreign hook'
contains "$err" 'warning: hook.worktreeinclude.command in the global config is foreign, kept' 'message'
equal "$(git config --global hook.worktreeinclude.command)" 'echo other' 'foreign command kept'
equal "$(git config --global hook.worktreeinclude.event)" post-checkout 'foreign event kept'
git config --global --unset hook.worktreeinclude.command
git config --global --unset hook.worktreeinclude.event

git config --global alias.worktreeinclude '!echo other'
run_plain install
equal "$rc:$err" '1:worktreeinclude: alias.worktreeinclude is already set in the global config, nothing changed' 'alias'
absent "$installed"
equal "$(git config --global hook.worktreeinclude.command)" '' 'no command written'
run_plain uninstall
contains "$err" 'warning: alias.worktreeinclude in the global config is foreign, kept' 'message'
equal "$(git config --global alias.worktreeinclude)" '!echo other' 'foreign alias kept'
git config --global --unset alias.worktreeinclude

git config --global hook.worktreeinclude.event pre-commit
run_plain install
equal "$rc" 1 'foreign event'
contains "$err" 'hook.worktreeinclude.event is already set in the global config' 'message'
git config --global --unset hook.worktreeinclude.event

printf '[alias]\n\tworktreeinclude = !echo included\n' >"$T/included"
git config --global include.path "$T/included"
run_plain install
equal "$rc" 1 'foreign alias in an included file'
git config --global --unset include.path

git config --global hook.worktreeinclude.event post-checkout
run_plain install
equal "$rc" 0 'an event of post-checkout alone is the tool'"'"'s own'
run_plain uninstall
equal "$rc:$err" '0:' 'uninstall'

section 'install'
cp "$tool" "$src/install.cmd" "$download/"
rm -f -- "$HOME/.gitconfig"
run_in "$T/plain" sh "$download/worktreeinclude.sh" install
equal "$rc:$out:$err" "0:worktreeinclude: installed $version (global):" 'from a folder without .git'
exists "$installed"
equal "$(git config --global hook.worktreeinclude.event)" post-checkout 'event'
contains "$(git config --global hook.worktreeinclude.command)" 'worktreeinclude.sh' 'command'
contains "$(git config --global alias.worktreeinclude)" '!sh ' 'alias'
equal "$(git config --global core.hooksPath)" '' 'core.hooksPath is not set'

sed "s/^VERSION=.*/VERSION='99.0.0'/" "$tool" >"$download/worktreeinclude.sh"
run_in "$T/plain" sh "$download/worktreeinclude.sh" install --global
equal "$rc:$out" '0:worktreeinclude: installed 99.0.0 (global)' 'again with newer files'
run_in "$T/plain" git worktreeinclude status
contains "$out" 'global: 99.0.0' 'status'
run_in "$T/plain" git worktreeinclude install
equal "$rc:$out:$err" '0:worktreeinclude: installed 99.0.0 (global):' 'from the installed copy'
equal "$(git config --global --get-all hook.worktreeinclude.command | grep -c .)" 1 'one command'
equal "$(ls "${installed%/*}")" worktreeinclude.sh 'no temporary file left'
run_plain install
equal "$rc" 0 'back to the tested version'

# --- The hook --------------------------------------------------------------------------------------------------------

section 'new worktree'
new_repo basic
add_worktree wt -b feature
equal "$rc:$out:$err" '0::worktreeinclude: 2 copied, 0 failed' 'worktree add'
content "$base/wt/.env" A=1
content "$base/wt/secrets/key" key
equal "$(git -C "$base/wt" status --porcelain)" '' 'git status stays clean'

echo changed >"$base/wt/.env"
echo extra >"$base/wt/secrets/extra"
run git -C "$base/wt" worktree add -q -b linked "$base/from-linked"
equal "$err" 'worktreeinclude: 2 copied, 0 failed' 'from a linked worktree'
content "$base/from-linked/.env" A=1
absent "$base/from-linked/secrets/extra"

add_worktree detached --detach
equal "$rc:$err" '0:worktreeinclude: 2 copied, 0 failed' '--detach'
exists "$base/detached/.env"

run git clone -q "$repo" "$base/clone"
equal "$rc:$err" '0:' 'clone'
absent "$base/clone/.env"

rm -- "$base/wt/.env"
run git -C "$base/wt" checkout -q -b other
equal "$rc:$err" '0:' 'checkout'
absent "$base/wt/.env"
run git -C "$repo" checkout -q -b in-main
equal "$rc:$err" '0:' 'checkout in the main worktree'

# A branch that tracks a file which is local in the main worktree: its own content stays.
git -C "$repo" checkout -q -b tracks-env
echo committed >"$repo/.env"
git -C "$repo" add -f .env
git -C "$repo" commit -q -m env
git -C "$repo" checkout -q in-main
echo A=1 >"$repo/.env"
add_worktree_of tracked-env tracks-env
equal "$rc:$err" '0:worktreeinclude: 1 copied, 0 failed' 'a tracked file is not overwritten'
content "$base/tracked-env/.env" committed
equal "$(git -C "$base/tracked-env" status --porcelain)" '' 'git status stays clean'

new_repo silent
rm -rf -- "$repo/.env" "$repo/secrets"
add_worktree wt -b empty
equal "$rc:$err" '0:' 'nothing to copy'
printf 'x\n' >"$repo/.env"
rm -- "$repo/.worktreeinclude"
add_worktree wt2 -b unlisted
equal "$rc:$err" '0:' 'without .worktreeinclude'
absent "$base/wt2/.env"
printf '\357\273\277.env\r\n' >"$repo/.worktreeinclude"
add_worktree wt3 -b crlf
exists "$base/wt3/.env"

section 'which files'
new_repo select
printf 'by-gitignore\nonly-ignored\ntracked\ndir/\npat/\n' >"$repo/.gitignore"
printf 'by-*\nonly-listed\ntracked\ndir/*\n!dir/skip\npat/*.txt\n!pat/no.txt\n' >"$repo/.worktreeinclude"
echo committed >"$repo/tracked"
git -C "$repo" add -f tracked
commit_all "$repo"
git -C "$repo" branch old
printf 'only-ignored\n' >"$repo/.gitignore"
commit_all "$repo"
git -C "$repo" branch older-ignore
git -C "$repo" reset -q --hard HEAD~1
echo by-exclude >>"$repo/.git/info/exclude"
echo by-excludesfile >"$T/excludes"
git config --global core.excludesFile "$T/excludes"
mkdir -p "$repo/dir/sub" "$repo/pat"
for f in by-gitignore by-exclude by-excludesfile only-listed only-ignored dir/a dir/sub/b dir/skip pat/yes.txt \
    pat/no.txt pat/other; do
    echo "$f" >"$repo/$f"
done
add_worktree wt -b select
equal "$rc:$err" '0:worktreeinclude: 6 copied, 0 failed' 'summary'
for f in by-gitignore by-exclude by-excludesfile dir/a dir/sub/b pat/yes.txt; do
    content "$base/wt/$f" "$f"
done
for f in only-listed only-ignored dir/skip pat/no.txt pat/other; do
    absent "$base/wt/$f"
done
content "$base/wt/tracked" committed
equal "$(git -C "$base/wt" status --porcelain)" '' 'git status stays clean'

add_worktree_of older older-ignore
absent "$base/older/by-gitignore"
exists "$base/older/by-exclude"
equal "$(git -C "$base/older" status --porcelain)" '' 'an older .gitignore leaves no new file'

git config --global --unset core.excludesFile
mkdir -p "$HOME/.config/git"
echo by-default >"$HOME/.config/git/ignore"
echo by-default >"$repo/by-default"
add_worktree default -b default
content "$base/default/by-default" by-default
rm -- "$HOME/.config/git/ignore"

section 'unusual names'
new_repo names
ignore_and_list "$repo" '*.u'
rm -rf -- "$repo/.env" "$repo/secrets"
commit_all "$repo"
set -- 'with space.u' ' leading.u' 'two  spaces.u' 'ümlaut é.u' 'ファイル.u' '-dash.u' '--checkpoint=1.u' '[x].u' \
    '{a,b}.u' "it's.u" '$HOME.u' '`id`.u' '$(id).u' ';semi.u' '&and.u' '%s.u' '!bang.u' '#hash.u' '=eq.u' '~home.u' '(p).u'
if [ -z "$windows" ]; then
    set -- "$@" 'say "hi".u' 'star*.u' 'what?.u' 'back\slash.u' 'a\tb.u' ':colon.u' '<in>|.u'
fi
mkdir -p "$repo/-d/sp ace/ümlaut"
set -- "$@" '-d/-n.u' '-d/sp ace/ümlaut/x.u'
for f in "$@"; do
    printf '%s' "$f" >"$repo/$f"
done
count=$#
[ -n "$windows" ] || printf 'x' >"$repo/new${nl}line.u"
add_worktree wt -b names
equal "$rc:$err" "0:worktreeinclude: $count copied, 0 failed" 'summary'
for f in "$@"; do
    content "$base/wt/$f" "$f"
done
[ -n "$windows" ] || absent "$base/wt/new${nl}line.u"
run git -C "$base/wt" worktreeinclude apply -n
equal "$rc:$out" '0:worktreeinclude: 0 would be copied' 'apply finds nothing left'

# --- apply -----------------------------------------------------------------------------------------------------------

section 'apply'
new_repo apply
list="  .env${nl}  secrets/key"
run git -C "$repo" worktreeinclude disable
equal "$rc:$out$err" '0:worktreeinclude: disabled in this repository' 'disable'
equal "$(git -C "$repo" config hook.worktreeinclude.enabled)" false 'disable writes the repository config'
add_worktree wt -b one
equal "$rc:$err" '0:' 'the hook is excluded'
absent "$base/wt/.env"

run git -C "$base/wt" worktreeinclude apply -n
equal "$rc:$out" "0:$list${nl}worktreeinclude: 2 would be copied" 'apply -n'
absent "$base/wt/.env"
run git -C "$base/wt" worktreeinclude apply
equal "$rc:$out:$err" "0:$list${nl}worktreeinclude: 2 copied, 0 failed:" 'apply in the current worktree'
content "$base/wt/secrets/key" key
echo mine >"$base/wt/.env"
run git -C "$base/wt" worktreeinclude apply
equal "$rc:$out" '0:worktreeinclude: 0 copied, 0 failed' 'apply again'
content "$base/wt/.env" mine
rm -- "$base/wt/secrets/key"
run_in "$base/wt/secrets" git worktreeinclude apply
exists "$base/wt/secrets/key"

add_worktree wt2 -b two
run git -C "$repo" worktreeinclude apply "$base/wt2"
equal "$rc:$out" "0:$list${nl}worktreeinclude: 2 copied, 0 failed" 'apply <absolute path>'
add_worktree wt3 -b three
mkdir "$repo/sub"
run_in "$repo/sub" git worktreeinclude apply ../../wt3
equal "$rc" 0 'apply <relative path> through the alias'
exists "$base/wt3/.env"
add_worktree wt4 -b four
run_in "$repo/sub" sh "$tool" apply ../../wt4/
equal "$rc" 0 'apply <relative path> with a slash'
exists "$base/wt4/.env"

new_repo other
base="$T/my repos/apply"
repo="$base/main"
for path in "$base" "$base/wt/secrets" "$T/my repos/other/main" "$base/nothing" ''; do
    run git -C "$repo" worktreeinclude apply "$path"
    equal "$rc:$err" "1:worktreeinclude: not a worktree of this repository: $(native "$path")" "apply [$path]"
done
cp -R "$base/wt" "$base/copy-of-wt"
run git -C "$repo" worktreeinclude apply "$base/copy-of-wt"
equal "$rc" 1 'a copy of a worktree is none'
rm -rf -- "$base/copy-of-wt"

run git -C "$repo" worktreeinclude apply
equal "$rc:$out" '0:worktreeinclude: nothing to copy' 'apply in the main worktree'
run git -C "$repo" worktreeinclude apply "$repo"
equal "$rc:$out" '0:worktreeinclude: nothing to copy' 'apply <main worktree>'
run git -C "$repo" worktreeinclude apply --dry-run
equal "$rc:$out" "0:$list${nl}worktreeinclude: 2 would be copied" 'dry run in the main worktree'
run_in "$repo/.git" sh "$tool" apply
equal "$rc:$err" '1:worktreeinclude: not a git repository' 'inside the git directory'

add_worktree wt5 -b five
add_worktree gone -b six
rm -rf -- "$base/gone" "$base/wt2/.env"
run git -C "$repo" worktreeinclude apply --all -n
equal "$rc" 0 'apply --all -n'
contains "$out" 'worktreeinclude: 3 would be copied' 'total'
absent "$base/wt5/.env"
run git -C "$repo" worktreeinclude apply --all
equal "$rc" 0 'apply --all'
contains "$out" 'worktreeinclude: 3 copied, 0 failed' 'total'
contains "$out" "/wt5$nl$list" 'files grouped by worktree'
contains "$out" "/wt2$nl  .env$nl" 'files grouped by worktree'
contains "$err" 'worktreeinclude: skipped, folder missing: ' 'missing folder'
contains "$err" '/gone' 'missing folder'
exists "$base/wt5/secrets/key"
absent "$base/gone"

mkdir "$base/gone"
run git -C "$repo" worktreeinclude apply --all
equal "$rc" 1 'a folder that is no worktree any more'
contains "$err" 'not a worktree of this repository: ' 'message'
absent "$base/gone/.env"

git clone -q --bare "$repo" "$base/bare.git"
run_in "$base/bare.git" sh "$tool" apply
equal "$rc:$out" '0:worktreeinclude: nothing to copy' 'bare repository'
run git -C "$base/bare.git" worktree add -q "$base/bare-wt" main
equal "$rc:$err" '0:' 'worktree of a bare repository'
run git -C "$base/bare-wt" worktreeinclude apply --all
equal "$rc:$out" '0:worktreeinclude: nothing to copy' 'apply in the worktree of a bare repository'

run git -C "$repo" worktreeinclude enable
equal "$rc:$out$err" '0:worktreeinclude: enabled in this repository' 'enable'
equal "$(git -C "$repo" config hook.worktreeinclude.enabled)" '' 'enable removes the entry'
run git -C "$repo" worktreeinclude enable
equal "$rc" 0 'enable twice'

section 'status, disable and other hooks'
new_repo status
run git -C "$repo" worktreeinclude status
equal "$rc:$err" '0:' 'status'
contains "$out" "git: $git_found${nl}global: $version${nl}local: not installed${nl}hook: active${nl}main: " 'status'
contains "$out" "/status/main${nl}.worktreeinclude: yes" 'status'
git config --global hook.other.command 'echo OTHER-RAN >&2; :'
git config --global hook.other.event post-checkout
add_worktree wt -b one
contains "$err" 'OTHER-RAN' 'another hook runs'
contains "$err" 'worktreeinclude: 2 copied, 0 failed' 'and this one'
git -C "$base/wt" worktreeinclude disable >/dev/null
add_worktree wt2 -b two
contains "$err" 'OTHER-RAN' 'another hook still runs'
lacks "$err" 'copied' 'disabled from a linked worktree, excluded everywhere'
run git -C "$repo" worktreeinclude status
contains "$out" 'hook: excluded' 'status'
run_plain install
run git -C "$repo" worktreeinclude status
contains "$out" 'hook: excluded' 'install keeps the exclusion'
git -C "$repo" worktreeinclude enable >/dev/null
git config --global --unset hook.other.command
git config --global --unset hook.other.event

section 'local and global installation'
new_repo both
sed "s/^VERSION=.*/VERSION='98.0.0'/" "$tool" >"$download/worktreeinclude.sh"
run_in "$repo" sh "$download/worktreeinclude.sh" install --local
equal "$rc:$out" '0:worktreeinclude: installed 98.0.0 (local)' 'install --local'
local_script="$repo/.git/worktreeinclude/worktreeinclude.sh"
exists "$local_script"
# Mark the local copy to see which one runs.
inject "$local_script" '[ "${1-}" != hook ] || echo LOCAL-RAN >&2'
add_worktree wt -b one
equal "$(lines "$err" copied)" 1 'the hook runs once'
equal "$(lines "$err" LOCAL-RAN)" 1 'the repository installation wins'
run git -C "$base/wt" checkout -q -b other
equal "$rc:$err" '0:' 'a checkout does not start the script'
run git -C "$base/wt" worktreeinclude status
contains "$out" "global: $version${nl}local: 98.0.0${nl}hook: active" 'status'
run git -C "$repo" worktreeinclude uninstall
equal "$rc:$out" '0:worktreeinclude: removed (global)' 'uninstall the global one from the local copy'
add_worktree only-local -b two
equal "$err" "LOCAL-RAN${nl}worktreeinclude: 2 copied, 0 failed" 'the local one alone'
run git -C "$repo" worktreeinclude status
contains "$out" "global: not installed${nl}local: 98.0.0${nl}hook: active" 'status'
run git -C "$repo" worktreeinclude install
equal "$rc:$out" '0:worktreeinclude: installed 98.0.0 (global)' 'install runs the installed copy'
run_plain install
run git -C "$base/wt" worktreeinclude uninstall --local
equal "$rc:$out" "0:worktreeinclude: removed (local)${nl}worktreeinclude: the global installation stays active" \
    'uninstall --local from a linked worktree'
absent "$repo/.git/worktreeinclude"
equal "$(git -C "$repo" config --local alias.worktreeinclude)" '' 'local alias removed'
exists "$installed"
exists "$base/wt/.env"
add_worktree only-global -b three
equal "$err" 'worktreeinclude: 2 copied, 0 failed' 'the global one alone'
run git -C "$repo" worktreeinclude uninstall --local
contains "$out" 'not installed (local)' 'uninstall --local twice'

section 'missing or broken script, uninstall'
new_repo broken
rm -- "$installed"
add_worktree wt -b one
equal "$rc:$err" '0:' 'missing script'
absent "$base/wt/.env"
run git -C "$repo" worktreeinclude status
if [ "$rc" -ne 0 ]; then pass; else fail 'the alias of a missing script fails'; fi
run_in "$repo" sh "$tool" status
contains "$out" "global: script missing${nl}local: not installed${nl}hook: not installed" 'status'
printf 'exit 7\n' >"$installed"
add_worktree wt2 -b two
equal "$rc" 0 'failing script'
printf 'if\n' >"$installed"
add_worktree wt3 -b three
equal "$rc" 0 'script with a syntax error'
run_plain install
git -C "$repo" worktreeinclude disable >/dev/null
run git -C "$repo" worktreeinclude uninstall
equal "$rc:$out:$err" '0:worktreeinclude: removed (global):' 'uninstall by the installed copy itself'
absent "${installed%/*}"
equal "$(git config --global --get-regexp '^(hook\.worktreeinclude|alias\.worktreeinclude)')" '' 'entries removed'
equal "$(git -C "$repo" config hook.worktreeinclude.enabled)" false 'uninstall keeps the exclusion'
run_in "$repo" sh "$tool" status
contains "$out" 'hook: not installed' 'status'
run_plain install

# --- Security --------------------------------------------------------------------------------------------------------

section 'PATH'
clean_path="${realgit%/*}:/usr/bin:/bin"
run_in "$T/plain" env PATH="$clean_path" sh "$tool" install
equal "$rc:$err" '0:' 'no warning'
run_in "$T/plain" env PATH="$clean_path:." sh "$tool" install
equal "$rc:$err" '0:worktreeinclude: warning: PATH has relative entries, programs in a repository can run' 'relative'
run_in "$T/plain" env PATH="$clean_path:" sh "$tool" install
if [ -n "$windows" ]; then
    equal "$err" '' 'Windows ignores empty entries'
else
    contains "$err" 'warning: PATH has relative entries' 'empty entry'
fi

section 'committed programs never run'
new_repo trap
for p in git tar tr sed rm mv cp mkdir rmdir cat cygpath uname; do
    printf '#!/bin/sh\necho %s >>"%s"\n' "$p" "$marker" >"$repo/$p"
    chmod +x "$repo/$p"
    git -C "$repo" add "$p"
    git -C "$repo" update-index --chmod=+x "$p"
done
git -C "$repo" commit -q -m programs
run_in "$repo" env PATH=".:$PATH" sh -c tar
exists "$marker"
rm -f -- "$marker"
# Git and sh themselves are found before the script runs; the repository has no sh of its own.
run env PATH=".:$PATH" "$realgit" -C "$repo" worktree add -q -b one "$base/wt"
equal "$rc:$err" '0:worktreeinclude: 2 copied, 0 failed' 'hook'
nothing_ran hook
for args in status 'apply -n' apply disable enable 'install --local' 'uninstall --local'; do
    rm -f -- "$base/wt/.env"
    # shellcheck disable=SC2086
    run env PATH=".:$PATH" "$realgit" -C "$base/wt" worktreeinclude $args
    equal "$rc" 0 "[$args]"
    nothing_ran "[$args]"
done
rm -f -- "$base/wt/.env"
run_in "$base/wt" env PATH=. "$realsh" "$tool" apply
equal "$rc" 0 'PATH with only the current folder'
exists "$base/wt/.env"
nothing_ran 'PATH=.'
if [ -z "$windows" ]; then
    rm -f -- "$base/wt/.env"
    run_in "$base/wt" env PATH=":$PATH" sh "$tool" apply
    exists "$base/wt/.env"
    nothing_ran 'empty PATH entry'
fi

# --- Links, submodules, failures -------------------------------------------------------------------------------------

section 'links in the index'
mkdir -p "$outside"
new_repo gitlinks
ignore_and_list "$repo" '*.env'
rm -rf -- "$repo/secrets" "$repo/.env"
commit_all "$repo"
# A branch with a link "cfg" to a folder outside and a submodule "mod"; the main worktree has folders there.
git -C "$repo" checkout -q -b evil
blob=$(printf '%s' '../../../outside' | git -C "$repo" hash-object -w --stdin)
git -C "$repo" update-index --add --cacheinfo "120000,$blob,cfg"
git -C "$repo" update-index --add --cacheinfo "160000,$(git -C "$repo" rev-parse HEAD),mod"
git -C "$repo" commit -q -m evil
git -C "$repo" checkout -q -f main
rm -rf -- "$repo/cfg" "$repo/mod"
mkdir -p "$repo/cfg/deep" "$repo/mod"
for f in a.env cfg/secret.env cfg/deep/secret.env mod/secret.env; do
    echo "$f" >"$repo/$f"
done
for links in true false; do
    git -C "$repo" config core.symlinks "$links"
    if [ "$links" = true ] && [ -z "$can_link" ]; then
        skip 'no right to create symlinks, core.symlinks=true'
        continue
    fi
    add_worktree_of "wt-$links" evil
    equal "$rc:$err" '0:worktreeinclude: 1 copied, 0 failed' "core.symlinks=$links"
    exists "$base/wt-$links/a.env"
    absent "$base/wt-$links/mod/secret.env"
    equal "$(ls -A "$outside")" '' 'nothing written outside'
    run git -C "$base/wt-$links" worktreeinclude apply
    equal "$rc:$out:$err" '0:worktreeinclude: 0 copied, 0 failed:' 'apply'
    equal "$(ls -A "$outside")" '' 'nothing written outside'
done
git -C "$repo" config --unset core.symlinks

# link_tests <function that links a folder> <name>
link_tests() {
    maker=$1
    section "$2"
    rm -rf -- "$outside"
    mkdir "$outside"
    echo secret >"$outside/secret.env"
    new_repo "$2"
    ignore_and_list "$repo" '*.env' shared
    rm -rf -- "$repo/secrets"
    commit_all "$repo"
    mkdir -p "$repo/data" "$repo/cfg/deep"
    echo real >"$repo/data/real.env"
    "$maker" "$outside" "$repo/shared"
    "$maker" "$outside" "$repo/data/linked"
    echo cfg >"$repo/cfg/deep/c.env"
    add_worktree wt -b one
    equal "$rc:$err" '0:worktreeinclude: 3 copied, 0 failed' 'links in the source are not followed'
    absent "$base/wt/shared"
    absent "$base/wt/data/linked"
    content "$base/wt/data/real.env" real

    # Links in the target, on a folder of the path and below it.
    rm -rf -- "$base/wt/cfg" "$base/wt/data" "$base/wt/.env"
    "$maker" "$outside" "$base/wt/cfg"
    mkdir "$base/wt/data"
    run git -C "$base/wt" worktreeinclude apply
    equal "$rc:$err" '0:' 'apply'
    contains "$out" 'data/real.env' 'other files arrive'
    lacks "$out" 'cfg/' 'nothing below a link'
    absent "$outside/deep"
    rm -f -- "$base/wt/cfg" 2>/dev/null || rmdir -- "$base/wt/cfg"
    mkdir "$base/wt/cfg"
    "$maker" "$outside" "$base/wt/cfg/deep"
    run git -C "$base/wt" worktreeinclude apply
    equal "$rc:$out" '0:worktreeinclude: 0 copied, 0 failed' 'a link deeper in the path'
    equal "$(ls -A "$outside")" 'secret.env' 'nothing written outside'
}

if [ -n "$can_link" ]; then
    link_tests make_link symlinks

    section 'linked files'
    new_repo linked-files
    printf '.env\n*.env\n' >"$repo/.gitignore"
    printf '*.env\n' >"$repo/.worktreeinclude"
    rm -rf -- "$repo/secrets"
    commit_all "$repo"
    make_link "$outside/secret.env" "$repo/out.env"
    make_link "$outside/nothing" "$repo/dangling.env"
    add_worktree wt -b one
    equal "$rc:$err" '0:worktreeinclude: 1 copied, 0 failed' 'a linked file is not copied'
    absent "$base/wt/out.env"
    absent "$base/wt/dangling.env"
    rm -- "$base/wt/.env"
    make_link "$outside/created" "$base/wt/.env"
    run git -C "$base/wt" worktreeinclude apply
    equal "$rc:$out" '0:worktreeinclude: 0 copied, 0 failed' 'a dangling link in the target stays'
    absent "$outside/created"
    mv -- "$repo/.worktreeinclude" "$repo/list"
    make_link list "$repo/.worktreeinclude"
    add_worktree wt2 -b two
    equal "$rc:$err" '0:' 'a linked .worktreeinclude does not count'
    absent "$base/wt2/.env"
else
    section 'symlinks'
    skip 'no right to create symlinks'
fi

if [ -n "$windows" ]; then
    link_tests make_junction junctions
fi

section 'submodules'
git init -q "$T/lib"
ignore_and_list "$T/lib" '*.env'
commit_all "$T/lib"
new_repo super
ignore_and_list "$repo" '*.env'
rm -rf -- "$repo/secrets"
git -C "$repo" -c protocol.file.allow=always submodule add -q "$T/lib" lib 2>/dev/null
commit_all "$repo"
echo own >"$repo/lib/own.env"
add_worktree wt -b one
equal "$rc:$err" '0:worktreeinclude: 1 copied, 0 failed' 'superproject'
absent "$base/wt/lib/own.env"
run git -C "$repo/lib" worktree add -q -b libwt "$base/libwt"
equal "$rc:$err" '0:worktreeinclude: 1 copied, 0 failed' 'worktree of a submodule'
content "$base/libwt/own.env" own
run git -C "$base/libwt" worktreeinclude status
contains "$out" "/super/main/lib${nl}.worktreeinclude: yes" 'status in a submodule'

section 'a file that cannot be copied'
new_repo failing
ignore_and_list "$repo" '*.env'
rm -rf -- "$repo/secrets" "$repo/.env"
commit_all "$repo"
for f in a.env locked.env z.env; do
    echo "$f" >"$repo/$f"
done
# An unreadable file for tar. Windows and root read it anyway: there the installed copy gets a function "tar"
# that loses the file and fails.
stand_in=
if [ -z "$windows" ] && [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$repo/locked.env"
else
    stand_in=1
    inject "$installed" \
        'tar() { command tar "$@" || return; [ "$3" != -xkf ] || { rm -f -- "$2/locked.env"; return 2; }; }'
fi
run git -C "$repo" worktree add -q -b one "$base/wt"
equal "$rc" 0 'worktree add never fails'
contains "$err" 'worktreeinclude: tar reported errors, check the copied files' 'hook'
contains "$err" "worktreeinclude: failed: locked.env${nl}worktreeinclude: 2 copied, 1 failed" 'hook'
exists "$base/wt/a.env"
exists "$base/wt/z.env"
absent "$base/wt/locked.env"
rm -- "$base/wt/a.env"
run git -C "$base/wt" worktreeinclude apply
equal "$rc" 1 'apply'
contains "$err" 'worktreeinclude: failed: locked.env' 'apply'
contains "$out" "  a.env${nl}worktreeinclude: 1 copied, 1 failed" 'apply'
run git -C "$repo" worktreeinclude apply --all
equal "$rc" 1 'apply --all'
[ -z "$stand_in" ] || run_plain install

# --- install.cmd -----------------------------------------------------------------------------------------------------

if [ -n "$windows" ]; then
    section 'install.cmd'
    cp "$tool" "$src/install.cmd" "$download/"
    cmd_file="$(cygpath -w "$download")\\install.cmd"
    run_plain uninstall
    run_in "$T/plain" cmd //c "$cmd_file"
    equal "$rc" 0 'full path'
    contains "$out" "worktreeinclude: installed $version (global)" 'full path'
    run_in "$download" cmd //c '.\install.cmd'
    equal "$rc" 0 '.\install.cmd'
    run_in "$T/plain" cmd //c "$cmd_file" --bogus
    equal "$rc" 2 'exit code passed on'
    new_repo cmd
    run_in "$repo" cmd //c "$cmd_file" --local
    contains "$out" 'installed' '--local'
    exists "$repo/.git/worktreeinclude/worktreeinclude.sh"

    system32=$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32
    run_in "$T/plain" env PATH="$system32" cmd //c "$cmd_file"
    equal "$rc" 1 'no git'
    contains "$err" 'worktreeinclude: git.exe not found on PATH' 'no git'
    mkdir -p "$T/fakegit/cmd"
    cp "$system32/whoami.exe" "$T/fakegit/cmd/git.exe"
    run_in "$T/plain" env PATH="$T/fakegit/cmd:$system32" cmd //c "$cmd_file"
    equal "$rc" 1 'no sh'
    contains "$err" 'worktreeinclude: sh.exe of Git not found' 'no sh'

    new_repo cmd-trap
    mkdir "$base/bin"
    for f in "$repo/git.exe" "$repo/sh.exe" "$repo/where.exe" "$base/bin/sh.exe"; do
        cp "$system32/whoami.exe" "$f"
    done
    for f in git.cmd git.bat sh.cmd where.cmd; do
        printf '@echo ran>>"%s"\r\n' "$(cygpath -w "$marker")" >"$repo/$f"
    done
    run_in "$repo" cmd //c git
    lacks "$out" 'usage: git' 'a plain lookup finds the program of the repository'
    rm -f -- "$marker"
    for path in "$PATH" ".:$PATH"; do
        run_in "$repo" env PATH="$path" cmd //c "$cmd_file" --local
        equal "$rc" 0 'with programs in the repository'
        contains "$out" "worktreeinclude: installed $version (local)" 'with programs in the repository'
        absent "$marker"
    done
    contains "$err" 'warning: PATH has relative entries' 'relative entry'
fi

# ---------------------------------------------------------------------------------------------------------------------

printf '\n%s passed, %s failed, %s skipped\n' "$passed" "$failed" "$skipped"
[ "$failed" -eq 0 ]
