import SwiftUI

/// Who shows the panel: the background part, or the app itself while there is no background part yet.
protocol Owner: AnyObject {
    func putRight() throws  // sets everything up or puts it back in place; not on the main thread
    func wasPutRight()
    func remove() throws  // takes everything out again; not on the main thread
    func switched(_ fix: Fix)
    func wished()  // you want macOS to be asked for its permission
    func changedLanguage()  // of the item names
    func wasRead()  // you answered the news
    func close()  // the panel can go
    func end()  // everything is removed, the program can go too
}

/// Feeds the panel. It looks at the real state again whenever something changes.
final class Model: ObservableObject {
    enum Page: Equatable {
        case main  // everything
        case news  // only what you should know before you play; opens by itself
        case asking(Question)  // asks once more
        case gone(String)  // the last words
        case icon(IconHint)  // what to do about Petit Mac's own icon

        /// It is there to be read while you do something else. So a click somewhere else does not close it.
        var stays: Bool {
            switch self {
            case .news, .icon: true
            default: false
            }
        }
        /// Nobody clicked for it, so it must not take the keyboard away from what you are doing. The last words come
        /// like that after the app was thrown away.
        var comesByItself: Bool {
            switch self {
            case .news, .gone: true
            default: false
            }
        }
    }
    enum Question { case remove, stopGame, quitPetitMac }

    @Published var report: Report
    @Published var page = Page.main
    @Published var working = false
    @Published var problem: String?
    @Published var notificationsBlocked = false
    @Published var copied = false  // the report is on the clipboard
    let places: Places
    // the app shows the panel by itself, so it holds only what belongs to Petit Boost
    var isAlone = false
    weak var owner: Owner?
    var resized: (CGSize) -> Void = { _ in }
    var backToGame: () -> Void = {}  // brings the game to the front
    // before Petit Mac comes to the front: this time it is Petit Mac you want, not the game
    var wantsPetitMac: () -> Void = {}

    init(_ places: Places, report: Report? = nil) {
        self.places = places
        self.report = report ?? Report(places)
    }

    func look() { report = Report(places) }

    func set(_ fix: Fix, on: Bool) {
        problem = nil
        do {
            try places.set(fix, on: on)
            owner?.switched(fix)
        } catch { problem = error.localizedDescription }
        look()
    }

    func setOverlay(on: Bool) {
        problem = nil
        do { try Overlay.set(places, on: on) } catch { problem = error.localizedDescription }
        look()
    }

    func set(onlyPointed on: Bool) {  // the helper notices by itself, as with the amounts
        problem = nil
        do { try places.set(onlyPointed: on) } catch { problem = error.localizedDescription }
        look()
    }

    func set(namesLanguage new: Language?) {  // the background part starts the helper again
        problem = nil
        do {
            try places.set(namesLanguage: new)
            owner?.changedLanguage()
        } catch { problem = error.localizedDescription }
        look()
    }

    func chooseWindow() {  // the helper asks macOS for its chooser, and nothing of ours may be in its way
        do {
            try places.chooseWindow()
            owner?.close()
        } catch { problem = error.localizedDescription }
    }

    func wishToSee() {  // the background part asks macOS, because the permission is for that program
        do {
            try places.wishToSee()
            owner?.wished()
            owner?.close()
        } catch { problem = error.localizedDescription }
    }

