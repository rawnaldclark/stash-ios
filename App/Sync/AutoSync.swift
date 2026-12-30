import BackgroundTasks
import Network
import StashKit
import SwiftUI

/// Asks iOS to wake Stash for a sync. iOS picks the moment, often while the phone charges, and may skip one: opening the app makes
/// up for it (`SyncModel.catchUp`).
@MainActor
enum AutoSync {
    static let id = name(in: Bundle.main.infoDictionary ?? [:])

    /// Must happen before the app has finished launching.
    /// [last]: what else the time is good for.
    static func register(_ sync: SyncModel, _ downloads: Downloads, last: @escaping @MainActor () async -> Void) {
        let isPermitted = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
            MainActor.assumeIsolated {
                Journal.shared.note("sync", "iOS woke Stash for it")
                let work = Task {
                    await Self.use(sync, downloads)
                    if !Task.isCancelled { await last() }
                    task.setTaskCompleted(success: !Task.isCancelled)
                }
                task.expirationHandler = {
                    Task { @MainActor in
                        Journal.shared.note("sync", "iOS took its time back")
                        sync.cutOff()
                        downloads.suspend()
                        work.cancel()
                    }
                }
            }
        }
        if !isPermitted { Journal.shared.note("sync", "iOS won't wake Stash for it: \(id) isn't permitted") }
    }

    /// What Stash does with the time iOS gives it. When that is taken back, this ends at once.
    static func use(_ sync: SyncModel, _ downloads: Downloads, isOnScreen: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }) async {
        sync.openAgain()
        sync.plan()
        await sync.catchUp()
        await sync.finish()
        // Whatever iOS's time allows; the rest waits for the next time.
        if !Task.isCancelled { await downloads.finish() }
        guard Task.isCancelled else { return }
        // A sync that was cut off starts the downloads too: too late now. For a listener who has opened Stash meanwhile they go on.
        if isOnScreen() { downloads.start() } else { downloads.suspend() }
    }

    /// The task's name as this copy of Stash permits it. AltStore and SideStore put their own app id in it when they install Stash, and iOS
    /// refuses any other.
    static func name(in info: [String: Any]) -> String { (info["BGTaskSchedulerPermittedIdentifiers"] as? [String])?.first ?? "app.stashfm.ios.sync" }

    static func plan(_ schedule: SyncSchedule) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        guard let next = schedule.next(after: Date()) else { return }
        let request = BGProcessingTaskRequest(identifier: id)
        request.earliestBeginDate = next
        request.requiresNetworkConnectivity = true
        // Fails in the simulator and when the owner has turned background refresh off: opening the app still catches up.
        do { try BGTaskScheduler.shared.submit(request) } catch {
            Journal.shared.note("sync", "iOS won't wake Stash for it: \((error as NSError).domain) \((error as NSError).code)")
        }
    }

    /// Whether the phone is on a network that doesn't cost by the megabyte.
    nonisolated static func isOnWifi() async -> Bool {
        let monitor = NWPathMonitor()
        for await path in monitor { return path.status == .satisfied && !path.isExpensive }
        return false
    }
}

extension SyncSchedule {
    private static let letters = ["M", "T", "W", "T", "F", "S", "S"]
    static let names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    static func letter(_ day: Int) -> String { letters[day] }

    var time: String { date.formatted(date: .omitted, time: .shortened) }
    var date: Date {
        get { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() }
        set {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            hour = parts.hour ?? 6
            minute = parts.minute ?? 0
        }
    }

    var daysLine: String {
        switch days {
        case Self.daily: "daily"
        case Self.weekdays: "weekdays"
        case Self.weekends: "weekends"
        default: (0..<7).filter(includes).map { String(Self.names[$0].prefix(3)) }.joined(separator: ", ")
        }
    }

    /// The row on the Sync tab.
    var summary: String {
        if !isOn { return "Off" }
        if days == 0 { return "No day picked" }
        return wifiOnly ? "At \(time) · Wi-Fi" : "At \(time)"
    }
}

/// When Auto-sync runs, as a sentence whose words change on a tap (Android's ScheduleCard).
struct ScheduleSheet: View {
    @Environment(SyncModel.self) private var sync
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var showsDays = false
    @State private var showsTime = false

