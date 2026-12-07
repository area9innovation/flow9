#!/usr/bin/env python3
"""Regression test for flowc incremental compilation with `"#include file"` strings.

test1_1.flow includes test_content_1 and test_content_2 as strings, and test1.flow
imports test1_1. The test compiles test1.flow to JS several times and checks that

  - the first compile saves an incremental (.module) file for both modules,
  - a compile with nothing changed loads both and saves none,
  - a new modification time on an included file makes flowc delete and save the
    incremental file of the including module,
  - new content of an included file is in the generated JS, and the old content
    is not,
  - with use-md5=1, new content with the same size and the same modification
    time is in the generated JS as well.

Run it with no setup at all:  python3 runtest.py

The test copies its files to a temporary folder and compiles there, with obj=objc
in that folder, so it changes nothing in the checkout.

It finds flow9/bin next to itself, so neither `flowc` nor `flowcpp` needs to be on the
PATH. By default it uses `flowc`, which runs the compiler source under flowcpp and so
picks up edits to tools/flowc with no rebuild. Set FLOWC=flowc1 to test the built jar
instead, or FLOWC=/some/other/flowc to point somewhere else entirely.
"""

import os
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
# .../flow9/tools/flowc/tests/string_import -> .../flow9/bin
FLOW_BIN = os.path.abspath(os.path.join(HERE, "..", "..", "..", "..", "bin"))
# flowc execs `flowcpp`, and flowc1 is a sibling, so putting bin first covers both.
SUBPROC_ENV = dict(os.environ, PATH=FLOW_BIN + os.pathsep + os.environ.get("PATH", ""))
FLOWC = os.environ.get("FLOWC", "flowc")

FIXTURES = ["test1.flow", "test1_1.flow", "test_content_1", "test_content_2"]
JS = "test1.js"

INCLUDING = "test1_1"  # has the "#include" strings
IMPORTER = "test1"     # imports test1_1


class Failed(Exception):
    pass


class Workdir:
    """A copy of the fixtures, and a clock for the modification times of the included files."""

    def __init__(self, path):
        self.path = path
        for f in FIXTURES:
            shutil.copy(os.path.join(HERE, f), path)
        # flowc compares modification times for equality. Start in the past and step
        # in whole seconds, so that no time is in the future and no two steps collide.
        self.mtime = int(time.time()) - 1000
        for f in ("test_content_1", "test_content_2"):
            self.write(f, self.read(f))

    def read(self, name):
        with open(os.path.join(self.path, name), encoding="utf8") as f:
            return f.read()

    def text(self, name):
        """The content without the line end, which is `\\n` in the generated JS."""
        return self.read(name).strip()

    def write(self, name, content, new_mtime=True):
        """Writes the file. With new_mtime=False the file keeps the modification time it had."""
        full = os.path.join(self.path, name)
        if new_mtime:
            self.mtime += 10
            mtime = self.mtime
        else:
            mtime = int(os.stat(full).st_mtime)
        with open(full, "w", encoding="utf8") as f:
            f.write(content)
        os.utime(full, (mtime, mtime))

    def compile(self, use_md5):
        """Compiles test1.flow. Returns (generated js, lines of the compiler log)."""
        args = [FLOWC, "server=0", "obj=objc", "verbose=1", "js=" + JS, "file=test1.flow"]
        if use_md5:
            args.append("use-md5=1")
        res = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             universal_newlines=True, env=SUBPROC_ENV, cwd=self.path)
        if res.returncode != 0:
            raise Failed("`%s` exited with %d\n%s" % (" ".join(args), res.returncode, res.stdout))
        return (self.read(JS), [line.strip() for line in res.stdout.split("\n")])


def saved(log, module):
    return ("Saving incremental for " + module) in log


def loaded(log, module):
    return ("Loaded incremental for " + module) in log


def deleted(log, module):
    # The line continues with the path of the .module file.
    return any(line.startswith("Deleting outdated incremental for " + module + ",") for line in log)


def check(condition, message, log):
    if not condition:
        raise Failed(message + "\n" + "\n".join(log))


