#!/bin/sh
# git-hook-worktreeinclude:
# copies the files that Git ignores and that are listed in .worktreeinclude into every new worktree.
#
# Everything in a repository is untrusted: nothing read from a worktree is executed, sourced or evaluated,
# every name is quoted, and Git runs only in the root folder of a worktree.
#
# The script consists of functions and ends with `main "$@"; exit`, so it can replace or remove itself while running.

VERSION='2026.12.1'

nl='
'

msg() { printf 'worktreeinclude: %s\n' "$1"; }
warn() { printf 'worktreeinclude: %s\n' "$1" >&2; }
die() { warn "$1"; exit 1; }

# True if $1 is a regular file and not a link to one.
plain_file() { [ -f "$1" ] && [ ! -L "$1" ]; }
# True if something is at $1, a dangling link included.
taken() { [ -e "$1" ] || [ -L "$1" ]; }

usage() {
    cat <<'EOF'
usage: git worktreeinclude <command> [options]

  install [-g|--global|-l|--local]            install for the user (default) or for this repository
  uninstall [-g|--global|-l|--local]          remove that installation
  status                                      show what is installed and whether the hook is active here
  apply [<worktree>|-a|--all] [-n|--dry-run]  copy into existing worktrees, by default the current one
  disable                                     exclude this repository, with all its worktrees, from the hook
  enable                                      include it again
  help, -h                                    show this usage
  version, -v, --version                      show the version
EOF
}

usage_error() {
    usage >&2
    exit 2
}

cleanup() {
    [ -z "$list" ] || rm -f -- "$list" "$list.tmp"
    [ -z "$temp" ] || rm -f -- "$temp"
}

# --- Environment -----------------------------------------------------------------------------------------------------