    func openPrivacySettings() {
        if let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(page)
        }
        owner?.close()
    }

    func forgetAmounts() {
        problem =
            unlink(places.amounts) == 0 || errno == ENOENT
            ? nil : Trouble(errno, "The amounts could not be forgotten").description
        look()
    }

    func openPetitMac() {
        guard let app = PetitMac.find(places) else {
            problem = "Petit Mac was not found in your Applications folder."
            return
        }
        wantsPetitMac()
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) {
            [weak self] _, error in
            DispatchQueue.main.async {
                if let error { self?.problem = error.localizedDescription } else { self?.owner?.close() }
            }
        }
    }

    func act(_ action: Report.Action) {
        problem = nil
        if action == .resume {
            Pause.end(places)
            look()
            return
        }
        guard let owner else { return }
        inBackground {
            try owner.putRight()
        } then: {
            owner.wasPutRight()
        }
    }

    func ask(_ question: Question) {
        problem = nil
        page = .asking(question)
    }

    func answer(_ question: Question) {
        switch question {
        case .remove: remove()
        case .stopGame: stopGame()
        case .quitPetitMac: quitPetitMac()
        }
    }

    /// Petit Mac would leave a running game behind, without its icon and this panel. So the game ends first.
    func quitPetitMac() {
        guard report.isPlaying else {
            PetitMac.quit(places)
            owner?.close()
            return
        }
        inBackground { [places] in
            try PetitMac.stopGame(places)
        } then: { [weak self] in
            guard let self else { return }
            PetitMac.quit(places)
            owner?.close()
        }
    }

    func stopGame() {
        inBackground { [places] in
            try PetitMac.stopGame(places)
        } then: { [weak self] in
            self?.page = .main
        }
    }

    func remove() {
        guard let owner else { return }
        let reminder = places.isOn(.icon) ? " " + IconHint.farewell : ""
        inBackground {
            try owner.remove()
        } then: { [weak self] in
            guard let self else { return }
            let inTrash = Package.current.map { Setup(self.places).trash($0) } ?? false
            page = .gone(Setup(places).farewell(inTrash: inTrash) + reminder)
        }
    }

    /// Puts a text for an issue on the clipboard, and into a file.
    func copyReport() {
        let text = Letter.write(report, places)
        // tests leave your clipboard alone
        if places.practice {
            try? Data(text.utf8).write(to: URL(fileURLWithPath: places.home + "/stand-in-clipboard"))
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.copied = false }
    }

    /// You have seen the news.
    func read() {
        Newsroom.markRead(report.unread, places)
        look()
        owner?.wasRead()
    }

    private func inBackground(_ work: @escaping () throws -> Void, then: @escaping () -> Void) {
        working = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work() }
            DispatchQueue.main.async { [self] in
                working = false
                look()
                switch result {
                case .success: then()
                case .failure(let error):
                    page = .main
                    problem = error.localizedDescription
                }
            }
        }
    }
}

/// The colors of Petit Mac's own menu, so that the two look alike.
enum Look {
    static func color(_ hex: Int) -> Color {
        Color(
            .sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
            blue: Double(hex & 255) / 255)
    }
    static let back = color(0x0E121E), raised = color(0x1A223B), line = color(0x3D4970)
    static let ink = color(0xF8F3E4), soft = color(0xC2BCB0), muted = color(0x9A9DB0), dark = color(0x241908)
    static let gold = color(0xF7D768), amber = color(0xE6A756), blue = color(0x84BCFF), green = color(0x72CA90),
        coral = color(0xFF7B66)
}

struct GoldButton: ButtonStyle {
    var fill = Look.gold, ink = Look.dark
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Capsule().fill(fill))
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

