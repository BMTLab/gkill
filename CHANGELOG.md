# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog][keepachangelog],
and this project adheres to [Semantic Versioning][semver].

## [Unreleased]

### Changed

- Where a pattern matches only such copies, gkill names their PIDs on stderr,
  and ends with `GK_ERR_NO_PROCESS` (3) as before.
- A `ps` that fails while gkill looks for those copies ends the run with `GK_ERR_INTERNAL` (70),
  before gkill lists or ends a process.

### Fixed

- A pattern that the command line of the calling shell holds matched each subshell of that shell,
  such as a stage of its pipe that runs a function, and `-f` ended it:
  in `gkill -f PATTERN | filter`, where `filter` is a function of the shell,
  the pipe lost its reader.
  Now a pattern leaves out each copy of gkill's chain: a process that forked without an exec,
  and so keeps the command line of the shell, or of the parent of that shell, that forked it.
  A PID still ends such a copy.
- Ctrl+C also ends a loop of bash around gkill, which used to go on with its next pass.
  `$?` stays 130, and a parent that reads the status itself sees that SIGINT ended gkill.
- In a locale such as en_US.UTF-8, a superscript two as the value of `-t`, or in place of a PID,
  ended gkill with 1 and an error of bash.
  Now such a value ends with `GK_ERR_USAGE` (2), and such a word is a pattern.

## [2.0.0] - 2026-11-08

### Changed

- Without `-f`, gkill lists the processes that match, ends none,
  and exits with the new code `GK_ERR_FORCE_REQUIRED` (6).
  It used to ask "Do you want to continue? [y/N]",
  and without a terminal it read the end of stdin and exited with 0,
  so a script could not tell a refusal from a success.
- The table of processes is short: a header and a row for each process,
  `PID`, `USER` and `COMMAND`, with no blank line and no title.
  It used to show the columns `PID`, `Owner`, `Name` and `CMD`, indented between blank lines,
  under a title such as `DRY-RUN: The following processes match your query:`.
- With `-f`, gkill prints a table of `PID`, `RESULT` and `COMMAND`,
  where `RESULT` names the signal after which each process was gone.
  It used to print nothing when every process ended.
- A `COMMAND` over 100 characters keeps its start and its end, with `...` between,
  and `-v` prints it whole. It used to print each command line whole.
- `-v` reports each signal on stderr, a line for each step, as `gkill: PID 1234: TERM sent, ended`.
  It used to write the steps to stdout, among the table.
- Each message goes to stderr after `gkill:`, and each failure says what to do next;
  a usage error names the option and points to `--help`.
  The messages used to start with `ERROR:`,
  and the error of a process still alive went to stdout.
- A bug ends with the new code `GK_ERR_INTERNAL` (70), and its message names the line.
  It used to end with 1 or with the status of the command that failed,
  so gkill no longer returns `GK_ERR_GENERAL` (1).
- Colors go to a terminal only, and `NO_COLOR` turns them off; only `RESULT` is colored.
  A pipe used to get the escapes of the colors too.
- gkill runs under the first `bash` on `PATH`, not under `/bin/bash`.
- A word after the PID or the pattern ends with `GK_ERR_USAGE` (2),
  with a hint to quote a pattern that holds spaces.
  It used to be dropped without a word,
  so `gkill -f vite --port 5173` ended each process of vite.
- A number names a PID alone, and ends with `GK_ERR_NO_PROCESS` (3) where no process runs with it.
  It used to become a pattern then, so after process 4821 had ended,
  `gkill -f 4821` could end other processes whose command lines held `4821`.
  Digits as a pattern take brackets, as `'[4]821'`.
- A PID of gkill, of the shell that runs it, or of a parent of that shell
  ends with `GK_ERR_USAGE` (2), under `-n` too.
  It used to end like any other PID, so `gkill -f "$$"` in a script ended the script.

### Added

- `--help`, as `-h`.
- `--version`, which prints `gkill` and the version that the card of `gkill.sh` names.
- The reason of a process that outlives KILL, on stderr:
  a zombie and the parent that has not reaped it, a process that the user may not signal,
  or the state of the process.
- `make install`, which links the program into `~/.local/bin` as `gkill`,
  and `make uninstall`.
- The skill `ending-processes` for Claude Code, which `make install` links into `~/.claude/skills`:
  it teaches each session to end processes with gkill, in place of `pkill -f`,
  which ends the shell of an agent whose command line holds the pattern.

### Fixed

- A PID or a timeout with a leading zero was read as octal:
  `gkill -f 010` ended PID 8, and `-t 08` failed with an error of bash.
  Now `010` is PID 10, and `08` is 8 seconds.
- A pattern that starts with a dash, as `gkill -- '--port 5173'`,
  reached `pgrep` as its options, which printed its usage, and gkill found no process.
  Now it is a pattern.
- A shell that sourced `gkill.sh` a second time got the error
  `GK_SCRIPT_SOURCED: readonly variable`.
- Sourced in a shell with a function `ps`, `pgrep` or `kill`,
  gkill ran that function in place of the real one.
- Sourced in a shell and run in a subshell, as in `gkill -n PATTERN | cat`,
  gkill listed that subshell where the command line of the shell holds the pattern,
  as under `bash -c`, and `-f` ended it.
  Now it leaves the subshell out, as it leaves out itself.
- A pattern that pgrep cannot read, as `[`, ended with `GK_ERR_NO_PROCESS` (3),
  as if no process matched.
  Now it ends with `GK_ERR_USAGE` (2), and says that pgrep cannot read it.
- A number of more than 7 digits wrapped around in the arithmetic of bash:
  `gkill -n 18446744073709551617` listed PID 1, the init of the system.
  Now such a number names no process, as no PID of Linux has more than 7 digits.
- A failure of pgrep itself ended with `GK_ERR_NO_PROCESS` (3) too.
  Now it ends with `GK_ERR_INTERNAL` (70), and names the status of pgrep.

## [1.0.0] - 2025-11-23

### Added

- gkill, which ends processes by PID or by pattern with TERM, then INT, then KILL,
  and leaves out itself and its parents.

[keepachangelog]: https://keepachangelog.com/en/1.1.0/
[semver]: https://semver.org/spec/v2.0.0.html
[Unreleased]: https://github.com/BMTLab/gkill/compare/v2.0.0...HEAD
[2.0.0]: https://github.com/BMTLab/gkill/compare/v1.0.0...v2.0.0
[1.0.0]: https://github.com/BMTLab/gkill/releases/tag/v1.0.0
