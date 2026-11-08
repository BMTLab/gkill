#!/usr/bin/env python3
"""Plant each fault of a list in a copy of this repository, and run the tests that must catch it.

Usage: tests/faults/plant.py LIST...

A list is a TOML file of [[fault]] tables. A fault names the file that it changes,
the old text, which stands in that file once, or as often as its count says,
the new text, which breaks the code, the bats file of its tests in tests,
and a filter, a regular expression of the names of the tests that must catch it.

The runner copies the repository into a temporary folder, without .git and .claude,
plants each fault alone there, runs bats on the tests of its filter,
and puts the file back, so the checkout stays as it is.
A fault is CAUGHT where one of its tests fails, and MISSED where they all pass.
It is BROKEN where its old text does not stand in its file as often as its count says,
where its filter starts with a dash, which bats reads as flags of its own,
or where bats runs no test, prints no plan, or runs over the time limit.
stdout gets a line for each fault, and after each list a line that counts its caught faults,
as "caught 51 of 51 faults of tests/faults/gkill.toml".

It runs on Python 3.11 or newer, for tomllib, and needs bats on PATH.

Exit codes:
  0   every fault was caught
  10  EXIT_USAGE: a wrong command line
  20  EXIT_LIST: a list that cannot be read, or that holds no fault
  30  EXIT_MISSED: a fault was missed or broken
  40  EXIT_NO_BATS: bats is not on PATH
"""

import argparse
import contextlib
import os
import re
import shutil
import signal

# ruff: ignore[suspicious-subprocess-import], plant.py exists to run bats.
import subprocess
import sys
import tempfile
import tomllib
from dataclasses import dataclass
from pathlib import Path
from typing import NoReturn, Self

EXIT_USAGE = 10
EXIT_LIST = 20
EXIT_MISSED = 30
EXIT_NO_BATS = 40

# This file lies in tests/faults of the repository that it copies.
REPOSITORY = Path(__file__).resolve().parents[2]
# The history of git, and the worktrees that Claude Code keeps in .claude, stay out of the copy.
COPY_IGNORED = (".git", ".claude")
# The keys of a fault that hold text: each one but new holds some, as a fault may drop a line.
TEXT_KEYS = ("name", "file", "old", "new", "tests", "filter")
# Each test of gkill stops after 30 s, so the tests of one fault get this long in all.
RUN_TIMEOUT_SECONDS = 600
# A group that TERM leaves running gets KILL after this long.
STOP_TIMEOUT_SECONDS = 10
# The TAP of bats opens with its plan, 1..N, and marks each failed test with "not ok".
PLAN_PATTERN = re.compile(rb"^1\.\.(\d+)$", re.MULTILINE)
FAILED_PATTERN = re.compile(rb"^not ok ", re.MULTILINE)


class UsageError(Exception):
    """A wrong command line, which ends the run with EXIT_USAGE."""


class ListError(Exception):
    """A list that cannot be read, or that holds no fault, which ends the run with EXIT_LIST."""


class ArgumentParser(argparse.ArgumentParser):
    """An argument parser that raises UsageError where argparse would exit with 2."""

    # ruff: ignore[no-self-use], argparse calls error on its parser, so it stays a method.
    def error(self, message: str) -> NoReturn:
        """Raise UsageError with the words of argparse.

        Parameters
        ----------
        message
            What argparse found wrong in the command line.

        Raises
        ------
        UsageError
            Always.
        """
        raise UsageError(message)


@dataclass(frozen=True, slots=True)
class Fault:
    """A fault of a list: the text that it changes, and the tests that must catch it."""

    name: str
    file: str
    old: str
    new: str
    tests: str
    test_filter: str
    count: int

    @classmethod
    def from_table(cls, table: object, list_path: Path) -> Self:
        """Build a fault from a [[fault]] table of a list, and check the type of each key.

        Parameters
        ----------
        table
            The table, as tomllib reads it.
        list_path
            The list that holds the table, for the message of a wrong one.

        Returns
        -------
        Self
            The fault.

        Raises
        ------
        ListError
            Where the table lacks a text, holds a value of a wrong type, or a count below 1.
        """
        if not isinstance(table, dict):
            message = f"{list_path}: a [[fault]] is no table"
            raise ListError(message)

        texts: dict[str, str] = {}
        wrong_keys: list[str] = []

        for key in TEXT_KEYS:
            value = table.get(key)

            if isinstance(value, str) and (value or key == "new"):
                texts[key] = value
            else:
                wrong_keys.append(key)

        if wrong_keys:
            message = f"{list_path}: the fault {table.get('name')!r} needs text in {wrong_keys}"
            raise ListError(message)

        count = table.get("count", 1)

        # A bool of TOML is an int to Python too.
        if isinstance(count, bool) or not isinstance(count, int) or count < 1:
            message = f"{list_path}: the fault {texts['name']!r} needs a count of 1 or more"
            raise ListError(message)

        return cls(
            name=texts["name"],
            file=texts["file"],
            old=texts["old"],
            new=texts["new"],
            tests=texts["tests"],
            test_filter=texts["filter"],
            count=count,
        )


