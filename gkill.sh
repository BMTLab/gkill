#!/usr/bin/env bash

# End processes by PID or by a pattern of their command line, with TERM, then INT, then KILL.
#
# Usage: gkill [-f] [-t SECONDS] [-n] [-v] [-h|--help] PID|PATTERN;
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
#   6 GK_ERR_FORCE_REQUIRED.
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
#
# Version: 1.0.0

# region Constants

# Detect whether script is sourced or executed.
# bashsupport disable=BP5001
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
  readonly GK_SCRIPT_SOURCED=true
else
  readonly GK_SCRIPT_SOURCED=false
  set -o errexit -o nounset -o pipefail
fi

# Error codes (readonly; safe for repeated sourcing)
if [[ -z "${GK_ERR_GENERAL+x}" ]]; then
  readonly GK_ERR_GENERAL=1
fi
if [[ -z "${GK_ERR_USAGE+x}" ]]; then
  readonly GK_ERR_USAGE=2
fi
if [[ -z "${GK_ERR_NO_PROCESS+x}" ]]; then
  readonly GK_ERR_NO_PROCESS=3
fi
if [[ -z "${GK_ERR_PARTIAL_FAILURE+x}" ]]; then
  readonly GK_ERR_PARTIAL_FAILURE=4
fi
if [[ -z "${GK_ERR_MISSING_DEPENDENCY+x}" ]]; then
  readonly GK_ERR_MISSING_DEPENDENCY=5
fi
if [[ -z "${GK_ERR_FORCE_REQUIRED+x}" ]]; then
  readonly GK_ERR_FORCE_REQUIRED=6
fi

# endregion Constants

# region Usage

#######################################
# Print usage information.
#
# Outputs:
#   Usage text to stdout.
#######################################
function __gk_usage() {
  command cat <<'EOF'
gkill - terminate processes with graceful signal escalation

Usage:
  gkill [-f] [-t seconds] [-n] [-v] [-h] <pid|pattern>

Options:
  -f            Terminate the matching processes. Without -f, gkill lists them,
                terminates none and exits with GK_ERR_FORCE_REQUIRED (6).
  -t <seconds>  Timeout in seconds to wait after each signal (default: 5).
                The script waits up to this time for the process to exit
                before escalating to the next, stronger signal.
  -n            Dry-run. List matching processes but do not send signals.
  -v            Verbose mode. Show detailed status messages.
  -h, --help    Show this help message.

Patterns:
  Input is treated as an Extended Regex (pgrep -f).
  Example: 'my_app' matches any command line containing "my_app".
  Note: 'app*' in regex means "ap" followed by zero or more "p"s.

Permissions:
  - Without sudo: Limits search to your own processes.
  - With sudo: Searches all system processes.

Colors:
  Colors go to a terminal only, so a pipe or a file gets plain text.
  Set NO_COLOR to a non-empty value to turn them off on a terminal too.

Exit codes:
  0  Success: the targets are gone, or -n listed them.
  1  GK_ERR_GENERAL: an unexpected error.
  2  GK_ERR_USAGE: a wrong option, a missing PID or pattern, a wrong timeout.
  3  GK_ERR_NO_PROCESS: no running process matches.
  4  GK_ERR_PARTIAL_FAILURE: some processes are still alive.
  5  GK_ERR_MISSING_DEPENDENCY: pgrep is missing.
  6  GK_ERR_FORCE_REQUIRED: processes match, but -f was not given,
     so none was terminated; run gkill again with -f.
EOF
}

# endregion Usage

# region Error model

#######################################
# Print error message and return/exit with code.
#
# Arguments:
#   1: Message text.
#   2: Return code (optional, default: GK_ERR_GENERAL).
#
# Outputs:
#   Error message to stderr.
#######################################
function __gk_error() {
  local -r message="$1"
  local -ir code="${2:-${GK_ERR_GENERAL}}"

  printf 'ERROR: %s\n' "${message}" >&2

  if [[ "${GK_SCRIPT_SOURCED}" == true ]]; then
    return "${code}"
  else
    exit "${code}"
  fi
}

# endregion Error model

# region Output

