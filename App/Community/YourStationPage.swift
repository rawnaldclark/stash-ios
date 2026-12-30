import StashKit
import SwiftUI

/// The listener's own station (Android's YourStationScreen): its name and line, its link, and going live.
struct YourStationPage: View {
    @Environment(OnAir.self) private var onAir
    @Environment(HomeLayout.self) private var layout
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Edit?
    @State private var text = ""
    @State private var isDeleting = false

    private enum Edit { case name, vibe }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 4) {
                    IconButton("chevron.left", "Back", size: 19) { dismiss() }
                    Text("Your station").stashFont(.title).accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                .padding(.leading, -8)
                if let station = onAir.mine { page(station) } else if onAir.knowsMine {
                    CommunityCard(icon: "dot.radiowaves.left.and.right", title: "You don't have a station yet", words: "Go live to start one. Anyone in Community can tune in.", action: "Go live", act: { onAir.goLive() })
                } else if onAir.hasMineFailed { CommunityCard.failed(retry: { Task { await onAir.loadMine() } }) } else {
                    ForEach(0..<3, id: \.self) { _ in PostSkeleton() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .clearsChrome()
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .task { await onAir.loadMine() }
        .onChange(of: layout.hasCommunity) { if !layout.hasCommunity { dismiss() } }
        .alert(editing == .vibe ? "What's playing tonight?" : "Rename your station", isPresented: Binding { editing != nil } set: { if !$0 { editing = nil } }, presenting: editing) { what in
            let most = what == .vibe ? 60 : 40
            TextField(what == .vibe ? "What's playing tonight?" : "Station name", text: Binding { text } set: { text = String($0.prefix(most)) }).textInputAutocapitalization(.sentences)
            Button("Cancel", role: .cancel) {}
            Button("Save") { save(what) }
        }
        .alert("Delete this station?", isPresented: $isDeleting) {
            Button("Delete", role: .destructive) { Task { if await onAir.deleteMine() { dismiss() } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(onAir.isMineOn ? "Your session ends for everyone listening. The station's votes and followers go with it. This can't be undone." : "Its votes and followers go with it. This can't be undone.")
        }
    }

    private func save(_ what: Edit) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let station = onAir.mine else { return }
        if what == .vibe, words != station.vibe ?? "" { onAir.change(StationEdit(vibe: words)) }
        if what == .name, !words.isEmpty, words != station.name { onAir.change(StationEdit(name: words)) }
    }

    @ViewBuilder private func page(_ station: Station) -> some View {
        if station.isRemoved { notice("Taken down by a moderator. It will be deleted within a day.") } else if station.isHidden { notice("Hidden by votes: only you see it.") }
        card(station).disabled(onAir.isSaving)
        Button { (text, editing) = (station.vibe ?? "", .vibe) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What's playing tonight?").stashFont(.label).foregroundStyle(Color(palette.textSecondary))
                    Text(verbatim: station.vibe.map { "“\($0)”" } ?? "Add a line about what you play").font(.custom("Inter-Regular", size: 16, relativeTo: .body))
                        .foregroundStyle(Color(station.vibe == nil ? palette.textSecondary : palette.text)).lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text("Edit").stashFont(.bodyStrong).foregroundStyle(album.ink)
            }
            .padding(.horizontal, 16).padding(.vertical, 14).glassCard().contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .disabled(onAir.isSaving)
        requests
        goLive(station)
        // Being on the air is what keeps it.
        if !onAir.isMineOn, let day = station.leavesWords() {
            Text(verbatim: "Go live by \(day) or this station and its votes are deleted.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.horizontal, 4)
        }
        Button { isDeleting = true } label: {
            Text("Delete station").stashFont(.bodyStrong).foregroundStyle(Color(Palette.error)).frame(maxWidth: .infinity, minHeight: 48).overlay { Capsule().strokeBorder(Color(Palette.error).opacity(0.45)) }.contentShape(Capsule())
        }
        .buttonStyle(Pressed())
        .disabled(onAir.isSaving)
    }

    private func notice(_ words: LocalizedStringKey) -> some View {
        Text(words).stashFont(.body).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color(Palette.error).opacity(0.12), in: RoundedRectangle(cornerRadius: 16)).overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(Palette.error).opacity(0.35)) }
    }

    private func card(_ station: Station) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                StationFace(station: station, side: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: station.name).stashFont(.titleSmall).lineLimit(2)
                    Text(verbatim: "\(counted(station.followers, "follower", "followers")) · ▲ \(station.up) ▼ \(station.down)").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
                        .accessibilityLabel("\(counted(station.followers, "follower", "followers")), \(station.up) up, \(station.down) down")
                }
                Spacer(minLength: 0)
                Button { (text, editing) = (station.name, .name) } label: {
                    Text("Rename").font(.custom("Inter-SemiBold", size: 13, relativeTo: .body)).padding(.horizontal, 12).frame(minHeight: 34).overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.16)) }.frame(minHeight: 44)
                }
                .buttonStyle(Pressed())
            }
            HStack(spacing: 10) {
                Image(systemName: "link").font(.system(size: 14)).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
                Text(verbatim: station.link.replacingOccurrences(of: "https://", with: "")).stashFont(.body).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                ShareLink(item: "Tune in to \(station.name) on Stash: \(station.link)") { Text("Share").stashFont(.bodyStrong).foregroundStyle(album.ink).padding(.horizontal, 12).frame(minHeight: 44) }.buttonStyle(Pressed())
            }
            .padding(.leading, 12)
            .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(16)
        .glassCard()
    }

    private var requests: some View {
        @Bindable var sessions = sessions
        return Toggle(isOn: $sessions.takesAll) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto-accept requests").stashFont(.bodyStrong)
                Text("Songs listeners ask for go straight into your queue, in every session.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
        }
        .tint(album.accent).padding(.horizontal, 16).padding(.vertical, 12).glassCard()
    }

    private func goLive(_ station: Station) -> some View {
        Button { onAir.goLive() } label: {
            HStack(spacing: 8) {
                if onAir.isGoing { ProgressView().tint(album.onAccent) } else {
                    LiveDot(side: 9)
                    Text(onAir.isMineOn ? "On the air" : "Go live now").font(.custom("Inter-SemiBold", size: 15, relativeTo: .body))
                }
            }
            .foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 52).background(album.accent.opacity(station.isRemoved ? 0.4 : 1), in: Capsule())
        }
        .buttonStyle(Pressed())
        .disabled(onAir.isSaving || onAir.isGoing || station.isRemoved)
    }
}
