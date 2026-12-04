#!/usr/bin/env bash
# Generate a parser and its accessors together, then exercise them on parsed input.
set -euo pipefail
cd "$(dirname "$0")/../.."
repo=$PWD
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lingo-ast-groups.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
runner=${FLOWCPP:-$repo/bin/flowcpp}
bin/flowc1 server=0 bytecode="$tmp/generator.bytecode" lib/lingo/pegcode/pegcompiler.flow
(
    cd "$tmp"
    "$runner" --batch "$tmp/generator.bytecode" -- file="$repo/tests/lingo_ast_groups/groups.lingo" \
        flowparser=groups_parser.flow flowparserast=groups_ast.flow
)
bin/flowc1 server=0 I="$tmp" bytecode="$tmp/check.bytecode" tests/lingo_ast_groups/check.flow
"$runner" --batch "$tmp/check.bytecode"
bin/flowc1 server=0 bytecode="$tmp/conditional.bytecode" tests/java_ast_conditional_test.flow
"$runner" --batch "$tmp/conditional.bytecode"
