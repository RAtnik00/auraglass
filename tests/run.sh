#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
test_build_dir="$(mktemp -d "${TMPDIR:-/tmp}/auraglass-tests.XXXXXX")"
trap 'rm -rf "$test_build_dir"' EXIT
test_compiler="${CC:-clang}"
test_flags=(-Wall -Wextra -Werror -Wno-unused-parameter -Wno-unused-const-variable)
if [[ "${1:-}" == "--sanitize" ]]; then
    test_flags+=(-fsanitize=address,undefined -fno-omit-frame-pointer)
elif [[ $# -gt 0 ]]; then
    echo "Usage: $0 [--sanitize]" >&2
    exit 2
fi

for source in tests/*_test.c; do
    binary="$test_build_dir/$(basename "$source" .c)"
    "$test_compiler" "${test_flags[@]}" "$source" -o "$binary"
    "$binary"
done
for source in tests/*_test.m; do
    binary="$test_build_dir/$(basename "$source" .m)"
    "$test_compiler" "${test_flags[@]}" -fobjc-arc "$source" -framework Foundation -o "$binary"
    "$binary"
done
for source in tests/*_test.mm; do
    binary="$test_build_dir/$(basename "$source" .mm)"
    "$test_compiler" "${test_flags[@]}" -std=c++17 -fobjc-arc "$source" -framework Foundation -framework CoreGraphics -o "$binary"
    "$binary"
done
for plist in Preferences/Resources/*.plist Spotlight/*.plist LiveRenderer/*.plist AuraGlass.plist layout/Library/PreferenceLoader/Preferences/*.plist; do
    plutil -lint "$plist"
done

python3 tests/package_migration_test.py
