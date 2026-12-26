#!/usr/bin/env bash

# End processes by PID or by a pattern of their command line, with TERM, then INT, then KILL.
#
# Usage: gkill [-f] [-n] [-v] [-t SECONDS] [--] PID|PATTERN, gkill --help or gkill --version;
#   a shell may also source this file for the function gkill.
# Effects: with -f, sends TERM, INT and KILL to each process that matches,
#   apart from gkill itself, its parents, and their copies that a pattern matches,
#   and waits for each to end;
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
# See: gkill --help, README.md, tests/integration/gkill.bats, skills/ending-processes/SKILL.md.
#
# How it works:
#   A number names a PID alone, which must run; one of more than 7 digits names none.
#   Any other value is an extended regular expression, which pgrep -f matches
#   against whole command lines: of the processes of the user, or of every user under root.
#   gkill leaves out itself and each of its parents up to PID 1, and refuses their PIDs,
#   so a pattern that the shell which runs it holds ends no part of that shell.
#   A pattern leaves out a copy of one of them too, as a subshell is:
#   a process that forked without an exec, and so keeps the command line of its shell,
#   such as a stage of a pipe that runs a function. A PID still ends such a copy.
#   After a signal, it checks every half second, up to -t seconds,
#   whether the process is gone, before it sends the next one.
#   A process that a script started with & ignores INT, so TERM and KILL end it.
#   stdout gets a table, PID first, and stderr each failure, so an agent reads both short.
#
# Version: 2.0.0

# region Constants

# The version of the last release, as the card names it: a test holds the two together.
: "${GK_VERSION:=2.0.0}"
readonly GK_VERSION

# The exit codes are public, so each keeps its number.
# A shell that sources this file again keeps the values that it has, which are readonly.
: "${GK_ERR_GENERAL:=1}"
: "${GK_ERR_USAGE:=2}"
: "${GK_ERR_NO_PROCESS:=3}"
: "${GK_ERR_PARTIAL_FAILURE:=4}"
: "${GK_ERR_MISSING_DEPENDENCY:=5}"
: "${GK_ERR_FORCE_REQUIRED:=6}"
# A bug: 70, which stays apart from the public codes.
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
  --version   Print the name and the version of gkill.

PID or PATTERN:
  A number names a PID alone: where no process runs with it, gkill ends with 3.
  Anything else is an extended regular expression, which pgrep -f matches
  against whole command lines, so quote it, as 'vite --port 5173':
  a word after it is an error. Digits as a pattern take brackets, as '[8]080'.
  'ge*' means g and any number of e; 'ge.*' means ge and anything after it.
  gkill never ends itself, the shell that runs it, or the parents of that shell,
  and a PID of one of them ends with 2.
  A pattern also leaves out a copy of one of them, as a subshell is: a stage
  of a pipe that runs a function, or a ( ... ) group, which holds the command
  line of its shell. A PID ends such a copy.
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
  2   GK_ERR_USAGE: a wrong option, timeout or pattern, a missing or empty PID
      or pattern, or the PID of gkill, the shell that runs it or a parent
  3   GK_ERR_NO_PROCESS: no process matches, or none runs with the PID
  4   GK_ERR_PARTIAL_FAILURE: a process is still alive after KILL
  5   GK_ERR_MISSING_DEPENDENCY: pgrep is missing
  6   GK_ERR_FORCE_REQUIRED: processes match, and none ended without -f
  70  GK_ERR_INTERNAL: a bug in gkill, whose message names the line,
      or a failure of pgrep itself, or of ps in the search for copies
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
# List gkill itself and each of its parents, up to PID 1.
#
# Arguments:
#   1: The name of an array of the caller, which gets the PIDs.
#
# Outputs:
#   The PIDs, gkill first, to the array that $1 names.
#######################################
function __gk_collect_ancestor_pids() {
  local -n _ancestor_pids_ref=$1
  # BASHPID names the process that runs gkill, also a subshell of a sourced gkill
  # in a pipeline, where $$ names the shell that sourced it.
  local current_pid="${BASHPID}"
  local parent_pid=''

  _ancestor_pids_ref=()

  # The walk ends at PID 1, at a parent that ps no longer lists,
  # and at a PID that names itself as its parent.
  while [[ -n "${current_pid}" ]]; do
    _ancestor_pids_ref+=("${current_pid}")

    if ! parent_pid="$(command ps -o ppid= -p "${current_pid}" 2>/dev/null)"; then
      break
    fi

    # ps pads the PID with spaces.
    parent_pid="${parent_pid//[[:space:]]/}"

    if [[ -z "${parent_pid}" || "${parent_pid}" == "${current_pid}" ]]; then
      break
    fi

    if [[ "${parent_pid}" == '1' ]]; then
      _ancestor_pids_ref+=('1')
      break
    fi

    current_pid="${parent_pid}"
  done
}