#######################################
# Decide whether the output should be colored.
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
# Centralized logging function.
# Handles verbosity checks and color formatting.
#
# Colors only where __gk_should_color allows them,
# so that a pipe gets plain text.
#
# Arguments:
#   1: Should Log (bool) - usually passed from is_verbose.
#   2: Message (string).
#   3: Color Code (string, optional).
#   4: No Newline Flag (bool, optional) - if true, uses printf without \n.
#
# Outputs:
#   Formatted message to stdout.
#######################################
function __gk_log() {
  local -r should_perform_logging="$1"
  local -r log_message_content="$2"
  local text_color_ansi="${3:-}"
  local -r should_omit_newline="${4:-false}"

  if [[ "${should_perform_logging}" == false ]]; then
    return 0
  fi

  # A pipe and NO_COLOR get no color, as __gk_should_color decides.
  if ! __gk_should_color; then
    text_color_ansi=''
  fi

  local -r color_reset='\033[0m'

  if [[ -n "${text_color_ansi}" ]]; then
    if [[ "${should_omit_newline}" == true ]]; then
      printf '%b%s%b' \
        "${text_color_ansi}" "${log_message_content}" "${color_reset}"
    else
      printf '%b%s%b\n' \
        "${text_color_ansi}" "${log_message_content}" "${color_reset}"
    fi
  else
    if [[ "${should_omit_newline}" == true ]]; then
      printf '%s' "${log_message_content}"
    else
      printf '%s\n' "${log_message_content}"
    fi
  fi
}

#######################################
# Show the table of targets under a header line.
#
# Arguments:
#   1: Nameref array of PIDs.
#   2: Header line, such as the DRY-RUN one.
#
# Outputs:
#   The header and the table to stdout.
#######################################
function __gk_show_targets() {
  local -n _shown_pids_ref=$1
  local -r header_line="$2"

  printf '\n%s\n' "${header_line}"

  # Header row
  printf '  %-8s %-12s %-20s %s\n' \
    'PID' 'Owner' 'Name' 'CMD'

  local current_pid
  local current_process_name
  local current_process_owner
  local current_process_command_line

  for current_pid in "${_shown_pids_ref[@]}"; do
    current_process_name="$(__gk_get_process_name "${current_pid}")"
    current_process_owner="$(__gk_get_process_owner "${current_pid}")"
    current_process_command_line="$(__gk_get_process_command_line "${current_pid}")"

    printf '  %-8d %-12s %-20s %s\n' \
      "${current_pid}" "${current_process_owner}" \
      "${current_process_name}" "${current_process_command_line}"
  done

  printf '\n'
}

# endregion Output

# region Processes

#######################################
# Check if a process is currently running.
#
# Uses `ps -p` to avoid confusion between "no permission" and
# "no such process" that can occur with `kill -0`.
#
# Arguments:
#   1: PID to check.
#
# Returns:
#   0: Process exists.
#   1: Process does not exist.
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
#   - The script's own PID ($$).
#   - All parents up to (and including) PID 1, when available.
#
# Arguments:
#   1: Output nameref array (_ancestor_pids_ref).
#######################################
function __gk_collect_ancestor_pids() {
  local -n _ancestor_pids_ref=$1

  _ancestor_pids_ref=()

  local current_pid="$$"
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
  if [[ "${EUID}" -ne 0 ]]; then
    _pgrep_flags_ref+=('-u' "${EUID}")
  fi
}

