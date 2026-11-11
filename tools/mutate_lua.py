#!/usr/bin/env python3
"""
Line-level mutation testing for the Lua sources.

Break one source line at a time, run the busted specs, and record which tests go red.
A mutant that no test catches ("survived") marks behavior that nothing guards.
A test that never goes red under any mutant guards nothing.

Everything runs in copies under a temp directory; the working tree is never modified.

Usage (from anywhere):
    python3 tools/mutate_lua.py --src src/modules/landingOps --spec spec/modules/landingOps
    python3 tools/mutate_lua.py --src src/modules/landingOps --spec spec/modules/landingOps \
        --files heliWave,laneGeometry --out /tmp/mut.json

Limits: mutants are made with regexes, not a parser, so some survivors are equivalent
(a changed initial value that cannot change the result) and need a human look.
"""

import argparse
import collections
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
from typing import NamedTuple

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IGNORED_DIRS = (".git", "node_modules", "slim", "htmls-app", "__pycache__")
TEST_TIMEOUT_SEC = 20

# (pattern, replacement) pairs; the first match of each pattern in a line yields one mutant
SWAPS = [
    (r"==", "~="),
    (r"~=", "=="),
    (r"<=", ">"),
    (r">=", "<"),
    (r"(?<![<=~>-])<(?![=<])", ">="),
    (r"(?<![<=~>-])>(?![=>])", "<="),
    (r"\band\b", "or"),
    (r"\bor\b", "and"),
    (r"\btrue\b", "false"),
    (r"\bfalse\b", "true"),
    (r"\bnot\s+", ""),
    (r" \+ ", " - "),
    (r" - ", " + "),
    (r" \* ", " / "),
]

SKIP_DELETE = re.compile(
    r"^(end|else|elseif|then|do|local function|function|if|for|while|repeat|until|return|\}|\{|\)|local \w+\s*=\s*require)"
)


class Mutant(NamedTuple):
    rel_file: str
    line_index: int  # zero-based
    kind: str
    new_line: str


class Result(NamedTuple):
    rel_file: str
    line: int  # one-based line number
    kind: str
    original: str
    outcome: str  # killed | survived | invalid | timeout
    failed_tests: list[str]


class Bucket(NamedTuple):
    base: str
    name: str
    spec: str
    mutants: list[Mutant]


class Args(argparse.Namespace):
    src: str = ""
    spec: str = ""
    files: str | None = None
    jobs: int = 1
    out: str = ""


def generate_mutants(rel_file: str, lines: list[str]) -> Iterator[Mutant]:
    """Yield every mutant of one file."""
    for i, line in enumerate(lines):
        stripped = line.strip()
        if not stripped or stripped.startswith("--"):
            continue
        indent = line[: len(line) - len(line.lstrip())]
        code = line.split("--")[0]

        if (
            not SKIP_DELETE.match(stripped)
            and not stripped.endswith(("{", ",", "(", "and", "or"))
            and not stripped.startswith(("local ", "}"))
        ):
            yield Mutant(rel_file, i, "delete", indent + "-- MUT")

        match = re.match(r"^(\s*)return\s+(.+)$", line)
        if match and match.group(2) not in ("nil", "false", "true"):
            yield Mutant(rel_file, i, "return-nil", match.group(1) + "return nil")

        for pattern, replacement in SWAPS:
            found = re.search(pattern, code)
            if found:
                new_line = line[: found.start()] + replacement + line[found.end() :]
                yield Mutant(rel_file, i, f"swap {pattern}->{replacement}", new_line)

        number = re.search(r"(?<![\w.\"'])(\d+)(?![\w.\"'])", code)
        if number:
            bumped = str(int(number.group(1)) + 1)
            new_line = line[: number.start()] + bumped + line[number.end() :]
            yield Mutant(rel_file, i, "num+1", new_line)


def make_workdir(base: str, name: str) -> str:
    target = os.path.join(base, name)
    if os.path.exists(target):
        shutil.rmtree(target)
    _ = shutil.copytree(
        ROOT, target, ignore=shutil.ignore_patterns(*IGNORED_DIRS), symlinks=True
    )
    return target


def run_specs(workdir: str, spec: str) -> set[str] | None:
    """Return the set of failing test names, or None on timeout."""
    proc = subprocess.Popen(
        ["busted", "--lua=luajit", spec, "-o", "TAP"],
        cwd=workdir,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        start_new_session=True,
    )
    try:
        out, _ = proc.communicate(timeout=TEST_TIMEOUT_SEC)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        _ = proc.communicate()
        return None
    return {
        m.group(1)
        for line in out.splitlines()
        if (m := re.match(r"not ok \d+ - (.*)", line))
    }


