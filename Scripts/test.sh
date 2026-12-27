#!/bin/zsh
# Builds a copy of the app that has the tests in it and runs them, several at a time.
# They work in temporary folders and never touch the game, Petit Mac or the installed Petit Boost.
#
#   Scripts/test.sh            all tests
#   Scripts/test.sh "a name"   the tests with this text in their name
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build
Scripts/build.sh with-tests > build/tests.log 2>&1 || { tail -20 build/tests.log; echo "The build failed."; exit 1 }
tool="$PWD/build/tests/Petit Boost.app/Contents/MacOS/PetitBoost"
export TOOL=$tool WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
"$tool" --self-test --list | grep -F -- "${1:-}" > "$WORK/list" || { echo "There is no test called \"$1\"."; exit 2 }
one='home=$WORK/$1; mkdir "$home"; name=$(sed -n "$1p" "$WORK/list")
  "$TOOL" --self-test --only "$name" --home "$home" > "$WORK/$1.txt" 2>&1 && echo "ok    $name" || { echo "FAIL  $name"; touch "$WORK/failed"; grep -a -A8 "  FAIL" "$WORK/$1.txt" || tail -5 "$WORK/$1.txt"; }'
seq $(wc -l < "$WORK/list") | xargs -P 8 -I{} /bin/zsh -c "$one" test {}
echo "$(cat "$WORK"/*.txt | grep -a -c '^  ok  ') checks passed, $(cat "$WORK"/*.txt | grep -a -c '^  FAIL') failed"
[[ ! -e $WORK/failed ]]