#######################################
# Determine whether PID should be skipped as part of
# the current invocation ancestor chain (self, sudo, shells, etc.).
#
# Arguments:
#   1: Nameref array of ancestor PIDs.
#   2: PID to check.
#
# Returns:
#   0: PID belongs to ancestor chain (should be skipped).
#   1: PID is not an ancestor (can be processed).
#######################################
function __gk_should_skip_pid() {
  # shellcheck disable=SC2178
  local -n _skipped_pids_ref=$1
  local -r candidate_pid="$2"

  local ancestor_pid

  for ancestor_pid in "${_skipped_pids_ref[@]}"; do
    if [[ "${candidate_pid}" -eq "${ancestor_pid}" ]]; then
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
#   2: Output nameref array for PIDs (_resolved_pids_ref).
#
# Returns:
#   0: PIDs found.
#   1: No PIDs found.
#######################################
function __gk_resolve_pids() {
  local -r search_query_string="$1"
  local -n _resolved_pids_ref=$2

  _resolved_pids_ref=()

  # Guard against empty pattern matching everything
  if [[ -z "${search_query_string}" ]]; then
    return 1
  fi

  # Precompute ancestor PIDs so we never target our own invocation chain.
  # shellcheck disable=SC2034 # Passed by name to helpers, which use it.
  local -a ancestor_pids_array=()
  __gk_collect_ancestor_pids ancestor_pids_array

  # 1. Check if input is a valid integer (PID)
  # Note: If a user provides a specific PID of a root process,
  # we still attempt to add it here.
  # The 'kill' command later will handle the "Permission denied" error.
  # This is standard behavior.
  if [[ "${search_query_string}" =~ ^[0-9]+$ ]]; then
    # Verify it actually exists
    if __gk_is_process_listed "${search_query_string}"; then
      _resolved_pids_ref+=("${search_query_string}")

      return 0
    fi
  fi

  # 2. Use pgrep to find by name/pattern (Extended Regex)
  # We verify pgrep availability in gkill main function.
  local -a pgrep_flags=()
  __gk_build_pgrep_flags pgrep_flags

  local raw_pgrep_output

  if raw_pgrep_output="$(command pgrep "${pgrep_flags[@]}" "${search_query_string}")"; then
    local current_pid_item

    # Split by newlines
    while IFS= read -r current_pid_item; do
      # Skip self / ancestor processes (sudo, shells, etc.)
      if __gk_should_skip_pid ancestor_pids_array "${current_pid_item}"; then
        continue
      fi

      _resolved_pids_ref+=("${current_pid_item}")
    done <<<"${raw_pgrep_output}"
  fi

  if [[ "${#_resolved_pids_ref[@]}" -gt 0 ]]; then
    return 0
  fi

  return 1
}

#######################################
# Get the name of a process by PID for display.
#
# Arguments:
#   1: PID.
#
# Outputs:
#   Process name (comm) to stdout.
#######################################
function __gk_get_process_name() {
  local -ir pid_to_lookup="$1"
  local process_command_name=''

  # ps -p <pid> -o comm= outputs just the command name without headers
  if process_command_name="$(command ps -p "${pid_to_lookup}" -o comm= 2>/dev/null)"; then
    printf '%s' "${process_command_name}"
  else
    printf 'unknown'
  fi
}

#######################################
# Get the effective user (owner) of a process for display.
#
# Arguments:
#   1: PID.
#
# Outputs:
#   Process owner username to stdout.
#######################################
function __gk_get_process_owner() {
  local -ir pid_to_lookup="$1"
  local process_owner_name=''

  # ps -p <pid> -o user= outputs the effective username
  if process_owner_name="$(command ps -p "${pid_to_lookup}" -o user= 2>/dev/null)"; then
    printf '%s' "${process_owner_name}"
  else
    printf 'unknown'
  fi
}

#######################################
# Get the full command line (args) of a process by PID.
#
# Arguments:
#   1: PID.
#
# Outputs:
#   Full command line to stdout.
#######################################
function __gk_get_process_command_line() {
  local -ir pid_to_lookup="$1"
  local process_command_line=''

  # ps -p <pid> -o args= outputs the full command line without headers
  if process_command_line="$(command ps -p "${pid_to_lookup}" -o args= 2>/dev/null)"; then
    printf '%s' "${process_command_line}"
  else
    printf 'unknown'
  fi
}

# endregion Processes

# region Signals

#######################################
# Wait for a process to exit for a specified duration.
#
# Loops in small intervals checking if the process is still alive.
#
# Arguments:
#   1: PID to watch.
#   2: Max wait time in seconds.
#
# Returns:
#   0: Process is gone (success).
#   1: Process is still alive after timeout.
#######################################
function __gk_wait_for_pid_death() {
  local -ir pid_to_monitor="$1"
  local -ir timeout_limit_seconds="$2"

  # Calculate max cycles because we sleep 0.5s (2 cycles = 1 second)
  local -ir max_cycles=$((timeout_limit_seconds * 2))
  local -i current_cycle_count=0

  # Non-integer sleep supported by modern coreutils
  local -r check_interval_seconds=0.5

  while __gk_is_process_listed "${pid_to_monitor}"; do
    if ((current_cycle_count >= max_cycles)); then
      return 1
    fi

    command sleep "${check_interval_seconds}"
    current_cycle_count=$((current_cycle_count + 1))
  done

  return 0
}

#######################################
# Execute a single signal step (Send -> Log -> Wait -> Check).
#
# Encapsulates the logic of trying a specific signal and waiting for result.
#
# Arguments:
#   1: PID.
#   2: Signal Number (e.g. 15 or 2).
#   3: Signal Name (e.g. "SIGTERM").
#   4: Timeout (seconds).
#   5: Verbose Flag (bool).
#   6: Color for log (string).
#
# Returns:
#   0: Process successfully terminated.
#   1: Process still alive or error sending signal.
#######################################
function __gk_attempt_signal_step() {
  local -ir target_pid="$1"
  local -ir signal_number="$2"
  local -r signal_label="$3"
  local -ir step_timeout_seconds="$4"
  local -r is_verbose_mode="$5"
  local -r log_color_code="$6"

  # 1. Send Signal
  __gk_log "${is_verbose_mode}" \
    "  > Sending ${signal_label}..." \
    "${log_color_code}" true

  if ! builtin kill "-${signal_number}" "${target_pid}" 2>/dev/null; then
    # Determine whether the PID still exists to refine the message.
    local reason_message='Permission denied or PID gone'
    if __gk_is_process_listed "${target_pid}"; then
      reason_message='Permission denied'
    else
      reason_message='PID already gone'
    fi

    __gk_log "${is_verbose_mode}" " FAILED (${reason_message})"

    return 1
  fi

  # 2. Wait
  if __gk_wait_for_pid_death "${target_pid}" "${step_timeout_seconds}"; then
    __gk_log "${is_verbose_mode}" ' Terminated.'

    return 0
  fi

  # 3. Timeout reached
  __gk_log "${is_verbose_mode}" ' Timed out.'

  return 1
}

#######################################
# Attempt to kill a single PID with escalation.
#
# Steps:
#   1. SIGTERM -> Wait
#   2. SIGINT  -> Wait
#   3. SIGKILL -> Check
#
# Arguments:
#   1: PID.
#   2: Timeout per signal (seconds).
#   3: Verbose flag (bool).
#   4: Dry-run flag (bool).
#
# Outputs:
#   The log of the steps to stdout;
#   the error of a process that stays alive to stderr.
#
# Returns:
#   0: Successfully killed or already gone.
#   1: Failed to kill.
#######################################
function __gk_kill_single_pid() {
  local -ir pid_to_kill="$1"
  local -ir timeout_per_signal_seconds="$2"
  local -r is_verbose="$3"
  local -r is_dry_run="$4"
  local process_name=''
  local process_owner=''

  process_name="$(__gk_get_process_name "${pid_to_kill}")"
  process_owner="$(__gk_get_process_owner "${pid_to_kill}")"

  # Colors go to a terminal only, as __gk_should_color decides.
  # The header carries them inside its text, where __gk_log cannot strip them.
  local color_red='' color_yellow='' color_green='' color_reset=''

  if __gk_should_color; then
    color_red='\033[31m'
    color_yellow='\033[33m'
    color_green='\033[32m'
    color_reset='\033[0m'
  fi

  # Header Log (Always show if verbose or dry-run)
  local should_log_header=false

  if [[ "${is_verbose}" == true || "${is_dry_run}" == true ]]; then
    should_log_header=true
  fi

  if [[ "${should_log_header}" == true ]]; then
    local -r header_message="$(printf \
      'Targeting PID: %b%d%b (%s) [Owner: %s]' \
      "${color_yellow}" "${pid_to_kill}" "${color_reset}" \
      "${process_name}" "${process_owner}")"
    __gk_log true "${header_message}"
  fi

  # If process already died between discovery and handling, treat as success.
  if ! __gk_is_process_listed "${pid_to_kill}"; then
    if [[ "${is_verbose}" == true ]] \
      || [[ "${is_dry_run}" == true ]]; then
      __gk_log true "$(printf '  Not running anymore. Skipping.')"
    fi

    return 0
  fi

  if [[ "${is_dry_run}" == true ]]; then
    return 0
  fi

  # Step 1: SIGTERM (15)
  if __gk_attempt_signal_step \
    "${pid_to_kill}" 15 'SIGTERM' "${timeout_per_signal_seconds}" \
    "${is_verbose}" "${color_green}"; then
    return 0
  fi

  # Step 2: SIGINT (2)
  if __gk_attempt_signal_step \
    "${pid_to_kill}" 2 'SIGINT' "${timeout_per_signal_seconds}" \
    "${is_verbose}" "${color_yellow}"; then
    return 0
  fi

  # Step 3: SIGKILL (9)
  __gk_log "${is_verbose}" \
    '  > Sending SIGKILL...' "${color_red}" true

  builtin kill -9 "${pid_to_kill}" 2>/dev/null
  command sleep 0.5 # Kernel cleanup time

  if ! __gk_is_process_listed "${pid_to_kill}"; then
    __gk_log "${is_verbose}" " Killed!"

    return 0
  fi

  # Failure: the error goes to stderr, apart from the log of the steps on stdout,
  # and without color, as the errors of __gk_error.
  printf '  ERROR: PID %d is still alive (Zombie, or Permission Denied)\n' \
    "${pid_to_kill}" >&2

  return 1
}

#######################################
# Iterate over target PIDs and attempt termination.
#
# Arguments:
#   1: Name of array with PIDs (nameref).
#   2: Timeout (int).
#   3: Verbose flag (bool).
#   4: Dry run flag (bool).
#   5: Nameref for failure count output (_failure_count_ref).
#######################################
function __gk_process_batch_termination() {
  local -n _terminated_pids_ref=$1
  local -ir timeout_limit="$2"
  local -r is_verbose="$3"
  local -r is_dry_run="$4"
  local -n _failure_count_ref=$5

  _failure_count_ref=0
  local current_target_pid

  for current_target_pid in "${_terminated_pids_ref[@]}"; do
    if ! __gk_kill_single_pid \
      "${current_target_pid}" \
      "${timeout_limit}" \
      "${is_verbose}" \
      "${is_dry_run}"; then
      _failure_count_ref=$((_failure_count_ref + 1))
    fi
  done
}

# endregion Signals

# region Main

#######################################
# Parse command line arguments.
#
# Arguments:
#   1: Nameref for timeout (_timeout_seconds_ref).
#   2: Nameref for dry_run (_is_dry_run_ref).
#   3: Nameref for force flag (_is_force_mode_ref).
#   4: Nameref for verbose (_is_verbose_ref).
#   5: Nameref for help flag (_is_help_requested_ref).
#   6: Nameref for input query (_search_query_ref).
#   7+: Command line arguments ("$@").
#
# Returns:
#   0: Success.
#   1: Error during parsing.
#######################################
function __gk_parse_arguments() {
  local -n _timeout_seconds_ref=$1
  local -n _is_dry_run_ref=$2
  local -n _is_force_mode_ref=$3
  local -n _is_verbose_ref=$4
  local -n _is_help_requested_ref=$5
  local -n _search_query_ref=$6
  shift 6

  # Default values
  _timeout_seconds_ref=5
  _is_dry_run_ref=false
  _is_force_mode_ref=false
  _is_verbose_ref=false
  _is_help_requested_ref=false

  local OPTIND=1
  local current_option_flag
  local current_option_argument

  # The option -: lets getopts read --help, as the option - with the value help.
  while getopts ':t:nfvh-:' current_option_flag; do
    # getopts hands over only the letters of its optstring, : and ?,
    # and a branch takes each, so no default branch can run.
    # shellcheck disable=SC2249
    case "${current_option_flag}" in
      t)
        current_option_argument="${OPTARG}"
        if [[ ! "${current_option_argument}" =~ ^[0-9]+$ ]]; then
          __gk_error 'Timeout must be an integer.' "${GK_ERR_USAGE}" \
            || return "$?"
        fi
        _timeout_seconds_ref="${current_option_argument}"
        ;;
      n)
        _is_dry_run_ref=true
        ;;
      f)
        _is_force_mode_ref=true
        ;;
      v)
        _is_verbose_ref=true
        ;;
      h)
        _is_help_requested_ref=true

        return 0
        ;;
      -)
        if [[ "${OPTARG}" != 'help' ]]; then
          __gk_error "Invalid option: --${OPTARG}" "${GK_ERR_USAGE}" \
            || return "$?"
        fi

        _is_help_requested_ref=true

        return 0
        ;;
      :)
        __gk_error "Option -${OPTARG} requires an argument." \
          "${GK_ERR_USAGE}" \
          || return "$?"
        ;;
      \?)
        __gk_error "Invalid option: -${OPTARG}" \
          "${GK_ERR_USAGE}" \
          || return "$?"
        ;;
    esac
  done

  shift $((OPTIND - 1))

  if [[ "$#" -eq 0 ]]; then
    __gk_error 'No PID or process name specified.' \
      "${GK_ERR_USAGE}" \
      || return "$?"
  fi

  _search_query_ref="$1"

  # Validate empty query here to avoid downstream issues
  if [[ -z "${_search_query_ref}" ]]; then
    __gk_error 'PID or process name cannot be empty.' \
      "${GK_ERR_USAGE}" \
      || return "$?"
  fi

  return 0
}

