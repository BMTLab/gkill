# Working in this repository

gkill ends processes by PID or by a pattern of their command line, with TERM, then INT, then KILL,
and never ends itself, the shell that runs it, or the parents of that shell.
It is one bash file, `gkill.sh`, which runs as a program,
and which a shell may also source for the function `gkill`.
The repository is public, on `github.com/BMTLab/gkill`:
its tracked files hold no path, host or user name of a machine,
and the notes of one clone go into `CLAUDE.local.md`, which git ignores.

## Map

- `gkill.sh`: the program; its regions read top to bottom:
  Constants, Usage, Error model, Output, Processes, Signals, Main and Execution guard.
- `tests/integration/gkill.bats`: the tests, which start processes of their own
  and end only those.
- `tests/style/pre-commit-config.bats`: the order of the hooks of the message
  in `.pre-commit-config.yaml`, where wrap-message of commit-checks runs first,
  since it rewrites the message.
- `tests/helpers/test-helper.bash`: the sandbox, the processes and the assertions of the tests.
- `tests/helpers/fakes/`: the stand-ins: a process that writes down the signals it ignores,
  a shell of an agent that runs gkill, three more that read gkill through functions,
  run it through `exec`, or start a twin of themselves, a script with a subshell,
  a `ps` and a `pgrep` with rows that a test sets, a parent that never reaps its child,
  and a program that exits with the status that a test sets.
- `skills/ending-processes/`: the skill that teaches Claude Code to end processes with gkill,
  with its evals; `make install` links it into `~/.claude/skills`.
- `Makefile`: every task; `make help` lists them.
  A recipe that fails on purpose exits with a code of the block 80 to 89, as 80 for the skill.
- `.shellcheckrc`, `tests/.shellcheckrc`, `.editorconfig` and `.rumdl.toml`:
  the rules of ShellCheck, shfmt and rumdl.
- `.pre-commit-config.yaml`, `committed.toml`: the git hooks of `make hooks`,
  which check only what a commit adds and its message.
- `.github/dependabot.yml`: Dependabot, which moves the pins of the hooks
  in a weekly pull request, once a release is 3 days old.

## Commands

```bash
make check    # bash -n, ShellCheck, shfmt, rumdl and the tests: green before and after
make install  # link gkill.sh into ~/.local/bin as gkill, and the skill into ~/.claude/skills
make hooks    # install the git hooks, once per clone
```

## Invariants

- gkill leaves out its own chain: itself, as `BASHPID` names it, also in a subshell
  of a sourced gkill; each parent up to PID 1; and the subshell that runs `pgrep`,
  whose command line is that of gkill.
  A PID of that chain ends with the usage error, under `-n` too.
  The test of `asking-shell` holds this, and a change to the search keeps it green.
- A pattern also leaves out each copy of that chain: a match whose flags of `ps` are odd,
  as it forked without an exec, and for which one of two holds: its parent is gkill itself;
  or a process with its command line stands above it, at any height,
  which is of the chain or is such a child of gkill; the walk up ends at a program
  with that command line outside the chain, whose subshell the match then is.
  Each condition has a test that fails without it, in the region Self-protection:
  the flag keeps a twin that ran through an exec a target, the command line an orphan of a fork,
  and the chain a subshell of a script outside it.
  A PID still ends a copy, since `$!` after `( ... ) &` names one.
- `gkill PATTERN | grep PATTERN` still lists the `grep`, a program whose own arguments
  hold the pattern: it is no copy, and nothing tells it from a target.
- Without `-f`, and with `-n`, gkill sends no signal.
- A number names a PID alone, never a pattern, and one of more than 7 digits names none:
  the digits of a PID that has ended can stand in other command lines,
  and the arithmetic of bash wraps a long number around, as 2^64 + 1 to PID 1.
- stdout holds the table alone, PID first, and each message goes to stderr after `gkill:`.
  Agents read both, so each line stays short, and a long `COMMAND` keeps its start and its end.
- The exit codes 1 to 6 are public, 1 to 5 since 1.0.0 and 6 since 2.0.0,
  and 70 is the code of a bug, of a failure of pgrep itself,
  and of a failure of ps in the search for copies.
  A new code takes a number of its own, and stands in the card, `--help`, the README
  and the test that pins the numbers.
- The card names the version of the last release in `# Version:`, and `GK_VERSION` holds it too,
  as the test of `--version` checks: both move only with a release,
  together with its section of the CHANGELOG, and the changes before it stay under `[Unreleased]`.
- The options keep the forms that getopts gave them in 1.0.0:
  bundles such as `-fv`, and `-t5` beside `-t 5`.
  gkill takes one PID or one pattern, and a word after it ends with the usage error:
  a pattern that lost its quotes would match more than the agent meant.
- The card, `--help`, the README, the CHANGELOG and the skill change with the behavior,
  in the same commit: agents learn gkill from the skill.

## Traps

- A test ends only the processes that it started, each with a marker of its own,
  and under `-f` it gives `-t` its value in the same word:
  a fault in the parse could make the next word a PID or a pattern.
  No such fault lets `gkill -f` reach a process outside its test.
- bats 1.14.0 loses `BATS_killer_pid` in the EXIT trap of a test that failed under
  `BATS_TEST_TIMEOUT`: under nounset, it drops the test from its report,
  and without nounset, its countdown holds the output to the end of the timeout,
  which a run of one test at a time waits for.
  So `sandbox_teardown` turns nounset off first, and `stop_jobs` ends the countdown.
- A job that a shell without job control starts with `&` ignores INT, which bash cannot trap:
  `start_target` gives INT its default back through `env --default-signal=INT`.
- The ERR trap of the guard keeps the subshell of each `$(...)` beside its program,
  where bash would replace the subshell without the trap.
  A subshell that runs a search of processes names itself, as the one of `pgrep` does.

## Commits

- One branch, `main`, and every commit is signed; nothing is pushed without the word
  of the maintainer.
- A message has a subject in the imperative mood, of 72 characters at most,
  and a body of git trailers, such as `Why:`, `Rejected:` and `Verified:`.
  The hooks of `make hooks` check the subject, the trailers and the length of each line.

## When you

| When you                               | Read                                                                      |
| -------------------------------------- | ------------------------------------------------------------------------- |
| change an option, the output or a code | `skills/ending-processes/SKILL.md`, which agents learn it from            |
| change what a user of gkill can notice | `README.md` and `CHANGELOG.md`                                            |
| add a test                             | `tests/helpers/test-helper.bash` for its helpers                          |
