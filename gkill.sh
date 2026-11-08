#!/usr/bin/env bash

# End processes by PID or by a pattern of their command line, with TERM, then INT, then KILL.
#
# Usage: gkill [-f] [-n] [-v] [-t SECONDS] [--] PID|PATTERN, or gkill --help;
#   a shell may also source this file for the function gkill.
# Effects: with -f, sends TERM, INT and KILL to each process that matches,
#   apart from gkill itself and its parents, and waits for each to end;
#   it needs root only for the processes of other users, and no network.
#   Without -f, or with -n, it lists the processes and sends no signal.
# Dependencies: pgrep and ps, of procps.
# Settings: NO_COLOR, unset by default, which turns the colors off on a terminal too.
# Exit codes:
#   0 success,
#   1 GK_ERR_GENERAL,
#   2 GK_ERR_USAGE,
#   3 GK_ERR_NO_PROCESS,
#   4 GK_ERR_PARTIAL_FAILURE,
#   5 GK_ERR_MISSING_DEPENDENCY,
#   6 GK_ERR_FORCE_REQUIRED,
#   70 GK_ERR_INTERNAL.
# See: gkill --help, README.md, tests/gkill.bats.
#
# How it works:
#   A PID that runs names that process alone. Any other value is an extended
#   regular expression, which pgrep -f matches against whole command lines:
#   of the processes of the user, or of every user under root.
#   gkill leaves out itself and each of its parents up to PID 1,
#   so a pattern that the shell which runs it holds ends no part of that shell.
#   After a signal, it checks every half second, up to -t seconds,
#   whether the process is gone, before it sends the next one.
#   A process that a script started with & ignores INT, so TERM and KILL end it.
#   stdout gets a table, PID first, and stderr each failure, so an agent reads both short.
#
# Version: 1.0.0

# region Constants

# The exit codes are public, so each keeps its number.
# A shell that sources this file again keeps the values that it has, which are readonly.
: "${GK_ERR_GENERAL:=1}"
: "${GK_ERR_USAGE:=2}"
: "${GK_ERR_NO_PROCESS:=3}"
: "${GK_ERR_PARTIAL_FAILURE:=4}"
: "${GK_ERR_MISSING_DEPENDENCY:=5}"
: "${GK_ERR_FORCE_REQUIRED:=6}"
# A bug: 70, as bash.md gives it to a tool whose codes are public.
: "${GK_ERR_INTERNAL:=70}"
readonly GK_ERR_GENERAL GK_ERR_USAGE GK_ERR_NO_PROCESS GK_ERR_PARTIAL_FAILURE \
  GK_ERR_MISSING_DEPENDENCY GK_ERR_FORCE_REQUIRED GK_ERR_INTERNAL

# A COMMAND of the table keeps 100 characters at most: its start, ... and its end,
# so that a long command line, as one of Java, costs an agent few tokens.
: "${__GK_COMMAND_WIDTH:=100}"
: "${__GK_COMMAND_HEAD_WIDTH:=48}"
: "${__GK_COMMAND_TAIL_WIDTH:=49}"
# The step of each wait for a process to end, in seconds.
: "${__GK_CHECK_INTERVAL_SECONDS:=0.5}"
readonly __GK_COMMAND_WIDTH __GK_COMMAND_HEAD_WIDTH __GK_COMMAND_TAIL_WIDTH \
  __GK_CHECK_INTERVAL_SECONDS

# endregion Constants

# region Usage

