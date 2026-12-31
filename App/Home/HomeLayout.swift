import StashKit
import SwiftUI

/// How the listener has arranged Home (Android's HomeSectionsPreference and HomeMixRotationPreference), and which tab Stash opens on.
@MainActor @Observable
final class HomeLayout {
    /// The tabs that Stash can open on.
    static let firstTabs: [StashTab] = [.home, .library, .search]

    /// Every part, also the hidden ones, which keep their places.
    private(set) var order: [HomeSection]
    private(set) var hidden: Set<HomeSection>
    var showsLiked: Bool { didSet { if showsLiked != oldValue { defaults.set(showsLiked, forKey: "homeLiked") } } }
    var rotation: MixRotation { didSet { if rotation != oldValue { defaults.set(rotation.rawValue, forKey: "mixRotation") } } }
    var unplayedFirst: Bool { didSet { if unplayedFirst != oldValue { defaults.set(unplayedFirst, forKey: "unplayedMixesFirst") } } }
    var firstTab: StashTab { didSet { if firstTab != oldValue { defaults.set(firstTab.rawValue, forKey: "firstTab") } } }
    /// The listener's order for the cards at the top, by the mixes' numbers.
    private(set) var cards: [Int64]
    /// Community has a switch of its own, off until the listener turns it on, and whether they were asked.
    private(set) var hasCommunity: Bool
    private(set) var isCommunityUnasked: Bool
    /// Told when it is turned on or off.
    @ObservationIgnored var onCommunity: (Bool) -> Void = { _ in }
    /// What the order of the services' mixes goes by.
    private(set) var facts: [Int64: MixFacts] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let kept = Kept(defaults)
        (order, hidden, showsLiked, rotation, unplayedFirst, firstTab, cards) = (kept.order, kept.hidden, kept.showsLiked, kept.rotation, kept.unplayedFirst, kept.firstTab, kept.cards)
        (hasCommunity, isCommunityUnasked) = (kept.hasCommunity, kept.isCommunityUnasked)
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() {
        let kept = Kept(defaults)
        (order, hidden, showsLiked, rotation, unplayedFirst, firstTab, cards) = (kept.order, kept.hidden, kept.showsLiked, kept.rotation, kept.unplayedFirst, kept.firstTab, kept.cards)
        isCommunityUnasked = kept.isCommunityUnasked
        if hasCommunity != kept.hasCommunity {
            hasCommunity = kept.hasCommunity
            onCommunity(hasCommunity)
        }
    }

    private struct Kept {
        let order: [HomeSection], hidden: Set<HomeSection>, showsLiked: Bool, rotation: MixRotation, unplayedFirst: Bool, firstTab: StashTab, cards: [Int64], hasCommunity: Bool, isCommunityUnasked: Bool

        @MainActor init(_ defaults: UserDefaults) {
            order = HomeSection.order(kept: defaults.stringArray(forKey: "homeOrder") ?? []).filter { $0 != .community || Included.community }
            hidden = Set((defaults.stringArray(forKey: "homeHidden") ?? []).compactMap(HomeSection.init))
            showsLiked = defaults.object(forKey: "homeLiked") == nil || defaults.bool(forKey: "homeLiked")
            rotation = defaults.object(forKey: "mixRotation") == nil ? .daily : MixRotation(rawValue: defaults.integer(forKey: "mixRotation")) ?? .daily
            unplayedFirst = defaults.bool(forKey: "unplayedMixesFirst")
            let tab = defaults.string(forKey: "firstTab").flatMap(StashTab.init) ?? .home
            firstTab = HomeLayout.firstTabs.contains(tab) ? tab : .home
            cards = (defaults.array(forKey: "homeCards") as? [NSNumber] ?? []).map(\.int64Value)
            hasCommunity = Included.community && defaults.bool(forKey: "community")
            isCommunityUnasked = Included.community && defaults.object(forKey: "community") == nil && !defaults.bool(forKey: "communityAsked")
        }
    }

    func isShown(_ section: HomeSection) -> Bool { section == .community ? hasCommunity : !hidden.contains(section) }
    var shown: [HomeSection] { order.filter(isShown) }
    /// "7 of 8 sections shown", in Settings.
    var summary: String { "\(shown.count) of \(order.count) sections shown" }

    func setShown(_ section: HomeSection, _ isShown: Bool) {
        if section == .community { return setCommunity(isShown) }
        if isShown { hidden.remove(section) } else { hidden.insert(section) }
        defaults.set(hidden.map(\.rawValue).sorted(), forKey: "homeHidden")
    }

    /// The first time it comes to the top, where it is seen.
    private func setCommunity(_ on: Bool) {
        if on, defaults.object(forKey: "community") == nil {
            order = HomeSection.withCommunityFirst(order)
            defaults.set(order.map(\.rawValue), forKey: "homeOrder")
        }
        defaults.set(on, forKey: "community")
        (hasCommunity, isCommunityUnasked) = (on, false)
        onCommunity(on)
    }
    /// "Not now" on Home's card about it, which then doesn't come again.
    func leaveCommunity() {
        defaults.set(true, forKey: "communityAsked")
        isCommunityUnasked = false
    }

