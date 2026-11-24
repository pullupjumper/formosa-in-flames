"""Check the layout rules of docs/coding-style.md section 9 in Lua files.

Every rule of the section is checked here. Which statements may sit right below each other follows
the default rules of the Go linter wsl (https://github.com/bombsimon/wsl), translated to Lua.

Usage:
  python3 tools/check_layout.py              # uncommitted lines of Lua files under src/
  python3 tools/check_layout.py --base main  # lines changed since the merge base with main
  python3 tools/check_layout.py --all        # every line of every Lua file under src/
  python3 tools/check_layout.py FILE...      # every line of the given files

Only changed lines are reported by default, so old code is fixed when it is touched, not all at once.

Exit code 1 when a file breaks a rule.
"""

import argparse
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXCLUDED = {"src/core/gKH_State_Standalone.lua"}

BLOCK_KINDS = {"if", "for", "while", "do", "repeat"}
ONE_LINE_KINDS = {"if", "for", "while"}
CONTINUATION_ENDINGS = (
    "and",
    "or",
    "..",
    ",",
    "=",
    "+",
    "-",
    "*",
    "/",
    "(",
    "{",
    "[",
    "not",
)
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
LONG_OPEN = re.compile(r"\[(=*)\[")


@dataclass
class Frame:
    kind: str
    start: int
    parent: "Frame | None"
    depth: int
    end: int = -1
    awaits_do: bool = False


@dataclass
class Source:
    raw: list[str]
    code: list[str]
    in_long: list[bool]
    frames: list[Frame] = field(default_factory=list)
    statement_frame: dict[int, "Frame | None"] = field(default_factory=dict)

    def is_blank(self, i: int) -> bool:
        return (
            0 <= i < len(self.raw) and not self.in_long[i] and self.raw[i].strip() == ""
        )

    def first_word(self, i: int) -> str:
        match = IDENT.match(self.code[i].strip())
        return match.group(0) if match else ""


def strip_strings_and_comments(lines: list[str]) -> tuple[list[str], list[bool]]:
    """Blank out string and comment text so keywords inside them are not counted."""
    code_lines: list[str] = []
    in_long_flags: list[bool] = []
    long_close = None

    for line in lines:
        in_long_flags.append(long_close is not None)
        out: list[str] = []
        i = 0

        while i < len(line):
            if long_close:
                close_at = line.find(long_close, i)
                if close_at < 0:
                    i = len(line)
                    break
                i = close_at + len(long_close)
                long_close = None
                out.append('""')
                continue

            if line.startswith("--", i):
                opener = LONG_OPEN.match(line, i + 2)
                if opener:
                    long_close = "]" + opener.group(1) + "]"
                    i = opener.end()
                    continue
                break

            char = line[i]
            if char in "'\"":
                j = i + 1
                while j < len(line) and line[j] != char:
                    j += 2 if line[j] == "\\" else 1
                out.append('""')
                i = j + 1
                continue

            opener = LONG_OPEN.match(line, i)
            if opener:
                long_close = "]" + opener.group(1) + "]"
                i = opener.end()
                continue

            out.append(char)
            i += 1

        code_lines.append("".join(out))

    return code_lines, in_long_flags


def ends_with_continuation(code: str) -> bool:
    stripped = code.rstrip()
    for ending in CONTINUATION_ENDINGS:
        if stripped.endswith(ending):
            is_word = ending.isalpha()
            if not is_word or not re.search(r"[A-Za-z0-9_]" + ending + r"$", stripped):
                return True
    return False


def parse(text: str) -> Source:
    raw = text.split("\n")
    code, in_long = strip_strings_and_comments(raw)
    source = Source(raw, code, in_long)
    stack: list[Frame] = []
    bracket_depth = 0
    previous_code = ""

    for line_no, line in enumerate(code):
        stripped = line.strip()
        if stripped:
            frame = stack[-1] if stack else None
            frame_depth = frame.depth if frame else 0
            if bracket_depth == frame_depth and not ends_with_continuation(
                previous_code
            ):
                source.statement_frame[line_no] = frame
            previous_code = line

        i = 0
        while i < len(line):
            char = line[i]
            if char in "([{":
                bracket_depth += 1
            elif char in ")]}":
                bracket_depth -= 1
            elif match := IDENT.match(line, i):
                word = match.group(0)
                is_field = i > 0 and line[i - 1] in ".:"
                if not is_field:
                    handle_keyword(source, stack, word, line_no, bracket_depth)
                i += len(word)
                continue
            i += 1

    return source


def handle_keyword(
    source: Source, stack: list[Frame], word: str, line_no: int, bracket_depth: int
) -> None:
    top = stack[-1] if stack else None

    if word in ("function", "if", "for", "while", "repeat") or (
        word == "do" and not (top and top.awaits_do)
    ):
        frame = Frame(
            word, line_no, top, bracket_depth, awaits_do=word in ("for", "while")
        )
        stack.append(frame)
        source.frames.append(frame)
    elif top and word == "do":
        top.awaits_do = False
    elif word in ("end", "until") and stack:
        frame = stack.pop()
        frame.end = line_no


