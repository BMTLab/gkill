#!/usr/bin/env bats
# shellcheck shell=bash

# Test gkill.sh: the signals it sends, the processes it ends or spares, its usage and its codes.
#
# Each test ends only processes that it started itself, which hold a marker of their own,
# so that no pattern reaches a process of the user, also when gkill has a fault.
# A test that could turn a value into a pattern runs gkill without -f,
# and under -f, -t takes its value in the same word, as -t1,
# so that a parse that loses the next word never makes the value a PID or a pattern.

bats_require_minimum_version 1.11.0

# shellcheck source=../helpers/test-helper.bash
source "${BATS_TEST_DIRNAME}/../helpers/test-helper.bash"

# region Setup

# A test waits for gkill and for its processes; a hang ends after 30 s.
# shellcheck disable=SC2034 # bats reads it.
BATS_TEST_TIMEOUT=30

#######################################
# Give the test a sandbox, and source gkill.sh for its constants.
#######################################
function setup() {
  sandbox_setup
  source_gkill
}

#######################################
# End each process that the test left running.
#######################################
function teardown() {
  sandbox_teardown
}

# endregion Setup

# region Escalation

@test "a process that ignores TERM and INT gets TERM, then INT, then KILL" {
  # Arrange
  local pid=''
  start_target pid stubborn TERM INT

  # Act
  run "${PROGRAM}" -f -t1 "${pid}"

  # Assert
  assert_success
  assert_target_log stubborn ready TERM INT
  assert_process_ended "${pid}"
}

@test "a process that TERM ends gets no INT and no KILL" {
  # Arrange
  local pid=''
  start_target pid obedient

  # Act
  run "${PROGRAM}" -f -v -t1 "${pid}"

  # Assert
  assert_success
  assert_process_ended "${pid}"
  assert_output_contains 'TERM'
  assert_output_lacks 'INT'
  assert_output_lacks 'KILL'
}

@test "-t sets how long gkill waits after each signal before the next" {
  # Arrange
  local pid=''
  local -i gap=0
  start_target pid stubborn TERM INT

  # Act
  run "${PROGRAM}" -f -t2 "${pid}"
  target_signal_gap gap stubborn TERM INT

  # Assert
  assert_success
  # The gap is in microseconds: INT comes 2 s after TERM, and at least 5 s after it
  # where gkill lost the value of -t. A slow machine only adds the checks of the wait
  # to the gap, where a time of the whole run would add the start of gkill.
  if ((gap < 1800000 || gap > 4500000)); then
    fail_with_report "INT came $((gap / 1000)) ms after TERM, not about 2000"
  fi
}

# endregion Escalation

# region Targets

@test "a PID ends that process and no other" {
  # Arrange
  local first_pid=''
  local second_pid=''
  start_target first_pid first
  start_target second_pid second

  # Act
  run "${PROGRAM}" -f "${first_pid}"

  # Assert
  assert_success
  assert_process_ended "${first_pid}"
  assert_process_running "${second_pid}"
}

@test "a PID with a leading zero names the process of the decimal PID" {
  # Arrange: in arithmetic, a leading zero would read the PID as octal.
  local pid=''
  start_target pid zeroed

  # Act
  run --separate-stderr "${PROGRAM}" -n "0${pid}"

  # Assert
  assert_success
  assert_lists_pid "${pid}"
}

@test "a number that names no running process fails with GK_ERR_NO_PROCESS and matches no command line" {
  # Arrange: a target whose command line holds the PID of a process that has ended.
  local ended_pid=''
  local pid=''

  true &
  ended_pid="$!"
  wait "${ended_pid}"

  start_target pid "${ended_pid}"

  # Act
  run --separate-stderr "${PROGRAM}" -n "${ended_pid}"

  # Assert
  assert_failure "${GK_ERR_NO_PROCESS}"
  assert_stderr_contains "gkill: no process runs with PID ${ended_pid}"
}

