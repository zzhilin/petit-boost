import Foundation

/// Tests of the item names. This file lists them, the other files hold them. None may show anything,
/// take the keyboard, use the graphics chip or need more than a few seconds.
enum NameTests {
    typealias Check = (_ ok: Bool, _ what: String) -> Void
    // name, and what it does with the catalogue, an empty folder and `check`
    static let all: [(String, (Catalogue, String, Check) throws -> Void)] = [
        ("the game's window, made smaller for the recogniser", nameFeed),
        ("where the game's picture is, and which window was chosen", namePlace),
        ("what is shown, and which keys are taken", nameState),
        ("reads a list", listNames), ("things that look alike", listTwins), ("a list that moves", listScrolling),
        ("another list or page", listChanges), ("no list", listNothing), ("the pictures of the items", listCatalogue),
        ("items without a name are kept", listUnnamed),
        ("the digits of an amount", amountDigits), ("amounts on the display", amountsSeen),
        ("amounts that are remembered", amountsFile), ("Glen's question", shopQuestion),
        ("what Glen's question is about", shopNames),
        ("the language of the game", languageOfTheGame), ("names in other languages", namesInLanguages),
        ("the search in other languages", searchInLanguages), ("labels in other languages", labelsInLanguages),
        ("another language is chosen", languageChosen),
        ("how the names look", nameLabels), ("the windows of the names", nameWindows),
        ("the search field", nameSearchField),
    ]
}