def find_statement_end(source: Source, start: int) -> int:
    """Last code line of the statement that starts at `start`, before the next statement of the same frame."""
    frame = source.statement_frame[start]
    last = start

    for i in range(start + 1, len(source.code)):
        if i in source.statement_frame and source.statement_frame[i] is frame:
            break
        if frame and i == frame.end:
            break
        if source.code[i].strip():
            last = i

    return last


def starts_definition(source: Source, line_no: int) -> bool:
    words = IDENT.findall(source.code[line_no])
    return words[:1] == ["function"] or words[:2] == ["local", "function"]


def find_local_names(code: str) -> list[str]:
    declared = code.strip()[len("local") :].split("=", 1)[0]
    return [match.group(0) for match in IDENT.finditer(re.sub(r"<\w+>", "", declared))]


def check_frames(source: Source) -> list[tuple[int, str]]:
    issues: list[tuple[int, str]] = []

    for frame in source.frames:
        if frame.end < 0:
            continue
        if (
            frame.kind in ONE_LINE_KINDS
            and frame.start == frame.end
            and source.first_word(frame.start) == frame.kind
        ):
            issues.append((frame.start, f"write `{frame.kind}` on several lines"))
        if frame.end == frame.start:
            continue
        if frame.kind == "function" and source.is_blank(frame.start + 1):
            issues.append((frame.start + 1, "remove the blank line after `function`"))
        if source.is_blank(frame.end - 1):
            issues.append((frame.end - 1, "remove the blank line before `end`"))
        if frame.kind == "function" and starts_definition(source, frame.start):
            following = frame.end + 1
            is_next_function = following < len(source.raw) and (
                source.raw[following].lstrip().startswith("---")
                or starts_definition(source, following)
            )
            if is_next_function:
                issues.append((following, "add a blank line between functions"))

    return issues


@dataclass
class Statement:
    start: int
    end: int
    kind: str
    sets: list[str]
    segment_start: int
    above: "Statement | None" = None


LUA_KEYWORDS = {
    "and",
    "or",
    "not",
    "nil",
    "true",
    "false",
    "function",
    "local",
    "end",
    "then",
    "do",
    "in",
}
SEPARATORS = {"else", "elseif", "end", "until"}
BRANCHES = {"return", "break", "goto"}
TOP_LEVEL_ASSIGN = re.compile(r"(?<![=~<>])=(?!=)")


def find_set_names(code: str) -> list[str]:
    """Root names an assignment writes, such as `unit` for `unit.course = x`."""
    depth = 0
    for i, char in enumerate(code):
        if char in "([{":
            depth += 1
        elif char in ")]}":
            depth -= 1
        elif (
            depth == 0
            and TOP_LEVEL_ASSIGN.match(code, i)
            and (i == 0 or code[i - 1] not in "=~<>")
        ):
            target = re.sub(r"\[[^\]]*\]", "", code[:i])
            names = (
                match.group(0)
                for match in re.finditer(r"(?<![.:\w])[A-Za-z_]\w*", target)
            )
            return [name for name in names if name not in LUA_KEYWORDS]
    return []


def classify(source: Source, start: int) -> tuple[str, list[str]]:
    word = source.first_word(start)
    if word in BLOCK_KINDS:
        return "block", []
    if word in BRANCHES:
        return "branch", []
    if starts_definition(source, start):
        return "function", []
    if word == "local":
        return "assign", find_local_names(source.code[start])
    names = find_set_names(source.code[start])
    return ("assign", names) if names else ("call", [])


def build_statements(source: Source) -> list[Statement]:
    """Statements in line order, each linked to the statement right above it in the same block."""
    statements: list[Statement] = []
    last_in: dict[int, Statement | None] = {}
    segment_in: dict[int, int] = {}

    for start in sorted(source.statement_frame):
        frame = source.statement_frame[start]
        key = id(frame)
        if source.first_word(start) in SEPARATORS:
            last_in[key] = None
            segment_in[key] = start
            continue

        kind, sets = classify(source, start)
        segment_start = segment_in.get(key, frame.start if frame else -1)
        statement = Statement(
            start,
            find_statement_end(source, start),
            kind,
            sets,
            segment_start,
            last_in.get(key),
        )
        statements.append(statement)
        last_in[key] = statement

    return statements


def is_cuddled(source: Source, above: "Statement | None", statement: Statement) -> bool:
    if not above:
        return False
    return all(not source.is_blank(i) for i in range(above.end + 1, statement.start))


def uses_any(source: Source, first: int, last: int, names: list[str]) -> bool:
    if not names:
        return False
    pattern = re.compile(r"(?<![.:\w])(" + "|".join(map(re.escape, names)) + r")\b")
    return any(pattern.search(source.code[i]) for i in range(first, last + 1))


def count_code_lines(source: Source, first: int, last: int) -> int:
    return sum(1 for i in range(first, last + 1) if source.code[i].strip())