@test "a number of more than 7 digits names no process, where arithmetic would wrap it to PID 1" {
  # Arrange: 2^64 + 1 wraps around to 1, the PID of init, in the arithmetic of bash.

  # Act
  run --separate-stderr "${PROGRAM}" -n 18446744073709551617

  # Assert
  assert_failure "${GK_ERR_NO_PROCESS}"
  assert_stderr_contains 'gkill: no process runs with PID 18446744073709551617'
}

# Regression: gkill took the sign for a digit, and the arithmetic of bash failed on it.
@test "a superscript two is a pattern, not a number" {
  # Arrange: a pgrep that finds nothing, and a locale in which [0-9] of a regular expression
  # also matches that sign.
  put_fake exit-status "${FAKE_BIN}/pgrep"

  # Act
  run --separate-stderr env LC_ALL=en_US.UTF-8 "${PROGRAM}" -n $'\xc2\xb2'

  # Assert
  assert_failure "${GK_ERR_NO_PROCESS}"
  assert_stderr_contains $'gkill: no process matches: \xc2\xb2'
}

@test "-t with a leading zero takes its seconds as decimal" {
  # Arrange: 08 is no number in octal, which arithmetic reads after a leading zero.
  local pid=''
  start_target pid zeroed

  # Act
  run "${PROGRAM}" -f -t08 "${pid}"

  # Assert
  assert_success
  assert_process_ended "${pid}"
}

@test "a pattern ends every process whose command line matches it" {
  # Arrange
  local first_pid=''
  local second_pid=''
  start_target first_pid first
  start_target second_pid second

  # Act
  run "${PROGRAM}" -f "${TEST_MARKER}"

  # Assert
  assert_success
  assert_process_ended "${first_pid}"
  assert_process_ended "${second_pid}"
}

@test "a pattern that starts with a dash matches as a pattern" {
  # Arrange: the command line of the process holds the pattern, as one holds --port 5173.
  local pid=''
  start_target pid dashed

  # Act
  run --separate-stderr "${PROGRAM}" -n -- "-${TEST_MARKER#gkill-}-dashed"

  # Assert
  assert_success
  assert_lists_pid "${pid}"
}

@test "a pattern that no process matches fails with GK_ERR_NO_PROCESS" {
  # Arrange: no process of this test runs, and only this test knows its marker.

  # Act
  run "${PROGRAM}" -f "${TEST_MARKER}"

  # Assert: the lines about copies come only where the pattern left a copy out.
  assert_failure "${GK_ERR_NO_PROCESS}"
  assert_output_contains "gkill: no process matches: ${TEST_MARKER}"
  assert_output_lacks 'copies'
}

# endregion Targets

# region Listing and dry run

@test "without -f, gkill lists the targets, ends none and fails with GK_ERR_FORCE_REQUIRED" {
  # Arrange
  local pid=''
  start_target pid listed

  # Act
  run --separate-stderr "${PROGRAM}" "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_FORCE_REQUIRED}"
  assert_lists_pid "${pid}"
  assert_stderr_contains '-f'
  assert_process_running "${pid}"
  assert_target_log listed ready
}

#######################################
# Check that a dry run lists the targets, sends them no signal and succeeds.
#
# Arguments:
#   $@: The options of the run, -n among them.
#######################################
function a_dry_run_lists_the_targets_and_ends_none() {
  # Arrange
  local pid=''
  start_target pid listed

  # Act
  run --separate-stderr "${PROGRAM}" "$@" "${TEST_MARKER}"

  # Assert
  assert_success
  assert_lists_pid "${pid}"
  assert_process_running "${pid}"
  assert_target_log listed ready
}

bats_test_function --description '-n lists the targets, ends none and succeeds' \
  -- a_dry_run_lists_the_targets_and_ends_none -n
bats_test_function --description '-n with -f lists the targets, ends none and succeeds' \
  -- a_dry_run_lists_the_targets_and_ends_none -f -n

# endregion Listing and dry run

# region Self-protection

# The shells hold a marker of their own: the processes of bats that are no parents of gkill,
# such as the tests that run at once, share the command line of a test,
# so a pattern of that line would end them.
@test "a pattern in the command lines of the asking shell and its parents leaves them running" {
  # Arrange: asking-shell runs five levels, and the command line of each holds the marker.

  # Act
  run "${FAKES_DIRECTORY}/asking-shell" 4 "${PROGRAM}" "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_NO_PROCESS}"
  assert_output_contains 'the shell that ran gkill survived'$'\n''level 1 survived'
  assert_output_contains 'level 3 survived'$'\n''level 4 survived'
}

