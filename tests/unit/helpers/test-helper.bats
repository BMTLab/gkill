#!/usr/bin/env bats
# shellcheck shell=bash

# Test the sandbox that sandbox_setup gives each test: which repository git finds there.

bats_require_minimum_version 1.11.0

# shellcheck source=../../helpers/test-helper.bash
source "${BATS_TEST_DIRNAME}/../../helpers/test-helper.bash"

# region Setup

#######################################
# Give the test the sandbox that it tests.
#######################################
function setup() {
  sandbox_setup
}

# endregion Setup

# region Git

# Regression: under git rebase --exec, the tests of a project wrote into its own repository.
@test "git in a test stays in its own folder, whatever repository the caller names" {
  # Arrange: a repository of the caller, and a folder for another sandbox.
  local -r caller="${BATS_TEST_TMPDIR}/caller"
  local -r inner="${BATS_TEST_TMPDIR}/inner"

  git init --quiet -- "${caller}"
  mkdir -- "${inner}"

  # Act: a test makes its sandbox and a repository while GIT_DIR names that of the caller.
  (
    export GIT_DIR="${caller}/.git"
    BATS_TEST_TMPDIR="${inner}"
    sandbox_setup
    git init --quiet -- "${inner}/nested"
  )

  # Assert
  [[ -d "${inner}/nested/.git" ]]
}

# endregion Git
