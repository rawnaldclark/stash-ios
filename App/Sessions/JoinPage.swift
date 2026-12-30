import StashKit
import SwiftUI

/// Someone else's session, before the listener goes in (Android's JoinSessionScreen).
struct JoinPage: View {
    let invite: Sessions.Invite
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var look: RoomSite.Look?
    @State private var name = ""
    @State private var isJoining = false
    /// Goes up to look again.
    @State private var tries = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack { IconButton("chevron.left", "Back", size: 19) { dismiss() }; Spacer() }.padding(.horizontal, 4).padding(.vertical, 8)
            ScrollView {
                Group {
                    switch look {
                    case nil: ProgressView().frame(maxWidth: .infinity, minHeight: 320)
                    case .found(let room) where room.isFull && !isHere: problem("person.3.fill", "This session is full", room.station == nil ? "A private session holds 10 people. Try again when someone leaves." : "Try again when someone leaves.", "Close") { dismiss() }
                    case .found(let room): ready(room)
                    case .over: problem("magnifyingglass", "No session with that code", "Check the code with your friend. The session may also have ended.", "Close") { dismiss() }
                    case .busy: problem("hourglass", "Too many tries", "Wait a minute, then try again.", "Try again") { again() }
                    case .away: problem("icloud.slash", "Couldn't reach the session", "Check your connection and try again.", "Try again") { again() }
                    }
                }
                .padding(.horizontal, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.background).ignoresSafeArea())
        .onAppear { name = sessions.name }
        .task(id: tries) { look = await sessions.site.look(at: invite.code) }
    }

    /// Not while it goes in: the room is there a moment before the player opens.
    private var isHere: Bool { !isJoining && sessions.now?.code == invite.code }

    @ViewBuilder private func ready(_ room: RoomSite.Preview) -> some View {
        let quiet = Color(palette.textSecondary), host = room.host ?? "a friend"
        VStack(spacing: 0) {
            Text(verbatim: RoomPerson.initials(room.host)).font(.custom("Inter-SemiBold", fixedSize: 32)).foregroundStyle(album.onAccent)
                .frame(width: 84, height: 84).background(album.accent, in: Circle()).overlay { Circle().strokeBorder(RoomInk.crown, lineWidth: 3) }.accessibilityHidden(true)
            Text(verbatim: isHere ? "You're in \(host)'s session" : "Join \(host)'s session").font(.custom("SpaceGrotesk-Medium", size: 24, relativeTo: .title)).padding(.top, 20).accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                Circle().fill(Color(Palette.success)).frame(width: 8, height: 8)
                Text(verbatim: "\(room.members) listening now").stashFont(.body).foregroundStyle(quiet)
            }
            .padding(.top, 6)
            if let song = room.song {
                HStack(spacing: 12) {
                    RemoteCover(url: song.picture, corner: 10, size: 48).frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("NOW PLAYING").font(.custom("Inter-SemiBold", size: 10, relativeTo: .caption2)).kerning(1).foregroundStyle(quiet)
                        Text(verbatim: song.title).font(.custom("Inter-Regular", size: 16, relativeTo: .body))
                        Text(verbatim: song.artist).stashFont(.bodySmall).foregroundStyle(quiet)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(12).glassCard().padding(.top, 24)
                .accessibilityElement(children: .combine)
            }
            if !isHere {
                TextField("Show my name as", text: $name).stashFont(.body).textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.go).onSubmit(join).disabled(isJoining)
                    .padding(.horizontal, 14).frame(minHeight: 52).background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
                    .onChange(of: name) { if name.count > 40 { name = String(name.prefix(40)) } }
                    .padding(.top, 24)
            }
            Button(action: join) {
                HStack(spacing: 10) {
                    if isJoining { ProgressView().tint(album.onAccent) }
                    Text(isJoining ? "Joining…" : isHere ? "Open the session" : "Join").font(.custom("Inter-SemiBold", size: 15, relativeTo: .body))
                }
                .foregroundStyle(album.onAccent).frame(maxWidth: .infinity, minHeight: 52).background(album.accent.opacity(isJoining ? 0.6 : 1), in: Capsule())
            }
            .buttonStyle(Pressed())
            .disabled(isJoining)
            .padding(.top, isHere ? 24 : 16)
            if !isHere {
                Text(sessions.now?.isHost == true ? sessions.now?.isPrivate == true ? "You're hosting another session. Joining this one hands yours to someone else." : "You're on the air. Joining this one ends your session." : sessions.now != nil ? "You'll leave your current session." : "Your own queue is set aside and comes back when you leave.")
                    .stashFont(.bodySmall).foregroundStyle(quiet).padding(.top, 12)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 16).padding(.bottom, 32)
    }

    private func join() {
        guard !isJoining else { return }
        if isHere { return entered() }
        isJoining = true
        sessions.name = name
        Task {
            let isIn: Bool
            // A station lets in whoever has a key of Community's, and this page has said who sees the name.
            if case .found(let room) = look, let station = room.station {
                UserDefaults.standard.set(true, forKey: OnAir.named)
                isIn = await sessions.tuneIn(invite.code, station: station)
            } else { isIn = await sessions.join(invite.code) }
            if isIn { return entered() }
            isJoining = false
            again()
        }
    }
    private func entered() {
        sessions.wantsPlayer = true
        dismiss()
    }
    private func again() {
        look = nil
        tries += 1
    }

    private func problem(_ icon: String, _ title: LocalizedStringKey, _ body: LocalizedStringKey, _ button: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(Color(palette.textSecondary)).frame(width: 72, height: 72).background(Color(palette.glass), in: Circle()).accessibilityHidden(true)
            Text(title).stashFont(.title).accessibilityAddTraits(.isHeader)
            Text(body).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            Button(action: action) { Text(button).stashFont(.bodyStrong).padding(.horizontal, 24).frame(minHeight: 44).overlay { Capsule().strokeBorder(Color(palette.glassBorderBright)) }.contentShape(Capsule()) }.buttonStyle(Pressed()).padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.top, 64).padding(.bottom, 32)
    }
}