@test "a pattern in the command line of the asking shell leaves its subshells running" {
  # Arrange: asking-pipe reads gkill through functions, which run in copies of it:
  # two levels of a pipe, and process substitutions whose parents are gkill and tee.

  # Act
  run "${FAKES_DIRECTORY}/asking-pipe" "${PROGRAM}" "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_NO_PROCESS}"
  assert_output_contains 'the inner stage survived'
  assert_output_contains 'the outer stage survived'
  assert_output_contains 'the stderr stage survived'
  assert_output_contains 'the tee stage survived'
  assert_output_contains 'gkill: the pattern left out copies of the shell that runs gkill: PID '
}

@test "a pattern leaves the subshells running whose shell became gkill through exec" {
  # Arrange: the files that get the PIDs of the subshell of asking-exec and of its own subshell.
  local -r pid_file="${BATS_TEST_TMPDIR}/${TEST_MARKER}-exec.pid"
  local outer_pid=''
  local inner_pid=''

  # Act
  run "${FAKES_DIRECTORY}/asking-exec" "${PROGRAM}" "${TEST_MARKER}" "${pid_file}"

  # Assert: the PIDs come first, so that teardown ends the subshells where a check fails.
  read_pid_file outer_pid "${pid_file}.outer"
  read_pid_file inner_pid "${pid_file}"
  assert_failure "${GK_ERR_NO_PROCESS}"
  assert_process_running "${outer_pid}"
  assert_process_running "${inner_pid}"
  assert_output_contains "copies of the shell that runs gkill: PID ${outer_pid} ${inner_pid}"
}

@test "a pattern ends a twin of the asking shell that ran through an exec, and its subshell" {
  # Arrange: the files that get the PIDs of the twin of asking-twin and of its subshell.
  local -r pid_file="${BATS_TEST_TMPDIR}/${TEST_MARKER}-twin.pid"
  local twin_pid=''
  local subshell_pid=''

  # Act
  run "${FAKES_DIRECTORY}/asking-twin" "${PROGRAM}" "${TEST_MARKER}" "${pid_file}"

  # Assert: the PIDs come first, so that teardown ends both where a check fails.
  read_pid_file twin_pid "${pid_file}"
  read_pid_file subshell_pid "${pid_file}.subshell"
  assert_success
  assert_output_contains 'the shell that ran gkill survived'
  assert_process_ended "${twin_pid}"
  assert_process_ended "${subshell_pid}"
}

@test "a pattern ends the subshells that a script left behind, which are no part of the asking shell" {
  # Arrange: orphans that forked without an exec, as a subshell of the asking shell did.
  local outer_pid=''
  local inner_pid=''
  start_orphan_subshells outer_pid inner_pid

  # Act
  run "${PROGRAM}" -f "${TEST_MARKER}"

  # Assert
  assert_success
  assert_process_ended "${outer_pid}"
  assert_process_ended "${inner_pid}"
}

@test "a pattern ends a script outside the chain of gkill together with its subshells" {
  # Arrange: a script that the pattern matches, its subshell and the subshell inside that,
  # all with the same command line.
  local script_pid=''
  local outer_pid=''
  local inner_pid=''
  start_subshell_parent script_pid outer_pid inner_pid

  # Act
  run "${PROGRAM}" -f "${TEST_MARKER}"

  # Assert
  assert_success
  assert_process_ended "${script_pid}"
  assert_process_ended "${outer_pid}"
  assert_process_ended "${inner_pid}"
}

