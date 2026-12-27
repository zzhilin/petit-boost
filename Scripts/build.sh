#!/bin/zsh
# Builds build/Petit Boost.app. Needs only Apple's command line tools.
#
#   Scripts/build.sh               builds the app
#   Scripts/build.sh with-tests    builds a copy that has the tests in it, for Scripts/test.sh
set -euo pipefail
cd "${0:A:h:h}"
version=1.0
out=build tests=()
case "${1:-}" in
  "") ;;
  with-tests) out=build/tests tests=(-D TESTS Tests/*/*.swift) ;;
  *) echo "Unknown word: $1"; exit 2 ;;
esac
work=$out/work
library=Sources/GameLibrary
number=$(date +%Y%m%d.%H%M%S) # tells one build from another
library_id="$version ($number)"
app="$work/Petit Boost.app"
[[ -f Resources/names.bin ]] || { echo "Resources/names.bin is missing. Run Scripts/fetch-items.sh first."; exit 1 }
rm -rf "$work"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
notes=()
tell() { notes+=("$1"); echo "note: $1" }

# The switches the library asks for. The app only shows a switch that has an effect.
asks=($(cat $library/*.{m,h} | grep -oE 'featureOn *\( *"[^"]+"' | cut -d'"' -f2 | sort -u))
for name in graphics smooth window pointer timer dock; do
  (( ${asks[(Ie)$name]} )) || tell "nothing in the library asks for \"$name\", so the app does not show that switch"
done

echo "shaders"
python3 -I Tools/shaders.py $library/Shaders $work/swaps_files.h > $work/shaders.txt
python3 -I Tools/water.py $library/Water $work/water_files.h >> $work/shaders.txt
while read -r line; do tell "$line"; done < $work/shaders.txt # files that were left out, and why
grep -rhoE '(ps|vs|cs)_[0-9a-f]{8}' --exclude=fits.h $library | sort -u > $work/known.txt
for name in $(grep -oE '"(ps|vs|cs)_[0-9a-f]{8}' $library/fits.h | tr -d '"'); do
  grep -qx "$name" $work/known.txt || tell "fits.h counts $name, but no other part knows that shader"
done

echo "library"
clang -arch x86_64 -mmacosx-version-min=14.6 -O2 -fno-objc-arc -Wall "-DBUILD_ID=\"$library_id\"" -I $work \
  -dynamiclib $library/petit_boost.m -install_name @rpath/winemetal.so -Wl,-reexport_library,$library/winemetal_real.tbd \
  -framework Metal -framework Foundation -framework AppKit -framework QuartzCore -framework CoreGraphics \
  -Wl,-dead_strip_dylibs -o "$app/Contents/Resources/winemetal.so"
otool -l "$app/Contents/Resources/winemetal.so" | grep -A2 LC_REEXPORT_DYLIB | grep -q winemetal_real.so ||
  { echo "The library does not pass on Petit Mac's original file."; exit 1 }
codesign --force --sign - --identifier com.user.petitboost.library "$app/Contents/Resources/winemetal.so"

echo "app"
swiftc -O -wmo -num-threads 8 -swift-version 5 -target arm64-apple-macos15.2 -module-name PetitBoost \
  -import-objc-header Sources/ItemNames/shrink.h \
  Sources/App/*.swift Sources/ItemNames/*.swift $tests -o "$app/Contents/MacOS/PetitBoost"
strip -x "$app/Contents/MacOS/PetitBoost"

put() { /usr/bin/plutil -replace "$2" -string "$3" "$1" }
info="$app/Contents/Info.plist"
cp Resources/Info.plist "$info"
put "$info" CFBundleShortVersionString "$version"
put "$info" CFBundleVersion "$number"
put "$info" PetitBoostLibrary "$(shasum -a 256 "$app/Contents/Resources/winemetal.so" | cut -d' ' -f1)"
put "$info" PetitBoostLibraryBuild "$library_id"
put "$info" PetitBoostSwitches "${(j: :)asks}"

echo "icon"
"$app/Contents/MacOS/PetitBoost" --icon $work/AppIcon.iconset
iconutil -c icns $work/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"

# The background part is the same program in a small app of its own, so that opening Petit Boost starts a program that can
# ask it for its panel, and does not just wake the part that is already running.
agent="$app/Contents/Library/LoginItems/Petit Boost.app"
mkdir -p "$agent/Contents/MacOS" "$agent/Contents/Resources"
cp "$app/Contents/MacOS/PetitBoost" "$agent/Contents/MacOS/"
cp "$app/Contents/Resources/AppIcon.icns" Resources/names.bin "$agent/Contents/Resources/"
cp "$info" "$agent/Contents/Info.plist"
put "$agent/Contents/Info.plist" CFBundleIdentifier com.user.petitboost.agent

echo "signature"
codesign --force --sign - "$agent" 2>/dev/null
codesign --force --sign - "$app" 2>/dev/null
codesign --verify --deep --strict "$app"

# macOS need not remember the app at this place.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/$agent" "$PWD/$app" 2>/dev/null || true
rm -rf "$out/Petit Boost.app"; mv "$app" $out/; rm -rf "$work"
echo "built $PWD/$out/Petit Boost.app"
if (( $#notes )); then echo "Please check:"; printf '  %s\n' "${(@)notes}"; fi