#######################################
# Build the options of pgrep: the whole command line, and without root, the user alone.
#
# Arguments:
#   1: The name of an array of the caller, which gets the options.
#
# Globals:
#   EUID (read).
#
# Outputs:
#   The options, to the array that $1 names.
#######################################
function __gk_build_pgrep_flags() {
  local -n _pgrep_flags_ref=$1

  # -f matches the whole command line, not the name of the program alone.
  _pgrep_flags_ref=('-f')

  # Without root, gkill searches the processes of the user alone, which it may signal.
  if ((EUID != 0)); then
    _pgrep_flags_ref+=('-u' "${EUID}")
  fi
}

#######################################
# Tell whether a PID is one that gkill leaves out: itself, a parent, or a copy of them.
#
# Arguments:
#   1: The PID.
#   2...: The PIDs that gkill leaves out.
#
# Returns:
#   0 for a PID of that list, 1 for any other process.
#######################################
function __gk_should_skip_pid() {
  local -r candidate_pid="$1"
  shift
  local ancestor_pid=''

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
# List the copies of the chain of gkill among the processes that a pattern matches.
#
# A process forks a copy of itself that runs no program of its own, as a shell does
# for a subshell: a stage of a pipeline that runs a function, a ( ... ) group
# or a process substitution. The copy keeps the command line of its process,
# so a pattern that the shell which runs gkill holds matches the copy too.
# A match is such a copy when ps flags it as forked without an exec, and one of two holds:
# its parent is gkill itself, whose process forked it before it became gkill,
# as a shell does before it runs gkill through exec;
# or a process with the same command line stands above it, as its parent or further up,
# which is of the chain, or is itself such a child of gkill.
# The flag keeps a program in the list that a process of the chain started with its own arguments;
# the command line keeps an orphan of a fork, which init has taken over;
# and the process above must be one that gkill leaves out,
# or the subshell of a process outside the chain would go too:
# the walk ends at a program with that command line which is no part of the chain,
# since the match is a subshell of that program.
#
# Arguments:
#   1: The name of an array of the caller, which gets the PIDs of the copies.
#   2: The name of an array of the caller, which holds the PIDs of the chain, gkill first.
#   3...: The PIDs that the pattern matches.
#
# Outputs:
#   The PIDs of the copies, to the array that $1 names.
#
# Returns:
#   0, or GK_ERR_INTERNAL where ps fails.
#######################################
function __gk_collect_copy_pids() {
  local -n _copy_pids_ref=$1
  local -n _chain_pids_ref=$2
  shift 2
  local -r own_pid="${_chain_pids_ref[0]}"
  local -A is_of_chain=()
  local -A parent_pids=()
  local -A fork_flags=()
  local -A command_lines=()
  local ps_output=''
  local -i ps_status=0
  local pid=''
  local parent_pid=''
  local flags=''
  local command_line=''
  local ancestor_pid=''
  local -i steps_left=0
  local -i is_copy=0
  local -i has_candidate=0

  _copy_pids_ref=()

  for pid in "${_chain_pids_ref[@]}"; do
    is_of_chain["${pid}"]=1
  done

  for pid in "$@"; do
    if [[ ! -v is_of_chain["${pid}"] ]]; then
      has_candidate=1

      break
    fi
  done

  # A pattern that matches the chain alone needs no ps.
  if ((! has_candidate)); then
    return 0
  fi

  # Every process, since a copy may stand under a program that the pattern does not match,
  # as under tee in `gkill PATTERN | tee >(a_function)`;
  # f is the column of the flags, and -ww keeps each command line whole.
  ps_output="$(command ps -ww -e -o pid=,ppid=,f=,args=)" || ps_status=$?

  # Without the rows of ps, gkill cannot tell a copy from a target, so it ends none.
  if ((ps_status != 0)); then
    __gk_fail "${GK_ERR_INTERNAL}" "ps failed with status ${ps_status}" \
      'ps may say why above: fix that, then run gkill again' || return
  fi

  while read -r pid parent_pid flags command_line; do
    # A ps that prints nothing gives one empty line, which names no process.
    if [[ -z "${pid}" ]]; then
      continue
    fi

    parent_pids["${pid}"]="${parent_pid}"
    fork_flags["${pid}"]="${flags}"
    command_lines["${pid}"]="${command_line}"
  done <<<"${ps_output}"

  for pid in "$@"; do
    # A process that ended after pgrep found it has no row of ps.
    if [[ -v is_of_chain["${pid}"] || ! -v parent_pids["${pid}"] ]]; then
      continue
    fi

    # ps prints the flags as octal digits, and 1 marks a process that forked without an exec,
    # so the last digit of such a process is odd.
    if [[ "${fork_flags["${pid}"]}" != *[1357] ]]; then
      continue
    fi

    is_copy=0
    ancestor_pid="${parent_pids["${pid}"]}"

    if [[ "${ancestor_pid}" == "${own_pid}" ]]; then
      is_copy=1
    fi

    # The walk up ends at a process without a row, as the parent of PID 1 is;
    # the count of the rows bounds it, should two rows ever name each other.
    steps_left="${#parent_pids[@]}"

    while ((! is_copy && steps_left > 0)) && [[ -v parent_pids["${ancestor_pid}"] ]]; do
      if [[ "${command_lines["${ancestor_pid}"]}" == "${command_lines["${pid}"]}" ]]; then
        # A program with the command line of the match that is no part of the chain
        # forked the match as its own subshell, which is a target: the walk ends there.
        # A copy that the process of gkill forked before its exec has kept a command line
        # that no process of the chain has any more, and its own copies have it too.
        if [[ -v is_of_chain["${ancestor_pid}"] ]]; then
          is_copy=1
        elif [[ "${fork_flags["${ancestor_pid}"]}" != *[1357] ]]; then
          break
        elif [[ "${parent_pids["${ancestor_pid}"]}" == "${own_pid}" ]]; then
          is_copy=1
        fi
      fi

      ancestor_pid="${parent_pids["${ancestor_pid}"]}"
      steps_left=$((steps_left - 1))
    done

    if ((is_copy)); then
      _copy_pids_ref+=("${pid}")
    fi
  done
}

#######################################
# Find the processes that a PID or a pattern names, gkill and its parents left out,
# and for a pattern their copies too.
#
# A number names a PID alone, which ps must list, also one of another user,
# whose signals then fail with no permission, but never gkill or one of its parents.
# Any other value is an extended regular expression,
# which pgrep -f matches against whole command lines.
#
# Arguments:
#   1: The PID or the pattern.
#   2: The name of an array of the caller, which gets the PIDs.
#   3: The name of an array of the caller, which gets the PIDs of the copies
#      that the pattern matches and leaves out.
#
# Outputs:
#   The PIDs, in the order of pgrep, to the array that $2 names; none where the pattern matches
#   no process, or only gkill, its parents and their copies.
#   The PIDs of those copies, to the array that $3 names.
#
# Returns:
#   0, GK_ERR_NO_PROCESS where no process runs with the PID that a number names,
#   GK_ERR_USAGE where that PID is gkill or one of its parents, or where pgrep cannot read
#   the pattern, or GK_ERR_INTERNAL where pgrep fails otherwise, or ps does.
#######################################
function __gk_resolve_pids() {
  local -r search_query_string="$1"
  local -n _resolved_pids_ref=$2
  local -n _left_out_copy_pids_ref=$3
  local -a ancestor_pids_array=()
  local -a pgrep_flags=()
  local query_pid=''
  local digit_pattern=''
  local raw_pgrep_output=''
  local -i pgrep_status=0
  local -a matched_pids=()
  local current_pid_item=''

  _resolved_pids_ref=()
  _left_out_copy_pids_ref=()

  # An empty pattern would match every process; the parse refuses one before this.
  if [[ -z "${search_query_string}" ]]; then
    return 0
  fi

  __gk_collect_ancestor_pids ancestor_pids_array

  # A number names a PID alone, never a pattern: the digits of a PID that has ended
  # can stand in the command lines of other processes, which -f would end.
  # In en_US.UTF-8, [0-9] would also match a digit that arithmetic cannot read,
  # such as a superscript two.
  if [[ "${search_query_string}" =~ ^[[:digit:]]+$ ]]; then
    # Linux keeps each PID at 4194304 or below, so a number of more than 7 digits names none,
    # where arithmetic would wrap it around, as 18446744073709551617 to PID 1.
    # The leading zeros stay out of the group, and 10# reads the rest as decimal: 010 is PID 10.
    if [[ "${search_query_string}" =~ ^0*([[:digit:]]{1,7})$ ]]; then
      query_pid="$((10#${BASH_REMATCH[1]}))"
    fi

    if [[ -z "${query_pid}" ]] || ! __gk_is_process_listed "${query_pid}"; then
      digit_pattern="[${search_query_string:0:1}]${search_query_string:1}"
      __gk_fail "${GK_ERR_NO_PROCESS}" "no process runs with PID ${search_query_string}" \
        "to match these digits in command lines, give the pattern '${digit_pattern}'" || return
    fi

    # gkill never ends itself, the shell that runs it, or a parent of that shell,
    # also where a PID names one of them: under -n too, as a pattern leaves them out.
    if __gk_should_skip_pid "${query_pid}" "${ancestor_pids_array[@]}"; then
      __gk_fail "${GK_ERR_USAGE}" \
        "PID ${query_pid} is gkill, the shell that runs it, or a parent of that shell" \
        'gkill never ends them: end that process from another shell' || return
    fi

    _resolved_pids_ref+=("${query_pid}")

    return 0
  fi

  __gk_build_pgrep_flags pgrep_flags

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

  ancestor_pids_array+=("${raw_pgrep_output%%$'\n'*}")
  mapfile -t matched_pids <<<"${raw_pgrep_output}"

  # A copy of the chain matches the pattern through the command line of its shell alone,
  # so the pattern leaves it out; a PID above still names one.
  __gk_collect_copy_pids "$3" ancestor_pids_array "${matched_pids[@]}" || return

  for current_pid_item in "${matched_pids[@]}"; do
    if __gk_should_skip_pid "${current_pid_item}" \
      "${ancestor_pids_array[@]}" "${_left_out_copy_pids_ref[@]}"; then
      continue
    fi

    _resolved_pids_ref+=("${current_pid_item}")
  done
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
#      verbose, help and version, 1 or 0 but the timeout, and query.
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

  _parsed_options_ref['timeout']=5
  _parsed_options_ref['dry_run']=0
  _parsed_options_ref['force']=0
  _parsed_options_ref['verbose']=0
  _parsed_options_ref['help']=0
  _parsed_options_ref['version']=0
  _parsed_options_ref['query']=''

  while (($# > 0)); do
    case "$1" in
      -h | --help)
        _parsed_options_ref['help']=1

        return 0
        ;;
      --version)
        _parsed_options_ref['version']=1

        return 0
        ;;
      -f) _parsed_options_ref['force']=1 ;;
      -n) _parsed_options_ref['dry_run']=1 ;;
      -v) _parsed_options_ref['verbose']=1 ;;
      -t)
        if (($# < 2)); then
          __gk_fail "${GK_ERR_USAGE}" '-t needs a value' 'see: gkill --help' || return
        fi

        if [[ ! "$2" =~ ^[[:digit:]]+$ ]]; then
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
#   GK_ERR_MISSING_DEPENDENCY, GK_ERR_FORCE_REQUIRED, or GK_ERR_INTERNAL where pgrep fails,
#   or ps in the search for copies.
#######################################
function gkill() {
  local -A options=()
  local -a pids=()
  local -a copy_pids=()
  local -a no_match_hints=()
  # shellcheck disable=SC2034 # Passed by name to helpers, which use it.
  local -A users=() command_lines=()
  local -i alive_count=0

  __gk_parse_arguments options "$@" || return

  if ((options['help'])); then
    __gk_usage

    return 0
  fi

  if ((options['version'])); then
    printf 'gkill %s\n' "${GK_VERSION}"

    return 0
  fi

  if ! command -v pgrep >/dev/null 2>&1; then
    __gk_fail "${GK_ERR_MISSING_DEPENDENCY}" 'pgrep is missing: install procps' || return
  fi

  __gk_resolve_pids "${options['query']}" pids copy_pids || return

  if ((${#pids[@]} == 0)); then
    no_match_hints=('it has ended already, or the pattern misses it: try a wider one without -f')

    # A copy that the pattern left out may be a stage of the command that runs gkill,
    # which ends with that command, or a group that still runs, which a PID lists and ends.
    if ((${#copy_pids[@]} > 0)); then
      no_match_hints+=(
        "the pattern left out copies of the shell that runs gkill: PID ${copy_pids[*]}"
        'a stage of this command is gone by now: list a PID with gkill PID before -f'
      )
    fi

    __gk_fail "${GK_ERR_NO_PROCESS}" "no process matches: ${options['query']}" \
      "${no_match_hints[@]}" || return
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
  # At Ctrl+C, gkill ends by the signal itself, so that a loop of bash around it ends too:
  # after an exit with 130, that loop would start its next pass.
  trap 'trap - INT; kill -INT "$$"' INT
  trap 'exit 143' TERM

  gkill "$@"
fi

# endregion Execution guard

### End
