<p align="center"><img src="Docs/images/icon.png" width="112" alt=""></p>
<h1 align="center">Petit Boost</h1>
<p align="center">
  Makes <a href="https://planet.hoyoverse.com">Petit Planet</a> run better on Macs with Apple silicon.<br>
  Works with <a href="https://github.com/SailorSnoW/petit-mac">Petit Mac</a>, the app that runs the game.
</p>

<img src="Docs/images/panel.png" width="270" align="right" alt="The panel of Petit Boost with a switch for each feature">

## Features

- **Higher frame rate:** about 59 instead of 44 fps at 5120 × 2880 on an M5 Max, with the same graphics settings
- **Full screen fix:** the game fills the screen again after you open the lid or plug in a display
- **Pointer fix:** push the pointer against the edge to move it to another display
- **One Dock icon** for Petit Mac and the game
- **Item names** in the building list and the bag, with search, in all 15 languages of the game (off by default)
- **Update check** that warns you when a new game version is likely to cause trouble

Click Petit Mac's icon in the menu bar to turn each of these on or off.

> [!WARNING]
> Petit Boost is unofficial. HoYoverse forbids third-party plug-ins, and part of this one runs inside the game. Your account could be banned.

## Install

You need:

- macOS 15.2 or newer
- [Petit Mac 0.2.5](https://github.com/SailorSnoW/petit-mac/releases) with the game installed
- Apple's command line tools, version 26 or newer: `xcode-select --install`

Quit the game and Petit Mac, then run:

```sh
git clone https://github.com/zzhilin/petit-boost.git
cd petit-boost
./install.sh
```

Click **Set Up** in the panel that opens. After that, start the game from Petit Mac as usual.

**Update:** `git pull && ./install.sh`, then click **Update**.<br>
**Remove:** click **Remove Petit Boost…** in the panel.

## Good to know

Petit Boost has only been tested on one Mac, a MacBook Pro with an M5 Max. The frame rates are from normal play in different sessions, not from a benchmark.

**M1 to M4:** most speedups can run there too, but nobody has measured them yet. Petit Boost checks itself on your chip and leaves off what is wrong or slower. A large part of the speedup needs an M5, so expect less. [Your results help.](Docs/guide.md#chips-other-than-the-m5)

**Why Petit Mac?** It runs the Windows game on your Mac. The speedups are not about Petit Mac itself: they work on the game's shaders and on [Wine](https://www.winehq.org) and [DXMT](https://github.com/3Shain/dxmt), two open source parts inside it. They only know the versions in Petit Mac 0.2.5, so other ways to run the game are not supported.

[Guide](Docs/guide.md) · [Development](Docs/development.md) · [Report a problem](https://github.com/zzhilin/petit-boost/issues)

## Credits

The item names are based on [PetitLabels](https://github.com/SproutNan/PetitLabels) by SproutNan. Their pictures come from [MaaPetit](https://github.com/architect9331/MaaPetit) by architect9331 and the players' wiki [BWIKI](https://wiki.biligame.com/xbgd/), the translations from [Loomix](https://loomix.fun) and [Miracle Parade](https://github.com/ptrlrd/miracle-parade). The game runs on the Mac thanks to [Petit Mac](https://github.com/SailorSnoW/petit-mac) and [DXMT](https://github.com/3Shain/dxmt).

Petit Boost is licensed under the [AGPL-3.0](LICENSE). Petit Planet and its content belong to HoYoverse.
