import Foundation

// Item names: which item is which in the building list and in the bag, shown over the game. The idea, the measures and
// the ways to recognise things come from PetitLabels (https://github.com/SproutNan/PetitLabels, AGPL-3.0-only), the
// pictures of the items from MaaPetit (AGPL-3.0). See Tools/ItemData/SOURCES.md. This part runs as a program of its own
// (PetitBoost --names), outside of the game and only while the game runs.
//
// All places are in units: the game's picture has 720 units from top to bottom, whatever its size, and 1280 across on a
// 16:9 display. The small copy (Picture) has one pixel for each unit. The lowest 20 units are never copied: the
// player's number is written there.

/// Which of the game's lists is open.
enum Screen: Character {
    case none = "-"
    case compact = "S"
    case expanded = "E"
    case bag = "B"
    case shop = "G"
    var isBuilding: Bool { self == .compact || self == .expanded }
}

/// The game's picture, one pixel for each unit: 700 lines from the top, blue, green, red and an unused byte. Only the
/// parts that were asked for are up to date, the rest is what was there before.
final class Picture {
    let width: Int, height = 700, row: Int
    let pixels: UnsafeMutablePointer<UInt8>
    init(width: Int) {
        self.width = width
        row = width * 4
        pixels = .allocate(capacity: row * 700)
        pixels.initialize(repeating: 0, count: row * 700)
    }
    deinit { pixels.deallocate() }
    @inline(__always) func at(_ x: Int, _ y: Int) -> UnsafeMutablePointer<UInt8> { pixels + y * row + x * 4 }
}

/// A part of the picture, in units. `scale`: how many pixels of the copy for one unit; the lists use 1, text is read at
/// more.
struct Area: Equatable { var x: Int, y: Int, w: Int, h: Int, scale = 1 }

/// A part of the picture in more detail than the view, to read text in it: blue, green, red and an unused byte,
/// `area.scale` pixels for one unit. Only lent: the numbers are gone when the function that got it returns.
struct Detail {
    var area: Area, row: Int, pixels: UnsafePointer<UInt8>  // row: bytes from one line to the next
    var width: Int { area.w * area.scale }
    var height: Int { area.h * area.scale }
}

/// A name and where it belongs: the centre of the item's field.
struct Tag: Equatable { var x: Float, y: Float, name: String }

/// What one picture of the game showed.
struct Reading: Equatable {
    var screen = Screen.none
    var tags: [Tag] = []
    var offer: Offer? = nil  // only for .shop
    var width = 1280  // of the picture, in units
    var number: UInt64 = 0  // which picture it was
    // upper edge of the expanded list, the items slide under it. 360 on the page of plants, which has a row of buttons
    // more
    var top: Float = 312
    /// Glen's question whether you want to buy something: how many of it you had when we last saw it, and where to
    /// write that.
    struct Offer: Equatable { var name: String, amount: Int, x: Float, y: Float }
}
