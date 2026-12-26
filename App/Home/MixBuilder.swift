import StashKit
import SwiftUI

private extension MixDraft.Question {
    var name: String {
        switch self {
        case .genre: "Genre"
        case .feel: "Feel"
        case .when: "When"
        case .songs: "Songs"
        }
    }
    var asks: String {
        switch self {
        case .genre: "Which genre?"
        case .feel: "How should it feel?"
        case .when: "From when?"
        case .songs: "Start from songs?"
        }
    }
}

/// The mix builder (Android's MixBuilderScreen): a question a screen, each with Next and Skip. What was picked so far stays in sight as a line of chips, and a tap on one goes
/// back to its question. A mix can be made as soon as there is something to make it from. Changing one goes through the same screens.
struct MixBuilder: View {
    /// The mix that is being changed; nil makes a new one.
    let mix: Mix?
    @Environment(Mixes.self) private var mixes
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var draft: MixDraft
    @State private var question: MixDraft.Question
    @State private var fit: MixMaker.Fit?
    /// What the listener has of each genre, feeling and decade; nil until that is worked out.
    @State private var shelves: Shelves?
    @State private var showsAll = false
    @State private var isRenaming = false
    @State private var isSaving = false
    @FocusState private var naming: Bool

    init(mix: Mix?) {
        self.mix = mix
        _draft = State(initialValue: MixDraft(mix?.form ?? MixForm()))
        // `-ask when`: for the screenshots.
        _question = State(initialValue: MixDraft.Question.allCases.first { $0.name.lowercased() == UserDefaults.standard.string(forKey: "ask") } ?? .genre)
    }

    /// The listener's songs behind the tiles: how many, and a few with a cover.
    fileprivate struct Shelves {
        var genres: [(name: String, count: Int, covers: [Track])] = []
        var moods: [Mood: Track] = [:]
        var decades: [Int: Track] = [:]
        var isEmpty = true
    }

    /// What decides which songs fit: the name doesn't, nor how much of the mix is new.
    private var asked: MixForm {
        var form = draft.form
        (form.name, form.isBlend, form.new) = ("", false, 0)
        return form
    }

