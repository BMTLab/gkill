# shellcheck shell=bash
# shellcheck disable=SC2034 # The tests read the paths, the marker and the folders of the sandbox.

# Give each test of gkill a scratch home, processes for gkill to end,
# a marker that only those processes hold, and assertions on a run.
#
# Every test file sources it under a `# shellcheck source=` line, rather than with `load`,
# so that ShellCheck follows it into gkill.sh and sees what the tests read.
# The processes are children of the test, which bash reaps as soon as they end,
# and teardown ends each one that a test left running.

# region Paths

REPOSITORY_ROOT="$(readlink -f -- "${BASH_SOURCE[0]%/*}/../..")"
readonly REPOSITORY_ROOT
readonly FAKES_DIRECTORY="${REPOSITORY_ROOT}/tests/helpers/fakes"
readonly PROGRAM="${REPOSITORY_ROOT}/gkill.sh"
# How long a helper waits for a stand-in to get ready, in steps of 50 ms: 5 s.
readonly READY_ATTEMPTS=100

# endregion Paths

# region Sandbox

#######################################
# Give the test a home, the folders of XDG, a TMPDIR and a folder of stand-ins of its own,
# a marker for its processes, and an environment that no setting of the user reaches.
#
# Globals:
#   FAKE_HOME: Set to the scratch home, which HOME names too.
#   FAKE_BIN: Set to an empty folder for stand-ins, which comes first on PATH.
#   TEST_MARKER: Set to a word that no process outside this test holds in its command line,
#     so that a pattern of gkill reaches the processes of this test alone.
#   TARGET_PIDS: Set to an empty list of the processes that teardown ends.
#   HOME, XDG_CONFIG_HOME, XDG_CACHE_HOME, XDG_DATA_HOME, XDG_STATE_HOME,
#   XDG_RUNTIME_DIR, TMPDIR, PATH: Exported for the scratch home.
#   Every GIT_*: Unset, so that git finds the repository of a test from its folder.
#   GIT_CONFIG_GLOBAL, GIT_CONFIG_NOSYSTEM: Exported, so that git reads no config.
#   NO_COLOR, LC_*: Unset, so that a setting of the shell of the user changes no output.
#   LANG, TZ: Exported as a UTF-8 locale and UTC.
#######################################
function sandbox_setup() {
  FAKE_HOME="${BATS_TEST_TMPDIR}/home"
  FAKE_BIN="${BATS_TEST_TMPDIR}/bin"
  # $$ tells the tests that run at once apart, and RANDOM the runs of bats.
  TEST_MARKER="gkill-test-$$-${RANDOM}${RANDOM}"
  TARGET_PIDS=()
  export HOME="${FAKE_HOME}"
  # A program that reads a folder of XDG from the environment stays in the home too.
  export XDG_CONFIG_HOME="${FAKE_HOME}/.config"
  export XDG_CACHE_HOME="${FAKE_HOME}/.cache"
  export XDG_DATA_HOME="${FAKE_HOME}/.local/share"
  export XDG_STATE_HOME="${FAKE_HOME}/.local/state"
  # The runtime folder lies outside the home, as /run/user/UID does.
  export XDG_RUNTIME_DIR="${BATS_TEST_TMPDIR}/run"
  export TMPDIR="${BATS_TEST_TMPDIR}"
  export PATH="${FAKE_BIN}:${PATH}"
  # git exports GIT_DIR to the commands of git rebase --exec and of its hooks,
  # and the git of a test would then act on the repository that runs the tests.
  unset "${!GIT_@}"
  # GIT_CONFIG_GLOBAL wins over HOME, where the environment of the user sets it.
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  # The shell of an agent exports NO_COLOR, and a desktop session sets LC_* apart from LANG.
  unset NO_COLOR "${!LC_@}"
  export LANG=C.UTF-8 TZ=UTC

  mkdir -p -- "${FAKE_HOME}" "${FAKE_BIN}"
  # A session has its runtime folder from the start, and only its user may enter it.
  mkdir -m 0700 -- "${XDG_RUNTIME_DIR}"
  set -o nounset
}

#######################################
# Turn nounset off, then end each process and each job that the test left running.
#
# bats 1.14.0 reads BATS_killer_pid, a local of its bats_perform_test,
# in the EXIT trap of a test that failed under BATS_TEST_TIMEOUT:
# under nounset, that trap dies, and bats drops the test from its report.
#
# Globals:
#   TARGET_PIDS: The processes to end.
#######################################
function sandbox_teardown() {
  set +o nounset
  stop_targets
  stop_jobs
}

#######################################
# End each background job of the test, such as the countdown of BATS_TEST_TIMEOUT.
#
# After a failed test, bats 1.14.0 cannot see BATS_killer_pid in its EXIT trap,
# so its countdown runs on to the end of the timeout and holds the output of the test open:
# a run of bats that takes one test at a time waits that long for each failed test.
# stop_targets has ended the processes of the test, so the countdown is the job that is left.
#######################################
function stop_jobs() {
  local jobs_text=''
  local -a job_pids=()
  local job_pid=''

  jobs_text="$(jobs -p)"

  if [[ -n "${jobs_text}" ]]; then
    mapfile -t job_pids <<<"${jobs_text}"
  fi

  # A job that ended since jobs listed it is no failure.
  for job_pid in "${job_pids[@]}"; do
    kill -- "${job_pid}" 2>/dev/null || true
  done
}

#######################################
# Put a stand-in of helpers/fakes at a path, under the name of the program it stands in for.
#
# Arguments:
#   1: The stand-in, such as exit-status.
#   2: Its path, such as ${FAKE_BIN}/pgrep.
#
# Returns:
#   1 when the arguments are wrong.
#######################################
function put_fake() {
  if (($# != 2)); then
    printf 'put_fake: needs a stand-in and a path, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r fake="$1"
  local -r path="$2"

  mkdir -p -- "${path%/*}"
  cp -- "${FAKES_DIRECTORY}/${fake}" "${path}"
}

# endregion Sandbox

# region Program under test

#######################################
# Source gkill.sh for its constants and its function,
# then turn on the options of its guard, so that gkill runs as it does for real.
#######################################
function source_gkill() {
  # shellcheck source=../../gkill.sh
  source "${PROGRAM}"
  set -o nounset -o pipefail
  shopt -s inherit_errexit
}

# endregion Program under test

# region Processes

#######################################
# Start target-process in the background, and wait until its traps are set.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the PID.
#   2: The name of the process, which its log and its command line hold after TEST_MARKER.
#   3...: The signals that it writes down and ignores, such as TERM INT.
#
# Globals:
#   TEST_MARKER, BATS_TEST_TMPDIR: Read for the path of its log.
#   TARGET_PIDS: Extended with its PID, which teardown ends.
#
# Outputs:
#   The PID, to the variable that $1 names.
#
# Returns:
#   1 when the arguments are wrong, or when the process is not ready within 5 s.
#######################################
function start_target() {
  if (($# < 2)); then
    printf 'start_target: needs a variable and a name, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -n _target_pid_ref=$1
  local -r name="$2"
  shift 2
  local -r log="${BATS_TEST_TMPDIR}/${TEST_MARKER}-${name}.log"
  local -i attempt=0

  # A job of a shell without job control starts with INT ignored, which bash cannot trap,
  # so env gives INT its default back. The process closes the descriptors of bats,
  # which would wait for it otherwise.
  env --default-signal=INT "${FAKES_DIRECTORY}/target-process" "${log}" "$@" \
    </dev/null >/dev/null 2>&1 3>&- &
  _target_pid_ref="$!"
  TARGET_PIDS+=("${_target_pid_ref}")

  # The first line of the log, ready, comes once the traps are set.
  while [[ ! -s "${log}" ]]; do
    if ((attempt >= READY_ATTEMPTS)); then
      printf 'start_target: %s is not ready after 5 s\n' "${name}" >&2

      return 1
    fi

    sleep 0.05
    attempt=$((attempt + 1))
  done
}

#######################################
# Start zombie-parent in the background, and wait until its child is a zombie.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the PID of the zombie.
#
# Globals:
#   BATS_TEST_TMPDIR: Read for the file of the PID.
#   TARGET_PIDS: Extended with the PID of the parent, which teardown ends.
#
# Outputs:
#   The PID of the zombie, to the variable that $1 names.
#
# Returns:
#   1 when the argument is missing, or when no zombie is there within 5 s.
#######################################
function start_zombie() {
  if (($# != 1)); then
    printf 'start_zombie: needs a variable, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -n _zombie_pid_ref=$1
  local -r pid_file="${BATS_TEST_TMPDIR}/zombie.pid"
  local state=''
  local -i attempt=0

  "${FAKES_DIRECTORY}/zombie-parent" "${pid_file}" </dev/null >/dev/null 2>&1 3>&- &
  TARGET_PIDS+=("$!")

  while true; do
    if [[ -s "${pid_file}" ]]; then
      _zombie_pid_ref="$(<"${pid_file}")"
      # ps fails for a PID that is gone, and the loop then waits again.
      state="$(ps -o stat= -p "${_zombie_pid_ref}")" || state=''

      if [[ "${state}" == *Z* ]]; then
        return 0
      fi
    fi

    if ((attempt >= READY_ATTEMPTS)); then
      printf 'start_zombie: no zombie after 5 s\n' >&2

      return 1
    fi

    sleep 0.05
    attempt=$((attempt + 1))
  done
}

#######################################
# Wait until a stand-in has written a PID into its file, and take that PID.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the PID.
#   2: The file of the PID.
#
# Globals:
#   TARGET_PIDS: Extended with the PID, which teardown ends.
#
# Outputs:
#   The PID, to the variable that $1 names.
#
# Returns:
#   1 when the arguments are wrong, or when the file holds no PID within 5 s.
#######################################
function read_pid_file() {
  if (($# != 2)); then
    printf 'read_pid_file: needs a variable and a file, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -n _file_pid_ref=$1
  local -r pid_file="$2"
  local -i attempt=0

  while [[ ! -s "${pid_file}" ]]; do
    if ((attempt >= READY_ATTEMPTS)); then
      printf 'read_pid_file: no PID in %s after 5 s\n' "${pid_file}" >&2

      return 1
    fi

    sleep 0.05
    attempt=$((attempt + 1))
  done

  _file_pid_ref="$(<"${pid_file}")"
  TARGET_PIDS+=("${_file_pid_ref}")
}

#######################################
# Run subshell-parent, which ends at once and leaves its subshells behind as orphans.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the PID of the outer subshell.
#   2: The name of a variable of the caller, which gets the PID of the subshell inside it.
#
# Globals:
#   TEST_MARKER, BATS_TEST_TMPDIR: Read for the file of the PID,
#     whose path the command lines of the subshells hold.
#   TARGET_PIDS: Extended with both PIDs, which teardown ends.
#
# Outputs:
#   The PIDs, to the variables that $1 and $2 name.
#
# Returns:
#   1 when the arguments are wrong, or when the subshells are not there within 5 s.
#######################################
function start_orphan_subshells() {
  if (($# != 2)); then
    printf 'start_orphan_subshells: needs two variables, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r pid_file="${BATS_TEST_TMPDIR}/${TEST_MARKER}-orphan.pid"

  # The script ends at once, so its subshells are orphans as soon as the call returns.
  "${FAKES_DIRECTORY}/subshell-parent" "${pid_file}" leave </dev/null >/dev/null 2>&1 3>&-
  read_pid_file "$1" "${pid_file}.outer"
  read_pid_file "$2" "${pid_file}"
}

#######################################
# Start subshell-parent in the background, which keeps its subshells and waits for them.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the PID of the script.
#   2: The name of a variable of the caller, which gets the PID of its subshell.
#   3: The name of a variable of the caller, which gets the PID of the subshell inside that.
#
# Globals:
#   TEST_MARKER, BATS_TEST_TMPDIR: Read for the file of the PID,
#     whose path the command lines of the script and of its subshells hold.
#   TARGET_PIDS: Extended with the three PIDs, which teardown ends.
#
# Outputs:
#   The PIDs, to the variables that $1, $2 and $3 name.
#
# Returns:
#   1 when the arguments are wrong, or when the subshells are not there within 5 s.
#######################################
function start_subshell_parent() {
  if (($# != 3)); then
    printf 'start_subshell_parent: needs three variables, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -n _script_pid_ref=$1
  local -r pid_file="${BATS_TEST_TMPDIR}/${TEST_MARKER}-kept.pid"

  "${FAKES_DIRECTORY}/subshell-parent" "${pid_file}" keep </dev/null >/dev/null 2>&1 3>&- &
  _script_pid_ref="$!"
  TARGET_PIDS+=("${_script_pid_ref}")
  read_pid_file "$2" "${pid_file}.outer"
  read_pid_file "$3" "${pid_file}"
}

#######################################
# End each process that a test started and left running, and reap it.
#
# Globals:
#   TARGET_PIDS: The processes to end.
#######################################
function stop_targets() {
  local pid=''

  for pid in "${TARGET_PIDS[@]}"; do
    # A process that gkill ended already makes kill and wait fail, which is fine.
    kill -KILL "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
  done
}

# endregion Processes

# region Assertions

#######################################
# Assert that the last run succeeded.
#
# Globals:
#   status: The status of the last run.
#######################################
function assert_success() {
  if ((status != 0)); then
    fail_with_report "expected success, got status ${status}"
  fi
}

#######################################
# Assert that the last run failed with a given status.
#
# Arguments:
#   1: The status, such as ${GK_ERR_USAGE}.
#
# Globals:
#   status: The status of the last run.
#######################################
function assert_failure() {
  if (($# != 1)); then
    printf 'assert_failure: needs a status, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -ir expected="$1"

  if ((status != expected)); then
    fail_with_report "expected status ${expected}, got ${status}"
  fi
}

#######################################
# Assert that the output of the last run contains a fragment.
#
# Arguments:
#   1: The fragment, which may span lines.
#
# Globals:
#   output: The output of the last run.
#######################################
function assert_output_contains() {
  if (($# != 1)); then
    printf 'assert_output_contains: needs a fragment, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r fragment="$1"

  if [[ "${output}" != *"${fragment}"* ]]; then
    fail_with_report "output lacks: ${fragment}"
  fi
}

#######################################
# Assert that the output of the last run does not contain a fragment.
#
# Arguments:
#   1: The fragment, which may span lines.
#
# Globals:
#   output: The output of the last run.
#######################################
function assert_output_lacks() {
  if (($# != 1)); then
    printf 'assert_output_lacks: needs a fragment, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r fragment="$1"

  if [[ "${output}" == *"${fragment}"* ]]; then
    fail_with_report "output holds: ${fragment}"
  fi
}

#######################################
# Assert that the stderr of the last run, under run --separate-stderr, contains a fragment.
#
# Arguments:
#   1: The fragment, which may span lines.
#
# Globals:
#   stderr: The stderr of the last run.
#######################################
function assert_stderr_contains() {
  if (($# != 1)); then
    printf 'assert_stderr_contains: needs a fragment, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r fragment="$1"

  if [[ "${stderr}" != *"${fragment}"* ]]; then
    fail_with_report "stderr lacks: ${fragment}"
  fi
}

#######################################
# Assert that the last run, under run --separate-stderr, wrote nothing to stderr.
#
# Globals:
#   stderr: The stderr of the last run.
#######################################
function assert_stderr_empty() {
  if [[ -n "${stderr}" ]]; then
    fail_with_report "stderr holds: ${stderr}"
  fi
}

#######################################
# Assert that a line of the output of the last run matches an extended regular expression.
#
# Arguments:
#   1: The expression, which each line meets alone.
#
# Globals:
#   output: The output of the last run.
#######################################
function assert_output_line() {
  if (($# != 1)); then
    printf 'assert_output_line: needs an expression, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r line_pattern="$1"
  local -a output_lines=()
  local line=''

  mapfile -t output_lines <<<"${output}"

  for line in "${output_lines[@]}"; do
    if [[ "${line}" =~ ${line_pattern} ]]; then
      return 0
    fi
  done

  fail_with_report "no line matches: ${line_pattern}"
}

#######################################
# Assert that the output of the last run has a number of lines.
#
# Arguments:
#   1: The number of lines.
#
# Globals:
#   output: The output of the last run.
#######################################
function assert_output_line_count() {
  if (($# != 1)) || [[ ! "$1" =~ ^[[:digit:]]+$ ]]; then
    printf 'assert_output_line_count: needs a number, not: %s\n' "$*" >&2

    return 1
  fi

  local -ir expected="10#$1"
  local -a output_lines=()

  # An empty output has no line, where mapfile would read one empty line.
  if [[ -n "${output}" ]]; then
    mapfile -t output_lines <<<"${output}"
  fi

  if ((${#output_lines[@]} != expected)); then
    fail_with_report "expected ${expected} lines, got ${#output_lines[@]}"
  fi
}

#######################################
# Assert that a line of the output of the last run starts with a PID,
# as a row of the table of targets does.
#
# Arguments:
#   1: The PID.
#
# Globals:
#   output: The output of the last run.
#######################################
function assert_lists_pid() {
  if (($# != 1)) || [[ ! "$1" =~ ^[[:digit:]]+$ ]]; then
    printf 'assert_lists_pid: needs a PID, not: %s\n' "$*" >&2

    return 1
  fi

  # A row starts the output or follows a newline, with spaces before the PID.
  local -r row_pattern=$'(^|\n) *'"$1 "

  if [[ ! "${output}" =~ ${row_pattern} ]]; then
    fail_with_report "no row of PID $1"
  fi
}

#######################################
# Assert that a process runs, and is no zombie.
#
# Arguments:
#   1: The PID.
#######################################
function assert_process_running() {
  if (($# != 1)) || [[ ! "$1" =~ ^[[:digit:]]+$ ]]; then
    printf 'assert_process_running: needs a PID, not: %s\n' "$*" >&2

    return 1
  fi

  local state=''

  if ! state="$(ps -o stat= -p "$1")"; then
    fail_with_report "PID $1 has ended"
  fi

  if [[ "${state}" == *Z* ]]; then
    fail_with_report "PID $1 is a zombie"
  fi
}

#######################################
# Assert that a process has ended: it is gone, or a zombie that bash has not reaped yet.
#
# Arguments:
#   1: The PID.
#######################################
function assert_process_ended() {
  if (($# != 1)) || [[ ! "$1" =~ ^[[:digit:]]+$ ]]; then
    printf 'assert_process_ended: needs a PID, not: %s\n' "$*" >&2

    return 1
  fi

  local state=''

  # ps fails for a PID that is gone.
  state="$(ps -o stat= -p "$1")" || return 0

  if [[ "${state}" != *Z* ]]; then
    fail_with_report "PID $1 still runs"
  fi
}

#######################################
# Assert that the log of a target-process holds these lines, and no other.
#
# Arguments:
#   1: The name of the process, as start_target got it.
#   2...: The lines, such as ready TERM INT.
#
# Globals:
#   TEST_MARKER, BATS_TEST_TMPDIR: Read for the path of the log.
#######################################
function assert_target_log() {
  if (($# < 2)); then
    printf 'assert_target_log: needs a name and the lines, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r log="${BATS_TEST_TMPDIR}/${TEST_MARKER}-$1.log"
  shift
  local expected=''
  local actual=''

  printf -v expected '%s\n' "$@"
  # read ends at the end of the file with status 1, and keeps every newline.
  IFS= read -r -d '' actual <"${log}" || true

  if [[ "${actual}" != "${expected}" ]]; then
    fail_with_report "the log of the target holds:"$'\n'"${actual}"
  fi
}

#######################################
# Read the time between two signals that a target-process wrote down.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the microseconds.
#   2: The name of the process, as start_target got it.
#   3: The first signal, such as TERM.
#   4: The second signal, such as INT.
#
# Globals:
#   TEST_MARKER, BATS_TEST_TMPDIR: Read for the path of the times.
#
# Outputs:
#   The microseconds from the first signal to the second, to the variable that $1 names.
#
# Returns:
#   1 when the arguments are wrong, or when the process wrote no time of a signal.
#######################################
function target_signal_gap() {
  if (($# != 4)); then
    printf 'target_signal_gap: needs a variable, a name and two signals, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -n _gap_ref=$1
  local -r times="${BATS_TEST_TMPDIR}/${TEST_MARKER}-$2.log.times"
  local -r first_signal="$3"
  local -r second_signal="$4"
  local signal=''
  local time=''
  local first_time=''
  local second_time=''

  while read -r signal time; do
    if [[ "${signal}" == "${first_signal}" && -z "${first_time}" ]]; then
      first_time="${time}"
    fi

    if [[ "${signal}" == "${second_signal}" && -z "${second_time}" ]]; then
      second_time="${time}"
    fi
  done <"${times}"

  if [[ ! "${first_time}" =~ ^[[:digit:]]+$ || ! "${second_time}" =~ ^[[:digit:]]+$ ]]; then
    printf 'target_signal_gap: %s wrote no time of %s and %s\n' "$2" "${first_signal}" "${second_signal}" >&2

    return 1
  fi

  _gap_ref=$((10#${second_time} - 10#${first_time}))
}

#######################################
# Report a failed assertion with the whole run, and fail the test.
#
# Arguments:
#   1: What went wrong.
#
# Globals:
#   status, output: The status and the output of the last run.
#
# Outputs:
#   The report to stderr, which bats shows for a failed test.
#
# Returns:
#   1, always.
#######################################
function fail_with_report() {
  if (($# != 1)); then
    printf 'fail_with_report: needs a message, not %d arguments\n' "$#" >&2

    return 1
  fi

  local -r message="$1"

  {
    printf -- '-- %s --\n' "${message}"
    printf 'status: %s\n' "${status:-}"
    printf 'output:\n%s\n' "${output:-}"
    printf 'stderr:\n%s\n' "${stderr:-}"
    printf -- '--\n'
  } >&2

  return 1
}

# endregion Assertions