struct Panel: View {
    static let width: CGFloat = 300
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header
            switch model.page {
            case .main:
                state
                news
                if !model.report.stories.isEmpty || model.report.hasTrials { answer }
                problem
                if !model.isAlone { petitMac }
                line
                switches
                line
                footer
            case .news:
                state
                news
                answer
            case .asking(let question): ask(question)
            case .gone(let words): goodbye(words)
            case .icon(let hint): IconHint.Words(hint: hint, model: model)
            }
        }
        .padding(14)
        .frame(width: Panel.width)
        .fixedSize(horizontal: false, vertical: true)  // the panel is exactly as high as its content
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.back))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Look.line.opacity(0.7)))
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            model.resized($0)
        }
        .foregroundStyle(Look.ink)
        .disabled(model.working)
        .environment(\.colorScheme, .dark)
    }

    private var line: some View { Rectangle().fill(Look.line.opacity(0.45)).frame(height: 1) }

    // MARK: at the top

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: isAlone ? Icon.planet(points: 28) : Icon.petitMac(model.places, points: 28))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(isAlone ? "Petit Boost" : "Petit Mac").font(.system(.headline, design: .rounded, weight: .bold))
                Text(caption).font(.caption).foregroundStyle(Look.soft).lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.working {
                ProgressView().controlSize(.small)
            } else {
                Circle().fill(isGone ? Look.muted : hasWarning ? Look.amber : tint(model.report.words.mood)).frame(
                    width: 8, height: 8
                ).accessibilityHidden(true)
            }
        }
    }

    private var isGone: Bool { if case .gone = model.page { true } else { false } }
    private var isAlone: Bool { model.isAlone || isGone }
    private var caption: String {
        isGone ? "Removed" : hasWarning ? "Read this before you play" : model.report.words.title
    }
    /// Something about the game itself, while the fixes are fine.
    private var hasWarning: Bool {
        model.report.words.mood == .good && !model.report.isPlaying && model.report.stories.contains { !$0.isState }
    }

    /// What the state of the fixes means and what to do about it. Nothing when all is well.
    @ViewBuilder private var state: some View {
        let words = model.report.words
        if words.mood != .good {
            Card(
                symbol: symbol(words.mood), tint: tint(words.mood), title: model.page == .news ? words.title : nil,
                text: words.detail
            ) {
                if let action = words.action { Button(title(action)) { model.act(action) }.buttonStyle(GoldButton()) }
            }
        }
    }

    @ViewBuilder private var news: some View {
        ForEach(model.report.stories.filter { !$0.isState }, id: \.id) { story in
            Card(symbol: "exclamationmark.triangle.fill", tint: Look.amber, title: story.title, text: story.text) {
                EmptyView()
            }
        }
    }

    @ViewBuilder private var problem: some View {
        if let text = model.problem {
            Card(symbol: "xmark.octagon.fill", tint: Look.coral, title: "That did not work", text: text) { EmptyView() }
        }
    }

    private var answer: some View {
        HStack {
            Button {
                model.copyReport()
            } label: {
                Label(model.copied ? "Copied" : "Copy Report", systemImage: model.copied ? "checkmark" : "doc.on.doc")
                    .lineLimit(1)
            }
            .buttonStyle(GoldButton(fill: Look.raised, ink: Look.ink)).help(
                "Puts a text on the clipboard: versions and what was found. Paste it into an issue on GitHub.")
            Spacer()
            if !model.report.unread.isEmpty {
                Button("Got It") { model.read() }.buttonStyle(GoldButton()).keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: what Petit Mac's own menu holds, except Play and Diagnostics

    @ViewBuilder private var petitMac: some View {
        if model.report.isPlaying {
            if model.report.behind {
                Button {
                    model.backToGame()
                    model.owner?.close()
                } label: {
                    wide("Back to the Game", "gamecontroller.fill")
                }.buttonStyle(GoldButton())
            }
            HStack(spacing: 8) {
                Button {
                    model.ask(.stopGame)
                } label: {
                    wide("Stop Game", "stop.fill")
                }.buttonStyle(GoldButton(fill: Look.coral))
                Button {
                    model.openPetitMac()
                } label: {
                    Image(systemName: "macwindow").accessibilityLabel("Open Petit Mac")
                }
                .buttonStyle(GoldButton(fill: Look.raised, ink: Look.ink)).help("Open Petit Mac")
            }
        } else {
            Button {
                model.openPetitMac()
            } label: {
                wide("Open Petit Mac", "macwindow")
            }.buttonStyle(GoldButton()).disabled(model.report.petitMac == nil)
        }
        Toggle(isOn: Binding(get: { model.report.overlay }, set: { model.setOverlay(on: $0) })) {
            VStack(alignment: .leading, spacing: 1) {
                Text("FPS overlay").font(.callout)
                if model.report.overlayWaits {
                    Text("Comes with the next start of the game.").font(.caption).foregroundStyle(Look.gold)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.mini).tint(Look.gold)
        .disabled(!model.report.hasLibrary).opacity(model.report.hasLibrary ? 1 : 0.5)
        .help("Shows the frame rate and how busy the graphics chip is, drawn over the game by macOS.")
    }

    private func wide(_ title: String, _ sign: String) -> some View {
        Label(title, systemImage: sign).lineLimit(1).frame(maxWidth: .infinity)
    }

    // MARK: the switches

    private var switches: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !model.isAlone {
                Text("Petit Boost").font(.caption.weight(.semibold)).foregroundStyle(Look.soft).accessibilityAddTraits(
                    .isHeader)
            }
            ForEach(Fix.shown) { fix in
                Toggle(isOn: Binding(get: { model.report.on[fix] ?? true }, set: { model.set(fix, on: $0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fix.title).font(.callout)
                        Text(fix == .news && model.report.on[.news] == true ? newsLine : fix.detail)
                            .font(.caption).foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.mini).tint(Look.gold)
                .help(fix.help)
                if fix == .names, model.report.on[.names] == true { names }
            }
            if model.report.isPlaying {
                Text("Most changes apply at the next launch of the game.").font(.caption).foregroundStyle(Look.gold)
            }
        }
        .disabled(!model.report.isSetUp)
        .opacity(model.report.isSetUp ? 1 : 0.5)
    }

    /// What belongs to the item names, while they are on.
    private var names: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.report.namesWait {
                Button("Choose the game's window…") { model.chooseWindow() }.buttonStyle(.plain).foregroundStyle(
                    Look.gold
                ).underline()
                    .help(
                        "macOS opens its own chooser. Point at the game and click Share This Window. Petit Boost then sees this window until the game ends, the Mac sleeps or the screen is locked."
                    )
            } else if !model.report.isPlaying, !model.report.maySee, !model.report.askedToSee {
                Text("macOS will ask you to choose the game's window when you play.").foregroundStyle(Look.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.report.maySee {
                Text("Finds the game's window by itself.").foregroundStyle(Look.muted)
            } else {
                if model.report.askedToSee {
                    Text("Switch Petit Boost on in System Settings, under Screen & System Audio Recording.")
                        .foregroundStyle(Look.muted).fixedSize(horizontal: false, vertical: true)
                    Button("Open System Settings…") { model.openPrivacySettings() }.buttonStyle(.plain).foregroundStyle(
                        Look.gold
                    ).underline()
                }
                Button(model.report.askedToSee ? "Ask me again" : "Find the window by itself…") { model.wishToSee() }
                    .buttonStyle(.plain).foregroundStyle(model.report.askedToSee ? Look.soft : Look.gold).underline()
                    .help(
                        "macOS asks you for its Screen Recording permission. With it Petit Boost could see the whole screen, but it only looks at the game's window. After an update of Petit Boost macOS wants to be asked again."
                    )
            }
            Toggle(isOn: Binding(get: { model.report.onlyPointed }, set: { model.set(onlyPointed: $0) })) {
                Text("Only under the pointer").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.mini).tint(Look.gold)
            Picker(
                "Language",
                selection: Binding(get: { model.report.namesLanguage }, set: { model.set(namesLanguage: $0) })
            ) {
                Text("As in the game (\(model.report.gameLanguage.name))").tag(Language?.none)
                Divider()
                ForEach(Language.allCases, id: \.self) { Text($0.name).tag(Language?.some($0)) }
            }
            .pickerStyle(.menu).controlSize(.small).tint(Look.gold)
            Text("⌃⌥N pause   ⌃⌥H only one or all   ⌃F search").foregroundStyle(Look.muted).lineLimit(1)
                .help(
                    "In the game: Control-Option-N pauses the names, or opens macOS' chooser when no window is chosen. Control-Option-H switches between all of them and the one under the pointer, and Control-F searches in the building list."
                )
            if model.report.amounts > 0 {
                Button("Forget amounts (\(model.report.amounts))") { model.forgetAmounts() }.buttonStyle(.plain)
                    .foregroundStyle(Look.soft).underline()
                    .help(
                        "How many of each item you had when it was last seen in a list. All accounts of the game share them, so forget them when you go on to another one."
                    )
            }
        }
        .font(.caption).padding(.leading, 12)
    }

    private var newsLine: String {
        model.report.newsLine
            + (model.notificationsBlocked ? " Notifications are off, so only this panel tells you." : "")
    }

    // MARK: at the bottom

    private var footer: some View {
        HStack {
            Button("Remove Petit Boost…") { model.ask(.remove) }.disabled(!canRemove)
            Spacer()
            if !model.isAlone, model.report.petitMacRuns {
                Button("Quit Petit Mac") {
                    if model.report.isPlaying { model.ask(.quitPetitMac) } else { model.quitPetitMac() }
                }
            } else {
                Button("Close") { model.owner?.close() }
            }  // there is no icon to click
        }
        .buttonStyle(.plain).font(.caption).foregroundStyle(Look.soft)
    }

    private var canRemove: Bool {
        model.report.isSetUp || [.boosted, .outdated, .repairable].contains(model.report.layer)
    }

    @ViewBuilder private func ask(_ question: Model.Question) -> some View {
        let words =
            switch question {
            case .remove:
                (
                    "Remove Petit Boost?",
                    "Petit Mac gets its original file and its own small menu back. Petit Mac and the game stay as they are.",
                    "Remove"
                )
            case .stopGame:
                ("Stop Petit Planet?", "The game is asked to quit. If it doesn't answer, it is closed.", "Stop Game")
            case .quitPetitMac: ("Quit Petit Mac?", "Petit Planet is running and would be closed too.", "Quit Both")
            }
        Text(words.0).font(.callout.weight(.semibold))
        Text(words.1).font(.caption).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Cancel") { model.page = .main }.buttonStyle(GoldButton(fill: Look.line.opacity(0.7), ink: Look.ink))
                .keyboardShortcut(.cancelAction)
            Button(words.2) { model.answer(question) }.buttonStyle(GoldButton(fill: Look.coral))
        }
    }

    @ViewBuilder private func goodbye(_ words: String) -> some View {
        Text(words).font(.caption).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            Button("Close") { model.owner?.end() }.buttonStyle(GoldButton()).keyboardShortcut(.defaultAction)
        }
    }

    // MARK: words and signs

    private func title(_ action: Report.Action) -> String {
        switch action {
        case .setUp: "Set Up"
        case .update: "Update"
        case .repair: "Put Them Back"
        case .renew: "Repair"
        case .startAgain: "Start It Again"
        case .resume: "Turn Back On"
        }
    }

    private func symbol(_ mood: Report.Mood) -> String {
        switch mood {
        case .good: "checkmark.circle.fill"
        case .busy: "clock.fill"
        case .news: "arrow.up.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .off: "power"
        }
    }

    private func tint(_ mood: Report.Mood) -> Color {
        switch mood {
        case .good: Look.green
        case .news: Look.gold
        case .busy, .off: Look.blue
        case .attention: Look.amber
        }
    }
}

/// A box with a sign, for what needs to be read.
private struct Card<Extra: View>: View {
    let symbol: String, tint: Color, title: String?, text: String
    @ViewBuilder let extra: Extra

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.callout).foregroundStyle(tint).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let title { Text(title).font(.callout.weight(.semibold)) }
                Text(text).font(.caption).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true)
                extra.padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Look.raised))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.35)))
        .accessibilityElement(children: .contain)
    }
}