@test "sourced, a pattern ends a script that the shell started together with its subshells" {
  # Arrange: the file that gets the PID of the inner subshell of subshell-parent,
  # a child of the shell that is gkill itself, since the shell runs gkill as a function.
  local -r pid_file="${BATS_TEST_TMPDIR}/${TEST_MARKER}-sourced.pid"
  local script_pid=''
  local outer_pid=''
  local inner_pid=''

  # Act: the snippet expands its arguments in its own bash, and waits for the PID of the subshell.
  # shellcheck disable=SC2016
  run --separate-stderr bash -c 'source "$1"
    "$2" "$3" keep </dev/null >/dev/null 2>&1 3>&- &
    printf "%s\n" "$!" >"$3.script"
    while [[ ! -s "$3" ]]; do sleep 0.05; done
    gkill -f "$4"' \
    bash "${PROGRAM}" "${FAKES_DIRECTORY}/subshell-parent" "${pid_file}" "${TEST_MARKER}"

  # Assert: the PIDs come first, so that teardown ends each process where a check fails.
  # The table has its header and the three rows.
  read_pid_file script_pid "${pid_file}.script"
  read_pid_file outer_pid "${pid_file}.outer"
  read_pid_file inner_pid "${pid_file}"
  assert_success
  assert_output_line_count 4
  assert_process_ended "${script_pid}"
  assert_process_ended "${outer_pid}"
  assert_process_ended "${inner_pid}"
}

@test "rows of ps that name each other as parents end the walk, and the process stays a target" {
  # Arrange: a process that the pattern matches, and a ps whose rows of every process
  # give it a parent that names it as its own parent, with flags of a fork without an exec.
  local pid=''
  local rows=''
  start_target pid looped
  printf -v rows '%s 9999999 1 looped\n9999999 %s 1 looped' "${pid}" "${pid}"
  put_fake ps-rows "${FAKE_BIN}/ps"

  # Act
  run env FAKE_PS_ROWS="${rows}" "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_success
  assert_lists_pid "${pid}"
}

@test "a ps that prints no row leaves a match a target" {
  # Arrange: a process that the pattern matches, and a ps that lists no process at all.
  local pid=''
  start_target pid unlisted
  put_fake ps-rows "${FAKE_BIN}/ps"

  # Act
  run env FAKE_PS_ROWS='' "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_success
  assert_lists_pid "${pid}"
}

@test "a match that ended before gkill reads the processes gets a row and no failure" {
  # Arrange: a pgrep that finds a PID above the highest of Linux, which no process has.
  put_fake pgrep-pids "${FAKE_BIN}/pgrep"

  # Act
  run env FAKE_PGREP_PIDS='9999999' "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_success
  assert_lists_pid 9999999
  assert_output_contains '(ended)'
}

@test "a PID ends a subshell of the shell that runs gkill" {
  # Arrange: a FIFO on which the subshell waits without a child.
  local -r fifo="${BATS_TEST_TMPDIR}/subshell.fifo"
  mkfifo -- "${fifo}"

  # Act: the snippet expands its arguments in its own bash, and names its subshell by $!.
  # Its kill keeps the wait from a hang where gkill left the subshell running.
  # shellcheck disable=SC2016
  run bash -c '( read -r _ <>"$2" ) & "$1" -f "$!"; status="$?"; kill "$!" 2>/dev/null; wait; exit "${status}"' \
    bash "${PROGRAM}" "${fifo}"

  # Assert
  assert_success
  assert_output_contains 'TERM'
}

#######################################
# Check that a PID of the chain of gkill fails with GK_ERR_USAGE and lists nothing.
#
# Arguments:
#   1: A snippet for bash -c that runs gkill, as $1, on a PID of its chain.
#######################################
function a_pid_of_the_chain_of_gkill_fails_with_usage() {
  # Arrange: the snippet names the PID in the shell that runs gkill.
  local -r snippet="$1"

  # Act
  run --separate-stderr bash -c "${snippet}" bash "${PROGRAM}"

  # Assert
  assert_failure "${GK_ERR_USAGE}"
  assert_output_line_count 0
  assert_stderr_contains 'is gkill, the shell that runs it, or a parent of that shell'
}

# A command after gkill makes the shell fork it, so $$ names a parent of gkill, not gkill.
# shellcheck disable=SC2016 # The snippet expands in the bash that runs gkill.
bats_test_function \
  --description 'a PID of the chain of gkill fails with GK_ERR_USAGE: the shell that runs it' \
  -- a_pid_of_the_chain_of_gkill_fails_with_usage '"$1" -n "$$"; exit "$?"'
