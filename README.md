# gkill

End processes by PID or by a pattern of their command line: TERM first, then INT, then KILL.

## Features

- Ends each process gently first: TERM, then INT, then KILL,
  each only while the process is still alive, with a wait after each that `-t` sets.
- Takes a PID, or an extended regular expression
  that `pgrep -f` matches against whole command lines.
- Never ends itself, the shell that runs it, or the parents of that shell.
  So a pattern that the shell holds, as in `bash -c 'gkill -f server.py'`,
  ends no part of that shell, where `pkill -f server.py` ends the shell too.
  A PID of one of them ends with `2`.
- A pattern also leaves out a copy of one of them, as a subshell is,
  such as a stage of a pipe that runs a function: it holds the command line of its shell.
- Lists the processes and ends none without `-f`, and with `-n`.
- Prints a short table for agents and scripts: PID first, one row for each process,
  and with `-f` the signal that ended each one.
  Each failure goes to stderr with what to do next, and ends with a named exit code.
- Colors only on a terminal, and never under `NO_COLOR`.
- Runs as a program, or as the function `gkill` of a shell that sources it.

## Install

gkill needs Linux, bash 4.4 or newer, and `pgrep` and `ps` of procps.
`make install` links `gkill.sh` into `~/.local/bin` as `gkill`,
and the skill `ending-processes` into `~/.claude/skills`,
which teaches Claude Code to end processes with gkill in place of `pkill`, in every project.
`make uninstall` removes both links.

A shell that sources the file gets the function `gkill`, with no new process:

```bash
source /path/to/gkill/gkill.sh
```

## Usage

```bash
gkill [-f] [-n] [-v] [-t SECONDS] [--] PID|PATTERN
```

| Option         | What it does                                                       |
| -------------- | ------------------------------------------------------------------ |
| `-f`           | End the processes that match.                                      |
| `-n`           | List them and end none, even with `-f`.                            |
| `-v`           | Report each signal on stderr, and print whole command lines.       |
| `-t SECONDS`   | Wait up to this long after TERM and after INT; 5 by default.       |
| `-h`, `--help` | Print the usage.                                                   |
| `--version`    | Print `gkill` and its version, as the card of `gkill.sh` names it. |

Without `-f`, gkill lists the processes that match, ends none, and exits with 6:

```bash
gkill 'vite --port 5173'
```

```text
PID      USER       COMMAND
2381909  user       node /srv/app/node_modules/.bin/vite --port 5173
gkill: none ended: add -f to end the processes listed
```

With `-f`, it ends them, and RESULT names the signal after which each one was gone:

```bash
gkill -f 'vite --port 5173'
```

```text
PID      RESULT  COMMAND
2381909  TERM    node /srv/app/node_modules/.bin/vite --port 5173
```

RESULT is `TERM`, `INT` or `KILL`; `gone`, for a process that ended before a signal;
or `alive`, for one that outlived KILL, with its reason on stderr.
A COMMAND over 100 characters keeps its start and its end, with `...` between,
unless `-v` is given.

More examples:

```bash
gkill 12345                 # list the process of a PID first
gkill -f 12345              # end it, once the list shows the right process
gkill -f -t 1 'pytest -x'   # wait 1 s after TERM and after INT
gkill -n -- '--port 5173'   # -- lets a pattern start with a dash
sudo "$(command -v gkill)" -f nginx   # see and end the processes of every user
```

A number names a PID alone: where no process runs with it, gkill ends with `3`,
so the digits of a PID that has ended never match the command lines of other processes.
To match digits in command lines, give a pattern that is no bare number, as `'[8]080'`.
sudo does not search `~/.local/bin`, so it gets the path of gkill.
Quote a pattern that holds spaces: a word after the pattern is an error.
A pattern is a regular expression, not a glob:
`'ge*'` matches `g` followed by any number of `e`, and `'ge.*'` matches `ge` and anything after it.
Quote each pattern, and run gkill without `-f` first when a pattern is broad.

