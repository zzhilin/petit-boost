#!/bin/zsh
# Fetches the pictures of the items and makes Resources/names.bin. Each file is checked against its known sha256.
# They hold only pictures, names and numbers. Tools/ItemData/SOURCES.md says what each is for.
#
#   Scripts/fetch-items.sh [folder]    a folder that has some of the files already: those are not fetched again
set -euo pipefail
have=${1:+${1:A}}
cd "${0:A:h:h}"
data=https://raw.githubusercontent.com/architect9331/MaaPetit/v0.3.0-beta.5/resource/data
files=(
  "3a2d822d0afb938763d76a65628c44ed31441a17a32c78e9b5c7a9e4ddc94be4 https://github.com/architect9331/MaaPetit/releases/download/resource-packs/living-icons-3a2d822d.npz"
  "304799f5bc7adead5a621c42a522a0cd9d311019989a4cb3c410b93d94964875 $data/cuisine_ingredient_icons.npz"
  "90846f1d20e5fff8554763995d8c0ece84561c5acda3a6e3caba2ff985694b89 $data/cuisine_dish_icons.npz"
  "8c661badf494b323b920f76c90cd02a1155430daca31b23a24ded67b7c9f894f $data/flower_inventory.npz"
  "91db69b890c43e4dcc051deb304f6f466ece220db14c6d14397eef883fc64a99 $data/flower_ui.npz"
  "fc602cb3cc763a72dcd5a50280fe069cd5c8bc518d63688f370949360cdc52f2 $data/material_prices.json"
)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/in/corrections" "$work/raw"
cp Tools/ItemData/corrections/*.png "$work/in/corrections/"
for line in $files; do
  sum=${line%% *} url=${line#* } name=${${line#* }:t}
  if [[ -n $have && -f $have/$name ]]; then cp -L "$have/$name" "$work/in/$name"
  else echo "fetching $name"; curl -fsSL --retry 2 --max-time 300 -o "$work/in/$name" "$url" || { echo "Could not fetch $url"; exit 1 }; fi
  [[ $(shasum -a 256 "$work/in/$name" | cut -d' ' -f1) == $sum ]] || { echo "$name is not the file that was checked. Nothing was made."; exit 1 }
done
python3 -I Tools/ItemData/unpack.py "$work/in" "$work/raw"
cp Tools/ItemData/translations.tsv "$work/raw/"
swiftc -O Tools/ItemData/pack.swift -o "$work/pack"
"$work/pack" "$work/raw" "$work/names.bin" > "$work/said.txt"; tail -1 "$work/said.txt" | cut -d, -f1
mv "$work/names.bin" Resources/names.bin