    var body: some View {
        let ink = Color(palette.text)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    top
                    kicker.padding(.top, 8)
                    Text(question.asks).font(.custom("SpaceGrotesk-Bold", size: 38, relativeTo: .largeTitle)).padding(.top, 4).accessibilityAddTraits(.isHeader)
                    if mix == nil, question == .genre { sayIt }
                    chips
                    switch question {
                    case .genre: genres
                    case .feel: feelings
                    case .when: YearsPane(draft: $draft, covers: shelves?.decades ?? [:])
                    case .songs: SongsPane(draft: $draft)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            // The page fades out over the button below it, so that nothing is cut off sharply.
            .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28) } }
            bottom
        }
        .foregroundStyle(ink)
        .background(Color(palette.background).ignoresSafeArea())
        .animation(.easeOut(duration: 0.2), value: question)
        .task { await readShelves() }
        // A moment after the last change, so that not every tap counts the library again.
        .task(id: asked) {
            guard asked.isValid else { fit = nil; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let now = await mixes.fit(asked), !Task.isCancelled else { return }
            fit = now
        }
        .sheet(isPresented: $showsAll) { AllGenres(draft: $draft).stashTheme() }
    }

    private func readShelves() async {
        guard let found = await mixes.shelves() else { return }
        let songs = Dictionary(library.songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func covers(_ ids: [Int64], _ count: Int) -> [Track] {
            let first: [Track] = ids.prefix(200).compactMap { songs[$0] }
            return first.filter { $0.art != nil }.unique(count)
        }
        var made = Shelves()
        let most = found.genres.keys.sorted { a, b in
            let (x, y) = (found.genres[a]?.count ?? 0, found.genres[b]?.count ?? 0)
            return x == y ? a < b : x > y
        }
        for name in most.prefix(8) {
            let ids = found.genres[name] ?? []
            made.genres.append((name: name, count: ids.count, covers: covers(ids, 2)))
        }
        for (mood, ids) in found.moods { made.moods[mood] = covers(ids, 1).first }
        for (decade, ids) in found.decades { made.decades[decade] = covers(ids, 1).first }
        made.isEmpty = most.isEmpty
        shelves = made
    }

    private func save() {
        guard draft.form.isValid, !isSaving else { return }
        isSaving = true
        Task {
            var form = draft.form
            // Counted here too: the listener can be faster than the count.
            if let fit = await mixes.fit(form) { form.isBlend = fit.way == .turns }
            await mixes.save(form, as: mix)
            dismiss()
        }
    }

    // MARK: The top

    private var top: some View {
        HStack {
            IconButton("chevron.left", "Back", size: 19) { if let before = question.before { question = before } else { dismiss() } }.offset(x: -14)
            Spacer()
            if draft.form.isValid, question != .songs, mix != nil || question != .genre {
                Button(action: save) {
                    Text(mix == nil ? "Make now" : "Save").stashFont(.bodyStrong).padding(.horizontal, 22).frame(minHeight: 44).background(Color(palette.text).opacity(0.14), in: Capsule())
                }
                .buttonStyle(Pressed())
            }
        }
        .frame(minHeight: 56)
    }

    /// The mix's name, or "New mix", and how far along the questions this is.
    private var kicker: some View {
        HStack(spacing: 12) {
            if isRenaming {
                TextField("", text: $draft.form.name, prompt: Text(mix?.name ?? "").foregroundStyle(Color(palette.textTertiary)))
                    .stashFont(.body).focused($naming).submitLabel(.done).onSubmit { isRenaming = false }.onAppear { naming = true }
                    .frame(minHeight: 36)
                    .accessibilityLabel("Name")
            } else {
                Text(mix == nil ? "New mix" : draft.form.shownName).textCase(.uppercase).font(.custom("Inter-SemiBold", size: 14, relativeTo: .body)).kerning(2).lineLimit(1)
                    .foregroundStyle(Color(palette.textSecondary))
                if mix != nil {
                    Button { isRenaming = true } label: { Image(systemName: "pencil").font(.system(size: 14)).frame(width: 36, height: 36).contentShape(Rectangle()) }
                        .foregroundStyle(Color(palette.textSecondary)).accessibilityLabel("Rename")
                }
                HStack(spacing: 5) {
                    ForEach(MixDraft.Question.allCases) { q in
                        Capsule().fill(Color(palette.text).opacity(q == question ? 1 : q.rawValue < question.rawValue ? 0.55 : 0.22)).frame(width: q == question ? 36 : 24, height: 3)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Question \(question.rawValue + 1) of \(MixDraft.Question.allCases.count)")
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: 36)
    }

    @ViewBuilder private var sayIt: some View {
        TextField("", text: Binding { draft.said } set: { draft.say($0) }, prompt: Text("Say it: shoegaze from the 80s").foregroundStyle(Color(palette.textTertiary)))
            .stashFont(.title).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done).frame(minHeight: 52)
            .accessibilityLabel("Say it")
        if !draft.unknown.isEmpty { Text("Not understood: " + draft.unknown.joined(separator: ", ")).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)) }
    }

    /// What was picked so far. Always as high as a row of chips, so that the first pick doesn't move the page.
    private var chips: some View {
        let form = draft.form
        var all: [(MixDraft.Question, String)] = form.genres.map { (.genre, GenreNames.shown($0)) } + form.moods.map { (.feel, $0.shown) }
        if let years = form.years { all.append((.when, MixDraft.shown(years))) }
        if !form.seeds.isEmpty { all.append((.songs, form.seeds.count == 1 ? "1 song" : "\(form.seeds.count) songs")) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(all, id: \.1) { q, name in
                    Button { question = q } label: {
                        Text(name).stashFont(.bodyStrong).lineLimit(1).padding(.horizontal, 18).frame(minHeight: 44).background(Color(palette.text).opacity(0.12), in: Capsule())
                            .overlay { if q == question { Capsule().strokeBorder(Color(palette.text), lineWidth: 2) } }
                    }
                    .buttonStyle(Pressed())
                    .accessibilityHint("Goes back to this question")
                }
            }
        }
        .frame(minHeight: 60)
    }

    // MARK: Genre and feeling

    private var genres: some View {
        let known = shelves?.genres ?? [], own = known.prefix(6).map(\.name), menu = own.isEmpty ? GenreNames.menu.compactMap(\.genres.first).prefix(6).map { $0 } : own
        // One that was picked from all of them comes in first.
        let shown = (draft.form.genres.filter { !menu.contains($0) } + menu).prefix(6)
        return VStack(alignment: .leading, spacing: 0) {
            PaneTitle("Pick one or two") {
                Button { showsAll = true } label: { Label("All genres", systemImage: "chevron.right").labelStyle(Trailing()).stashFont(.bodyStrong).frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
            tiles(3) {
                ForEach(Array(shown), id: \.self) { genre in
                    let have = known.first { $0.name == genre }
                    PictureTile(isPicked: draft.form.genres.contains(genre), covers: have?.covers ?? []) { draft.toggle(genre: genre) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(GenreNames.shown(genre)).font(.custom("Inter-SemiBold", size: 15, relativeTo: .body)).lineLimit(2).minimumScaleFactor(0.8)
                            Text(have.map { $0.count == 1 ? "1 of yours" : "\($0.count) of yours" } ?? "None of yours")
                                .font(.custom("Inter-Regular", size: 11, relativeTo: .caption2)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private var feelings: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle("The mix leans this way") {}
            tiles(3) {
                ForEach(Mood.allCases) { mood in
                    PictureTile(isPicked: draft.form.moods.contains(mood), covers: shelves?.moods[mood].map { [$0] } ?? [], tint: mood.tint, aspect: 0.95) { draft.toggle(mood: mood) } label: {
                        VStack(alignment: .leading) {
                            Image(systemName: mood.emblem).font(.system(size: 21, weight: .medium))
                            Spacer(minLength: 0)
                            Text(mood.shown).stashFont(.bodyStrong).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                }
            }
        }
    }

    // MARK: The bottom

    /// Skip while nothing is picked. Then the button that goes on, with how many of the listener's songs fit; on the last question it makes the mix.
    @ViewBuilder private var bottom: some View {
        let ground = Color(palette.background), isValid = draft.form.isValid
        Group {
            if !isValid, let next = question.next {
                Button { question = next } label: {
                    Text("Skip").stashFont(.title).padding(.horizontal, 48).frame(minHeight: 60).background(Color(palette.text).opacity(0.10), in: Capsule())
                }
            } else if !isValid { Text("Pick anything on the way to make a mix").stashFont(.body).foregroundStyle(Color(palette.textTertiary)).frame(minHeight: 64) } else {
                Button { if let next = question.next { question = next } else { save() } } label: {
                    HStack(spacing: 14) {
                        let covers = fitting
                        if !covers.isEmpty {
                            HStack(spacing: -18) {
                                ForEach(covers) { SongCover(track: $0, side: 40, corner: 10).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(palette.text), lineWidth: 2) } }
                            }
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(question.next.map { "Next: \($0.name)" } ?? (mix == nil ? "Make the mix" : "Save the mix")).font(.custom("SpaceGrotesk-Bold", size: 20, relativeTo: .title3))
                            Text(counted).stashFont(.body).opacity(0.7)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.right").font(.system(size: 18, weight: .semibold)).padding(.trailing, 8)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 66)
                    .foregroundStyle(ground)
                    .background(Color(palette.text), in: RoundedRectangle(cornerRadius: 33))
                }
                .disabled(isSaving)
            }
        }
        .buttonStyle(Pressed())
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var fitting: [Track] {
        guard let ids = fit?.songs.prefix(30), !ids.isEmpty else { return [] }
        let wanted = Set(ids), songs = Dictionary(library.songs.filter { wanted.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { songs[$0] }.filter { $0.art != nil }.unique(3)
    }

    private var counted: String {
        guard let fit else { return "Counting your songs…" }
        let count = fit.songs.count
        if count == 0 { return shelves?.isEmpty != false ? "Its songs are found when you make it" : "None of yours fit yet, so it finds new ones" }
        return switch fit.way {
        case .both: "\(count) of your songs are both"
        case .turns: "\(count) of yours fit, taking turns"
        case .plain: count == 1 ? "1 of your songs fits" : "\(count) of your songs fit"
        }
    }
}

private extension [Track] {
    /// The first [count] that don't share a cover.
    func unique(_ count: Int) -> [Track] {
        var seen = Set<String>()
        return Array(filter { seen.insert($0.art ?? "").inserted }.prefix(count))
    }
}

// MARK: Tiles

private func tiles<Tiles: View>(_ columns: Int, @ViewBuilder _ content: () -> Tiles) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10, content: content)
}

private struct PaneTitle<Action: View>: View {
    let title: String
    let action: Action
    @Environment(\.palette) private var palette

    init(_ title: String, @ViewBuilder action: () -> Action) { self.title = title; self.action = action() }

    var body: some View {
        HStack {
            Text(title).stashFont(.titleSmall).foregroundStyle(Color(palette.textSecondary))
            Spacer(minLength: 8)
            action
        }
        .frame(minHeight: 44)
        .padding(.bottom, 4)
    }
}

/// The picture after the words.
private struct Trailing: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.font(.system(size: 13, weight: .medium))
        }
    }
}

/// The colour of a tile without a cover of the listener's: light at the top and dark at the bottom, so that the words read (Android's TilePalette).
private struct Tint {
    let hue: Double
    var strength = 0.55
    var colours: [Color] { [Color(hue: hue / 360, saturation: strength, brightness: 0.62), Color(hue: hue / 360, saturation: strength == 0 ? 0 : min(strength + 0.1, 1), brightness: 0.2)] }
    static let decades = [1960: Tint(hue: 100), 1970: Tint(hue: 45), 1980: Tint(hue: 14), 1990: Tint(hue: 200), 2000: Tint(hue: 165), 2010: Tint(hue: 0, strength: 0), 2020: Tint(hue: 28)]
}

private extension Mood {
    var tint: Tint {
        switch self {
        case .chill: Tint(hue: 205)
        case .energetic: Tint(hue: 38)
        case .focus: Tint(hue: 150)
        case .party: Tint(hue: 6)
        case .melancholy: Tint(hue: 185, strength: 0.4)
        case .romantic: Tint(hue: 352, strength: 0.5)
        }
    }
    /// Android's MoodEmblems, in Apple's symbols.
    var emblem: String {
        switch self {
        case .chill: "moon"
        case .energetic: "bolt"
        case .focus: "viewfinder"
        case .party: "party.popper"
        case .melancholy: "cloud.drizzle"
        case .romantic: "heart"
        }
    }
}

/// An answer: covers of the listener's own songs, or a colour, with a ring and a tick once it is picked.
private struct PictureTile<Words: View>: View {
    let isPicked: Bool
    var covers: [Track] = []
    var tint: Tint?
    var aspect: CGFloat = 1
    let action: () -> Void
    @ViewBuilder let label: Words
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        Button(action: action) {
            Color.clear.aspectRatio(aspect, contentMode: .fit)
                .overlay {
                    if !covers.isEmpty {
                        HStack(spacing: 0) { ForEach(covers) { track in Color.clear.overlay { SongCover(track: track, side: 150, corner: 0) }.clipped() } }
                    } else if let tint { LinearGradient(colors: tint.colours, startPoint: .top, endPoint: .bottom) } else {
                        LinearGradient(colors: [album.accent, album.accent], startPoint: .topLeading, endPoint: .bottomTrailing).overlay { LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                    }
                }
                .overlay { if !covers.isEmpty || tint == nil { LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.82)], startPoint: .top, endPoint: .bottom) } }
                .overlay { label.foregroundStyle(.white).multilineTextAlignment(.leading).padding(11).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading) }
                .overlay(alignment: .topTrailing) { if isPicked { Tick().padding(8) } }
                .clipShape(shape)
                .overlay { shape.strokeBorder(isPicked ? Color(palette.text) : .white.opacity(0.08), lineWidth: isPicked ? 3 : 1) }
                .contentShape(shape)
        }
        .buttonStyle(Pressed())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }
}

private struct Tick: View {
    var body: some View {
        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.black).frame(width: 26, height: 26).background(.white, in: Circle()).accessibilityHidden(true)
    }
}