## Exit codes

| Code | Name                        | Meaning                                                                                                            |
| ---- | --------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| `0`  | -                           | Success: the processes ended, or `-n` listed them.                                                                 |
| `1`  | `GK_ERR_GENERAL`            | No longer returned; a bug ends with `70`.                                                                          |
| `2`  | `GK_ERR_USAGE`              | A wrong option, timeout or pattern, a missing or empty PID or pattern, or the PID of gkill, its shell or a parent. |
| `3`  | `GK_ERR_NO_PROCESS`         | No process matches, or none runs with the PID.                                                                     |
| `4`  | `GK_ERR_PARTIAL_FAILURE`    | A process is still alive after KILL.                                                                               |
| `5`  | `GK_ERR_MISSING_DEPENDENCY` | `pgrep` is missing.                                                                                                |
| `6`  | `GK_ERR_FORCE_REQUIRED`     | Processes match, and none ended without `-f`.                                                                      |
| `70` | `GK_ERR_INTERNAL`           | A bug in gkill, whose message names the line, or a failure of `pgrep`, or of `ps` in the search for copies.        |

A shell that sources gkill gets the same codes from the function.

## Settings

| Variable   | Default | What it does                                          |
| ---------- | ------- | ----------------------------------------------------- |
| `NO_COLOR` | unset   | Any value turns off the colors that a terminal gets.  |

## How it works

- A number names a PID alone, which must run, and a number of more than 7 digits names none,
  since bash would wrap it around, as 2^64 + 1 to PID 1.
  Any other value goes to `pgrep -f`, which reads it as an extended regular expression,
  among the processes of the user, or of every user under root.
- gkill walks up from its own PID to PID 1, and leaves each process of that chain out:
  itself, the shell that runs it, and that shell's parents, such as `sudo` or a terminal.
  The subshell that runs `pgrep` names itself too, since its command line is that of gkill.
  A PID of that chain ends with `GK_ERR_USAGE`, under `-n` too.
- A pattern also leaves out each copy of that chain: a process that forked without an exec,
  as the flags of `ps` show, and so keeps the command line of the process that forked it.
  A shell forks one for a subshell: a stage of a pipe that runs a function,
  a `( ... )` group, or a process substitution.
  gkill takes a match for a copy where a process of the chain with the same command line
  stands above it, as its parent or further up, or where its parent is gkill itself,
  whose shell forked it and then ran gkill through `exec`.
  The subshell of a program outside the chain stays a target, also where that program
  has the command line of a shell of the chain.
  Where only such copies match, gkill ends with `GK_ERR_NO_PROCESS` and names their PIDs:
  a stage of the command itself is gone by then, and a group may still run.
  A PID still ends a copy, as `gkill -f "$!"` does after `( ... ) &`.
- A filter that names the pattern in its own arguments is no copy, so gkill lists it:
  in `gkill PATTERN | grep PATTERN`, the row of `grep` is one of the matches.
- After TERM and after INT, it checks every half second, up to `-t` seconds,
  whether the process is gone. After KILL, it checks once more after half a second.
- A process that a script started with `&` ignores INT, so TERM or KILL ends it.
- A process that outlives KILL is a zombie, which its parent must reap,
  or one that the user may not signal, which root may.

## Development

The checks need bats, ShellCheck, shfmt, rumdl and [yq](https://github.com/mikefarah/yq),
which reads `.pre-commit-config.yaml` for the test of the order of its hooks;
`make hooks` needs pre-commit, and GNU parallel, where it is installed, runs the tests at once.

```bash
make check    # bash -n, ShellCheck, shfmt, rumdl and the tests
make hooks    # install the git hooks of .pre-commit-config.yaml, once per clone
```

The tests in `tests/integration/gkill.bats` start processes of their own,
from the stand-ins in `tests/helpers/fakes`, and end only those:
each one holds a marker of its test, which no other process holds.

## License

MIT, see [LICENSE](LICENSE).
