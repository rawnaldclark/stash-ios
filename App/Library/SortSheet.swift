import StashKit
import SwiftUI

/// "Sort & filter" (Android's LibrarySortFilterSheet): what a list can be sorted by, and for Songs which of them it has. It works at once, and stays open to look at the result.
struct SortSheet: View {
    struct Filters {
        @Binding var filter: SongFilter
        /// Under FLAC, the one sample rate that shows; nil for any.
        @Binding var rate: Int?
        /// Those that the library's files have.
        let rates: [Int]
        let isOnline: Bool
    }

    let list: LibraryList
    @Binding var sort: SongSort
    var filters: Filters?
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(filters == nil ? "Sort" : "Sort & filter").stashFont(.titleSmall).padding(.horizontal, 20).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                label("SORT BY")
                ForEach(list.sorts, id: \.self) { choice in row(choice) }
                if list.sorts.contains(.genre) {
                    Text("Genre comes from the artist (Last.fm). A song sits under its artist's main genre.")
                        .stashFont(.bodySmall)
                        .foregroundStyle(Color(palette.textSecondary))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 4)
                }
                if let filters {
                    label("SHOW ONLY")
                    ChipRow(choices: SongFilter.offered(isOnline: filters.isOnline).map { ($0, $0.name) }, picked: filters.$filter).padding(.vertical, 4)
                    if filters.filter == .flac {
                        label("FLAC SAMPLE RATE")
                        ChipRow(choices: rates(filters), picked: filters.$rate).padding(.vertical, 4)
                    }
                }
            }
            .padding(.top, 28)
            .padding(.bottom, 16)
            .animation(.easeOut(duration: 0.2), value: filters?.filter)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(height), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }

    private var height: CGFloat { CGFloat(100 + 48 * list.sorts.count + (filters == nil ? 0 : 190)) }

    /// The one that is picked stays there when its last song has gone, so that it can be seen and changed.
    private func rates(_ filters: Filters) -> [(Int?, String)] {
        var choices: [(Int?, String)] = [(nil, "Any")]
        for rate in filters.rates { choices.append((rate, SongFilter.rateName(rate))) }
        if let rate = filters.rate, !filters.rates.contains(rate) { choices.append((rate, SongFilter.rateName(rate))) }
        return choices
    }

    private func label(_ words: String) -> some View {
        Text(words)
            .font(.custom("Inter-Medium", size: 11, relativeTo: .caption2))
            .tracking(1.2)
            .foregroundStyle(Color(palette.textSecondary))
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ choice: SongSort) -> some View {
        let lit = choice == sort
        return Button { sort = choice } label: {
            HStack {
                Text(list.name(of: choice)).stashFont(.body).foregroundStyle(lit ? album.ink : Color(palette.text))
                Spacer(minLength: 8)
                if lit { Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(album.ink).accessibilityHidden(true) }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}