def check_cuddles(source: Source) -> list[tuple[int, str]]:
    """Each statement may sit right below the one above only if the pair belongs together, as wsl rules it."""
    issues: list[tuple[int, str]] = []

    for statement in build_statements(source):
        above = statement.above
        if above and is_cuddled(source, above, statement):
            message = find_cuddle_issue(source, above, statement)
            if message:
                issues.append((statement.start, message))
        elif is_split_from_its_local(source, above, statement):
            issues.append(
                (
                    statement.start - 1,
                    "remove the blank line between `local` and the `if` that uses it",
                )
            )

    return issues


def is_split_from_its_local(
    source: Source, above: "Statement | None", statement: Statement
) -> bool:
    """An `if` one blank line below the only `local` it could cuddle with, where cuddling would pass."""
    if not above or source.first_word(above.start) != "local" or above.kind != "assign":
        return False
    if source.first_word(statement.start) != "if" or statement.start != above.end + 2:
        return False
    is_alone = not is_cuddled(source, above.above, above)
    return is_alone and uses_any(source, statement.start, statement.end, above.sets)


def find_cuddle_issue(
    source: Source, above: Statement, statement: Statement
) -> "str | None":
    word = source.first_word(statement.start)

    if statement.kind == "branch":
        if count_code_lines(source, statement.segment_start + 1, statement.end) > 2:
            return f"add a blank line before `{word}`"
        return None
    if statement.kind == "function":
        return "add a blank line before the function"
    if above.kind == "block":
        return "add a blank line after the block"
    if above.kind == "function":
        return "add a blank line after the function"

    if statement.kind == "block":
        is_related = above.kind == "assign" and uses_any(
            source, statement.start, statement.end, above.sets
        )
        if not is_related or is_cuddled(source, above.above, above):
            return f"add a blank line before `{word}`: only one line that sets a variable it uses may sit right above it"
        return None
    if (
        statement.kind == "call"
        and above.kind == "assign"
        and not uses_any(source, statement.start, statement.end, above.sets)
    ):
        return (
            "add a blank line before the call: it does not use what the line above sets"
        )
    return None


def check_blank_runs(source: Source) -> list[tuple[int, str]]:
    return [
        (i, "remove the second blank line")
        for i in range(1, len(source.raw))
        if source.is_blank(i) and source.is_blank(i - 1) and i != len(source.raw) - 1
    ]


def check_text(text: str) -> list[tuple[int, str]]:
    """Return (0-based line, message) for every rule the text breaks, in line order."""
    source = parse(text)
    issues = check_frames(source) + check_cuddles(source) + check_blank_runs(source)
    return sorted(set(issues))


HUNK = re.compile(r"^@@ -\S+ \+(\d+)(?:,(\d+))? @@", re.MULTILINE)


def git(*args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=ROOT, capture_output=True, text=True, check=True
    ).stdout


def is_checked(name: str) -> bool:
    return name.startswith("src/") and name.endswith(".lua") and name not in EXCLUDED


def find_changed_lines(base: "str | None") -> "dict[str, set[int] | None]":
    """Map each changed file to its changed 0-based lines, widened by one line each way; None means every line."""
    since = git("merge-base", base, "HEAD").strip() if base else "HEAD"
    changed: dict[str, set[int] | None] = {}

    for name in git("diff", "--name-only", "--diff-filter=d", since).split():
        if not is_checked(name):
            continue
        lines: set[int] = set()
        for hunk in HUNK.finditer(git("diff", "-U0", since, "--", name)):
            first = int(hunk.group(1)) - 1
            for line_no in range(first - 1, first + int(hunk.group(2) or 1) + 1):
                lines.add(line_no)
        changed[name] = lines

    for name in git("ls-files", "--others", "--exclude-standard").split():
        if is_checked(name):
            changed[name] = None

    return changed


class Args(argparse.Namespace):
    def __init__(self) -> None:
        super().__init__()
        self.files: list[str] = []
        self.all: bool = False
        self.base: str | None = None


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    _ = parser.add_argument("files", nargs="*")
    _ = parser.add_argument(
        "--all", action="store_true", help="check every Lua file under src/"
    )
    _ = parser.add_argument(
        "--base", help="check files changed since the merge base with this branch"
    )
    args = parser.parse_args(namespace=Args())

    targets: dict[str, set[int] | None]
    if args.files:
        targets = {name: None for name in args.files}
    elif args.all:
        targets = {
            str(p.relative_to(ROOT)): None for p in (ROOT / "src").rglob("*.lua")
        }
    else:
        targets = find_changed_lines(args.base)

    count = 0
    for name in sorted(targets):
        if name in EXCLUDED:
            continue
        lines = targets[name]
        for line_no, message in check_text((ROOT / name).read_text(encoding="utf-8")):
            if lines is None or line_no in lines:
                print(f"{name}:{line_no + 1}: {message}")
                count += 1

    return 1 if count else 0


if __name__ == "__main__":
    sys.exit(main())