def is_valid_lua(path: str) -> bool:
    result = subprocess.run(
        ["luajit", "-e", "assert(loadfile(os.getenv('MUTATED_FILE')))"],
        check=False,
        capture_output=True,
        env={**os.environ, "MUTATED_FILE": path},
    )
    return result.returncode == 0


def write_text(path: str, text: str) -> None:
    with open(path, "w", encoding="utf-8") as handle:
        _ = handle.write(text)


_done_lock = threading.Lock()
_done_count = 0


def report_progress(total: int) -> None:
    global _done_count
    with _done_lock:
        _done_count += 1
        if _done_count % 10 == 0 or _done_count == total:
            print(f"done {_done_count}/{total}", file=sys.stderr, flush=True)


def run_bucket(bucket: Bucket, total: int) -> list[Result]:
    workdir = make_workdir(bucket.base, bucket.name)
    results: list[Result] = []
    for mutant in bucket.mutants:
        path = os.path.join(workdir, mutant.rel_file)
        with open(path, encoding="utf-8") as handle:
            original = handle.read()
        lines = original.split("\n")
        old_line = lines[mutant.line_index]
        lines[mutant.line_index] = mutant.new_line
        write_text(path, "\n".join(lines))
        failed: set[str] = set()
        try:
            if not is_valid_lua(path):
                outcome = "invalid"
            else:
                run_result = run_specs(workdir, bucket.spec)
                if run_result is None:
                    outcome = "timeout"
                else:
                    failed = run_result
                    outcome = "killed" if failed else "survived"
        finally:
            write_text(path, original)
        results.append(
            Result(
                mutant.rel_file,
                mutant.line_index + 1,
                mutant.kind,
                old_line.strip(),
                outcome,
                sorted(failed),
            )
        )
        report_progress(total)
    return results


def list_passing_tests(spec: str) -> list[str]:
    out = subprocess.run(
        ["busted", "--lua=luajit", spec, "-o", "TAP"],
        check=False,
        cwd=ROOT,
        capture_output=True,
        text=True,
    ).stdout
    return [
        m.group(1)
        for line in out.splitlines()
        if (m := re.match(r"ok \d+ - (.*)", line))
    ]


def parse_args() -> Args:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    _ = parser.add_argument(
        "--src",
        required=True,
        help="source directory to mutate, relative to the repo root",
    )
    _ = parser.add_argument(
        "--spec", required=True, help="spec path to run, relative to the repo root"
    )
    _ = parser.add_argument(
        "--files",
        help="comma-separated source file names (without .lua) to limit the run",
    )
    _ = parser.add_argument(
        "--jobs",
        type=int,
        default=min(10, os.cpu_count() or 4),
        help="parallel workers",
    )
    _ = parser.add_argument(
        "--out", default="mutation_results.json", help="JSON result file"
    )
    return parser.parse_args(namespace=Args())


def collect_mutants(src: str, only: set[str] | None) -> list[Mutant]:
    mutants: list[Mutant] = []
    for name in sorted(os.listdir(os.path.join(ROOT, src))):
        if not name.endswith(".lua") or (only and name[:-4] not in only):
            continue
        rel_file = os.path.join(src, name)
        with open(os.path.join(ROOT, rel_file), encoding="utf-8") as handle:
            lines = handle.read().split("\n")
        mutants.extend(generate_mutants(rel_file, lines))
    return mutants


def main() -> None:
    args = parse_args()
    only = set(args.files.split(",")) if args.files else None
    base = tempfile.mkdtemp(prefix="mutate_lua_")
    results: list[Result] = []
    try:
        baseline = run_specs(make_workdir(base, "baseline"), args.spec)
        if baseline != set():
            sys.exit(f"Specs are not green before mutating: {baseline}")

        mutants = collect_mutants(args.src, only)
        print(f"mutants: {len(mutants)}", file=sys.stderr)
        buckets = [
            Bucket(base, f"w{k}", args.spec, mutants[k :: args.jobs])
            for k in range(args.jobs)
        ]
        with ThreadPoolExecutor(args.jobs) as pool:
            for part in pool.map(lambda b: run_bucket(b, len(mutants)), buckets):
                results.extend(part)
    finally:
        shutil.rmtree(base, ignore_errors=True)

    with open(args.out, "w", encoding="utf-8") as handle:
        json.dump(results, handle)

    print(dict(collections.Counter(r.outcome for r in results)))

    if only is None:
        kills = collections.Counter(name for r in results for name in r.failed_tests)
        never_red = [t for t in list_passing_tests(args.spec) if kills[t] == 0]
        print(f"tests never red under any mutant: {len(never_red)}")
        for name in never_red:
            print(f"  {name}")

    survivors = collections.Counter(
        os.path.basename(r.rel_file) for r in results if r.outcome == "survived"
    )
    print("survivors per file:")
    for name, count in survivors.most_common():
        print(f"  {name}: {count}")


if __name__ == "__main__":
    main()