    /// As a list tells of a drag.
    func move(_ from: IndexSet, to: Int) {
        order.move(fromOffsets: from, toOffset: to)
        defaults.set(order.map(\.rawValue), forKey: "homeOrder")
    }
    /// One place up or down, for whoever can't drag.
    func move(_ section: HomeSection, up: Bool) {
        guard let at = order.firstIndex(of: section), up ? at > 0 : at < order.count - 1 else { return }
        move(IndexSet(integer: at), to: up ? at - 1 : at + 2)
    }

    func setCards(_ shown: [Int64]) {
        cards = HomeCards.keep(shown, over: cards)
        defaults.set(cards.map { NSNumber(value: $0) }, forKey: "homeCards")
    }

    /// Reads what the mixes' order goes by: after a sync, and when Home is opened.
    func look(_ sync: SyncModel) async {
        let found = await sync.mixFacts()
        if found != facts { facts = found }
    }

    /// The services' mixes on this rail, in today's order.
    func mixes(on rail: MixRail, of playlists: [Playlist]) -> [Playlist] {
        let now = Date(), day = (Int(now.timeIntervalSince1970) + TimeZone.current.secondsFromGMT(for: now)) / 86_400
        return playlists.filter { $0.rail == rail }.inTurn(rail, facts, rotation, unplayedFirst: unplayedFirst, day: day)
    }
}

/// Settings › Appearance › Home layout, which "Edit Home" opens too (Android's SettingsHomeLayoutScreen): each part of Home with a switch and a handle.
struct HomeLayoutPage: View {
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var isChoosing = UserDefaults.standard.string(forKey: "sheet") == "rotation"

    var body: some View {
        @Bindable var layout = layout
        VStack(spacing: 0) {
            PageHeader(title: "Home layout")
            List {
                Text("Drag Home's sections into the order you like, or hide the ones you don't use.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).songRow()
                ForEach(layout.order, id: \.self) { section in row(section) }.onMove { layout.move($0, to: $1) }
                SettingsLabel("Your playlists").plainRow()
                SettingsToggleRow("Show Liked Songs on Home", "Your Stash, Spotify and YouTube likes as one card in Your playlists", $layout.showsLiked).glassCard().plainRow()
                SettingsLabel("Mixes").plainRow()
                VStack(spacing: 0) {
                    SettingsValueRow(title: "Reshuffle mixes", now: layout.rotation.name) { isChoosing = true }
                    SettingsLine()
                    SettingsToggleRow("Unplayed mixes first", "Mixes you've barely played lead", $layout.unplayedFirst)
                }
                .glassCard()
                .plainRow()
            }
            .stashList()
            .environment(\.editMode, .constant(.active))
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .sheet(isPresented: $isChoosing) {
            ChoiceSheet(title: "Reshuffle mixes", choices: MixRotation.allCases.map { .init($0, $0.name, "") }, selected: layout.rotation,
                        footer: "Made for you and Mood & decades bring different mixes to the front at midnight. Off: the newest first.") { layout.rotation = $0 }.stashTheme()
        }
    }

    private func row(_ section: HomeSection) -> some View {
        let isShown = layout.isShown(section)
        return Toggle(isOn: Binding { isShown } set: { layout.setShown(section, $0) }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(section.name).stashFont(.body).foregroundStyle(Color(isShown ? palette.text : palette.textSecondary))
                if !section.note.isEmpty { Text(section.note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
            }
        }
        .tint(album.accent)
        .frame(minHeight: 48)
        .songRow()
        .accessibilityAction(named: "Move \(section.name) up") { layout.move(section, up: true) }
        .accessibilityAction(named: "Move \(section.name) down") { layout.move(section, up: false) }
    }
}

private extension View {
    /// Something in a list that isn't one of its rows.
    func plainRow() -> some View { listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)).listRowBackground(Color.clear).listRowSeparator(.hidden) }
}

/// The end of Home (Android's EditHomeButton).
struct EditHomeButton: View {
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Label("Edit Home", systemImage: "slider.horizontal.3")
                .stashFont(.bodyStrong)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .foregroundStyle(Color(palette.text))
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
        .padding(.bottom, 8)
    }
}

/// "Reorder cards": Daily Discover and the mixes at the top of Home, each with a handle.
struct ReorderCardsSheet: View {
    /// As they were when the sheet opened; what changes here is kept at once.
    @State var cards: [Mix]
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Reorder cards").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Done") { dismiss() }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minWidth: 48, minHeight: 44)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            List {
                ForEach(cards) { mix in
                    Text(mix.name)
                        .stashFont(.body)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .songRow()
                        .accessibilityAction(named: "Move \(mix.name) up") { move(mix, by: -1) }
                        .accessibilityAction(named: "Move \(mix.name) down") { move(mix, by: 1) }
                }
                .onMove { from, to in
                    cards.move(fromOffsets: from, toOffset: to)
                    layout.setCards(cards.map(\.id))
                }
            }
            .stashList()
            .environment(\.editMode, .constant(.active))
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }

    private func move(_ mix: Mix, by step: Int) {
        guard let at = cards.firstIndex(where: { $0.id == mix.id }), cards.indices.contains(at + step) else { return }
        cards.swapAt(at, at + step)
        layout.setCards(cards.map(\.id))
    }
}