    var body: some View {
        @Bindable var sync = sync
        let s = sync.schedule
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: $sync.schedule.isOn) { Text("Auto-sync").font(.custom("Inter-Regular", size: 16, relativeTo: .body)) }.tint(album.accent)
                VStack(alignment: .leading, spacing: 12) {
                    if s.days == 0 {
                        Button { showsDays = true } label: {
                            Text("Not scheduled: pick at least one day").stashFont(.body).foregroundStyle(Color(Palette.error)).frame(minHeight: 44)
                        }
                    } else { sentence(s) }
                    if showsDays || s.days == 0 { days(s) }
                    if showsTime {
                        DatePicker("Sync time", selection: $sync.schedule.date, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(!s.isOn)
                .opacity(s.isOn ? 1 : 0.5)
                Text("iOS decides the exact moment, often while the phone is charging. If a sync is missed, it runs when you open Stash.")
                    .stashFont(.bodySmall)
                    .foregroundStyle(Color(palette.textSecondary))
            }
            .padding(20)
            .padding(.top, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }

    private func sentence(_ s: SyncSchedule) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { words(s) }
            VStack(alignment: .leading, spacing: 4) { words(s) }
        }
        .stashFont(.body)
    }

    @ViewBuilder private func words(_ s: SyncSchedule) -> some View {
        HStack(spacing: 6) {
            Text("Sync")
            chip(s.daysLine, lit: showsDays) { showsDays.toggle() }
        }
        HStack(spacing: 6) {
            Text("at")
            chip(s.time, lit: showsTime) { showsTime.toggle() }
        }
        HStack(spacing: 6) {
            Text("on")
            chip(s.wifiOnly ? "Wi-Fi only" : "any network", lit: false) { sync.schedule.wifiOnly.toggle() }
        }
    }

    private func chip(_ text: String, lit: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .stashFont(.bodyStrong)
                .lineLimit(1)
                .foregroundStyle(album.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(album.accent.opacity(lit ? 0.28 : 0.16), in: Capsule())
                .overlay { Capsule().strokeBorder(album.accent.opacity(lit ? 0.55 : 0.35)) }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func days(_ s: SyncSchedule) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { day in
                    Button { sync.schedule.toggle(day) } label: { circle(day, on: s.includes(day)) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(SyncSchedule.names[day])
                        .accessibilityAddTraits(s.includes(day) ? .isSelected : [])
                        .frame(maxWidth: .infinity)
                }
            }
            HStack(spacing: 6) {
                chip("Daily", lit: s.days == SyncSchedule.daily) { sync.schedule.days = SyncSchedule.daily }
                chip("Weekdays", lit: s.days == SyncSchedule.weekdays) { sync.schedule.days = SyncSchedule.weekdays }
                chip("Weekends", lit: s.days == SyncSchedule.weekends) { sync.schedule.days = SyncSchedule.weekends }
            }
        }
    }

