import StashKit
import SwiftUI

/// Which of a Google account's YouTube profiles to sync (Android's YouTubeProfileSheet). Below them: a Brand Account by its id, for when the
/// list can't be read.
struct ProfileSheet: View {
    /// Told the profile that was picked, nil for the account's own, and what it is called.
    let choose: (ProfileIdentity?, String) -> Void
    @Environment(Accounts.self) private var accounts
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [ServiceProfile]?
    @State private var hasFailed = false
    @State private var tries = 0
    @State private var isTyping = false
    @State private var typed = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Which profile has your music?").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                    Text("Your Google account's YouTube profiles. Stash syncs the one you pick.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                if let profiles { ForEach(profiles) { row($0) } } else if hasFailed { failed } else {
                    ProgressView().padding(24).frame(maxWidth: .infinity)
                }
                if isTyping { byID.padding(.top, 12) } else {
                    Button { isTyping = true } label: {
                        Text("Profile not listed? Enter its ID").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                }
            }
            .padding(.top, 28)
            .padding(.bottom, 20)
        }
        .buttonStyle(Pressed())
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
        .task(id: tries) {
            hasFailed = false
            profiles = await accounts.profiles(of: .youtubeMusic)
            hasFailed = profiles == nil
        }
    }

    private var failed: some View {
        HStack {
            Text("Couldn't load your profiles").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            Spacer(minLength: 8)
            Button("Retry") { tries += 1 }.stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal, 20)
    }

    private func row(_ profile: ServiceProfile) -> some View {
        let isInUse = profile.identity?.page == accounts.identity(.youtubeMusic)?.page
        return Button {
            choose(profile.identity, profile.name)
            dismiss()
        } label: {
            HStack(spacing: 14) {
                Group {
                    if let photo = profile.photo { RemoteCover(url: photo, corner: 20, size: 40) } else {
                        Image(systemName: "person.fill").font(.system(size: 17)).foregroundStyle(Color(palette.textSecondary))
                    }
                }
                .frame(width: 40, height: 40)
                .background(Color(palette.glass), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name).font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
                    if let handle = profile.handle { Text(handle).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if isInUse { Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(album.ink).accessibilityLabel("In use") }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isInUse ? [.isButton, .isSelected] : .isButton)
    }

    private var byID: some View {
        let identity = ProfileIdentity(typed: typed)
        return VStack(alignment: .leading, spacing: 10) {
            Text("On myaccount.google.com/brandaccounts, open the profile and copy the number from the address.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            TextField("", text: $typed, prompt: Text("Brand Account ID").foregroundStyle(Color(palette.textSecondary)))
                .stashFont(.body)
                .keyboardType(.numberPad)
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
                .accessibilityLabel("Brand Account ID")
            Button {
                choose(identity, "Brand Account")
                dismiss()
            } label: { Text("Use this profile").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minHeight: 44).contentShape(Rectangle()) }
                .disabled(identity == nil)
                .opacity(identity == nil ? 0.5 : 1)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 20)
    }
}
