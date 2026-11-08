# Makefile
#
# The tasks of gkill; `make help` lists them.

SHELL := bash
# inherit_errexit keeps errexit on inside each $(...) of a recipe.
.SHELLFLAGS := -O inherit_errexit -o errexit -o nounset -o pipefail -c
.DEFAULT_GOAL := help

SCRIPT := gkill.sh
INSTALL_DIR ?= $(HOME)/.local/bin
# The command drops the extension of its file, as a link on PATH does.
INSTALL_NAME ?= gkill
# The skill teaches Claude Code to end processes with gkill, in place of pkill;
# Claude Code reads the personal skills of the user from SKILLS_DIR, in every project.
SKILL := skills/ending-processes
SKILLS_DIR ?= $(HOME)/.claude/skills
SKILL_TARGET := $(SKILLS_DIR)/$(notdir $(SKILL))

# The exit codes of the recipes, the block 80 to 89, apart from the codes of gkill.
MAKE_ERR_SKILL_DIR := 80

BATS ?= bats
SHELLCHECK ?= shellcheck
SHFMT ?= shfmt
RUMDL ?= rumdl
PLANT_FAULTS ?= plant-faults
PRE_COMMIT ?= pre-commit

# bats cannot parse the @test lines of its own files, so bash -n reads only SHELL_FILES.
SHELL_FILES := $(SCRIPT) tests/support/test-helper.bash $(wildcard tests/support/bin/*)
BATS_FILES := $(wildcard tests/*.bats)
# bats runs the tests at the same time where GNU parallel is,
# since each test keeps its files in BATS_TEST_TMPDIR and its processes to itself;
# BATS_JOBS='--jobs 1' on the command line runs them one by one.
BATS_JOBS := $(if $(shell command -v parallel),--jobs $(shell nproc))

help: ## List the tasks
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) \
	  | awk -F ':.*## ' '{ printf "  %-14s %s\n", $$1, $$2 }'

lint: lint-shell lint-md format-check ## Run every linter, and the check of the format

lint-shell: ## bash -n and ShellCheck, on the program, the tests and the stand-ins
	for file in $(SHELL_FILES); do bash -n "$${file}"; done
	$(SHELLCHECK) $(SHELL_FILES) $(BATS_FILES)

lint-md: ## rumdl, on every Markdown file, as .rumdl.toml says
	$(RUMDL) check .

format: ## Format the shell code in place, as .editorconfig says
	$(SHFMT) -w $(SHELL_FILES) $(BATS_FILES)

format-check: ## Check the format of the shell code, as .editorconfig says
	$(SHFMT) -d $(SHELL_FILES) $(BATS_FILES)

test: ## Run the tests, which start the processes that gkill ends
	$(BATS) $(BATS_JOBS) $(BATS_FILES)

# Each list of tests/faults plants its faults again in the code as the checkout holds it,
# as the skill planting-faults asks: each path that differs from HEAD goes with each list,
# and --no-renames keeps a moved file from its old path.
# A run of every fault takes long, so check leaves it out.
# plant-faults ends with the status of a missed or broken fault, so the last line,
# which counts the faults of every list, comes only where each was caught.
faults: ## Plant each fault of tests/faults again, and fail where a test misses one
	@changed_text="$$(git diff --name-only --no-renames HEAD && git ls-files --others --exclude-standard)"; \
	changed=(); \
	if [[ -n "$${changed_text}" ]]; then mapfile -t changed <<<"$${changed_text}"; fi; \
	lists=(tests/faults/*.toml); \
	for list in "$${lists[@]}"; do \
	  $(PLANT_FAULTS) "$${list}" "$${changed[@]}"; \
	done; \
	faults_count="$$(cat -- "$${lists[@]}" | grep -c -x -F '[[fault]]')"; \
	printf 'ok faults: %s of %s caught, in %s lists\n' "$${faults_count}" "$${faults_count}" "$${#lists[@]}"

check: lint test ## Run everything a change must pass

hooks: ## Install the git hooks of .pre-commit-config.yaml, for commits and their messages
	$(PRE_COMMIT) install --install-hooks

# ln -sfn would put the link of the skill inside a directory of that name,
# so a directory that is no link stops the install before it starts.
install: ## Link the program into INSTALL_DIR as gkill, and the skill into SKILLS_DIR
	if [[ -d '$(SKILL_TARGET)' && ! -L '$(SKILL_TARGET)' ]]; then \
	  printf '%s is a directory, not a link: move it aside, then run make install again\n' \
	    '$(SKILL_TARGET)' >&2; \
	  exit $(MAKE_ERR_SKILL_DIR); \
	fi
	mkdir -p -- '$(INSTALL_DIR)' '$(SKILLS_DIR)'
	ln -sfn -- '$(CURDIR)/$(SCRIPT)' '$(INSTALL_DIR)/$(INSTALL_NAME)'
	ln -sfn -- '$(CURDIR)/$(SKILL)' '$(SKILL_TARGET)'

# Only a link into this checkout goes, so a gkill or a skill of another source stays;
# a missing link is no failure, since there is nothing to remove.
uninstall: ## Remove the links that install made
	link_target="$$(readlink -- '$(INSTALL_DIR)/$(INSTALL_NAME)' || true)"; \
	  if [[ "$${link_target}" == '$(CURDIR)/$(SCRIPT)' ]]; then \
	    rm -- '$(INSTALL_DIR)/$(INSTALL_NAME)'; \
	  fi
	link_target="$$(readlink -- '$(SKILL_TARGET)' || true)"; \
	  if [[ "$${link_target}" == '$(CURDIR)/$(SKILL)' ]]; then \
	    rm -- '$(SKILL_TARGET)'; \
	  fi

.PHONY: help lint lint-shell lint-md format format-check test faults check hooks install uninstall