# Removes empty and relative entries from PATH, so that no program of a repository is found.
# Builtins only: nothing may be looked up in PATH before that.
safe_path() {
    windows=
    [ ! -f /usr/bin/cygpath ] || windows=1
    relative_path=
    rest=${PATH-}:
    new=
    while [ -n "$rest" ]; do
        entry=${rest%%:*}
        rest=${rest#*:}
        case $entry in
            /*) new=$new${new:+:}$entry ;;
            # Windows ignores empty entries, macOS and Linux search the current folder.
            '') [ -n "$windows" ] || relative_path=1 ;;
            *) relative_path=1 ;;
        esac
    done
    # Git's own tools lie in one of these: ucrt64 since Git for Windows 2.56, mingw64 before, clangarm64 on ARM.
    [ -z "$windows" ] || new=/usr/bin:/ucrt64/bin:/mingw64/bin:/clangarm64/bin${new:+:$new}
    # An empty PATH would mean the current folder.
    PATH=${new:-/usr/bin:/bin}
    export PATH
}

# Git sets variables for hooks and aliases that would point it away from the folder it is started in.
unset_git_env() {
    git_vars=$(git rev-parse --local-env-vars) || exit 1
    unset $git_vars
}

# Sets found to the Git version, and new_enough if it has config hooks.
git_version() {
    found=$(git version) || exit 1
    found=${found#git version }
    major=${found%%.*}
    minor=${found#*.}
    minor=${minor%%[!0-9]*}
    new_enough=
    if [ "$major" -gt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -ge 54 ]; }; then
        new_enough=1
    fi
}

# --- Installations ---------------------------------------------------------------------------------------------------

# Sets abs to the physical, absolute path of the folder $1, on Windows in the long C:/ spelling,
# so that one folder always has one spelling.
abs_dir() {
    abs=$(cd -- "$1" && pwd -P) || return 1
    if [ -n "$windows" ]; then
        abs=$(cygpath -l -m -- "$abs") || return 1
    fi
    abs=${abs%/}
}

# Sets quoted to $1 as a single-quoted shell word.
shell_quote() {
    q_rest=$1
    quoted=
    while :; do
        case $q_rest in
            *\'*) quoted=$quoted${q_rest%%\'*}"'\\''"; q_rest=${q_rest#*\'} ;;
            *) break ;;
        esac
    done
    quoted="'$quoted$q_rest'"
}

# Sets script to the path of the installation of scope $1, and quoted to it as a shell word.
# The local scope needs open_repo.
script_path() {
    if [ "$1" = global ]; then
        [ -n "${HOME-}" ] || die 'HOME is not set'
        abs_dir "$HOME" || exit 1
        script=$abs/.config/git/worktreeinclude/worktreeinclude.sh
    else
        abs_dir "$common" || exit 1
        script=$abs/worktreeinclude/worktreeinclude.sh
    fi
    shell_quote "$script"
}

# Sets values to every value of key $2 in scope $1. True if there is one.
get_config() {
    values=$(git config "--$1" --includes --get-all "$2")
    case $? in
        0) return 0 ;;
        1) return 1 ;;
        *) exit 1 ;;
    esac
}

# Removes every value of key $2 in scope $1; a key that is not there is fine.
unset_config() {
    git config "--$1" --unset-all "$2"
    case $? in
        0 | 5) ;;
        *) exit 1 ;;
    esac
}

# True if every line of values contains $1.
each_value_has() {
    while IFS= read -r line; do
        case $line in
            *"$1"*) ;;
            *) return 1 ;;
        esac
    done <<EOF
$values
EOF
}

# True if every line of values is $1.
each_value_is() {
    while IFS= read -r line; do
        [ "$line" = "$1" ] || return 1
    done <<EOF
$values
EOF
}

# Finds out whose the entries of scope $1 are: command_state, event_state and alias_state are none, own or foreign.
inspect() {
    script_path "$1"
    command_state=none event_state=none alias_state=none

    if get_config "$1" hook.worktreeinclude.command; then
        command_state=foreign
        ! each_value_has "$quoted" || command_state=own
    fi
    if get_config "$1" hook.worktreeinclude.event; then
        event_state=$command_state
        if [ "$command_state" = none ]; then
            event_state=foreign
            ! each_value_is post-checkout || event_state=own
        fi
    fi
    if get_config "$1" alias.worktreeinclude; then
        alias_state=foreign
        ! each_value_has "$quoted" || alias_state=own
    fi
}

is_installed() { [ "$command_state" = own ] || [ "$alias_state" = own ]; }

# Sets scope from the options of install and uninstall.
scope_option() {
    scope=
    for arg in "$@"; do
        case $arg in
            -g | --global) [ "$scope" != local ] || usage_error; scope=global ;;
            -l | --local) [ "$scope" != global ] || usage_error; scope=local ;;
            *) usage_error ;;
        esac
    done
    scope=${scope:-global}
}

cmd_install() {
    git_version
    [ -n "$new_enough" ] || die "Git 2.54 or newer is required, found $found"
    [ "$scope" = global ] || open_repo || die 'not a git repository'
    inspect "$scope"

    foreign=
    [ "$command_state" != foreign ] || foreign=hook.worktreeinclude.command
    [ "$event_state" != foreign ] || foreign="$foreign hook.worktreeinclude.event"
    [ "$alias_state" != foreign ] || foreign="$foreign alias.worktreeinclude"
    if [ -n "$foreign" ]; then
        for key in $foreign; do
            warn "$key is already set in the $scope config, nothing changed"
        done
        exit 1
    fi

    [ -f "$self" ] || die "script not found: $self"
    mkdir -p -- "${script%/*}" || exit 1
    temp=$script.$$
    cp -- "$self" "$temp" && mv -f -- "$temp" "$script" || exit 1

    # Only a new worktree has an old commit of zeros: any other checkout ends in the command, without the script.
    # An event without a command makes Git fail, hence the order.
    git config "--$scope" --replace-all hook.worktreeinclude.command \
        "f() { case \${1-} in '' | *[!0]*) ;; *) [ ! -f $quoted ] || sh $quoted hook ;; esac; return 0; }; f" || exit 1
    git config "--$scope" --replace-all hook.worktreeinclude.event post-checkout || exit 1
    git config "--$scope" --replace-all alias.worktreeinclude "!sh $quoted" || exit 1

    msg "installed $VERSION ($scope)"
    [ -z "$relative_path" ] || warn 'warning: PATH has relative entries, programs in a repository can run'
}

# Removes the entry $1 of the current scope if its state $2 is own.
remove_entry() {
    case $2 in
        own) unset_config "$scope" "$1"; removed=1 ;;
        foreign) warn "warning: $1 in the $scope config is foreign, kept" ;;
    esac
}

cmd_uninstall() {
    [ "$scope" = global ] || open_repo || die 'not a git repository'
    inspect "$scope"
    removed=
    remove_entry hook.worktreeinclude.event "$event_state"
    remove_entry hook.worktreeinclude.command "$command_state"
    remove_entry alias.worktreeinclude "$alias_state"
    if taken "$script"; then
        rm -f -- "$script" || exit 1
        removed=1
    fi
    rmdir -- "${script%/*}" 2>/dev/null

    if [ -n "$removed" ]; then
        msg "removed ($scope)"
    else
        msg "not installed ($scope)"
    fi
    if [ "$scope" = local ]; then
        inspect global
        ! is_installed || msg 'the global installation stays active'
    fi
}

# Sets version from the script file $1 without running it.
read_version() {
    version=unknown
    while IFS= read -r line; do
        case $line in
            "VERSION='"*"'")
                version=${line#VERSION=\'}
                version=${version%\'}
                break
                ;;
        esac
    done <"$1"
}

# Sets state to what status shows for the installation of scope $1.
installation() {
    inspect "$1"
    state='not installed'
    if is_installed; then
        state='script missing'
        if [ -f "$script" ]; then
            read_version "$script"
            state=$version
        fi
    fi
}

# Sets state to what Git does here: active, excluded or not installed.
hook_state() {
    state='not installed'
    hook_command=$(git config --get hook.worktreeinclude.command) || return 0
    events=$(git config --get-all hook.worktreeinclude.event) || return 0
    case $nl$events$nl in
        *"${nl}post-checkout$nl"*) ;;
        *) return 0 ;;
    esac
    runs=
    for one in local global; do
        script_path "$one"
        case $hook_command in
            *"$quoted"*) [ ! -f "$script" ] || runs=1 ;;
        esac
    done
    [ -n "$runs" ] || return 0
    state=active
    [ "$(git config --type=bool --get hook.worktreeinclude.enabled)" != false ] || state=excluded
}

cmd_status() {
    git_version
    printf 'git: %s\n' "$found"
    installation global
    printf 'global: %s\n' "$state"
    if open_repo; then
        installation local
        printf 'local: %s\n' "$state"
        hook_state
        printf 'hook: %s\n' "$state"
        find_main
        listed=no
        case $main_state in
            ok)
                printf 'main: %s\n' "$main_label"
                ! plain_file "$main_root/.worktreeinclude" || listed=yes
                ;;
            bare) printf 'main: none (bare repository)\n' ;;
            *) printf 'main: not found\n' ;;
        esac
        printf '.worktreeinclude: %s\n' "$listed"
    fi
    [ -n "$new_enough" ] || warn "warning: Git 2.54 or newer is required, found $found"
}

cmd_disable() {
    open_repo || die 'not a git repository'
    git config --local --replace-all hook.worktreeinclude.enabled false || exit 1
    msg 'disabled in this repository'
}

cmd_enable() {
    open_repo || die 'not a git repository'
    unset_config local hook.worktreeinclude.enabled
    msg 'enabled in this repository'
}

# --- Worktrees -------------------------------------------------------------------------------------------------------

# Sets common to the git common directory of the current folder.
open_repo() {
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
}

# True if $1 leads to the root of a worktree of this repository.
# Sets root (physical path) and label (as Git spells it).
resolve_worktree() {
    tops=$(cd -- "$1" 2>/dev/null &&
        git rev-parse --path-format=absolute --show-toplevel --git-common-dir 2>/dev/null) || return 1
    label=${tops%%"$nl"*}
    [ "${tops#*"$nl"}" -ef "$common" ] || return 1
    root=$(cd -- "$label" && pwd -P) || return 1
}

# True if the listed linked worktree $1 is still one. Sets root.
linked_root() {
    resolve_worktree "$1" && [ "$root" -ef "$1" ]
}

# Looks for the main worktree, the first one Git lists. Sets main_state (ok, bare or missing),
# main_root (physical path), main_label (as Git spells it) and linked (the other worktrees, one per line).
find_main() {
    worktrees=$(git worktree list --porcelain) || exit 1
    main_state=missing main_root= main_label= linked= first=
    entries=0
    while IFS= read -r line; do
        case $line in
            'worktree '*)
                entries=$((entries + 1))
                if [ "$entries" -eq 1 ]; then
                    first=${line#worktree }
                else
                    linked=$linked${line#worktree }$nl
                fi
                ;;
            bare) [ "$entries" -ne 1 ] || main_state=bare ;;
        esac
    done <<EOF
$worktrees
EOF
    [ "$main_state" != bare ] || return 0
    # For a submodule Git lists its git directory, which leads to the worktree.
    if resolve_worktree "$first"; then
        main_state=ok main_root=$root main_label=$label
    fi
}

# Sets root to the current worktree.
current_root() {
    top=$(git rev-parse --show-toplevel) && root=$(cd -- "$top" && pwd -P) || exit 1
}

# Sets root if $1, given by the user, is the root folder of a worktree of this repository.
named_root() {
    [ -n "$1" ] || return 1
    path=./$prefix$1
    case $1 in
        /*) path=$1 ;;
        [A-Za-z]:* | \\*) [ -z "$windows" ] || path=$1 ;;
    esac
    [ -d "$path" ] || return 1
    if [ "$path" -ef "$main_root" ]; then
        root=$main_root
        return 0
    fi
    while IFS= read -r entry; do
        if [ -n "$entry" ] && [ "$path" -ef "$entry" ]; then
            linked_root "$entry"
            return
        fi
    done <<EOF
$linked
EOF
    return 1
}

# --- Copying ---------------------------------------------------------------------------------------------------------

report_failed() {
    warn "failed: $1"
    failed=$((failed + 1))
}

# True if no folder of $1 is a link in the source or target or a file in the target,
# and $1 is not at or below a link or submodule of the target's index.
path_ok() {
    case $indexed in
        *"$nl$1$nl"*) return 1 ;;
    esac
    case $1 in
        */*) dir=${1%/*} ;;
        *) return 0 ;;
    esac
    if [ "$dir" != "$checked" ]; then
        checked=$dir
        checked_ok=
        ! folders_ok "$dir" || checked_ok=1
    fi
    [ -n "$checked_ok" ]
}

folders_ok() {
    p_rest=$1/
    p_path=
    while [ -n "$p_rest" ]; do
        p_path=$p_path${p_rest%%/*}
        p_rest=${p_rest#*/}
        [ ! -L "$src/$p_path" ] || return 1
        if [ "$mode" != preview ]; then
            [ ! -L "$dst/$p_path" ] || return 1
            if [ ! -d "$dst/$p_path" ]; then
                [ ! -e "$dst/$p_path" ] || return 1
                absent=$p_path
            fi
        fi
        case $indexed in
            *"$nl$p_path$nl"*) return 1 ;;
        esac
        p_path=$p_path/
    done
}