# shellcheck disable=SC2016 # The snippet expands in the bash that runs gkill.
bats_test_function \
  --description 'a PID of the chain of gkill fails with GK_ERR_USAGE: PID 1, a parent of all' \
  -- a_pid_of_the_chain_of_gkill_fails_with_usage '"$1" -n 1'

# endregion Self-protection

# region Usage

@test "--help prints the usage to stdout and succeeds" {
  # Arrange: setup sources gkill.sh, which is all that help needs.

  # Act
  run --separate-stderr "${PROGRAM}" --help

  # Assert
  assert_success
  assert_output_contains 'Usage:'
  assert_stderr_empty
}

@test "-h prints the usage to stdout and succeeds" {
  # Arrange: setup sources gkill.sh, which is all that help needs.

  # Act
  run --separate-stderr "${PROGRAM}" -h

  # Assert
  assert_success
  assert_output_contains 'Usage:'
  assert_stderr_empty
}

@test "--version prints the name and the version of the card" {
  # Arrange: the card of gkill.sh names its version on a line of its own.
  local -r card_pattern=$'\n# Version: ([^\n]+)'
  local card=''
  local version=''

  card="$(<"${PROGRAM}")"

  if [[ ! "${card}" =~ ${card_pattern} ]]; then
    fail_with_report 'the card of gkill.sh names no version'
  fi

  version="${BASH_REMATCH[1]}"

  # Act
  run --separate-stderr "${PROGRAM}" --version

  # Assert
  assert_success
  # The output comes from GK_VERSION, so this also holds the constant to the card.
  if [[ "${output}" != "gkill ${version}" ]]; then
    fail_with_report "expected: gkill ${version}"
  fi
  assert_stderr_empty
}

#######################################
# Check that an option that gkill does not have fails with GK_ERR_USAGE and names it.
#
# Arguments:
#   1: The option, short or long.
#######################################
function an_unknown_option_fails_and_names_it() {
  # Arrange: gkill has no option -z and no option --bogus.

  # Act
  run --separate-stderr "${PROGRAM}" "$1" "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_USAGE}"
  assert_stderr_contains "$1"
}

bats_test_function --description 'an unknown option fails with GK_ERR_USAGE and names it' \
  -- an_unknown_option_fails_and_names_it '-z'
bats_test_function --description 'an unknown long option fails with GK_ERR_USAGE and names it' \
  -- an_unknown_option_fails_and_names_it '--bogus'

#######################################
# Check that -t with a value that is no whole number of seconds fails with GK_ERR_USAGE.
#
# Arguments:
#   1: The value.
#######################################
function a_timeout_that_is_no_whole_number_fails() {
  # Arrange: a locale in which [0-9] of a regular expression also matches a superscript two.
  local -r locale='en_US.UTF-8'

  # Act
  run --separate-stderr env LC_ALL="${locale}" "${PROGRAM}" -t "$1" "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_USAGE}"
}

bats_test_function --description '-t with a word fails with GK_ERR_USAGE' \
  -- a_timeout_that_is_no_whole_number_fails 'abc'
bats_test_function --description '-t with a fraction fails with GK_ERR_USAGE' \
  -- a_timeout_that_is_no_whole_number_fails '1.5'
bats_test_function --description '-t with a superscript two fails with GK_ERR_USAGE' \
  -- a_timeout_that_is_no_whole_number_fails $'\xc2\xb2'
bats_test_function --description '-t with an empty value fails with GK_ERR_USAGE' \
  -- a_timeout_that_is_no_whole_number_fails ''

@test "a bundle of short options acts as each of them" {
  # Arrange
  local pid=''
  start_target pid bundled

  # Act
  run --separate-stderr "${PROGRAM}" -fv "${pid}"

  # Assert
  assert_success
  assert_process_ended "${pid}"
  assert_stderr_contains "gkill: PID ${pid}: TERM sent, ended"
}

