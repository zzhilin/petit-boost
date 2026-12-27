# Development

You need Apple's command line tools with the SDK for macOS 26 or newer. Xcode is not necessary.

```sh
Scripts/fetch-items.sh    # downloads the item pictures and makes Resources/names.bin (once)
Scripts/build.sh          # builds build/Petit Boost.app
Scripts/test.sh           # builds a copy with the tests in it and runs them
```

The tests work in temporary folders. They don't touch the game, Petit Mac or the installed Petit Boost.

## Layout

| Folder | |
|---|---|
| `Sources/GameLibrary` | the library that runs inside the game, one file per fix. Each file starts with an explanation |
| `Sources/GameLibrary/Shaders` | faster versions of the game's shaders, see `swaps.h` |
| `Sources/GameLibrary/Water` | constants and patches for the water, see `water.h` |
| `Sources/App` | the app: panel, setup, background helper, update check |
| `Sources/ItemNames` | the item names: capture, recognition, labels, search, languages |
| `Tests` | the tests for the app and the item names |
| `Tools` | turn the shader files into C and make the item pictures |

## How it works

Petit Mac runs the Windows game with Wine and [DXMT](https://github.com/3Shain/dxmt), which translates Direct3D to Metal. DXMT's part on the Mac side is one file, `winemetal.so`. Petit Boost puts its own library in that place. It passes every call on to the original and changes a few of them on the way.

Petit Mac's own code is not involved in this. The speedups work on the game's shaders and on what DXMT 0.81 asks Metal for, the window, pointer and timing fixes on the Mac side of Wine 11. The app depends on Petit Mac for the rest: where the files are, when the game starts, its icon and its FPS overlay.

Every fix only acts on what it knows exactly: shaders by the fingerprint in their name, Wine and DXMT by the layout of their code. When something is different, for example after an update, the original does the work. After three failed starts in a row, the library stays passive.

The app is one program in three roles:

- the app in the Applications folder, which sets everything up,
- a helper in the background (`--agent`), which shows the panel and watches Petit Mac and the game,
- the item names (`--names`), which only run while the game does.

They share the folder `~/Library/Application Support/Petit Boost`. A switch is an empty file in it, such as `off-window` or `on-names`. Single parts of the faster graphics can be turned off the same way, for example `off-corner`, `off-water` or `off-swap-0062`. On chips other than the M5, the game library tries out during heavy play which parts are faster there, keeps the results in `trials.txt` and leaves the slower ones off (see `trials.h`; `off-trials` turns this off).

## After a game update

1. Play for at least five minutes. In `~/Library/Logs/PetitBoost.txt`, the lines that start with `fits:` say how many of the known shaders the game still uses.
2. Write new versions for shaders that have changed, and update the list in `fits.h`.
3. Run `"build/Petit Boost.app/Contents/MacOS/PetitBoost" --programs`, put the output into `KnownPrograms.swift` and update `gameVersion` in `Places.swift`.
4. Update the item pictures, see [SOURCES.md](../Tools/ItemData/SOURCES.md).

## Code style

```sh
xcrun clang-format -i Sources/GameLibrary/*.{h,m} Sources/ItemNames/*.h
xcrun swift-format format -i -r Sources Tests Tools
```