/// Every genre on the menu, by family.
private struct AllGenres: View {
    @Binding var draft: MixDraft
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("All genres").stashFont(.title).accessibilityAddTraits(.isHeader)
                    Text("Pick one or two. A third takes the place of the first.").stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary))
                    ForEach(GenreNames.menu) { family in
                        Text(family.name).stashFont(.label).foregroundStyle(Color(palette.textSecondary)).padding(.top, 14).accessibilityAddTraits(.isHeader)
                        Flow { ForEach(family.genres, id: \.self) { chip($0) } }
                    }
                }
                .padding(.top, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { dismiss() } label: { Text("Done").stashFont(.bodyStrong).foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 52).background(album.accent, in: Capsule()) }
                .buttonStyle(Pressed())
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.surface))
    }

    private func chip(_ genre: String) -> some View {
        let lit = draft.form.genres.contains(genre)
        return Button { draft.toggle(genre: genre) } label: {
            Text(GenreNames.shown(genre)).stashFont(.label).foregroundStyle(lit ? album.ink : Color(palette.textTertiary)).padding(.horizontal, 14).frame(minHeight: 40)
                .background(lit ? album.ink.opacity(0.14) : .clear, in: Capsule())
                .overlay { Capsule().strokeBorder(lit ? album.ink.opacity(0.4) : Color(palette.glassBorderBright)) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

/// Chips one after another, on as many rows as they need.
private struct Flow: Layout {
    private static let gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, in: proposal.width ?? .infinity).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, at) in zip(subviews, place(subviews, in: bounds.width).at) { view.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: .unspecified) }
    }

    private func place(_ views: Subviews, in width: CGFloat) -> (at: [CGPoint], size: CGSize) {
        var at: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, row) = (0, y + row + Self.gap, 0) }
            at.append(CGPoint(x: x, y: y))
            x += size.width + Self.gap
            row = max(row, size.height)
            widest = max(widest, x - Self.gap)
        }
        return (at, CGSize(width: widest, height: y + row))
    }
}

