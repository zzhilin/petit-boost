# Item pictures

`Resources/names.bin` holds the pictures that the item names are recognised by. `Scripts/fetch-items.sh` downloads the files below, checks each against its sha256 and makes it. They contain only pictures, names and numbers.

| File | Used for | From |
|---|---|---|
| `living-icons-3a2d822d.npz` | furniture, clothes and most other items | [MaaPetit resource pack](https://github.com/architect9331/MaaPetit/releases/tag/resource-packs) |
| `cuisine_ingredient_icons.npz` | fish, vegetables, flowers | [MaaPetit](https://github.com/architect9331/MaaPetit) v0.3.0-beta.5, `resource/data` |
| `cuisine_dish_icons.npz` | dishes | the same |
| `flower_inventory.npz` | names of the flowers | the same |
| `flower_ui.npz` | digits of the amounts | the same |
| `material_prices.json` | how precious an item is | the same |

MaaPetit made its pictures from the players' wiki [BWIKI](https://wiki.biligame.com/xbgd/). The pictures belong to HoYoverse.

## Corrections

`corrections/` has pictures that replace or complete the ones above, because the game draws the item differently:

| File | Why |
|---|---|
| `竹子（植物）.png` | the bamboo plant, from BWIKI. The files above only have the piece of wood with the same name |
| `红帝王花花苞.png` | the original is too soft to be told from 瑰茶帝王花花苞 |
| `李子.png` | the original is larger and has an olive rim that the game does not draw |
| `水蓝星星面绘.png` | the original differs from what the game shows in the bag |

## After a game update

1. Update the addresses and checksums in `Scripts/fetch-items.sh`, then run it.
2. Read the lists that `pack.swift` prints: items it left out and items that share a picture. A wrong name is much worse than none.
   - Items whose picture belongs to something else are listed in `placeholders` in `pack.swift`.
   - Items with the same picture get the plain one's name if there is one, otherwise up to three names, otherwise none.
3. Run the tests: `Scripts/build.sh`.
