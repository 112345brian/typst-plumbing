#!/usr/bin/env python3
"""Shows which lines of a piped document take Typst the longest.

    python3 tools/slow.py main.typ [options for `typst compile`]

It compiles the document once with Typst's own `--timings` report and reads it.
"""

import collections
import json
import os
import re
import subprocess
import sys
import tempfile
import time

# The entry for line 1 of a document is on this line of plumbing's `lines.typ`.
FIRST = 4
LOADED = re.compile(r'(?:include|import)\s+(?:path\(\s*)?"([^"]+)"')
QUOTED = re.compile(r'"((?:[^"\\]|\\.)*)"')


def read(root, name):
    try:
        with open(os.path.join(root, name.lstrip("/")), encoding="utf-8") as file:
            return file.read()
    except (OSError, UnicodeDecodeError):
        return ""


def join(folder_of, path):
    if path.startswith("/"):
        return path.lstrip("/")
    return os.path.normpath(os.path.join(os.path.dirname(folder_of), path))


def last_line(node, suffix):
    """The highest line of a file ending in `suffix` that the report names."""
    found = node["line"] if node["file"].endswith(suffix) else 0
    return max([found] + [last_line(child, suffix) for child in node["children"]])


def tree(events):
    top = {"file": "", "line": 0, "name": "", "time": 0, "children": []}
    stack = [top]
    for event in events:
        if event["ph"] == "B":
            args = event.get("args") or {}
            node = {
                "name": event["name"],
                "file": (args.get("file") or "").strip('"'),
                "line": args.get("line") or 0,
                "start": event["ts"],
                "time": 0,
                "children": [],
            }
            stack[-1]["children"].append(node)
            stack.append(node)
        elif event["ph"] == "E" and len(stack) > 1:
            node = stack.pop()
            node["time"] = event["ts"] - node["start"]
    return top


class Report:
    def __init__(self, root, main):
        self.root = root
        self.main = main
        source = read(root, main)
        call = re.search(r"pipeset\((.*?)\)", source, re.S)
        listed = QUOTED.findall(call.group(1)) if call else []
        self.listed = [join(main, name) for name in listed if name.endswith(".typ")]
        self.entered = 0
        # (file, line) -> microseconds spent there and nowhere listed below it.
        self.pieces = collections.Counter()
        self.loads = collections.Counter()

    def top_file(self):
        piped = [f for f in self.listed if "|>" in read(self.root, f)] or self.listed
        name = piped[self.entered] if self.entered < len(piped) else "(a file of the document)"
        self.entered += 1
        return name

    def loaded_file(self, parent):
        """The file that the piece `parent` includes or imports next."""
        name, line = parent
        after = "\n".join(read(self.root, name).split("\n")[line - 1 :])
        found = LOADED.findall(after)
        k = self.loads[parent]
        self.loads[parent] += 1
        return join(name, found[k]) if k < len(found) else "(a file included at %s:%d)" % parent

    def walk(self, node, parent, groups):
        """Returns the time of the pieces found under `node`, itself included.

        `parent` is the piece around `node`. `groups` maps each loop over the
        pieces of one file to that file's name.
        """
        inside = 0
        for child in node["children"]:
            # A piece is started by `at-line`, the last function in
            # `lines.typ`. Other calls into `lines.typ` under a piece run the
            # body of a function that the document defined on an earlier line,
            # and belong to the piece that called it.
            piece = (
                child["file"].endswith("/lines.typ")
                and node["file"] == child["file"]
                and node["line"] == self.dispatch
                and node["line"] > child["line"]
            )
            if not piece:
                inside += self.walk(child, parent, groups + [child])
                continue
            line = child["line"] - FIRST + 1
            # The nearest loop in plumbing's runner holds one file's pieces.
            loop = next(
                (g for g in reversed(groups) if g["name"] == "for loop" and g["file"].endswith("/files.typ")),
                node,
            )
            if "file_of" not in loop:
                if parent is None:
                    loop["file_of"] = self.top_file()
                elif line <= parent[1]:
                    loop["file_of"] = self.loaded_file(parent)
                else:
                    loop["file_of"] = parent[0]
            here = (loop["file_of"], line)
            nested = self.walk(child, here, [])
            self.pieces[here] += child["time"] - nested
            inside += child["time"]
        return inside


def main():
    if len(sys.argv) < 2 or sys.argv[1].startswith("-"):
        sys.exit(__doc__)
    document, options = sys.argv[1], sys.argv[2:]
    root = "."
    if "--root" in options[:-1]:
        root = options[options.index("--root") + 1]
    else:
        root = os.path.dirname(document) or "."
    name = os.path.relpath(document, root)

    with tempfile.TemporaryDirectory() as folder:
        trace = os.path.join(folder, "trace.json")
        output = os.path.join(folder, "out.pdf")
        started = time.time()
        result = subprocess.run(["typst", "compile", "--timings", trace, *options, document, output])
        total = time.time() - started
        # A document that does not compile stops part way, so its timings
        # would not add up. Typst has printed the error.
        if result.returncode != 0 or not os.path.exists(trace):
            sys.exit(result.returncode or 1)
        with open(trace, encoding="utf-8") as file:
            events = json.load(file)
    if isinstance(events, dict):
        events = events["traceEvents"]

    report = Report(root, name)
    top = tree(events)
    report.dispatch = last_line(top, "/lines.typ")
    report.walk(top, None, [])

    print("\nThe whole compile took %.2f s." % total)
    if not report.pieces:
        print("No line of the document was run by plumbing, so Typst's own --timings report names your files already.")
        return
    files = collections.Counter()
    for (file, _), spent in report.pieces.items():
        files[file] += spent
    print("Running the code of the document took %.2f s. The rest is mostly layout, which this cannot split by line.\n" % (sum(files.values()) / 1e6))
    print("Slowest files:")
    for file, spent in files.most_common(10):
        print("  %8.3f s  %s" % (spent / 1e6, file))
    print("\nSlowest places (a statement, or a paragraph):")
    for (file, line), spent in report.pieces.most_common(15):
        lines = read(root, file).split("\n")
        text = lines[line - 1].strip() if 0 < line <= len(lines) else ""
        print("  %8.3f s  %s:%d  %s" % (spent / 1e6, file, line, text[:60]))


if __name__ == "__main__":
    main()