// MARK: When

/// Any time, a decade, more of them, or the exact years on a slider.
private struct YearsPane: View {
    @Binding var draft: MixDraft
    let covers: [Int: Track]
    @State private var isExact = false

    var body: some View {
        let years = draft.form.years
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(years.map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" } ?? "A second decade stretches to it") {
                Button { isExact.toggle() } label: { Text(isExact ? "Done" : "Exact years").stashFont(.bodyStrong).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.plain)
            }
            tiles(4) {
                PictureTile(isPicked: years == nil, covers: Array(MixDraft.decades.compactMap { covers[$0] }.prefix(2))) { draft.set(years: nil) } label: {
                    Text("Any time").stashFont(.bodyStrong).lineLimit(2)
                }
                ForEach(MixDraft.decades, id: \.self) { decade in
                    PictureTile(isPicked: draft.has(decade: decade), covers: covers[decade].map { [$0] } ?? [], tint: Tint.decades[decade]) { draft.tap(decade: decade) } label: {
                        Text(MixDraft.shown(decade...decade + 9)).font(.custom("SpaceGrotesk-Bold", size: 20, relativeTo: .title3)).lineLimit(1)
                    }
                    .accessibilityLabel("\(decade)s")
                }
            }
            if isExact { YearsSlider(years: Binding { years ?? MixDraft.years } set: { draft.set(years: $0) }).padding(.top, 16) }
        }
    }
}

