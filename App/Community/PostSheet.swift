import StashKit
import SwiftUI

/// Posting to Community (Android's CommunityPicker and PostConfirmSheet): what it could be, when that isn't known yet, and then one look at what everyone will see before it goes.
struct PostSheet: View {
    @State var offer: CommunityModel.Offer
    @Environment(CommunityModel.self) private var community
    @Environment(Sharing.self) private var sharing
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CommunityDraft?
    @State private var room: CommunityRoom?
    @State private var name = ""
    /// The name wasn't known when the sheet opened: it has a field.
    @State private var asksName = false
    @State private var trouble: CommunityTrouble?
    @State private var isPosting = false

    var body: some View {
        Group { if case .pick = offer { PostPicker { offer = $0 } } else { ScrollView { confirm }.scrollBounceBehavior(.basedOnSize) } }
            .foregroundStyle(Color(palette.text))
            .background(Color(palette.surface).ignoresSafeArea())
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            // Its answer comes here, and it can't go twice.
            .interactiveDismissDisabled(isPosting)
            .task(id: offer.id) {
                if case .pick = offer { return }
                (name, asksName) = (sharing.name, sharing.name.isEmpty)
                do { draft = try await community.draft(offer) } catch { return trouble = error as? CommunityTrouble ?? .refused("unknown") }
                room = await community.room()
            }
    }

    private var confirm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Post to Community").stashFont(.title).accessibilityAddTraits(.isHeader).padding(.bottom, 4)
            if let draft {
                HStack(spacing: 12) {
                    PostCover(covers: draft.covers, side: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: draft.title).stashFont(.titleSmall)
                        Text(verbatim: draft.facts + (asksName ? "" : " · posting as \(name)")).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                    .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                if asksName {
                    TextField("Show my name as", text: $name).stashFont(.body).textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done)
                        .padding(.horizontal, 14).frame(minHeight: 48).background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorder)) }
                        .onChange(of: name) { if name.count > 40 { name = String(name.prefix(40)) } }
                }
                Text(verbatim: draft.promise).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
                if let room {
                    if room.isBlocked { said(CommunityTrouble.refused("blocked").text) } else {
                        Text(verbatim: "\(room.leftToday) of 3 posts left today · \(room.free) of 20 spots free").stashFont(.bodySmall).foregroundStyle(album.ink)
                    }
                }
                if let trouble { said(trouble == .refused("bad_request") ? "Add the name to show on your post." : trouble.text) }
                if trouble == .refused("live_limit") { quiet("See my posts") { dismiss(); community.wanted = .all(.yours) } }
                Button(action: post) {
                    Text(isPosting ? "Posting…" : "Post").stashFont(.bodyStrong).foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 48).background(album.accent, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(Pressed())
                .disabled(isPosting || room?.isBlocked == true)
                .padding(.top, 4)
                quiet("Cancel") { dismiss() }.frame(maxWidth: .infinity).disabled(isPosting)
            } else if let trouble {
                Text(trouble.text).stashFont(.body)
                quiet("OK") { dismiss() }.frame(maxWidth: .infinity, alignment: .trailing)
            } else { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 24)
    }

    private func said(_ words: String) -> some View { Text(verbatim: words).stashFont(.body).foregroundStyle(Color(Palette.error)) }
    private func quiet(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View { Button(title, action: action).stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44) }

    private func post() {
        guard let draft, !isPosting else { return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return trouble = .refused("bad_request") }
        (isPosting, trouble) = (true, nil)
        sharing.name = name
        Task {
            trouble = await community.post(draft, as: name)
            isPosting = false
            if trouble == nil { dismiss() }
        }
    }
}

/// The listener's playlists and mixes, then what they played last.
private struct PostPicker: View {
    let pick: (CommunityModel.Offer) -> Void
    @Environment(SyncModel.self) private var sync
    @Environment(Mixes.self) private var mixes
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette

    private struct Row: Identifiable { let offer: CommunityModel.Offer, title, line: String, picture: String?, track: Track?; var id: String { offer.id } }

    var body: some View {
        let playlists = sync.shown.filter { ($0.kind == .playlist || $0.kind == .mix) && $0.count > 0 }.map { list in
            Row(offer: .list(.playlist(list.id), list.name, isMix: list.kind == .mix), title: list.name, line: "\(list.kind == .mix ? "Mix" : "Playlist") · \(counted(list.count, "song", "songs"))", picture: list.artURL, track: nil)
        }
        let made = mixes.all.filter { !$0.songs.isEmpty }.map { mix in
            Row(offer: .list(.mix(mix.id), mix.name, isMix: true), title: mix.name, line: "Mix · \(counted(mix.songs.count, "song", "songs"))", picture: nil, track: mixes.cover(of: mix))
        }
        let lists = (playlists + made).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let songs = library.lastPlayed(20).map { Row(offer: .song($0), title: $0.title, line: "Song · \($0.artist)", picture: nil, track: $0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What are you digging?").stashFont(.title).accessibilityAddTraits(.isHeader)
                    Text("Your playlists and mixes, then recent songs").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
                ForEach(lists + songs) { row in
                    Button { pick(row.offer) } label: {
                        HStack(spacing: 12) {
                            if let track = row.track { SongCover(track: track, side: 44, corner: 6) } else { RemoteCover(url: row.picture, corner: 6, size: 44).frame(width: 44, height: 44) }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: row.title).stashFont(.body)
                                Text(verbatim: row.line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(Pressed())
                }
                if lists.isEmpty, songs.isEmpty { Text("Nothing to post yet. Play a song or make a playlist first.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(20) }
            }
            .padding(.bottom, 24)
        }
    }
}

/// A row of a song's menu, while Community is on.
struct PostButton: View {
    let track: () -> Track?
    @Environment(CommunityModel.self) private var community
    @Environment(HomeLayout.self) private var layout

    var body: some View { if layout.hasCommunity { Button("Post to Community", systemImage: PlayerAction.post.icon) { if let track = track() { community.offering = .song(track) } } } }
}