# True if the folder $1 of the target is where it says, with no link on the way.
in_place() {
    [ ! -L "$1" ] && cd -P -- "$1" 2>/dev/null || return 1
    here=$PWD
    cd -- "$dst" || return 1
    [ "$here" = "$1" ]
}

# Creates the missing folders of $files in the target, those of one depth with one mkdir (a process is slow on
# Windows). A folder is only created after its parent was checked.
make_folders() {
    depth=1 deeper=1
    while [ -n "$deeper" ]; do
        deeper= prev= last= ok=
        set --
        while IFS= read -r name; do
            [ "${name%/*}" != "$prev" ] || continue
            prev=${name%/*}
            m_rest=${name#./} folder=$dst level=0
            while [ "$level" -lt "$depth" ]; do
                case $m_rest in */*) ;; *) continue 2 ;; esac
                folder=$folder/${m_rest%%/*} m_rest=${m_rest#*/} level=$((level + 1))
            done
            deeper=1
            [ "$folder" != "$last" ] || continue
            last=$folder
            ! taken "$folder" || continue
            parent=${folder%/*}
            [ "$parent" = "$ok" ] || in_place "$parent" || continue
            ok=$parent
            set -- "$@" "$folder"
            [ $# -lt 100 ] || { mkdir -- "$@"; set --; ok=; }
        done <<EOF
$files
EOF
        [ $# -eq 0 ] || mkdir -- "$@"
        depth=$((depth + 1))
    done
}

# Sets files to the paths to copy, one per line with a leading ./.
select_files() {
    files=
    (cd -- "$src" && git ls-files -z --others --ignored --exclude-from=.worktreeinclude) >"$list.tmp" || return 1
    # A newline in a name becomes a mark, the NUL bytes become newlines.
    names=$(LC_ALL=C tr '\000\n' '\n\001' <"$list.tmp") || return 1
    [ -n "$names" ] || return 0
    marks=$(printf '\001\t')
    newline_mark=${marks%?} tab=${marks#?}

    # Links (120000) and submodules (160000) of the target's index: check-ignore fails on paths at or below them.
    (cd -- "$dst" && git ls-files -z --stage) >"$list.tmp" || return 1
    indexed=$nl$(LC_ALL=C tr '\000\n' '\n\001' <"$list.tmp" |
        LC_ALL=C sed -n "s/^1[26]0000 [^$tab]*$tab//p")$nl || return 1

    while IFS= read -r name; do
        case $name in
            *"$newline_mark"* | */) continue ;;
        esac
        plain_file "$src/$name" || continue
        path_ok "$name" || continue
        if [ "$mode" != preview ]; then
            # Nothing can be in the way below a folder that the target does not have.
            case $name in
                "$absent"/*) ;;
                *) ! taken "$dst/$name" || continue ;;
            esac
        fi
        printf './%s\0' "$name"
    done >"$list" <<EOF
$names
EOF
    [ -s "$list" ] || return 0

    (
        cd -- "$dst" || exit 128
        git check-ignore -z --stdin
    ) <"$list" >"$list.tmp"
    case $? in
        0) ;;
        1) return 0 ;;
        *)
            warn 'git check-ignore failed, nothing copied'
            return 1
            ;;
    esac
    files=$(LC_ALL=C tr '\000' '\n' <"$list.tmp") || return 1
}

# Copies the selected files, or only lists them, and counts.
transfer() {
    if [ "$mode" != copy ]; then
        while IFS= read -r name; do
            printf '  %s\n' "${name#./}"
            copied=$((copied + 1))
        done <<EOF
$files
EOF
        return 0
    fi

    make_folders
    while IFS= read -r name; do
        folder=$dst/${name#./}
        folder=${folder%/*}
        if [ "$folder" != "$made" ]; then
            made=$folder made_ok=
            ! in_place "$folder" || made_ok=1
        fi
        if [ -n "$made_ok" ]; then
            printf '%s\0' "$name"
        else
            report_failed "${name#./}"
        fi
    done >"$list" <<EOF
$files
EOF
    # Only a failed name is missing in the list.
    if [ "$failed" -ne 0 ]; then
        files=$(LC_ALL=C tr '\000' '\n' <"$list") || return 1
        [ -n "$files" ] || return 0
    fi

    # The exit code of a pipe is the one of its last program: a file marks an error of either tar.
    rm -f -- "$list.tmp"
    { tar -C "$src" -cf - --null -T "$list" || : >"$list.tmp"; } | tar -C "$dst" -xkf - || : >"$list.tmp"
    if [ -e "$list.tmp" ]; then
        warn 'tar reported errors, check the copied files'
        broken=1
    fi

    while IFS= read -r name; do
        name=${name#./}
        if plain_file "$dst/$name"; then
            copied=$((copied + 1))
            [ -z "$show" ] || printf '  %s\n' "$name"
        else
            report_failed "$name"
        fi
    done <<EOF
$files
EOF
}

# Copies from the worktree $1 into the worktree $2 what .worktreeinclude selects. Mode $3:
#   copy     copy
#   list     only list what copy would do
#   preview  list what a new worktree would get, $2 is the main worktree itself
# Sets copied (in the listing modes: would be copied), failed and broken. Returns 1 if it could not run at all.
copy_into() {
    src=$1 dst=$2 mode=$3
    copied=0 failed=0 broken=
    checked= made= absent=
    plain_file "$src/.worktreeinclude" || return 0
    gitdir=$(cd -- "$dst" && git rev-parse --path-format=absolute --git-dir) || return 1
    list=$gitdir/worktreeinclude.$$
    status=0
    select_files || status=1
    if [ "$status" -eq 0 ] && [ -n "$files" ]; then
        transfer || status=1
    fi
    rm -f -- "$list" "$list.tmp"
    list=
    return "$status"
}

# The hook command runs this after the checkout of a new worktree or clone; only a linked worktree gets files.
cmd_hook() {
    exec >&2
    unset_git_env
    dirs=$(git rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null) || return 0
    common=${dirs#*"$nl"}
    [ ! "${dirs%%"$nl"*}" -ef "$common" ] || return 0
    top=$(git rev-parse --show-toplevel 2>/dev/null) && target=$(cd -- "$top" && pwd -P) || return 0
    find_main
    if [ "$main_state" != ok ]; then
        # With a separate git directory, Git lists that directory instead of the main worktree: stay silent there.
        [ "$main_state" = bare ] || [ "$first" -ef "$common" ] || warn 'main worktree not found, nothing copied'
        return 0
    fi
    show=
    copy_into "$main_root" "$target" copy
    [ $((copied + failed)) -eq 0 ] || msg "$copied copied, $failed failed"
    return 0
}

# Applies to the worktree $1 and adds to the totals. Returns 1 if it could not run at all.
apply_to() {
    one_mode=copy
    if [ -n "$dry" ]; then
        one_mode=list
        [ ! "$1" -ef "$main_root" ] || one_mode=preview
    fi
    copy_into "$main_root" "$1" "$one_mode" || {
        result=1
        return 1
    }
    total=$((total + copied))
    total_failed=$((total_failed + failed))
    [ "$failed" -eq 0 ] && [ -z "$broken" ] || result=1
}

cmd_apply() {
    all= dry= wanted= targets=0
    for arg in "$@"; do
        case $arg in
            -a | --all) all=1 ;;
            --dry-run | -n) dry=1 ;;
            -*) usage_error ;;
            *) wanted=$arg; targets=$((targets + 1)) ;;
        esac
    done
    [ "$targets" -le 1 ] || usage_error
    [ -z "$all" ] || [ "$targets" -eq 0 ] || usage_error

    unset_git_env
    open_repo || die 'not a git repository'
    find_main
    if [ "$main_state" = bare ]; then
        msg 'nothing to copy'
        return 0
    fi
    [ "$(git rev-parse --is-inside-work-tree)" = true ] || die 'not a git repository'
    [ "$main_state" = ok ] || die 'main worktree not found, nothing copied'

    total=0 total_failed=0 result=0 show=1
    if [ -n "$all" ]; then
        while IFS= read -r one <&3; do
            [ -n "$one" ] || continue
            if [ ! -d "$one" ]; then
                warn "skipped, folder missing: $one"
                continue
            fi
            printf '%s\n' "$one"
            if ! linked_root "$one"; then
                warn "not a worktree of this repository: $one"
                result=1
                continue
            fi
            apply_to "$root"
        done 3<<EOF
$linked
EOF
    else
        if [ "$targets" -eq 1 ]; then
            named_root "$wanted" || die "not a worktree of this repository: $wanted"
        else
            current_root
        fi
        if [ -z "$dry" ] && [ "$root" -ef "$main_root" ]; then
            msg 'nothing to copy'
            return 0
        fi
        apply_to "$root" || return 1
    fi

    if [ -n "$dry" ]; then
        msg "$total would be copied"
    else
        msg "$total copied, $total_failed failed"
    fi
    return "$result"
}

# ---------------------------------------------------------------------------------------------------------------------

main() {
    set -f
    unset CDPATH
    safe_path
    self=$0
    # Read before the Git variables are unset: the folder the alias was started in.
    prefix=${GIT_PREFIX-}
    list= temp=
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM

    action=${1-help}
    [ $# -eq 0 ] || shift
    case $action in
        hook) cmd_hook ;;
        apply) cmd_apply "$@" ;;
        install | uninstall)
            scope_option "$@"
            unset_git_env
            "cmd_$action"
            ;;
        status | disable | enable)
            [ $# -eq 0 ] || usage_error
            unset_git_env
            "cmd_$action"
            ;;
        help | -h)
            [ $# -eq 0 ] || usage_error
            usage
            ;;
        version | -v | --version)
            [ $# -eq 0 ] || usage_error
            printf 'git-hook-worktreeinclude %s\n' "$VERSION"
            ;;
        *) usage_error ;;
    esac
}

main "$@"; exit