#######################################
# Check that -t takes its value, so that the PID after it stays the operand.
#
# Arguments:
#   $@: The options, -t and its value among them.
#######################################
function a_timeout_takes_its_value_and_leaves_the_operand() {
  # Arrange: a dry run, so that a value that became the operand ends nothing.
  local pid=''
  start_target pid timed

  # Act
  run --separate-stderr "${PROGRAM}" "$@" "${pid}"

  # Assert
  assert_success
  assert_output_line_count 2
  assert_lists_pid "${pid}"
}

bats_test_function --description 'the value of -t in its own word leaves the PID the operand' \
  -- a_timeout_takes_its_value_and_leaves_the_operand -n -t7
bats_test_function --description 'the value of -t in the next word leaves the PID the operand' \
  -- a_timeout_takes_its_value_and_leaves_the_operand -n -t 7
bats_test_function --description 'the value of -t at the end of a bundle leaves the PID the operand' \
  -- a_timeout_takes_its_value_and_leaves_the_operand -nt7

@test "a pattern that pgrep cannot read fails with GK_ERR_USAGE" {
  # Arrange: an open bracket is no extended regular expression.

  # Act
  run --separate-stderr "${PROGRAM}" -n '['

  # Assert
  assert_failure "${GK_ERR_USAGE}"
  assert_stderr_contains 'gkill: pgrep cannot read the pattern: ['
}

@test "a word after the PID or the pattern fails with GK_ERR_USAGE" {
  # Arrange: a pattern with a space that lost its quotes, as vite --port 5173.

  # Act
  run --separate-stderr "${PROGRAM}" -n "${TEST_MARKER}" --port 5173

  # Assert
  assert_failure "${GK_ERR_USAGE}"
  assert_stderr_contains 'quote a pattern that holds spaces'
}

@test "a call without a PID or a pattern fails with GK_ERR_USAGE" {
  # Arrange: the call names no PID and no pattern.

  # Act
  run --separate-stderr "${PROGRAM}"

  # Assert
  assert_failure "${GK_ERR_USAGE}"
}

@test "an empty PID or pattern fails with GK_ERR_USAGE" {
  # Arrange: an empty pattern would match every process.

  # Act
  run --separate-stderr "${PROGRAM}" ''

  # Assert
  assert_failure "${GK_ERR_USAGE}"
}

# endregion Usage

# region Output

@test "a listing prints a header and one row for each process: PID, USER and COMMAND" {
  # Arrange
  local first_pid=''
  local second_pid=''
  local user=''
  start_target first_pid first
  start_target second_pid second
  user="$(id -un)"

  # Act
  run --separate-stderr "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_success
  assert_output_line_count 3
  assert_output_line '^PID +USER +COMMAND$'
  assert_output_line "^${first_pid} +${user} +[^ ]"
  assert_output_line "^${second_pid} +${user} +[^ ]"
}

@test "with -f, each row names the signal after which its process was gone" {
  # Arrange
  local obedient_pid=''
  local stubborn_pid=''
  start_target obedient_pid obedient
  start_target stubborn_pid stubborn TERM INT

  # Act
  run --separate-stderr "${PROGRAM}" -f -t1 "${TEST_MARKER}"

  # Assert
  assert_success
  assert_output_line_count 3
  assert_output_line '^PID +RESULT +COMMAND$'
  assert_output_line "^${obedient_pid} +TERM +[^ ]"
  assert_output_line "^${stubborn_pid} +KILL +[^ ]"
}

@test "a long command line keeps its start and its end" {
  # Arrange: the name alone makes the command line longer than the table.
  local pid=''
  local -r name='long-name-of-a-process-that-makes-its-command-line-long'
  local -r whole_line="bash ${FAKES_DIRECTORY}/target-process ${BATS_TEST_TMPDIR}/${TEST_MARKER}-${name}.log"
  start_target pid "${name}"

  # Act
  run --separate-stderr "${PROGRAM}" -n "${pid}"

  # Assert: the first 48 characters, ..., and the last 49, 100 in all.
  assert_success
  assert_output_contains " ${whole_line:0:48}...${whole_line: -49}"
  assert_output_lacks "${whole_line}"
}

