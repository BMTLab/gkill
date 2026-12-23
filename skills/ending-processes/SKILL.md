---
name: ending-processes
description: >-
  Ends processes with the user's gkill, which sends TERM, then INT, then KILL,
  lists its targets and ends none without -f, and never ends the shell that runs it
  or the parents of that shell.
  Use in place of pkill, pkill -f, killall and kill
  whenever a command must stop a process by its PID or by a pattern of its command line:
  a dev server, a watcher, a stuck test, build or program, the holder of a port;
  and when the user asks to kill, stop or end a process, or to free a port.
---

# Ending processes

`gkill` is on PATH, as `make install` of its repository links it.
`gkill --help` explains it.

Never `pkill -f`, `killall` or `kill $(pgrep -f ...)`.
The shell of an agent runs each command as `bash -c '...'`,
so its own command line holds the pattern.
From 2.1.348 on, Claude Code leaves that shell out where the command itself calls `pkill -f`.
In a script or a `bash -c` that the command starts, `pkill -f` still ends the shell around it.
Everywhere, `pkill -f` ends each match at once, with no list to read first.
gkill leaves out itself, the shell that runs it, and the parents of that shell,
and gkill exits with 2 for a PID of one of them.
A pattern also leaves out a copy of one of them, which holds the command line of its shell:
a stage of a pipe that runs a function, as `grep` and `find` are in the shell of an agent,
and a `( ... )` group.
Where only such copies match, gkill exits with 3 and names their PIDs:
a stage of the command that ran gkill is gone by then, so list a PID before you end it.

## Steps

1. List the processes that match, without `-f`, for a PID too.
   gkill ends none, and exits with 6:

   ```bash
   gkill 'vite --port 5173'
   ```

   ```text
   PID      USER       COMMAND
   2381909  user       node /srv/app/node_modules/.bin/vite --port 5173
   gkill: none ended: add -f to end the processes listed
   ```

2. Read the rows.
   Where one is no process to end, narrow the pattern, or take the PID of a row.
3. End them with `-f`, and read RESULT, the signal after which each process was gone:

   ```bash
   gkill -f 'vite --port 5173'
   ```

   ```text
   PID      RESULT  COMMAND
   2381909  TERM    node /srv/app/node_modules/.bin/vite --port 5173
   ```

   RESULT is `TERM`, `INT` or `KILL`; `gone`, for a process that ended before a signal;
   or `alive`, for one that outlived KILL, with its reason on stderr.

## Patterns and PIDs

- A pattern is an extended regular expression,
  which `pgrep -f` matches against whole command lines.
  Quote it.
  `'ge*'` matches `g` and any number of `e`; write `'ge.*'` for `ge` and anything after it.
- A number names a PID alone: where no process runs with it, gkill exits with 3 and ends nothing.
  To match digits in command lines, give a pattern that is no bare number, as `'[8]080'`.
- Quote a pattern that holds spaces: gkill refuses a word after the pattern.
- A pattern that starts with a dash goes after `--`: `gkill -f -- '--port 5173'`.
- To end a process that the command itself started, use its PID, as `gkill -f "$!"`:
  a `( ... ) &` group or a function with `&` after it is a copy of the shell,
  which a pattern leaves out and a PID ends.
- To free a port, find its process first, then end it by its PID:
  `ss -ltnpH 'sport = :8080'` names the PID after `pid=`.
- Without root, gkill sees only the processes of the user.
  `sudo "$(command -v gkill)" -f PATTERN` sees every process.
  Give sudo the path of gkill, since sudo does not search `~/.local/bin`.
- gkill ends the processes that match, not their children:
  `npm run dev` starts node, which a pattern of npm leaves running,
  so list the child by its own pattern, such as `'vite'`, too.

## Exit codes

| Code | What it means                                                  | What to do next                                                   |
| ---- | -------------------------------------------------------------- | ----------------------------------------------------------------- |
| 0    | every process ended, or `-n` listed them                       | nothing                                                           |
| 2    | a wrong option, timeout or pattern, or a PID of its own shell  | read the message and `gkill --help`, and quote the pattern        |
| 3    | no process matches, or none runs with the PID                  | it ended already, or the pattern is wrong: list with a wider one  |
| 4    | a process is still alive after KILL                            | read its reason on stderr: a zombie goes with its parent, or sudo |
| 6    | processes match, and none ended without `-f`                   | read the list, then run the same command with `-f`                |
| 70   | a bug in gkill, or pgrep failed, or ps in a search for copies  | tell the user, with the messages on stderr                        |

## Options

- `-t SECONDS`: wait longer after TERM and after INT, 5 by default,
  for a process that saves its work before it ends.
- `-n`: list the processes and end none, even with `-f`.
- `-v`: report each signal on stderr, and print whole command lines,
  which the table cuts to 100 characters otherwise.

## Never

- End a process with a broad pattern, such as `gkill -f node` or `gkill -f python`,
  before a list without `-f` has shown each row.
- End a process of the user, such as an editor or a browser, that the task did not name:
  ask first.
- Filter the output of gkill by its own pattern, as `gkill PATTERN | grep PATTERN`:
  the arguments of the filter hold the pattern, so gkill lists the filter, and `-f` ends it.
