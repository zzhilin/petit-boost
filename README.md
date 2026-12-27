<p align="center"><img src="Docs/images/icon.png" width="112" alt=""></p>
<h1 align="center">Petit Boost</h1>
<p align="center">
  <b>A smoother Petit Planet on your Mac.</b><br>
  An add-on for <a href="https://github.com/SailorSnoW/petit-mac">Petit Mac</a>, the app that runs the game.
</p>

<img src="Docs/images/panel.png" width="270" align="right" alt="The panel of Petit Boost with a switch for each feature">

## What you get

- **More frames:** about 59 fps instead of 44 on an M5 Max at 5K, with the same graphics settings
- **Item names in your language**, right on the pictures in the building list and the bag, with search
- **A game that stays full screen**, even after you open the lid or plug in a display
- **A pointer that can leave the game:** push it against the edge to reach your other display
- **One Dock icon** for Petit Mac and the game
- **A warning** when a game update is likely to cause trouble

Each one has its own switch. Click Petit Mac's icon in the menu bar to find them. Item names start switched off.

> [!WARNING]
> Petit Boost is unofficial, and HoYoverse forbids third-party plug-ins. Part of it runs inside the game, so your account could be banned. Don't use it with an account you can't afford to lose.

## Install

You need a Mac with Apple silicon, macOS 15.2 or newer and Apple's command line tools (`xcode-select --install`).

1. Get [Petit Mac 0.2.5](https://github.com/SailorSnoW/petit-mac/releases), install the game with it, then quit both.
2. Open Terminal and run:

   ```sh
   git clone https://github.com/zzhilin/petit-boost.git
   cd petit-boost
   ./install.sh
   ```

3. Click **Set Up** in the panel that opens, and start the game from Petit Mac as usual.

**Update:** run `git pull && ./install.sh` in the same folder, then click **Update**.<br>
**Remove:** click **Remove Petit Boost…** in the panel.

## Questions

**How much faster will it be on my Mac?**<br>
Nobody knows yet. It has only run on one Mac, an M5 Max, and the numbers above are from normal play there. It should also work on M1 to M4, with a smaller gain. [Your results help.](Docs/guide.md#chips-other-than-the-m5)

**Does the game look different?**<br>
Not visibly. Your graphics settings stay the same.

**Why do I need Petit Mac?**<br>
Petit Planet is a Windows game, and Petit Mac runs it on your Mac. Petit Boost speeds up the game's graphics, not Petit Mac itself, but it is made for the parts inside version 0.2.5.

[Guide](Docs/guide.md) · [How it works](Docs/development.md) · [Report a problem](https://github.com/zzhilin/petit-boost/issues)

## Credits

Item names are based on [PetitLabels](https://github.com/SproutNan/PetitLabels), with pictures from [MaaPetit](https://github.com/architect9331/MaaPetit) and [BWIKI](https://wiki.biligame.com/xbgd/) and translations from [Loomix](https://loomix.fun) and [Miracle Parade](https://github.com/ptrlrd/miracle-parade). The game runs on the Mac thanks to [Petit Mac](https://github.com/SailorSnoW/petit-mac), [DXMT](https://github.com/3Shain/dxmt) and [Wine](https://www.winehq.org).

Petit Boost is licensed under the [AGPL-3.0](LICENSE). Petit Planet and its content belong to HoYoverse.
