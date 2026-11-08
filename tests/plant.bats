#!/usr/bin/env bats
# shellcheck shell=bash

# Test tests/faults/plant.py, the runner of the fault lists:
# its verdict on each fault, its exit codes, and its copy of the repository.
#
# The lists of tests/support/faults plant their faults in the lines of gkill.sh
# that the test of --version covers, so each run starts no process of gkill.

bats_require_minimum_version 1.11.0

# shellcheck source=support/test-helper.bash
source "${BATS_TEST_DIRNAME}/support/test-helper.bash"

# region Setup

# A run copies the repository and runs one test of gkill; a hang ends after 60 s.
# shellcheck disable=SC2034 # bats reads it.
BATS_TEST_TIMEOUT=60

# The exit codes of plant.py, as its --help names them.
readonly PLANT_EXIT_USAGE=10
readonly PLANT_EXIT_LIST=20
readonly PLANT_EXIT_MISSED=30

#######################################
# Give the test a sandbox, and name the runner and its lists.
#
# Globals:
#   RUNNER: The runner of the fault lists.
#   LISTS: The folder of the lists of these tests.
#######################################
function setup() {
  sandbox_setup
  RUNNER="${REPOSITORY_ROOT}/tests/faults/plant.py"
  LISTS="${SUPPORT_DIRECTORY}/faults"
}

#######################################
# End each process that the test left running.
#######################################
function teardown() {
  sandbox_teardown
}

# endregion Setup

# region Verdicts

@test "plant.py reports a fault that a test fails on as CAUGHT, and succeeds" {
  # Arrange: the fault cuts the version that --version prints.

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/caught.toml"

  # Assert
  assert_success
  assert_output_contains 'CAUGHT the version is cut: 1 of 1 tests failed'
  assert_output_contains "caught 1 of 1 faults of ${LISTS}/caught.toml"
}

@test "plant.py reports a fault that every test passes as MISSED, and fails" {
  # Arrange: the fault changes a comment, which no test reads.

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/missed.toml"

  # Assert
  assert_failure "${PLANT_EXIT_MISSED}"
  assert_output_contains 'MISSED a comment changes: 1 of 1 tests passed'
  assert_output_contains 'caught 0 of 1 faults'
}

@test "plant.py reports a fault whose old text is missing as BROKEN" {
  # Arrange: the old text of the fault stands nowhere in gkill.sh.

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/missing-text.toml"

  # Assert
  assert_failure "${PLANT_EXIT_MISSED}"
  assert_output_contains 'BROKEN the text is missing: its old text stands 0 times in gkill.sh, not 1'
}

@test "plant.py reports a fault whose filter selects no test as BROKEN" {
  # Arrange: no test of tests/gkill.bats has the name of the filter.

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/no-test.toml"

  # Assert
  assert_failure "${PLANT_EXIT_MISSED}"
  assert_output_contains 'BROKEN no test is selected: its filter selects no test of tests/gkill.bats'
}

@test "plant.py reports a fault whose filter starts with a dash as BROKEN" {
  # Arrange: bats would read the filter as a pack of its own flags.

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/dash-filter.toml"

  # Assert
  assert_failure "${PLANT_EXIT_MISSED}"
  assert_output_contains 'BROKEN the filter starts with a dash: its filter starts with a dash'
}

# endregion Verdicts

# region Copy

@test "plant.py puts the file back before it plants the next fault" {
  # Arrange: both faults of the list change the same line of gkill.sh.

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/same-text.toml"

  # Assert
  assert_success
  assert_output_contains 'caught 2 of 2 faults'
}

@test "plant.py writes nothing in the checkout" {
  # Arrange: the time of the last change of gkill.sh, to the nanosecond.
  local -r program="${REPOSITORY_ROOT}/gkill.sh"
  local changed_before=''
  local changed_after=''

  changed_before="$(stat -c '%.9Y' -- "${program}")"

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/caught.toml"

  # Assert
  changed_after="$(stat -c '%.9Y' -- "${program}")"
  assert_success
  if [[ "${changed_after}" != "${changed_before}" ]]; then
    fail_with_report "gkill.sh changed at ${changed_after}, not ${changed_before}"
  fi
}

# endregion Copy

# region Error model

@test "plant.py fails with EXIT_LIST for a list that holds no fault" {
  # Arrange: the list holds an empty array of faults.

  # Act
  run --separate-stderr "${RUNNER}" "${LISTS}/empty.toml"

  # Assert
  assert_failure "${PLANT_EXIT_LIST}"
  assert_stderr_contains 'holds no [[fault]]'
}

@test "plant.py fails with EXIT_USAGE without a list" {
  # Arrange: the command line names no list.

  # Act
  run --separate-stderr "${RUNNER}"

  # Assert
  assert_failure "${PLANT_EXIT_USAGE}"
  assert_stderr_contains 'see plant.py --help'
}

# endregion Error model

### End
