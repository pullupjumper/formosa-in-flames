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
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IGNORED_DIRS = (".git", "node_modules", "slim", "htmls-app", "__pycache__")
TEST_TIMEOUT_SEC = 20

# (pattern, replacement) pairs; the first match of each pattern in a line yields one mutant
SWAPS = [
    (r"==", "~="), (r"~=", "=="), (r"<=", ">"), (r">=", "<"),
    (r"(?<![<=~>-])<(?![=<])", ">="), (r"(?<![<=~>-])>(?![=>])", "<="),
    (r"\band\b", "or"), (r"\bor\b", "and"),
    (r"\btrue\b", "false"), (r"\bfalse\b", "true"),
    (r"\bnot\s+", ""),
    (r" \+ ", " - "), (r" - ", " + "), (r" \* ", " / "),
]

SKIP_DELETE = re.compile(
    r"^(end|else|elseif|then|do|local function|function|if|for|while|repeat|until|return|\}|\{|\)"
    r"|local \w+\s*=\s*require)"
)


def generate_mutants(lines):
    """Yield (line_index, kind, replacement_line) for every mutant of a file."""
    for i, line in enumerate(lines):
        stripped = line.strip()
        if not stripped or stripped.startswith("--"):
            continue
        indent = line[: len(line) - len(line.lstrip())]
        code = line.split("--")[0]

        if (not SKIP_DELETE.match(stripped)
                and not stripped.endswith(("{", ",", "(", "and", "or"))
                and not stripped.startswith(("local ", "}"))):
            yield (i, "delete", indent + "-- MUT")

        match = re.match(r"^(\s*)return\s+(.+)$", line)
        if match and match.group(2) not in ("nil", "false", "true"):
            yield (i, "return-nil", match.group(1) + "return nil")

        for pattern, replacement in SWAPS:
            found = re.search(pattern, code)
            if found:
                yield (i, f"swap {pattern}->{replacement}", line[: found.start()] + replacement + line[found.end():])

        number = re.search(r"(?<![\w.\"'])(\d+)(?![\w.\"'])", code)
        if number:
            yield (i, "num+1", line[: number.start()] + str(int(number.group(1)) + 1) + line[number.end():])


def make_workdir(base, name):
    target = os.path.join(base, name)
    if os.path.exists(target):
        shutil.rmtree(target)
    shutil.copytree(ROOT, target, ignore=shutil.ignore_patterns(*IGNORED_DIRS), symlinks=True)
    return target


def run_specs(workdir, spec):
    """Return the set of failing test names, or None on timeout."""
    proc = subprocess.Popen(
        ["busted", "--lua=luajit", spec, "-o", "TAP"],
        cwd=workdir, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, start_new_session=True,
    )
    try:
        out, _ = proc.communicate(timeout=TEST_TIMEOUT_SEC)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        proc.communicate()
        return None
    return {m.group(1) for line in out.splitlines() if (m := re.match(r"not ok \d+ - (.*)", line))}


def is_valid_lua(path):
    result = subprocess.run(
        ["luajit", "-e", "assert(loadfile(os.getenv('MUTATED_FILE')))"],
        capture_output=True, env={**os.environ, "MUTATED_FILE": path},
    )
    return result.returncode == 0


def run_bucket(args):
    base, name, spec, jobs = args
    workdir = make_workdir(base, name)
    results = []
    for rel_file, index, kind, new_line in jobs:
        path = os.path.join(workdir, rel_file)
        with open(path, encoding="utf-8") as handle:
            original = handle.read()
        lines = original.split("\n")
        old_line = lines[index]
        lines[index] = new_line
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines))
        try:
            if not is_valid_lua(path):
                outcome, failed = "invalid", set()
            else:
                failed = run_specs(workdir, spec)
                if failed is None:
                    outcome, failed = "timeout", set()
                else:
                    outcome = "killed" if failed else "survived"
        finally:
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(original)
        results.append((rel_file, index + 1, kind, old_line.strip(), outcome, sorted(failed)))
    return results


def list_passing_tests(spec):
    out = subprocess.run(
        ["busted", "--lua=luajit", spec, "-o", "TAP"], cwd=ROOT, capture_output=True, text=True
    ).stdout
    return [m.group(1) for line in out.splitlines() if (m := re.match(r"ok \d+ - (.*)", line))]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--src", required=True, help="source directory to mutate, relative to the repo root")
    parser.add_argument("--spec", required=True, help="spec path to run, relative to the repo root")
    parser.add_argument("--files", help="comma-separated source file names (without .lua) to limit the run")
    parser.add_argument("--jobs", type=int, default=min(10, os.cpu_count() or 4), help="parallel workers")
    parser.add_argument("--out", default="mutation_results.json", help="JSON result file")
    args = parser.parse_args()

    only = set(args.files.split(",")) if args.files else None
    base = tempfile.mkdtemp(prefix="mutate_lua_")
    try:
        baseline = run_specs(make_workdir(base, "baseline"), args.spec)
        if baseline != set():
            sys.exit(f"Specs are not green before mutating: {baseline}")

        jobs = []
        src_dir = os.path.join(ROOT, args.src)
        for name in sorted(os.listdir(src_dir)):
            if not name.endswith(".lua") or (only and name[:-4] not in only):
                continue
            rel_file = os.path.join(args.src, name)
            with open(os.path.join(ROOT, rel_file), encoding="utf-8") as handle:
                lines = handle.read().split("\n")
            jobs.extend((rel_file, i, kind, new) for i, kind, new in generate_mutants(lines))

        print(f"mutants: {len(jobs)}", file=sys.stderr)
        buckets = [(base, f"w{k}", args.spec, jobs[k::args.jobs]) for k in range(args.jobs)]
        results = []
        with ThreadPoolExecutor(args.jobs) as pool:
            for part in pool.map(run_bucket, buckets):
                results.extend(part)
    finally:
        shutil.rmtree(base, ignore_errors=True)

    with open(args.out, "w", encoding="utf-8") as handle:
        json.dump(results, handle)

    counts = collections.Counter(r[4] for r in results)
    print(dict(counts))

    if only is None:
        kills = collections.Counter(name for r in results for name in r[5])
        never_red = [t for t in list_passing_tests(args.spec) if kills[t] == 0]
        print(f"tests never red under any mutant: {len(never_red)}")
        for name in never_red:
            print(f"  {name}")

    survivors = collections.Counter(os.path.basename(r[0]) for r in results if r[4] == "survived")
    print("survivors per file:")
    for name, count in survivors.most_common():
        print(f"  {name}: {count}")


if __name__ == "__main__":
    main()