    private func circle(_ day: Int, on: Bool) -> some View {
        Text(SyncSchedule.letter(day))
            .stashFont(.label)
            .foregroundStyle(on ? album.onAccent : Color(palette.textSecondary))
            .frame(width: 36, height: 36)
            .background(on ? album.accent : Color(palette.glass), in: Circle())
            .overlay { Circle().strokeBorder(Color(palette.glassBorder)) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// The last syncs: what each brought, and what it couldn't do (Android's SyncHistoryScreen).
struct SyncHistoryPage: View {
    @Environment(SyncModel.self) private var sync
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var runs: [SyncRun]?
    @State private var opened: Int64?
    @State private var isAsking = false
    @State private var isUndoing = false
    /// What came of an undo, for an alert.
    @State private var undone: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton("chevron.left", "Back", size: 19) { dismiss() }
                Text("History").stashFont(.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            ScrollView {
                if let point = sync.undoPoint, !sync.isSyncing { undoCard(point) }
                BlockedSongsCard()
                LeavingCards()
                if sync.isPaused {
                    Text("Auto-sync paused after Undo. Tap Sync to resume.")
                        .stashFont(.bodySmall)
                        .foregroundStyle(Color(palette.textSecondary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                }
                if let runs {
                    if runs.isEmpty {
                        Text("No syncs yet.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(32)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(runs) { run in
                                if run.id != runs.first?.id { Color(palette.glassBorder).frame(height: 1) }
                                row(run)
                            }
                        }
                        .padding(.horizontal, 16)
                        .glassCard()
                        .padding(16)
                    }
                }
            }
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .stashPage()
        .task(id: sync.isSyncing) { runs = await sync.history() }
        .alert("Undo last sync?", isPresented: $isAsking) {
            Button("Cancel", role: .cancel) {}
            Button("Undo sync") { undo() }
        } message: {
            Text("Your library goes back to how it was before the last sync: playlists it hid come back, playlists it added are hidden, and playlists it emptied are refilled in their original order.\n\nSongs you've picked or taken off this phone since stay as they are. Files that were already deleted can't be brought back.\n\nAuto-sync then pauses until you tap Sync, so it doesn't redo it.")
        }
        .alert("Undo last sync", isPresented: Binding { undone != nil } set: { if !$0 { undone = nil } }, presenting: undone) { _ in Button("OK") {} } message: { Text($0) }
    }

    /// Takes the last sync's changes back (Android's UndoSyncCard).
    private func undoCard(_ point: UndoPoint) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Undo last sync").font(.custom("Inter-SemiBold", size: 16, relativeTo: .body))
                Text("Puts back the \(counted(point.changed, "playlist", "playlists")) it changed, as they were \(point.at.formatted(.relative(presentation: .named)))")
                    .stashFont(.bodySmall)
                    .foregroundStyle(Color(palette.textSecondary))
            }
            Spacer(minLength: 0)
            Button { isAsking = true } label: {
                Text(isUndoing ? "Undoing…" : "Undo").stashFont(.bodyStrong).foregroundStyle(album.ink).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(Pressed())
            .disabled(isUndoing)
        }
        .padding(16)
        .glassCard()
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func undo() {
        isUndoing = true
        Task {
            undone = switch await sync.undo() {
            case nil: "Couldn't undo that sync. Nothing was changed."
            case 0?: "Nothing to undo."
            case let count?: "\(count == 1 ? "1 playlist is back to how it was" : "\(count.formatted()) playlists are back to how they were") before that sync. Auto-sync is paused until you tap Sync."
            }
            isUndoing = false
        }
    }

    private func row(_ run: SyncRun) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(run.finished.formatted(.relative(presentation: .named)))
                Spacer()
                Text(Self.length(run)).foregroundStyle(Color(palette.textSecondary))
            }
            .stashFont(.body)
            HStack(spacing: 8) {
                if run.outcome == .stopped || run.outcome == .failed {
                    pill(run.outcome == .stopped ? "Stopped" : "Sync failed", run.outcome == .stopped ? palette.textSecondary : Palette.error)
                } else {
                    Text("+\(run.newSongs.formatted())").stashFont(.bodyStrong).foregroundStyle(Color(Palette.success))
                    Text("\(run.newSongs == 1 ? "song" : "songs") · \(counted(run.playlists, "playlist", "playlists"))").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
                }
                Spacer(minLength: 0)
                if run.outcome == .partly { pill("Not all read", Palette.warning) }
                if run.detail != nil {
                    Image(systemName: opened == run.id ? "chevron.up" : "chevron.down").font(.system(size: 12, weight: .medium)).foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
                }
            }
            if opened == run.id, let detail = run.detail { Text(detail).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture { if run.detail != nil { opened = opened == run.id ? nil : run.id } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(run.detail == nil ? [] : .isButton)
    }

    private func pill(_ text: String, _ color: ARGB) -> some View {
        Text(text).stashFont(.label).foregroundStyle(Color(color)).padding(.horizontal, 9).padding(.vertical, 3).background(Color(color).opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
    }

    /// "45s" or "1m 12s".
    private static func length(_ run: SyncRun) -> String {
        let seconds = max(1, Int(run.finished.timeIntervalSince(run.started)))
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}