@test "-v prints a long command line whole" {
  # Arrange: the name alone makes the command line longer than the table.
  local pid=''
  local -r name='long-name-of-a-process-that-makes-its-command-line-long'
  local -r whole_line="bash ${FAKES_DIRECTORY}/target-process ${BATS_TEST_TMPDIR}/${TEST_MARKER}-${name}.log"
  start_target pid "${name}"

  # Act
  run --separate-stderr "${PROGRAM}" -n -v "${pid}"

  # Assert
  assert_success
  assert_output_contains " ${whole_line}"
}

@test "-v reports each signal on stderr, and stdout keeps the table alone" {
  # Arrange
  local pid=''
  start_target pid stubborn TERM INT

  # Act
  run --separate-stderr "${PROGRAM}" -f -v -t0 "${pid}"

  # Assert
  assert_success
  assert_output_line_count 2
  assert_stderr_contains "gkill: PID ${pid}: TERM sent, still alive"
  assert_stderr_contains "gkill: PID ${pid}: KILL sent, ended"
}

@test "in a pipe, the output holds no escape of the terminal" {
  # Arrange: run hands gkill a pipe as its stdout, where a color is noise.
  local pid=''
  start_target pid obedient

  # Act
  run "${PROGRAM}" -f -v "${pid}"

  # Assert
  assert_success
  assert_output_lacks $'\e'
}

# endregion Output

# region Sourcing

@test "sourced, gkill returns its status and leaves the shell running" {
  # Arrange: a new bash sources gkill.sh, as an rc file of the user does.

  # Act
  run bash -c 'source "$1"; gkill --bogus; printf "the shell goes on after status %d\n" "$?"' \
    bash "${PROGRAM}"

  # Assert
  assert_success
  assert_output_contains "the shell goes on after status ${GK_ERR_USAGE}"
}

@test "sourced and run in a subshell, gkill leaves that subshell out" {
  # Arrange: a pipeline runs the function in a subshell, whose command line holds the marker.

  # Act: the snippet expands its arguments in its own bash.
  # shellcheck disable=SC2016
  run --separate-stderr bash -c 'source "$1"; gkill -n "$2" | cat; exit "${PIPESTATUS[0]}"' \
    bash "${PROGRAM}" "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_NO_PROCESS}"
}

@test "a shell that sources gkill.sh again gets no error" {
  # Arrange: a new bash, as an rc file that the user sources again.

  # Act: the snippet expands its arguments in its own bash.
  # shellcheck disable=SC2016
  run --separate-stderr bash -c 'source "$1"; source "$1"; printf "the shell goes on\n"' \
    bash "${PROGRAM}"

  # Assert
  assert_success
  assert_output_contains 'the shell goes on'
  assert_stderr_empty
}

@test "sourced, gkill runs the real ps, pgrep and kill, past functions of those names" {
  # Arrange: a shell whose functions ps, pgrep and kill do nothing, as a function of the user may,
  # and a process that writes down TERM and INT, which only the real kill sends.
  local pid=''
  local -r shadows='function ps() { return 1; }; function pgrep() { return 1; }; function kill() { return 0; }'
  start_target pid shadowed TERM INT

  # Act
  run bash -c "${shadows}"'; source "$1"; gkill -f -t1 "$2"' bash "${PROGRAM}" "${TEST_MARKER}"

  # Assert
  assert_success
  assert_target_log shadowed ready TERM INT
  assert_process_ended "${pid}"
}

# endregion Sourcing

# region Error model

@test "a process that outlives KILL fails the run with GK_ERR_PARTIAL_FAILURE" {
  # Arrange
  local zombie_pid=''
  start_zombie zombie_pid

  # Act
  run --separate-stderr "${PROGRAM}" -f -t0 "${zombie_pid}"

  # Assert
  assert_failure "${GK_ERR_PARTIAL_FAILURE}"
  assert_stderr_contains "gkill: PID ${zombie_pid} is a zombie"
}

# Regression: gkill ended with an exit of 130, and the loop started its next pass.
@test "Ctrl+C ends gkill and the loop of bash around it" {
  # Arrange: a pgrep during which the user presses Ctrl+C.
  put_fake interrupt-the-group "${FAKE_BIN}/pgrep"

  # Act: setsid keeps the signal away from bats,
  # which may run with INT ignored, where no bash that it starts could trap it.
  run --separate-stderr setsid --wait env --default-signal=INT \
    bash -c 'for pass in 1 2; do "$@"; printf "after pass %s\n" "${pass}"; done' _ \
    "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_failure 130
  assert_output_line_count 0
}