@dataclass(frozen=True, slots=True)
class BatsRun:
    """What a run of bats showed: the tests of its plan, and how many of them failed."""

    planned: int | None
    failed: int
    is_timed_out: bool
    first_line: str


@dataclass(frozen=True, slots=True)
class Verdict:
    """The verdict on a fault: the line of the report, and whether its tests caught it."""

    line: str
    is_caught: bool


def read_faults(list_path: Path) -> list[Fault]:
    """Read the faults of a list.

    Parameters
    ----------
    list_path
        The list, a TOML file of [[fault]] tables.

    Returns
    -------
    list[Fault]
        The faults, in the order of the list.

    Raises
    ------
    ListError
        Where the list cannot be read, is no TOML, or holds no fault.
    """
    try:
        with list_path.open("rb") as list_file:
            document = tomllib.load(list_file)
    except OSError as error:
        message = f"{list_path}: {error.strerror or error}"
        raise ListError(message) from error
    except (tomllib.TOMLDecodeError, UnicodeDecodeError) as error:
        message = f"{list_path}: {error}"
        raise ListError(message) from error

    tables = document.get("fault")

    if not isinstance(tables, list) or not tables:
        message = f"{list_path}: holds no [[fault]]"
        raise ListError(message)

    return [Fault.from_table(table, list_path) for table in tables]


def bats_environment() -> dict[str, str]:
    """Build the environment of a run of bats, without the traces of a bats that runs this script.

    A bats that runs this script, as tests/plant.bats does, sets BATS_* for its own run,
    and puts its libexec folder first on PATH, where its inner bats needs those settings.
    Both go, so that the run here starts the bats of the user afresh.

    Returns
    -------
    dict[str, str]
        The environment, under LC_ALL=C, which keeps the TAP of bats in one form.
    """
    libexec = os.environ.get("BATS_LIBEXEC")
    environment = {key: value for key, value in os.environ.items() if not key.startswith("BATS_")}
    folders = environment.get("PATH", "").split(os.pathsep)
    environment["PATH"] = os.pathsep.join(folder for folder in folders if folder != libexec)
    environment["LC_ALL"] = "C"

    return environment


def stop_group(process: subprocess.Popen[bytes]) -> None:
    """Stop a run of bats and every process of its group: TERM first, then KILL.

    Parameters
    ----------
    process
        The run, which leads a group of its own.
    """
    # The group may have ended between the timeout and now.
    with contextlib.suppress(ProcessLookupError):
        os.killpg(process.pid, signal.SIGTERM)

    try:
        process.wait(timeout=STOP_TIMEOUT_SECONDS)
    except subprocess.TimeoutExpired:
        with contextlib.suppress(ProcessLookupError):
            os.killpg(process.pid, signal.SIGKILL)

        process.wait(timeout=STOP_TIMEOUT_SECONDS)


def run_bats(bats: str, copy: Path, fault: Fault) -> BatsRun:
    """Run the tests of a fault in the copy, and read their plan and failures from the TAP.

    Parameters
    ----------
    bats
        The path of bats.
    copy
        The copy of the repository, which holds the planted fault.
    fault
        The fault, whose tests and filter bats runs.

    Returns
    -------
    BatsRun
        The plan, None where bats printed none, and the count of the failed tests.

    Raises
    ------
    ValueError
        Where copy is no folder.
    """
    if not copy.is_dir():
        message = f"copy is no folder: {copy}"
        raise ValueError(message)

    command = [bats, "--tap", "--filter", fault.test_filter, fault.tests]

    # bats starts processes of its own, so the run leads a group, which a timeout stops whole.
    # ruff: ignore[subprocess-without-shell-equals-true], the command is an argv list of bats.
    with subprocess.Popen(
        command,
        cwd=copy,
        env=bats_environment(),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
    ) as process:
        try:
            output, errors = process.communicate(timeout=RUN_TIMEOUT_SECONDS)
        except subprocess.TimeoutExpired:
            stop_group(process)

            return BatsRun(planned=None, failed=0, is_timed_out=True, first_line="")

    # The plan stands on stdout alone: bats writes an error, such as "Found no tests",
    # to stderr without a newline, which would join the plan in one stream.
    plan = PLAN_PATTERN.search(output)
    lines = (errors or output).decode(errors="replace").splitlines()

    return BatsRun(
        planned=int(plan.group(1)) if plan else None,
        failed=len(FAILED_PATTERN.findall(output)),
        is_timed_out=False,
        first_line=lines[0] if lines else "",
    )


