#!/usr/bin/env bats
# shellcheck shell=bash
# Test what .pre-commit-config.yaml decides itself: the order of the hooks of the message.
#
# wrap-message of commit-checks rewrites the message, so it runs before each hook that reads it.
# The rules of a message live in commit-checks and committed, whose own tests hold them;
# a run of their hooks needs the network to install them, so no test here runs one.

bats_require_minimum_version 1.11.0

# shellcheck source=../helpers/test-helper.bash
source "${BATS_TEST_DIRNAME}/../helpers/test-helper.bash"

# region Setup

# The repository of wrap-message, which rewrites a message, and of the hooks that check it.
readonly COMMIT_CHECKS_REPOSITORY='https://github.com/BMTLab/commit-checks'
# The hooks that read the message, each of which must run after wrap-message,
# add-session-trailer among them, which adds a trailer to it.
readonly -a MESSAGE_HOOKS=(
  add-session-trailer trailers line-length subject-in-imperative-mood blank-line-after-subject
  message-without-dashes-or-curly-quotes line-ends-without-articles-or-possessives committed
)

# The expressions of yq that each plant one fault in the config of the repository.
# shellcheck disable=SC2034 # The tests read them by name.
readonly COMMITTED_FIRST='.repos = ([.repos[] | select(.repo == "https://github.com/crate-ci/committed")]
  + [.repos[] | select(.repo != "https://github.com/crate-ci/committed")])' \
  LINE_LENGTH_LOCAL='(.repos[] | select(.repo == "https://github.com/BMTLab/commit-checks") | .hooks)
  |= map(select(.id != "line-length"))
  | .repos += [{"repo": "local", "hooks": [{"id": "line-length"}]}]' \
  NO_TRAILERS='(.repos[].hooks) |= map(select(.id != "trailers"))' \
  NO_WRAP_MESSAGE='(.repos[].hooks) |= map(select(.id != "wrap-message"))' \
  NO_HOOK='.repos = []' \
  LINE_LENGTH_TWICE='.repos = [{"repo": "local", "hooks": [{"id": "line-length"}]}] + .repos'

#######################################
# Give each test a sandbox, so that no test reads or writes a file of the user.
#######################################
function setup() {
  sandbox_setup
}

# endregion Setup

# region Helpers

#######################################
# List the faults of the hooks of the message in a config:
# wrap-message runs before each hook that reads the message,
# and each hook of commit-checks among them comes from commit-checks.
#
# Arguments:
#   1: The config.
#   2: The name of the array that takes a line for each fault.
# Outputs:
#   Each fault, appended to the array that $2 names.
#######################################
function list_message_hook_faults() {
  local -n _faults_ref=$2
  local -A places=()
  local -A repositories=()
  local -i place=0
  local listing
  local repository
  local id

  # shellcheck disable=SC2016 # $repo is a variable of yq, which the shell never expands.
  listing="$(yq -r '.repos[] | .repo as $repo | .hooks[] | $repo + " " + .id' "$1")"

  # An empty listing still gives one empty line to read.
  while read -r repository id; do
    if [[ -z "${id}" ]]; then
      continue
    fi

    # The checks below keep one place for each id, so a second run would hide the first.
    if [[ -v places["${id}"] ]]; then
      _faults_ref+=("${id} runs twice")
    fi

    places["${id}"]="${place}"
    repositories["${id}"]="${repository}"
    place=$((place + 1))
  done <<<"${listing}"

  if ((place == 0)); then
    _faults_ref+=('the config lists no hook')

    return 0
  fi

  if [[ ! -v places['wrap-message'] ]]; then
    _faults_ref+=('the config runs no wrap-message')

    return 0
  fi

  for id in wrap-message "${MESSAGE_HOOKS[@]}"; do
    if [[ ! -v places["${id}"] ]]; then
      _faults_ref+=("the config runs no ${id}")
    elif ((places["${id}"] < places['wrap-message'])); then
      _faults_ref+=("${id} runs before wrap-message")
    fi

    if [[ -v repositories["${id}"] && "${id}" != 'committed'
      && "${repositories["${id}"]}" != "${COMMIT_CHECKS_REPOSITORY}" ]]; then
      _faults_ref+=("${id} comes from ${repositories["${id}"]}, not from commit-checks")
    fi
  done
}

# endregion Helpers

# region The config of the repository

@test "wrap-message of commit-checks runs before each hook that reads the message" {
  # Arrange
  local -a faults=()

  # Act
  list_message_hook_faults "${REPOSITORY_ROOT}/.pre-commit-config.yaml" faults

  # Assert
  # bats prints the output of a failed test, so the list names each fault.
  printf '%s\n' "${faults[@]}"
  ((${#faults[@]} == 0))
}

# endregion The config of the repository

# region The faults that the helper names

#######################################
# Check that the list of faults names the one fault planted in the config of the repository.
#
# Arguments:
#   1: The name of the constant that holds the expression of yq that plants the fault.
#   2: The fault that the list names.
#######################################
function a_planted_fault_is_named() {
  # Arrange
  local -r config="${BATS_TEST_TMPDIR}/planted.yaml"
  local -a faults=()

  yq "${!1}" "${REPOSITORY_ROOT}/.pre-commit-config.yaml" >"${config}"

  # Act
  list_message_hook_faults "${config}" faults

  # Assert
  # bats prints the output of a failed test, so the list names each fault.
  printf '%s\n' "${faults[@]}"
  ((${#faults[@]} == 1))
  [[ "${faults[0]}" == "$2" ]]
}

bats_test_function --description 'the faults name a hook of the message that runs before wrap-message' \
  -- a_planted_fault_is_named COMMITTED_FIRST 'committed runs before wrap-message'
bats_test_function --description 'the faults name a hook of commit-checks that a local block runs' \
  -- a_planted_fault_is_named LINE_LENGTH_LOCAL 'line-length comes from local, not from commit-checks'
bats_test_function --description 'the faults name a hook of the message that the config lacks' \
  -- a_planted_fault_is_named NO_TRAILERS 'the config runs no trailers'
bats_test_function --description 'the faults name a config without wrap-message' \
  -- a_planted_fault_is_named NO_WRAP_MESSAGE 'the config runs no wrap-message'
bats_test_function --description 'the faults name a config that lists no hook' \
  -- a_planted_fault_is_named NO_HOOK 'the config lists no hook'
bats_test_function --description 'the faults name a hook of the message that runs twice' \
  -- a_planted_fault_is_named LINE_LENGTH_TWICE 'line-length runs twice'

# endregion The faults that the helper names

### End