@test "a pgrep that fails itself ends the run with GK_ERR_INTERNAL" {
  # Arrange: a pgrep first on PATH that ends with 3, as pgrep does on a failure of its own.
  put_fake exit-status "${FAKE_BIN}/pgrep"

  # Act
  run --separate-stderr env FAKE_EXIT_STATUS=3 "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_INTERNAL}"
  assert_stderr_contains 'gkill: pgrep failed with status 3'
}

@test "a ps that fails itself ends the run with GK_ERR_INTERNAL, before gkill lists a process" {
  # Arrange: a process that the pattern matches, and a ps first on PATH that ends with 1.
  local pid=''
  start_target pid plain
  put_fake exit-status "${FAKE_BIN}/ps"

  # Act
  run --separate-stderr env FAKE_EXIT_STATUS=1 "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_INTERNAL}"
  assert_output_line_count 0
  assert_stderr_contains 'gkill: ps failed with status 1'
}

@test "a missing pgrep fails with GK_ERR_MISSING_DEPENDENCY" {
  # Arrange: a PATH of one folder, which holds bash and no pgrep.
  local bash_path=''
  bash_path="$(command -v bash)"
  ln -s -- "${bash_path}" "${FAKE_BIN}/bash"

  # Act
  run --separate-stderr env PATH="${FAKE_BIN}" "${PROGRAM}" -n "${TEST_MARKER}"

  # Assert
  assert_failure "${GK_ERR_MISSING_DEPENDENCY}"
  assert_stderr_contains 'pgrep'
}

#######################################
# Check that an exit code keeps the number that scripts and the README know it by.
#
# Arguments:
#   1: The name of the constant.
#   2: Its public number.
#######################################
function an_exit_code_keeps_its_public_number() {
  # Arrange: a new bash sources gkill.sh, which sets the constant.

  # Act
  run bash -c 'source "$1"; printf "%s\n" "${!2}"' bash "${PROGRAM}" "$1"

  # Assert
  assert_success
  if [[ "${output}" != "$2" ]]; then
    fail_with_report "$1 is ${output}, not $2"
  fi
}

bats_test_function --description 'GK_ERR_GENERAL is 1' \
  -- an_exit_code_keeps_its_public_number GK_ERR_GENERAL 1
bats_test_function --description 'GK_ERR_USAGE is 2' \
  -- an_exit_code_keeps_its_public_number GK_ERR_USAGE 2
bats_test_function --description 'GK_ERR_NO_PROCESS is 3' \
  -- an_exit_code_keeps_its_public_number GK_ERR_NO_PROCESS 3
bats_test_function --description 'GK_ERR_PARTIAL_FAILURE is 4' \
  -- an_exit_code_keeps_its_public_number GK_ERR_PARTIAL_FAILURE 4
bats_test_function --description 'GK_ERR_MISSING_DEPENDENCY is 5' \
  -- an_exit_code_keeps_its_public_number GK_ERR_MISSING_DEPENDENCY 5
bats_test_function --description 'GK_ERR_FORCE_REQUIRED is 6' \
  -- an_exit_code_keeps_its_public_number GK_ERR_FORCE_REQUIRED 6
bats_test_function --description 'GK_ERR_INTERNAL is 70' \
  -- an_exit_code_keeps_its_public_number GK_ERR_INTERNAL 70

@test "a failure that no code plans ends with GK_ERR_INTERNAL and names its line" {
  # Arrange: /dev/full fails each write, which gkill does not plan for.

  # Act: the snippet expands its arguments in its own bash.
  # shellcheck disable=SC2016
  run --separate-stderr bash -c '"$1" --help >/dev/full' bash "${PROGRAM}"

  # Assert
  assert_failure "${GK_ERR_INTERNAL}"
  assert_stderr_contains 'gkill: internal error at line '
}

# endregion Error model

### End