/// Two thumbs on one line: from which year to which.
private struct YearsSlider: View {
    @Binding var years: ClosedRange<Int>
    /// Which thumb the finger has: the first, or the second.
    @State private var isFirst: Bool?
    @Environment(\.palette) private var palette
    private static let thumb: CGFloat = 26

    var body: some View {
        let all = MixDraft.years, ink = Color(palette.text)
        VStack(spacing: 4) {
            GeometryReader { space in
                let step = (space.size.width - Self.thumb) / CGFloat(all.count - 1)
                let from = CGFloat(max(years.lowerBound, all.lowerBound) - all.lowerBound) * step, to = CGFloat(min(years.upperBound, all.upperBound) - all.lowerBound) * step
                ZStack(alignment: .leading) {
                    Capsule().fill(ink.opacity(0.2)).frame(height: 4).padding(.horizontal, Self.thumb / 2)
                    Capsule().fill(ink).frame(width: max(to - from, 0), height: 4).offset(x: from + Self.thumb / 2)
                    thumb("From", years.lowerBound, at: from) { year in years = min(max(year, all.lowerBound), years.upperBound)...years.upperBound }
                    thumb("To", years.upperBound, at: to) { year in years = years.lowerBound...max(min(year, all.upperBound), years.lowerBound) }
                }
                .frame(height: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let x = drag.location.x - Self.thumb / 2, year = min(max(all.lowerBound + Int((x / step).rounded()), all.lowerBound), all.upperBound)
                    // The nearer one. Where both are in one place, the side the finger is on says which.
                    let first = isFirst ?? (abs(x - from) == abs(x - to) ? x < from : abs(x - from) < abs(x - to))
                    isFirst = first
                    years = first ? min(year, years.upperBound)...years.upperBound : years.lowerBound...max(year, years.lowerBound)
                }.onEnded { _ in isFirst = nil })
            }
            .frame(height: 44)
            HStack {
                Text(verbatim: "\(all.lowerBound)")
                Spacer()
                Text(verbatim: "\(all.upperBound)")
            }
            .stashFont(.label).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
        }
    }

    private func thumb(_ name: String, _ year: Int, at x: CGFloat, set: @escaping (Int) -> Void) -> some View {
        Circle().fill(Color(palette.text)).frame(width: Self.thumb, height: Self.thumb).offset(x: x)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(String(year))
            .accessibilityAdjustableAction { set(year + ($0 == .increment ? 1 : -1)) }
    }
}

