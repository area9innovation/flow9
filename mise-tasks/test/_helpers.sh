#!/usr/bin/env bash
# To be sourced by the test tasks, not executed. mise lists only executable files
# as tasks, so keep this file without the executable bit.

# Prints the path of a binary and where it comes from: the date of its last commit
# when the file is as committed, otherwise the modification time of the local file.
_print_binary() {
  local label="$1" file="$2" rel="${2#"$FLOW"/}" origin
  if git -C "$FLOW" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1 &&
    git -C "$FLOW" diff --quiet -- "$rel" 2>/dev/null; then
    origin="committed $(git -C "$FLOW" log -1 --format=%cs -- "$rel")"
  else
    origin="local build, $(date -r "$file" '+%F %R')"
  fi
  echo "$label $file ($origin)"
}

# Prints which compiler jar the tests are about to use. flowc1 runs
# tools/flowc/flowc.jar, which can be older than the compiler sources;
# `mise run build-flowc` rebuilds it.
print_flowc1() {
  _print_binary "flowc1: " "$FLOW/tools/flowc/flowc.jar"
}

# Prints which bytecode runner the tests are about to use on Linux, where bin/flowcpp
# takes a local build in QtByteRunner-build-release before the committed
# platforms/qt/bin/linux/QtByteRunner. Keep the choice the same as in bin/flowcpp.
print_flowcpp() {
  local runner="$FLOW/platforms/qt/bin/linux/QtByteRunner"
  if [[ -f "$FLOW/QtByteRunner-build-release/QtByteRunner" ]]; then
    runner="$FLOW/QtByteRunner-build-release/QtByteRunner"
  fi
  if [[ "$(uname)" == Linux ]]; then
    _print_binary "flowcpp:" "$runner"
  fi
}

# list_test_names <list file>
#
# Prints the test names in a list file, one per line: `#` starts a comment, and
# blank lines and spaces are dropped. run_test_list runs these names when it gets
# none, and the hidden task test:list prints them for shell completion.
list_test_names() {
  sed -e 's/#.*//' -e 's/[[:space:]]//g' -e '/^$/d' "$1"
}

# run_test_list <list file> [test name ...]
#
# Runs the function run_one <name> <work dir> for each name, and prints one line
# per test and a summary. Without names it takes them from the list file: one name
# per line, `#` starts a comment. A name is the file name in tests/ without .flow;
# tests/foo.flow is accepted as well.
# run_one must return non-zero when the test fails; its output goes to a log that
# is printed only for a failed test. Returns 1 when a test failed, and when there
# is no test to run.
run_test_list() {
  local list="$1"
  shift
  local -a names=("$@")
  if ((${#names[@]} == 0)); then
    if [[ ! -r "$list" ]]; then
      echo "Cannot read the test list $list" >&2
      return 1
    fi
    mapfile -t names < <(list_test_names "$list")
  fi
  if ((${#names[@]} == 0)); then
    echo "No tests to run: $list names none" >&2
    return 1
  fi

  TEST_WORK_DIR="$(mktemp -d)"
  trap 'rm -rf "$TEST_WORK_DIR"' EXIT

  local -a failed=()
  local name start rc
  for name in "${names[@]}"; do
    name="${name##*/}"
    name="${name%.flow}"
    start=$SECONDS
    rc=0
    run_one "$name" "$TEST_WORK_DIR" >"$TEST_WORK_DIR/$name.log" 2>&1 || rc=$?
    if ((rc == 0)); then
      printf 'ok    %s (%ss)\n' "$name" "$((SECONDS - start))"
    else
      if ((rc == 124)); then
        # The compile or the run. A test that does not call quit never exits.
        printf 'FAIL  %s (a step did not end within %ss)\n' "$name" "$TEST_TIMEOUT"
      else
        printf 'FAIL  %s (exit status %s, %ss)\n' "$name" "$rc" "$((SECONDS - start))"
      fi
      # The last line of a log can lack its line end, so sed gets one more line.
      { tail -n 40 "$TEST_WORK_DIR/$name.log"; echo; } | sed 's/^/      /'
      failed+=("$name")
    fi
  done

  echo
  echo "${#names[@]} tests, ${#failed[@]} failed"
  if ((${#failed[@]} > 0)); then
    printf '  %s\n' "${failed[@]}"
    return 1
  fi
}
