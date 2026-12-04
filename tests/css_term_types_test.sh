#!/usr/bin/env bash
# Compile each expression independently: a failure in one must not mask a regression in another.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

reject() {
    printf 'import formats/css/css;\nimport runtime;\nmain() { println(%s); }\n' "$1" > css_operand.flow
    if "$root/bin/flowc1" server=0 "I=$root/lib" bytecode=css_operand.bytecode css_operand.flow > diagnostic 2>&1; then
        echo "Unexpectedly accepted: $1" >&2
        exit 1
    fi
    # A missing import or a compiler startup failure is not a successful negative test.
    if ! grep -F 'Error:' diagnostic | grep -Fq "$2"; then
        cat diagnostic >&2
        exit 1
    fi
}

reject 'CssPx(CssPx(CssInt(12)))' CssNumericLiteral
reject 'CssPt(CssString("x"))' CssNumericLiteral
reject 'CssEm(CssTrue())' CssNumericLiteral
reject 'CssDeg(CssNegate(CssInt(1)))' CssNumericLiteral
reject 'CssPercentage(CssPercentage(CssInt(1)))' CssNumericLiteral
reject 'CssNegate(CssNegate(CssInt(1)))' CssUnaryTerm
reject 'CssNegate(CssList([]))' CssUnaryTerm
reject 'CssList([CssList([CssInt(1)])])' CssAtom
echo 'CSS operand type checks passed'