def judge(fault: Fault, run: BatsRun) -> Verdict:
    """Judge a fault by the run of its tests.

    Parameters
    ----------
    fault
        The fault.
    run
        The run of its tests, with the fault planted.

    Returns
    -------
    Verdict
        CAUGHT where a test failed, MISSED where every test passed,
        and BROKEN where the run cannot tell.
    """
    if run.is_timed_out:
        return Verdict(
            f"BROKEN {fault.name}: its tests ran over {RUN_TIMEOUT_SECONDS} s", is_caught=False
        )

    if run.planned is None:
        return Verdict(
            f"BROKEN {fault.name}: bats printed no plan: {run.first_line}", is_caught=False
        )

    if run.planned == 0:
        return Verdict(
            f"BROKEN {fault.name}: its filter selects no test of {fault.tests}", is_caught=False
        )

    if run.failed > 0:
        return Verdict(
            f"CAUGHT {fault.name}: {run.failed} of {run.planned} tests failed", is_caught=True
        )

    return Verdict(
        f"MISSED {fault.name}: {run.planned} of {run.planned} tests passed", is_caught=False
    )


def plant(bats: str, copy: Path, fault: Fault) -> Verdict:
    """Plant a fault in the copy, run its tests, and put the file back.

    Parameters
    ----------
    bats
        The path of bats.
    copy
        The copy of the repository.
    fault
        The fault to plant.

    Returns
    -------
    Verdict
        The verdict on the fault.
    """
    # bats reads a filter that starts with a dash as a pack of its own flags.
    if fault.test_filter.startswith("-"):
        return Verdict(f"BROKEN {fault.name}: its filter starts with a dash", is_caught=False)

    path = copy / fault.file

    try:
        original = path.read_bytes()
    except OSError as error:
        return Verdict(
            f"BROKEN {fault.name}: {fault.file}: {error.strerror or error}", is_caught=False
        )

    old = fault.old.encode()
    found = original.count(old)

    if found != fault.count:
        reason = f"its old text stands {found} times in {fault.file}, not {fault.count}"
        return Verdict(f"BROKEN {fault.name}: {reason}", is_caught=False)

    path.write_bytes(original.replace(old, fault.new.encode()))

    try:
        run = run_bats(bats, copy, fault)
    finally:
        path.write_bytes(original)

    return judge(fault, run)


def plant_lists(bats: str, lists: list[tuple[Path, list[Fault]]]) -> int:
    """Plant each fault of each list in one copy of the repository, and print the report.

    Parameters
    ----------
    bats
        The path of bats.
    lists
        Each list, with its faults.

    Returns
    -------
    int
        0 where every fault was caught, or EXIT_MISSED.

    Raises
    ------
    ValueError
        Where lists is empty.
    """
    if not lists:
        message = "lists is empty"
        raise ValueError(message)

    is_every_fault_caught = True

    with tempfile.TemporaryDirectory(prefix="plant-") as folder:
        copy = Path(folder) / REPOSITORY.name
        shutil.copytree(
            REPOSITORY, copy, symlinks=True, ignore=shutil.ignore_patterns(*COPY_IGNORED)
        )

        for list_path, faults in lists:
            caught = 0

            for fault in faults:
                verdict = plant(bats, copy, fault)
                sys.stdout.write(f"{verdict.line}\n")
                sys.stdout.flush()

                if verdict.is_caught:
                    caught += 1

            sys.stdout.write(f"caught {caught} of {len(faults)} faults of {list_path}\n")
            is_every_fault_caught = is_every_fault_caught and caught == len(faults)

    return 0 if is_every_fault_caught else EXIT_MISSED


def main(argv: list[str]) -> int:
    """Plant the faults of the lists that the command line names, and report each one.

    Parameters
    ----------
    argv
        The arguments of the command line, without the name of the program.

    Returns
    -------
    int
        0 where every fault was caught, or the exit code of the failure.
    """
    parser = ArgumentParser(
        prog="plant.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("lists", nargs="+", type=Path, metavar="LIST", help="a list of faults")

    try:
        arguments = parser.parse_args(argv)
        lists = [(list_path, read_faults(list_path)) for list_path in arguments.lists]
    except UsageError as error:
        sys.stderr.write(f"plant.py: {error}: see plant.py --help\n")
        return EXIT_USAGE
    except ListError as error:
        sys.stderr.write(f"plant.py: {error}\n")
        return EXIT_LIST

    bats = shutil.which("bats", path=bats_environment()["PATH"])

    if bats is None:
        sys.stderr.write("plant.py: bats is not on PATH: install bats-core\n")
        return EXIT_NO_BATS

    return plant_lists(bats, lists)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