#######################################
# Main logic orchestrator.
#
# Arguments:
#   $@: Command line arguments.
#
# Returns:
#   0: Success.
#   Non-zero: Error.
#######################################
function gkill() {
  local -i timeout_duration_seconds=0
  local is_dry_run_mode=false
  local is_force_mode=false
  local is_verbose_mode=false
  local is_help_requested=false
  local user_search_query=''

  # 1. Parse Arguments
  __gk_parse_arguments \
    timeout_duration_seconds \
    is_dry_run_mode \
    is_force_mode \
    is_verbose_mode \
    is_help_requested \
    user_search_query \
    "$@" || return "$?"

  # 2. Handle Help
  if [[ "${is_help_requested}" == true ]]; then
    __gk_usage

    return 0
  fi

  # 3. Dependency Check (pgrep is critical)
  if ! command -v pgrep >/dev/null 2>&1; then
    __gk_error 'Required utility "pgrep" is not installed.' \
      "${GK_ERR_MISSING_DEPENDENCY}" \
      || return "$?"
  fi

  # 4. Resolve PIDs
  local -a resolved_target_pids_array=()

  if ! __gk_resolve_pids \
    "${user_search_query}" \
    resolved_target_pids_array; then
    __gk_error "No running processes found matching: '${user_search_query}'" \
      "${GK_ERR_NO_PROCESS}" \
      || return "$?"
  fi

  local -ir total_processes_count="${#resolved_target_pids_array[@]}"
  # At this point we know there is at least one PID.

  # 5. Dry-run: show table and exit
  if [[ "${is_dry_run_mode}" == true ]]; then
    __gk_show_targets resolved_target_pids_array \
      'DRY-RUN: The following processes match your query:'

    return 0
  fi

  # 6. Without -f, list the targets and stop.
  # gkill never asks, since a script or an agent has no terminal to answer on.
  if [[ "${is_force_mode}" == false ]]; then
    __gk_show_targets resolved_target_pids_array \
      'The following processes match your query:'
    __gk_error 'gkill terminates nothing without -f: run it again with -f to terminate these processes.' \
      "${GK_ERR_FORCE_REQUIRED}" \
      || return "$?"
  fi

  # 7. Process Batch
  local -i failed_terminations_count=0
  __gk_process_batch_termination \
    resolved_target_pids_array \
    "${timeout_duration_seconds}" \
    "${is_verbose_mode}" \
    false \
    failed_terminations_count

  # 8. Final Report/Exit
  if [[ "${failed_terminations_count}" -gt 0 ]]; then
    local -r final_error_message="$(printf \
      'Failed to terminate %d/%d processes.' \
      "${failed_terminations_count}" "${total_processes_count}")"
    __gk_error "${final_error_message}" "${GK_ERR_PARTIAL_FAILURE}" \
      || return "$?"
  fi

  return 0
}

# endregion Main

# region Execution guard

# Execution Guard:
# If the script is executed directly (not sourced), run the main function.
# If sourced, do nothing (just load the function).
if [[ "${GK_SCRIPT_SOURCED}" == false ]]; then
  gkill "$@"
  exit_code="$?"

  exit "${exit_code}"
fi

# endregion Execution guard

### End
