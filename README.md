# git-hook-worktreeinclude

Every new Git worktree gets your local files, such as `.env`.

## TL;DR

1. Install once. Download or clone this repository, then run in its folder:
   - **Windows**, from a command line:

     ```powershell
     .\install.cmd
     ```

   - **macOS**, **Linux**:

     ```sh
     sh worktreeinclude.sh install
     ```

2. Add a file `.worktreeinclude` to your project, in `.gitignore` syntax, for example with the line `.env`.
3. Done: `git worktree add` now copies those files.

Needs Git 2.54 or newer and `sh` (Git for Windows brings it).

## `.worktreeinclude` Examples

```gitignore
# all env files, except the production one
.env*
!.env.production

# one file and one folder
config/local.yml
secrets/
```

A new worktree gets those of them that Git ignores:

```sh
git worktree add ../my-feature
```

```text
worktreeinclude: 3 copied, 0 failed
```

## Good to know

- Only files that are listed **and** ignored by Git are copied. Nothing is overwritten.
- Update: `git pull` in the tool folder, then install again as in step 1.

## CLI reference

```text
git worktreeinclude install   [-g|--global | -l|--local]              # for your user (default) or this repo only
git worktreeinclude uninstall [-g|--global | -l|--local]              # remove that installation
git worktreeinclude status                                            # what is installed and active here
git worktreeinclude apply     [<worktree> | -a|--all] [-n|--dry-run]  # copy into existing worktrees, -n lists only
git worktreeinclude disable                                           # hook off for this repo
git worktreeinclude enable                                            # hook on again
git worktreeinclude help      | -h                                    # all commands and options
git worktreeinclude version   | -v | --version                        # the version
```

See what a new worktree would get, run in the main worktree:

```sh
git worktreeinclude apply -n
```

Copy into all existing worktrees:

```sh
git worktreeinclude apply -a
```

Exit codes: 0 success, 1 failure, 2 wrong usage.

## Limits

- A worktree for foreign code gets your local secrets too.
- Relative entries in `PATH` let programs of a repository run before the script starts.
- A leftover folder without `.git` inside the main worktree is copied from.
- Hard links, and changes made between a check and the copy, are not detected.

## License

[MIT](LICENSE)