#######################################
# Print the usage.
#
# Outputs:
#   The usage, to stdout.
#######################################
function __gk_usage() {
  command cat <<'EOF'
Usage: gkill [-f] [-n] [-v] [-t SECONDS] [--] PID|PATTERN

End processes with TERM, then INT, then KILL.
Without -f, gkill only lists the processes that match.

Options:
  -f          End the processes that match.
  -n          List them and end none, even with -f.
  -v          Report each signal on stderr, and print whole command lines.
  -t SECONDS  Wait up to this long after TERM and after INT (default: 5).
  -h, --help  Print this help.

PID or PATTERN:
  A PID that runs names that process. Anything else is an extended regular
  expression, which pgrep -f matches against whole command lines, so quote it,
  as 'vite --port 5173': a word after it is an error.
  'ge*' means g and any number of e; 'ge.*' means ge and anything after it.
  gkill never ends itself, the shell that runs it, or the parents of that shell.
  Without root, it sees only your own processes.

Output:
  stdout: a table with a row for each process, PID first. Its columns are
  PID, USER and COMMAND; under -f, they are PID, RESULT and COMMAND.
  RESULT is TERM, INT or KILL, the signal that ended the process;
  gone, for one that ended before a signal; or alive.
  A COMMAND over 100 characters keeps its start and its end, with ... between,
  unless -v is given.
  stderr: what went wrong, and what to do next.

Settings:
  NO_COLOR  Any value turns off the colors that a terminal gets.

Exit codes:
  0   success: the processes ended, or -n listed them
  1   GK_ERR_GENERAL: no longer returned; a bug ends with 70
  2   GK_ERR_USAGE: a wrong option, timeout or pattern, or a missing or empty PID
      or pattern
  3   GK_ERR_NO_PROCESS: no process matches
  4   GK_ERR_PARTIAL_FAILURE: a process is still alive after KILL
  5   GK_ERR_MISSING_DEPENDENCY: pgrep is missing
  6   GK_ERR_FORCE_REQUIRED: processes match, and none ended without -f
  70  GK_ERR_INTERNAL: a bug in gkill, whose message names the line,
      or a failure of pgrep itself
EOF
}

# endregion Usage

# region Error model

#######################################
# Print a message to stderr and return its code.
#
# Arguments:
#   1: The exit code.
#   2...: The lines of the message.
#
# Outputs:
#   Each line of the message, after the name of the tool, to stderr.
#
# Returns:
#   The code in $1.
#######################################
function __gk_fail() {
  local -ir code="$1"
  shift

  printf 'gkill: %s\n' "$@" >&2

  return "${code}"
}

