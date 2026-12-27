#!/bin/zsh
# Builds Petit Boost on this Mac and opens it. Nothing is changed before you click the button in its panel.
#
#   ./install.sh          checks the Mac, fetches the item pictures, builds and opens the app
#   ./install.sh check    only checks the Mac
#   ./install.sh build    everything except opening the app
set -euo pipefail
cd "${0:A:h}"
word=${1:-}
[[ -z $word || $word == check || $word == build ]] || { echo "Unknown word: $word"; exit 2 }
wrong=0
no() { echo "✗ $1"; wrong=1 }
yes() { echo "✓ $1" }

autoload -Uz is-at-least
system=$(sw_vers -productVersion)
[[ $(sysctl -n hw.optional.arm64 2>/dev/null || echo 0) == 1 ]] && yes "Apple silicon" || no "This Mac has no Apple silicon."
is-at-least 15.2 $system && yes "macOS $system" || no "macOS $system is too old, 15.2 is needed."
if ! xcode-select -p >/dev/null 2>&1; then no "Apple's command line tools are missing. Install them with: xcode-select --install"
else
  sdk=$(xcrun --show-sdk-version 2>/dev/null || echo 0)
  is-at-least 26.0 $sdk && yes "Command line tools for macOS $sdk" || no "The command line tools are for macOS $sdk, 26 or newer is needed. Look in System Settings > General > Software Update."
fi
app=
for place in /Applications/PetitMac.app "$HOME/Applications/PetitMac.app"; do [[ -d $place ]] && { app=$place; break }; done
if [[ -z $app ]]; then no "Petit Mac isn't in your Applications folder. Get it from https://github.com/SailorSnoW/petit-mac/releases, and start the game with it once."
else
  version=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?")
  [[ $version == 0.2.5 ]] && yes "Petit Mac $version" || echo "! Petit Mac $version. Petit Boost was made for 0.2.5. If its graphics file is another one, Petit Boost leaves it alone and says so."
fi
(( wrong )) && exit 1
[[ $word == check ]] && exit 0

# The pictures are made once, and again when something about how they are made has changed.
fresh=1
for part in Scripts/fetch-items.sh Tools/ItemData/{unpack.py,npz.py,pack.swift,translations.tsv} Tools/ItemData/corrections/*.png; do
  [[ Resources/names.bin -nt $part ]] || fresh=0
done
(( fresh )) || Scripts/fetch-items.sh
echo "building, this takes about a minute"
mkdir -p build
Scripts/build.sh > build/build.log 2>&1 || { tail -20 build/build.log; echo "The build failed. The whole text is in build/build.log."; exit 1 }
echo "built: $PWD/build/Petit Boost.app"
[[ $word == build ]] && exit 0
if pgrep -f '^Z:.*PetitPlanet\.exe' >/dev/null; then echo "The game is running. Quit it and Petit Mac, then open build/Petit Boost.app."; exit 0; fi
open "build/Petit Boost.app"
echo "Petit Boost is open. Click Set Up (or Update) in its panel to put it in place."
