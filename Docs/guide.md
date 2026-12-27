# Guide

- [Switches](#switches)
- [Item names](#item-names)
- [One icon in the Dock](#one-icon-in-the-dock)
- [Game updates](#game-updates)
- [Troubleshooting](#troubleshooting)
- [What it changes on your Mac](#what-it-changes-on-your-mac)

Click **Petit Mac's icon** in the menu bar to open the panel. It takes the place of Petit Mac's small menu. Hold **Option** while you click to get the original one, for example for its diagnostics. Opening Petit Boost from the Applications folder shows the same panel.

## Switches

Most changes take effect the next time the game starts.

| Switch | What it does |
|---|---|
| FPS overlay | Shows the frame rate over the game. This is Petit Mac's own option. |
| Faster graphics | Keeps images compressed in memory, removes slow code from the game's shaders and draws the most expensive steps in a faster way. Single pixels can differ, nearly always by one brightness step out of 255. The soft shadows in corners use other samples and look the same on average. |
| Smoother motion | *Off by default.* Shows a generated frame between every two real ones. Costs about 5% of the real frame rate, up to 15 ms of delay and 1 GB of memory. Name tags, legs and leaves can show small flaws. Pauses by itself when the game reaches about 55 fps. |
| Keep the game full screen | Fills the screen again after you open or close the lid or change displays. |
| Let the pointer leave the game | Push the pointer against the edge for a quarter of a second. Move it back over the game to go on playing. |
| One icon in the Dock | See [below](#one-icon-in-the-dock). |
| Precise frame timing | Short waits in the game end on time, so frames come more evenly. |
| Open on the main display | The game starts on the display you use as the main one. |
| Steady menu bar icon | *Off by default.* Petit Mac's icon changes while you play. This adds one that looks the same and never changes. Then turn off Petit Mac's own icon in System Settings > Menu Bar. Don't drag it out of the menu bar, because that quits Petit Mac. |
| Item names | *Off by default.* See [below](#item-names). |
| Warn me about bad updates | See [below](#game-updates). |

## Item names

Writes the Chinese names over the item pictures in the building list and the bag. When Glen (格连) offers you something, you also see how many you already have.

Petit Boost has to see the game's window for this. There are two ways:

1. **Allow it once.** Click **Find the window by itself…** in the panel and switch Petit Boost on in System Settings. After every update of Petit Boost you have to allow it again, because macOS sees each build as a new app.
2. **Choose the window each time.** Without the permission, macOS asks you at every start of the game. Point at the game and click **Share This Window**. If it isn't offered, press Command-Tab to bring another app to the front first.

| Keys in the game | |
|---|---|
| Control-Option-N | pauses the names or brings them back |
| Control-Option-H | shows all names, or only the one under the pointer |
| Control-F | searches the building list, in Chinese or pinyin (`xrk` finds 向日葵) |

**Privacy.** This part runs outside the game and only looks at the game's window. Nothing leaves your Mac. It remembers the amounts of your items until you click **Forget amounts**, and keeps small pictures of up to 60 items that it couldn't name.

**Limits.** Most flower seedlings (花苗) have no name yet, and new items have none until the pictures are updated. It works best on 16:9 displays. While it looks at the game, macOS shows its screen sharing sign and holds back notifications.

## One icon in the Dock

While Petit Mac is open, its icon stands for the game as well:

- **Back to the game:** click the icon.
- **To Petit Mac:** choose it with Command-Tab, or click **Open Petit Mac** in the panel.
- **Quit both:** quit or force quit Petit Mac.

If Petit Mac crashes, the game goes on and gets its own icon.

## Game updates

Petit Boost looks for new versions of the game every few hours, but never while you play. It checks whether Petit Mac has everything the new version needs and whether other players report problems. After you have played it, it also checks whether the game ran well and whether the speedups still work.

You only hear about it when something is wrong. Then click **Copy Report** and paste the text into an [issue](https://github.com/zzhilin/petit-boost/issues). It contains versions and log lines, but no personal data.

## Troubleshooting

| Problem | What to do |
|---|---|
| The game doesn't start | After three failed starts in a row, the fixes switch themselves off. Click **Turn Back On** to try again. |
| Something looks wrong | Turn off one switch at a time and restart the game. |
| No item names | Press Control-Option-N in the game. If nothing happens, turn **Item names** off and on again. |
| Petit Mac's own menu opens | Open Petit Boost from the Applications folder once. |
| No notifications | Allow them in System Settings > Notifications > Petit Boost. |
| Petit Mac was updated | Petit Boost puts itself back. If it doesn't know the new version, it leaves Petit Mac alone and tells you. |

The logs are `~/Library/Logs/PetitBoost.txt` (last start of the game) and `~/Library/Logs/PetitBoost.log` (the app).

## What it changes on your Mac

- **Petit Mac's graphics file.** `winemetal.so` is replaced. The original stays next to it as `winemetal_real.so`, with a second copy in `~/Library/Application Support/Petit Boost`.
- **One of Petit Mac's Windows settings:** the display that the game opens on.
- **A login item** that opens the panel, puts the fixes back after a Petit Mac update and checks for new game versions.

It never changes the game's files and never sends input to the game. It does run inside the game's process, where it replaces translated shaders and changes how Wine and DXMT talk to macOS.

**Network.** It asks two public addresses, never while the game runs, and sends nothing about you or your Mac:

- `sg-hyp-api.hoyoverse.com` for the newest version of the game
- `api.github.com/repos/SailorSnoW/petit-mac` for problems that players report with a new version

With **Warn me about bad updates** off, it asks nothing.

**Mouse and keys.** While Petit Mac, the game or the panel is open, macOS tells Petit Boost where you click, so that it can open the panel from Petit Mac's icon. With the item names on, it also gets their shortcuts, but no other keys. Nothing of this is recorded.

**Removing it.** **Remove Petit Boost…** puts the original file back and moves the app to the Trash. What stays are the display setting and a few MB of graphics caches.