#######################################
# End a run that failed where no code planned it: the ERR trap calls it.
# It passes on unchanged the code that gkill returns, the 141 of a closed pipe,
# and a code of this tool that a helper has reported.
#
# Arguments:
#   1: The status of the failed command.
#   2: Its line.
#   3: The command.
#
# Outputs:
#   The report of a bug, with its line and command, to stderr.
#
# Returns:
#   Never: it exits with the code it passes on, or with GK_ERR_INTERNAL.
#######################################
function __gk_internal_error() {
  # A code of this tool that a helper has reported comes up through the return
  # of a fail helper, or out of a $(...), whose own trap has dealt with it.
  local -r return_pattern='^return( |$)'
  local -r substitution_assignment_pattern='^[[:alpha:]_][[:alnum:]_]*="?[$][(]'
  local -i is_code_of_tool=0

  # In the guard, FUNCNAME holds only this function and the top level:
  # the command that failed there is gkill, which returned its code.
  if ((${#FUNCNAME[@]} == 2 || $1 == 141)); then
    exit "$1"
  fi

  # The codes are public and no tens, so each one stands here by name.
  if (($1 == GK_ERR_USAGE || $1 == GK_ERR_NO_PROCESS || $1 == GK_ERR_PARTIAL_FAILURE)) \
    || (($1 == GK_ERR_MISSING_DEPENDENCY || $1 == GK_ERR_FORCE_REQUIRED || $1 == GK_ERR_INTERNAL)); then
    is_code_of_tool=1
  fi

  # A program may return such a number too, so only the command tells it from a bug.
  if ((is_code_of_tool)) \
    && [[ "$3" =~ ${return_pattern} || "$3" =~ ${substitution_assignment_pattern} ]]; then
    exit "$1"
  fi

  # A command with a heredoc spans many lines, and its first line names it.
  printf 'gkill: internal error at line %s (status %s): %s\n' "$2" "$1" "${3%%$'\n'*}" >&2

  exit "${GK_ERR_INTERNAL}"
}

# endregion Error model

# region Output

#######################################
# Tell whether the table should be colored.
#
# Colors go to a terminal only, and NO_COLOR (https://no-color.org)
# turns them off, so that a pipe, a file or an agent gets plain text.
#
# Globals:
#   NO_COLOR (read).
#
# Returns:
#   0 to use colors; 1 otherwise.
#######################################
function __gk_should_color() {
  [[ -z "${NO_COLOR:-}" && -t 1 ]]
}

#######################################
# Cut a command line to the width of the table:
# its start and its end stay, with ... between them.
#
# The end of a command line often tells two processes apart,
# as the script that node runs or the port of a server does.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the line.
#   2: The command line.
#   3: 1 to keep the whole line, 0 to cut it.
#
# Outputs:
#   The line, to the variable that $1 names.
#######################################
function __gk_cut_command_line() {
  local -n _cut_line_ref=$1
  local -r whole_line="$2"
  local -ir is_whole="$3"

  if ((is_whole || ${#whole_line} <= __GK_COMMAND_WIDTH)); then
    _cut_line_ref="${whole_line}"

    return 0
  fi

  _cut_line_ref="${whole_line:0:__GK_COMMAND_HEAD_WIDTH}...${whole_line: -__GK_COMMAND_TAIL_WIDTH}"
}

#######################################
# Print the table of the processes that match: PID, USER and COMMAND.
#
# Arguments:
#   1: The name of the map of users by PID.
#   2: The name of the map of command lines by PID.
#   3: 1 to print whole command lines, 0 to cut them.
#   4...: The PIDs.
#
# Outputs:
#   The table, a header and a row for each PID, to stdout.
#######################################
function __gk_print_targets() {
  local -n _listed_users_ref=$1
  local -n _listed_command_lines_ref=$2
  local -ir is_whole="$3"
  shift 3
  local pid=''
  local command_line=''

  printf '%-8s %-10s %s\n' 'PID' 'USER' 'COMMAND'

  # A process that ended after pgrep found it has no line of ps.
  for pid in "$@"; do
    __gk_cut_command_line command_line "${_listed_command_lines_ref["${pid}"]:-(ended)}" "${is_whole}"
    printf '%-8s %-10s %s\n' "${pid}" "${_listed_users_ref["${pid}"]:--}" "${command_line}"
  done
}

#######################################
# Report a step of a process on stderr, when -v asks for it.
#
# Arguments:
#   1: 1 to report, 0 not to.
#   2: The PID.
#   3: What happened, such as "TERM sent, ended".
#
# Outputs:
#   With $1, the step, after the name of the tool and the PID, to stderr.
#######################################
function __gk_report_step() {
  if (($1)); then
    printf 'gkill: PID %s: %s\n' "$2" "$3" >&2
  fi
}

#######################################
# Say on stderr why a process outlived KILL, and what to do next: it is a zombie,
# the user may not signal it, or its state ends no signal, as D does.
#
# Arguments:
#   1: The PID.
#   2: Its state and its parent, as ps -o stat=,ppid= prints them.
#
# Outputs:
#   The reason, after the name of the tool and the PID, to stderr.
#######################################
function __gk_report_alive() {
  local -r pid="$1"
  local state=''
  local parent_pid=''

  read -r state parent_pid <<<"$2"

  if [[ "${state}" == Z* ]]; then
    printf 'gkill: PID %s is a zombie, which its parent, PID %s, has not reaped: end the parent to free it\n' \
      "${pid}" "${parent_pid}" >&2

    return 0
  fi

  # kill -0 sends no signal, and fails where the user may not signal the process.
  if ! builtin kill -0 "${pid}" 2>/dev/null; then
    printf 'gkill: PID %s is still alive: you may not signal it, so end it with gkill under sudo\n' \
      "${pid}" >&2

    return 0
  fi

  printf 'gkill: PID %s is still alive after KILL, in state %s: run gkill on it again later\n' \
    "${pid}" "${state}" >&2
}

# endregion Output

# region Processes

#######################################
# Tell whether ps lists a process: one that runs, or a zombie that its parent has not reaped.
#
# Uses `ps -p` to avoid confusion between "no permission" and
# "no such process" that can occur with `kill -0`.
#
# Arguments:
#   1: PID to check.
#
# Returns:
#   0: ps lists the process.
#   1: ps does not list it.
#######################################
function __gk_is_process_listed() {
  local -ir pid_to_check="$1"

  if command ps -p "${pid_to_check}" >/dev/null 2>&1; then
    return 0
  fi

  return 1
}

#######################################
# Collect ancestor PIDs for the current process.
#
# The resulting array includes:
#   - The PID of the process that runs gkill (BASHPID).
#   - All parents up to (and including) PID 1, when available.
#
# Arguments:
#   1: Output nameref array (_ancestor_pids_ref).
#######################################
function __gk_collect_ancestor_pids() {
  local -n _ancestor_pids_ref=$1

  _ancestor_pids_ref=()

  # BASHPID names the process that runs gkill, also a subshell of a sourced gkill
  # in a pipeline, where $$ names the shell that sourced it.
  local current_pid="${BASHPID}"
  local parent_pid=''

  # Walk up the PPID chain until we reach PID 1 or an unknown parent.
  while [[ -n "${current_pid}" ]]; do
    _ancestor_pids_ref+=("${current_pid}")

    if ! parent_pid="$(command ps -o ppid= -p "${current_pid}" 2>/dev/null)"; then
      break
    fi

    # Strip whitespace from ps output
    parent_pid="${parent_pid//[[:space:]]/}"

    # Stop if parent is empty or self
    if [[ -z "${parent_pid}" || "${parent_pid}" == "${current_pid}" ]]; then
      break
    fi

    if [[ "${parent_pid}" == 1 ]]; then
      _ancestor_pids_ref+=("1")
      break
    fi

    current_pid="${parent_pid}"
  done

  return 0
}

#######################################
# Build pgrep flags taking into account current privileges.
#
# Arguments:
#   1: Output nameref array (_pgrep_flags_ref).
#######################################
function __gk_build_pgrep_flags() {
  local -n _pgrep_flags_ref=$1

  _pgrep_flags_ref=('-f') # Match full command line

  # If NOT root, restrict search to current user's UID
  if ((EUID != 0)); then
    _pgrep_flags_ref+=('-u' "${EUID}")
  fi
}

#######################################
# Determine whether PID should be skipped as part of
# the current invocation ancestor chain (self, sudo, shells, etc.).
#
# Arguments:
#   1: PID to check.
#   2...: The PIDs of gkill and its parents.
#
# Returns:
#   0: PID belongs to ancestor chain (should be skipped).
#   1: PID is not an ancestor (can be processed).
#######################################
function __gk_should_skip_pid() {
  local -r candidate_pid="$1"
  shift

  local ancestor_pid

  for ancestor_pid in "$@"; do
    # ps and pgrep print each PID in one decimal form, so equal text is the same PID,
    # where (( )) would read a PID from outside with a leading zero as octal.
    if [[ "${candidate_pid}" == "${ancestor_pid}" ]]; then
      return 0
    fi
  done

  return 1
}

#######################################
# Resolve input query to an array of unique PIDs.
#
# Handles explicit PIDs and name patterns via pgrep.
# Excludes the current script's PID and all of its ancestors
# (sudo, parent shells, etc.) to prevent killing its own invocation.
#
# Scope logic:
#   If running as root ($EUID 0), searches all processes.
#   If running as user, adds '-u $EUID' to pgrep
#   to search only owned processes.
#
# Arguments:
#   1: Query string (PID or Name).
#   2: Output nameref array for PIDs (_resolved_pids_ref), empty where none matches.
#
# Returns:
#   0, GK_ERR_USAGE where pgrep cannot read the pattern,
#   or GK_ERR_INTERNAL where pgrep fails otherwise.
#######################################
function __gk_resolve_pids() {
  local -r search_query_string="$1"
  local -n _resolved_pids_ref=$2

  _resolved_pids_ref=()

  # Guard against empty pattern matching everything
  if [[ -z "${search_query_string}" ]]; then
    return 0
  fi

  # Precompute ancestor PIDs so we never target our own invocation chain.
  local -a ancestor_pids_array=()
  __gk_collect_ancestor_pids ancestor_pids_array

  # 1. Check if input is a valid integer (PID)
  # Note: If a user provides a specific PID of a root process,
  # we still attempt to add it here.
  # The 'kill' command later will handle the "Permission denied" error.
  # This is standard behavior.
  if [[ "${search_query_string}" =~ ^[0-9]+$ ]]; then
    # A leading zero makes a number octal in arithmetic, so 10# reads 010 as PID 10, not 8.
    local -r query_pid="$((10#${search_query_string}))"

    # Verify it actually exists
    if __gk_is_process_listed "${query_pid}"; then
      _resolved_pids_ref+=("${query_pid}")

      return 0
    fi
  fi

  # 2. Use pgrep to find by name/pattern (Extended Regex)
  # We verify pgrep availability in gkill main function.
  local -a pgrep_flags=()
  __gk_build_pgrep_flags pgrep_flags

  local raw_pgrep_output
  local -i pgrep_status=0

  # pgrep runs in the subshell of $(...), whose command line is that of gkill, the pattern too.
  # The ERR trap of the guard keeps that subshell beside pgrep, which then matches it,
  # so the subshell names itself on the first line, and the loop leaves it out with the parents.
  # -- ends the options of pgrep, so a pattern such as --port 5173 is no option of its own.
  raw_pgrep_output="$(printf '%s\n' "${BASHPID}" && command pgrep "${pgrep_flags[@]}" -- "${search_query_string}")" \
    || pgrep_status=$?

  # pgrep ends with 1 where no process matches, with 2 where it cannot read the pattern,
  # and with 3 where it fails itself.
  if ((pgrep_status == 1)); then
    return 0
  fi

  if ((pgrep_status == 2)); then
    __gk_fail "${GK_ERR_USAGE}" "pgrep cannot read the pattern: ${search_query_string}" \
      'put a backslash before a special character, as \[ for [' || return
  fi

  if ((pgrep_status != 0)); then
    __gk_fail "${GK_ERR_INTERNAL}" "pgrep failed with status ${pgrep_status}" \
      'pgrep may say why above: fix that, then run gkill again' || return
  fi

  local current_pid_item

  ancestor_pids_array+=("${raw_pgrep_output%%$'\n'*}")

  # Split by newlines
  while IFS= read -r current_pid_item; do
    # Skip self / ancestor processes (sudo, shells, etc.)
    if __gk_should_skip_pid "${current_pid_item}" "${ancestor_pids_array[@]}"; then
      continue
    fi

    _resolved_pids_ref+=("${current_pid_item}")
  done <<<"${raw_pgrep_output}"
}

#######################################
# Read the user and the command line of each process, with one ps.
#
# Arguments:
#   1: The name of a map of the caller, which gets the user by PID.
#   2: The name of a map of the caller, which gets the command line by PID.
#   3...: The PIDs.
#
# Outputs:
#   The users and the command lines, to the maps that $1 and $2 name;
#   a process that ended after pgrep found it gets no key.
#######################################
function __gk_read_processes() {
  local -n _read_users_ref=$1
  local -n _read_command_lines_ref=$2
  shift 2
  local pid_list=''
  local ps_output=''
  local pid=''
  local user=''
  local command_line=''

  printf -v pid_list '%s,' "$@"

  # ps fails when none of the processes runs any more, which leaves both maps empty;
  # -ww keeps each command line whole, and user:32 each name of a user.
  if ! ps_output="$(command ps -ww -o pid=,user:32=,args= -p "${pid_list%,}" 2>/dev/null)"; then
    return 0
  fi

  while read -r pid user command_line; do
    _read_users_ref["${pid}"]="${user}"
    _read_command_lines_ref["${pid}"]="${command_line}"
  done <<<"${ps_output}"
}

# endregion Processes

# region Signals

#######################################
# Wait until ps no longer lists a process, or until the time is up.
#
# Arguments:
#   1: The PID.
#   2: How many steps of __GK_CHECK_INTERVAL_SECONDS to wait at most.
#
# Returns:
#   0 once the process is gone, 1 when it is still there after the last step.
#######################################
function __gk_wait_until_gone() {
  local -r pid="$1"
  local -ir step_limit="$2"
  local -i step_count=0

  while __gk_is_process_listed "${pid}"; do
    if ((step_count >= step_limit)); then
      return 1
    fi

    command sleep "${__GK_CHECK_INTERVAL_SECONDS}"
    step_count=$((step_count + 1))
  done
}

#######################################
# Send a signal to a process, then wait until it is gone, or until the time is up.
#
# Arguments:
#   1: The PID.
#   2: The signal: TERM, INT or KILL.
#   3: How many steps of __GK_CHECK_INTERVAL_SECONDS to wait at most.
#   4: 1 to report the step on stderr, 0 not to.
#
# Outputs:
#   With $4, what the signal did, to stderr.
#
# Returns:
#   0 once the process is gone, 1 while it is still there.
#######################################
function __gk_signal_and_wait() {
  local -r pid="$1"
  local -r signal="$2"
  local -ir step_limit="$3"
  local -ir is_verbose="$4"

  # kill fails for a process that has just ended, and for one that the user may not signal.
  if ! builtin kill "-${signal}" "${pid}" 2>/dev/null; then
    if __gk_is_process_listed "${pid}"; then
      __gk_report_step "${is_verbose}" "${pid}" "${signal} failed: no permission"

      return 1
    fi

    __gk_report_step "${is_verbose}" "${pid}" "ended before ${signal}"

    return 0
  fi

  if __gk_wait_until_gone "${pid}" "${step_limit}"; then
    __gk_report_step "${is_verbose}" "${pid}" "${signal} sent, ended"

    return 0
  fi

  __gk_report_step "${is_verbose}" "${pid}" "${signal} sent, still alive"

  return 1
}

#######################################
# End a process with TERM, then INT, then KILL, each only while it is still alive.
#
# Arguments:
#   1: The name of a variable of the caller, which gets the result:
#      TERM, INT or KILL, the signal after which the process was gone;
#      gone, for a process that ended before a signal; or alive.
#   2: The PID.
#   3: The seconds to wait after TERM and after INT.
#   4: 1 to report each signal on stderr, 0 not to.
#
# Outputs:
#   The result, to the variable that $1 names; with $4, each signal, to stderr.
#######################################
function __gk_end_process() {
  local -n _result_ref=$1
  local -r pid="$2"
  # Each step of the wait takes half a second.
  local -ir step_limit="$(($3 * 2))"
  local -ir is_verbose="$4"
  local signal=''

  # A process that ended between the search and now is no failure.
  if ! __gk_is_process_listed "${pid}"; then
    __gk_report_step "${is_verbose}" "${pid}" 'ended before a signal'
    _result_ref='gone'

    return 0
  fi

  for signal in TERM INT; do
    if __gk_signal_and_wait "${pid}" "${signal}" "${step_limit}" "${is_verbose}"; then
      _result_ref="${signal}"

      return 0
    fi
  done

  # No process can catch KILL, so one step is enough:
  # a process that ps still lists after it is a zombie, or one that the user may not signal.
  if __gk_signal_and_wait "${pid}" KILL 1 "${is_verbose}"; then
    _result_ref='KILL'

    return 0
  fi

  _result_ref='alive'
}

#######################################
# End each process, and print a row for each as it ends: PID, RESULT and COMMAND.
#
# Arguments:
#   1: The name of a variable of the caller, which gets how many processes are still alive.
#   2: The name of the map of command lines by PID.
#   3: The seconds to wait after TERM and after INT.
#   4: 1 to report each signal on stderr and print whole command lines, 0 not to.
#   5...: The PIDs.
#
# Outputs:
#   The count, to the variable that $1 names; the table, to stdout;
#   why each process outlived KILL, and with $4 each signal, to stderr.
#######################################
function __gk_end_processes() {
  local -n _alive_count_ref=$1
  local -n _ended_command_lines_ref=$2
  local -ir timeout_seconds="$3"
  local -ir is_verbose="$4"
  shift 4
  local -A result_colors=()
  local color_reset=''
  local color=''
  local pid=''
  local result=''
  local process_status=''
  local command_line=''

  _alive_count_ref=0

  # A terminal gets the result in color: green for TERM and INT, yellow for KILL, red for alive.
  if __gk_should_color; then
    result_colors=(['TERM']='\033[32m' ['INT']='\033[32m' ['KILL']='\033[33m' ['alive']='\033[31m')
    color_reset='\033[0m'
  fi

  printf '%-8s %-7s %s\n' 'PID' 'RESULT' 'COMMAND'

  # A process that ended after pgrep found it has no line of ps.
  for pid in "$@"; do
    __gk_end_process result "${pid}" "${timeout_seconds}" "${is_verbose}"

    # ps fails for a process that ended after the last check of KILL, which is no failure.
    if [[ "${result}" == 'alive' ]]; then
      if process_status="$(command ps -o stat=,ppid= -p "${pid}" 2>/dev/null)"; then
        __gk_report_alive "${pid}" "${process_status}"
      else
        result='KILL'
      fi
    fi

    __gk_cut_command_line command_line "${_ended_command_lines_ref["${pid}"]:-(ended)}" "${is_verbose}"
    color="${result_colors["${result}"]:-}"
    printf '%-8s %b%-7s%b %s\n' "${pid}" "${color}" "${result}" "${color:+${color_reset}}" "${command_line}"

    if [[ "${result}" == 'alive' ]]; then
      _alive_count_ref=$((_alive_count_ref + 1))
    fi
  done
}

# endregion Signals

# region Main

#######################################
# Parse command line arguments into a map of the caller.
#
# The short options take the forms that getopts gave them in gkill 1.0.0:
# a bundle such as -fv, and the value of -t in its own word or the next one, as -t5 or -t 5.
# The first operand ends the options, and so does --.
#
# Arguments:
#   1: The name of the map, which gets the keys timeout, dry_run, force,
#      verbose and help, 1 or 0 but the timeout, and query.
#   2...: Command line arguments ("$@").
#
# Outputs:
#   The options, to the map that $1 names.
#
# Returns:
#   0, or GK_ERR_USAGE from the fail helper.
#######################################
function __gk_parse_arguments() {
  local -n _parsed_options_ref=$1
  shift

  # Default values
  _parsed_options_ref['timeout']=5
  _parsed_options_ref['dry_run']=0
  _parsed_options_ref['force']=0
  _parsed_options_ref['verbose']=0
  _parsed_options_ref['help']=0
  _parsed_options_ref['query']=''

  while (($# > 0)); do
    case "$1" in
      -h | --help)
        _parsed_options_ref['help']=1

        return 0
        ;;
      -f) _parsed_options_ref['force']=1 ;;
      -n) _parsed_options_ref['dry_run']=1 ;;
      -v) _parsed_options_ref['verbose']=1 ;;
      -t)
        if (($# < 2)); then
          __gk_fail "${GK_ERR_USAGE}" '-t needs a value' 'see: gkill --help' || return
        fi

        if [[ ! "$2" =~ ^[0-9]+$ ]]; then
          __gk_fail "${GK_ERR_USAGE}" "-t takes a whole number of seconds, not: $2" || return
        fi

        # 10# reads a leading zero as decimal: 08 is 8 seconds, not a failure of octal.
        _parsed_options_ref['timeout']="$((10#$2))"
        shift
        ;;
      -t?*)
        # -t5 is -t 5, as getopts reads it.
        set -- -t "${1#-t}" "${@:2}"
        continue
        ;;
      --)
        shift
        break
        ;;
      --*)
        __gk_fail "${GK_ERR_USAGE}" "unknown option: $1" 'see: gkill --help' || return
        ;;
      -[fnvh]?*)
        # A bundle goes on as its first option and the rest: -fv as -f -v, -ft5 as -f -t5.
        set -- "${1:0:2}" "-${1:2}" "${@:2}"
        continue
        ;;
      -?*)
        __gk_fail "${GK_ERR_USAGE}" "unknown option: ${1:0:2}" 'see: gkill --help' || return
        ;;
      *) break ;;
    esac

    shift
  done

  if (($# == 0)); then
    __gk_fail "${GK_ERR_USAGE}" 'give a PID or a pattern' 'see: gkill --help' || return
  fi

  # A word after the operand is most often a pattern with a space that lost its quotes,
  # as in gkill -f vite --port 5173, which would end each process of vite.
  if (($# > 1)); then
    __gk_fail "${GK_ERR_USAGE}" "give one PID or pattern, not $#: quote a pattern that holds spaces" \
      'see: gkill --help' || return
  fi

  _parsed_options_ref['query']="$1"

  # Validate empty query here to avoid downstream issues
  if [[ -z "${_parsed_options_ref['query']}" ]]; then
    __gk_fail "${GK_ERR_USAGE}" 'the PID or the pattern is empty, which would match every process' \
      'see: gkill --help' || return
  fi

  return 0
}

#######################################
# List the processes that a PID or a pattern names, or end them with -f.
#
# Arguments:
#   $@: Command line arguments.
#
# Outputs:
#   The table of the processes to stdout;
#   each failure, and with -v each signal, to stderr.
#
# Returns:
#   0, or a code of the fail helper: GK_ERR_USAGE, GK_ERR_NO_PROCESS, GK_ERR_PARTIAL_FAILURE,
#   GK_ERR_MISSING_DEPENDENCY, GK_ERR_FORCE_REQUIRED, or GK_ERR_INTERNAL where pgrep fails.
#######################################
function gkill() {
  local -A options=()
  local -a pids=()
  # shellcheck disable=SC2034 # Passed by name to helpers, which use it.
  local -A users=() command_lines=()
  local -i alive_count=0

  __gk_parse_arguments options "$@" || return

  if ((options['help'])); then
    __gk_usage

    return 0
  fi

  if ! command -v pgrep >/dev/null 2>&1; then
    __gk_fail "${GK_ERR_MISSING_DEPENDENCY}" 'pgrep is missing: install procps' || return
  fi

  __gk_resolve_pids "${options['query']}" pids || return

  if ((${#pids[@]} == 0)); then
    __gk_fail "${GK_ERR_NO_PROCESS}" "no process matches: ${options['query']}" \
      'it has ended already, or the pattern misses it: try a wider one without -f' || return
  fi

  __gk_read_processes users command_lines "${pids[@]}"

  if ((options['dry_run'])); then
    __gk_print_targets users command_lines "${options['verbose']}" "${pids[@]}"

    return 0
  fi

  # gkill never asks, since a script or an agent has no terminal to answer on.
  if ((! options['force'])); then
    __gk_print_targets users command_lines "${options['verbose']}" "${pids[@]}"
    __gk_fail "${GK_ERR_FORCE_REQUIRED}" 'none ended: add -f to end the processes listed' || return
  fi

  __gk_end_processes alive_count command_lines \
    "${options['timeout']}" "${options['verbose']}" "${pids[@]}"

  if ((alive_count > 0)); then
    __gk_fail "${GK_ERR_PARTIAL_FAILURE}" \
      "still alive: ${alive_count} of ${#pids[@]} processes, each with its reason above" || return
  fi
}

# endregion Main

# region Execution guard

# A shell that sources this file gets the function gkill and its helpers alone;
# run as a program, it runs gkill under strict mode and the traps.
# bashsupport disable=BP5001
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -o errexit -o nounset -o pipefail -o errtrace
  shopt -s inherit_errexit
  trap '__gk_internal_error "$?" "${LINENO}" "${BASH_COMMAND}"' ERR
  trap 'exit 130' INT
  trap 'exit 143' TERM

  gkill "$@"
fi

# endregion Execution guard

### End