def check_recompiled(log):
    """The including module must be compiled again. flowc may load the importer or
    compile it again: the type of what test1_1 exports did not change."""
    check(deleted(log, INCLUDING), "incremental file of %s was not deleted" % INCLUDING, log)
    check(saved(log, INCLUDING), "incremental file of %s was not saved" % INCLUDING, log)


def check_reused(log):
    for module in (INCLUDING, IMPORTER):
        check(loaded(log, module), "incremental file of %s was not loaded" % module, log)
        check(not saved(log, module), "incremental file of %s was saved again" % module, log)


def check_js(js, present, absent, log):
    for s in present:
        check(s in js, "'%s' is not in the generated JS" % s, log)
    for s in absent:
        check(s not in js, "stale '%s' is in the generated JS" % s, log)


def test_create_and_load(w, use_md5):
    js, log = w.compile(use_md5)
    for module in (INCLUDING, IMPORTER):
        check(saved(log, module), "incremental file of %s was not saved" % module, log)
    check_js(js, [w.text("test_content_1"), w.text("test_content_2")], [], log)
    js, log = w.compile(use_md5)
    check_reused(log)


def test_new_mtime_same_content(w, use_md5):
    w.write("test_content_1", w.read("test_content_1"))
    js, log = w.compile(use_md5)
    check_recompiled(log)
    check_js(js, [w.text("test_content_1"), w.text("test_content_2")], [], log)


def test_change_first(w, use_md5):
    old = w.text("test_content_1")
    w.write("test_content_1", "first include, version 2")
    js, log = w.compile(use_md5)
    check_recompiled(log)
    check_js(js, ["first include, version 2", w.text("test_content_2")], [old], log)


def test_change_second(w, use_md5):
    old = w.text("test_content_2")
    w.write("test_content_2", "second include, version 2")
    js, log = w.compile(use_md5)
    check_recompiled(log)
    check_js(js, [w.text("test_content_1"), "second include, version 2"], [old], log)


def test_change_both(w, use_md5):
    old = [w.text("test_content_1"), w.text("test_content_2")]
    w.write("test_content_1", "first include, version 3")
    w.write("test_content_2", "second include, version 3")
    js, log = w.compile(use_md5)
    check_recompiled(log)
    check_js(js, ["first include, version 3", "second include, version 3"], old, log)


def test_no_change(w, use_md5):
    js, log = w.compile(use_md5)
    check_reused(log)
    check_js(js, [w.text("test_content_1"), w.text("test_content_2")], [], log)


def test_same_size_same_mtime(w, use_md5):
    """Only the md5 sum can show this change. Without use-md5=1 flowc compares the
    modification time and the size only, and it keeps the old string."""
    old = w.text("test_content_1")
    new = "X" * len(w.read("test_content_1"))
    w.write("test_content_1", new, new_mtime=False)
    js, log = w.compile(use_md5)
    check_recompiled(log)
    check_js(js, [new], [old], log)


TESTS = [
    (test_create_and_load, "Incremental files are created and loaded"),
    (test_new_mtime_same_content, "New modification time of an included file"),
    (test_change_first, "New content of the first included file"),
    (test_change_second, "New content of the second included file"),
    (test_change_both, "New content of both included files"),
    (test_no_change, "No change: incremental files are loaded"),
]
MD5_TESTS = TESTS + [
    (test_same_size_same_mtime, "New content with the same size and modification time"),
]


def run(use_md5):
    """Runs every test of the mode, in order: each one starts from the state the
    previous one left. Returns the number of failed tests."""
    print("Testing with use-md5=1" if use_md5 else "Testing without use-md5")
    failed = 0
    with tempfile.TemporaryDirectory() as path:
        w = Workdir(path)
        for test, name in (MD5_TESTS if use_md5 else TESTS):
            try:
                test(w, use_md5)
                print("PASSED: " + name)
            except Failed as e:
                failed += 1
                print("FAILED: %s\n%s" % (name, e))
    return failed


def main():
    print("Using compiler: %s (flow9/bin at %s)" % (FLOWC, FLOW_BIN))
    failed = run(False) + run(True)
    if failed:
        print("%d test(s) failed" % failed)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
