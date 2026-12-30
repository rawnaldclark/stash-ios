import StashKit
import SwiftUI

/// Settings › Library & Storage › Listening history: pause it, or clear some days or all of it (Android's ListeningHistorySheet). Each clearing is asked about with
/// how many plays go.
struct HistorySheet: View {
    @Environment(Listening.self) private var listening
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    /// Nil until they have been read.
    @State private var counts: [Day: DayCount]?
    @State private var picksDays = UserDefaults.standard.string(forKey: "ask") == "days"
    @State private var asked: Asked?
    @State private var asks = false

    /// What a clearing is about: these days, or everything with nil.
    struct Asked: Equatable {
        var days: ClosedRange<Day>?
        let plays: Int

        var title: String {
            guard let days else { return "Clear your whole listening history?" }
            return "Clear \(HeardWords.longDate(days.lowerBound))\(days.count == 1 ? "" : " – \(HeardWords.longDate(days.upperBound))")?"
        }

        var message: String {
            guard plays > 0 else { return "There are no listens on those days. \(Listening.kept)" }
            return "\(HeardWords.count(plays, "play")) \(plays == 1 ? "leaves" : "leave") this phone's history, and play counts are worked out again without them. \(Listening.kept)"
        }
    }

    var body: some View {
        @Bindable var listening = listening
        let all = (counts ?? [:]).values.reduce(0) { $0 + $1.plays }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Listening history").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                Text(all == 0 ? "What this phone remembers about the songs you play." : "This phone remembers \(HeardWords.count(all, "play"))\(counts?.keys.min().map { " since \(HeardWords.longDate($0))" } ?? "").")
                    .stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 4)
                SettingsToggleRow("Pause history", "While paused, nothing you play is saved, and nothing is sent to Last.fm or ListenBrainz.", $listening.isPaused).glassCard().padding(.top, 16)
                SettingsLabel("Clear")
                VStack(spacing: 0) {
                    row("calendar", "Clear a date range", "Pick the first and last day", Color(palette.text)) { picksDays = true }
                    SettingsLine()
                    row("trash", "Clear everything", all == 0 ? "Nothing to clear" : HeardWords.count(all, "play"), Color(Palette.error)) { ask(nil) }
                }
                .disabled(all == 0)
                .opacity(all == 0 ? 0.4 : 1)
                .glassCard()
                Text("Clearing removes listens from this phone only. \(Listening.kept)").stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).padding(.horizontal, 4).padding(.top, 10)
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 28)
        }
        .overlay(alignment: .bottom) { if let message = listening.library.message { Notice(message: message) { listening.library.message = nil } } }
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.height(520), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
        .task(id: listening.changes) { if let read = await listening.dayCounts() { counts = Dictionary(read.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a }) } }
        .sheet(isPresented: $picksDays) {
            // Not before they have been read: the calendar begins at the first play.
            if let counts {
                DaysPicker(counts: counts, today: listening.today) { days in
                    picksDays = false
                    // The question comes once the calendar has gone: iOS shows no two at once.
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        ask(days)
                    }
                }
                .followsAlbum(of: player).stashTheme()
            }
        }
        .alert(asked?.title ?? "", isPresented: $asks, presenting: asked) { asked in
            Button("Cancel", role: .cancel) {}
            if asked.plays > 0 { Button("Clear", role: .destructive) { Task { await listening.clear(asked.days) } } }
        } message: { Text($0.message) }
    }

    private func ask(_ days: ClosedRange<Day>?) {
        asked = Asked(days: days, plays: (counts ?? [:]).values.reduce(0) { $0 + (days?.contains($1.day) != false ? $1.plays : 0) })
        asks = true
    }

    private func row(_ icon: String, _ title: String, _ note: String, _ ink: Color, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 17)).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).stashFont(.body)
                    Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
