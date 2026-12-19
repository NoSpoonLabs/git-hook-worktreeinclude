#!/bin/sh
# Releases the next version: raises VERSION in worktreeinclude.sh, commits it as "Version <v>", tags that commit <v>
# and pushes both to origin, atomically. The GitHub release is created by hand afterwards.
#
# Version YYYY.M.N: N counts the releases of the month from 1.
# The next one follows the highest of VERSION and the tags on origin.
#
# Commit and tag are built without touching the checkout, local main and the local tag follow only after the push.
# A refused, failed or interrupted push therefore leaves no commit and no tag behind.

usage='usage: bump-version [-n|--dry-run] [-y|--yes]'
file=worktreeinclude.sh
version_pattern='^[0-9]{4}\.(0|[1-9][0-9]*)\.[1-9][0-9]*$'

die() { printf 'bump-version: %s\n' "$1" >&2; exit 1; }

dry_run= yes=
for arg in "$@"; do
    case $arg in
        -n | --dry-run) dry_run=1 ;;
        -y | --yes) yes=1 ;;
        -h | --help) echo "$usage"; exit 0 ;;
        *) die "unknown option $arg, $usage" ;;
    esac
done

cd -- "$(dirname -- "$0")/.." || exit 1

# --- Checks ----------------------------------------------------------------------------------------------------------

[ "$(git symbolic-ref -q --short HEAD)" = main ] || die 'releases are made on main only'
changes=$(git status --porcelain --untracked-files=no) || exit 1
[ -z "$changes" ] || die 'there are uncommitted changes, commit or discard them first'
base=$(git rev-parse HEAD) || exit 1
refs=$(git ls-remote origin) || die 'cannot read origin'
remote_main=$(printf '%s\n' "$refs" | awk '$2 == "refs/heads/main" { print $1 }')
[ "$remote_main" = "$base" ] || die 'main differs from origin/main, pull or push first'

# --- Next version ----------------------------------------------------------------------------------------------------

current=$(git cat-file blob "$base:$file" | sed -n "s/^VERSION='\(.*\)'$/\1/p")
printf '%s\n' "$current" | grep -Eq "$version_pattern" || die "VERSION '$current' in $file is not YYYY.M.N"
latest=$({ echo "$current"; printf '%s\n' "$refs" | sed -n 's|.*refs/tags/||p'; } |
    grep -E "$version_pattern" | sort -t . -k 1,1n -k 2,2n -k 3,3n | tail -n 1)
IFS=. read -r latest_year latest_month latest_number <<EOF
$latest
EOF

today=$(date +%Y.%m) || exit 1
year=${today%.*}
month=${today#*.}
month=${month#0}
if [ "$latest_year.$latest_month" = "$year.$month" ]; then
    next=$year.$month.$((latest_number + 1))
elif [ "$latest_year" -lt "$year" ] || { [ "$latest_year" -eq "$year" ] && [ "$latest_month" -lt "$month" ]; }; then
    next=$year.$month.1
else
    die "version $latest lies in a later month than today ($year.$month)"
fi

# Tags on origin are part of the calculation above, so only a local one can be in the way.
! git rev-parse -q --verify "refs/tags/$next" >/dev/null ||
    die "tag $next already exists locally but not on origin, remove it with: git tag -d $next"

# --- Release ---------------------------------------------------------------------------------------------------------

url=$(git remote get-url --push origin | sed 's|//[^/@]*@|//|')
cat <<EOF
$current -> $next
  commit  "Version $next" on main, sets VERSION in $file
  tag     $next on that commit
  push    both or neither to $url
EOF
[ -z "$dry_run" ] || { echo 'dry run, nothing changed'; exit 0; }
if [ -z "$yes" ]; then
    printf 'Push? [y/N] '
    answer=
    read -r answer
    # A line piped by PowerShell ends with CR LF and can start with a byte order mark.
    case $(printf '%s' "$answer" | LC_ALL=C tr -cd '[:alnum:]') in
        y | Y | yes) ;;
        *) die 'cancelled, nothing changed' ;;
    esac
fi

# A separate index, so that neither the index nor the working tree is touched before the push.
index=$(git rev-parse --absolute-git-dir)/bump-version.index
trap 'rm -f -- "$index"' EXIT
mode=$(git ls-tree "$base" -- "$file" | cut -d ' ' -f 1)
blob=$(git cat-file blob "$base:$file" | sed "s/^VERSION='.*'$/VERSION='$next'/" | git hash-object -w --stdin) &&
    GIT_INDEX_FILE=$index git read-tree "$base" &&
    GIT_INDEX_FILE=$index git update-index --cacheinfo "$mode,$blob,$file" &&
    tree=$(GIT_INDEX_FILE=$index git write-tree) &&
    commit=$(git commit-tree "$tree" -p "$base" -m "Version $next") &&
    tagger=$(git var GIT_COMMITTER_IDENT) &&
    tag=$(printf 'object %s\ntype commit\ntag %s\ntagger %s\n\nVersion %s\n' "$commit" "$next" "$tagger" "$next" |
        git mktag) ||
    die 'could not create the commit, nothing changed'

git push --atomic origin "$commit:refs/heads/main" "$tag:refs/tags/$next" ||
    die 'push failed, nothing was committed or tagged locally'

git update-ref "refs/tags/$next" "$tag" &&
    [ "$(git symbolic-ref -q --short HEAD)" = main ] &&
    git merge -q --ff-only "$commit" ||
    die "$next is pushed, but local main was not updated, run: git pull --tags"

echo "Pushed $next. Now create the GitHub release for this tag."
case $url in
    *github.com[:/]*)
        slug=${url#*github.com[:/]}
        echo "  https://github.com/${slug%.git}/releases/new?tag=$next"
        ;;
esac