// MARK: Songs

/// Up to five of the listener's own songs for the mix to sound like, and how much of it is new.
private struct SongsPane: View {
    enum Shelf: String, CaseIterable, Identifiable {
        case mostPlayed = "Most played", recent = "Recent", liked = "Liked"
        var id: Self { self }
    }

    @Binding var draft: MixDraft
    @Environment(Library.self) private var library
    @Environment(SyncModel.self) private var sync
    @Environment(\.palette) private var palette
    @State private var shelf = Shelf.mostPlayed
    @State private var query = ""
    /// Nil until the first search has ended.
    @State private var found: [Track]?
    private static let shares = [("Mostly yours", 0.25), ("Half and half", 0.5), ("Mostly new", 0.85)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            search.padding(.top, 8)
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                shelves
                let songs = offered
                if songs.isEmpty { nothing("Nothing here yet.") } else { cards(songs) }
            } else if let found { if found.isEmpty { nothing("None of your songs match") } else { cards(found) } } else { Color.clear.frame(height: 140) }
            if !draft.form.seeds.isEmpty { picked }
            PaneTitle("Yours or new") {}.padding(.top, 12)
            share
        }
        .task(id: query) {
            let words = query.trimmingCharacters(in: .whitespaces), songs = library.songs
            guard words.count >= 2 else { found = nil; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let matching = await Task.detached { Array(songs.matching(words).prefix(20)) }.value
            if !Task.isCancelled { found = matching }
        }
    }

    private var offered: [Track] {
        let songs: [Track] = switch shelf {
        case .mostPlayed: Array(library.songs.filter { $0.playCount > 0 }.sorted { ($0.playCount, $0.id) > ($1.playCount, $1.id) }.prefix(9))
        case .recent: library.lastPlayed(9)
        case .liked: Array(library.songs.liked(and: sync.serviceLikes).prefix(9))
        }
        return songs.filter { !$0.title.isEmpty && !$0.artist.isEmpty }
    }

    private var search: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Search your songs").foregroundStyle(Color(palette.textTertiary))).stashFont(.body).autocorrectionDisabled().submitLabel(.search)
                .accessibilityLabel("Search your songs")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }.foregroundStyle(Color(palette.textTertiary)).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .glassCard()
    }

    private var shelves: some View {
        HStack(spacing: 20) {
            ForEach(Shelf.allCases) { s in
                let lit = s == shelf
                Button { shelf = s } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.rawValue).font(.custom(lit ? "Inter-SemiBold" : "Inter-Regular", size: 16, relativeTo: .body)).foregroundStyle(Color(lit ? palette.text : palette.textTertiary))
                        Capsule().fill(lit ? Color(palette.text) : .clear).frame(width: 32, height: 2)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(lit ? .isSelected : [])
            }
        }
        .padding(.top, 8)
    }

    private func nothing(_ words: String) -> some View { Text(words).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).padding(.vertical, 12) }

    private func cards(_ songs: [Track]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(songs) { track in
                    let seed = MixForm.Seed(artist: track.artist, title: track.title), isPicked = draft.has(seed), canPick = isPicked || !draft.isFull
                    Button { draft.toggle(seed) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            SongCover(track: track, side: 108, corner: 12)
                                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(isPicked ? Color(palette.text) : Color(palette.glassBorder), lineWidth: isPicked ? 3 : 1) }
                                .overlay(alignment: .topTrailing) { if isPicked { Tick().padding(6) } }
                                .padding(.bottom, 5)
                            Text(track.title).stashFont(.label)
                            Text(track.artist).font(.custom("Inter-Regular", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary))
                        }
                        .lineLimit(1)
                        .frame(width: 108, alignment: .leading)
                    }
                    .buttonStyle(Pressed())
                    .disabled(!canPick)
                    .opacity(canPick ? 1 : 0.4)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                }
            }
        }
        .padding(.top, 12)
    }

    /// Every pick, wherever it was made, with a way to take it out.
    private var picked: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle("Picked") { Text("\(draft.form.seeds.count) of \(MixForm.mostSeeds)").stashFont(.titleSmall) }.padding(.top, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(draft.form.seeds, id: \.self) { seed in
                        HStack(spacing: 0) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(seed.title).stashFont(.bodyStrong)
                                Text(seed.artist).font(.custom("Inter-Regular", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary))
                            }
                            .lineLimit(1)
                            .frame(maxWidth: 180, alignment: .leading)
                            .fixedSize()
                            Button { draft.remove(seed) } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).frame(width: 44, height: 48).contentShape(Rectangle()) }
                                .buttonStyle(.plain).foregroundStyle(Color(palette.textSecondary)).accessibilityLabel("Remove \(seed.title) by \(seed.artist)")
                        }
                        .padding(.leading, 18)
                        .background(Color(palette.text).opacity(0.12), in: Capsule())
                    }
                }
            }
        }
    }

    private var share: some View {
        let ink = Color(palette.text), now = Self.shares.min { abs($0.1 - draft.form.new) < abs($1.1 - draft.form.new) }?.0
        return HStack(spacing: 0) {
            ForEach(Self.shares, id: \.0) { name, new in
                let lit = name == now
                Button { draft.form.new = new } label: {
                    Text(name).stashFont(.bodyStrong).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(lit ? Color(palette.background) : Color(palette.textSecondary))
                        .frame(maxWidth: .infinity, minHeight: 46).background(lit ? ink : .clear, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(lit ? .isSelected : [])
            }
        }
        .padding(4)
        .background(ink.opacity(0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(ink.opacity(0.08)) }
    }
}
