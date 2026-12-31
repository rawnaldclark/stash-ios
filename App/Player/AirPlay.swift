import AVKit
import SwiftUI

/// The way to a speaker or a TV. The list is Apple's own, and only Apple's own button opens it: that lies over the picture, unseen.
struct AirPlayButton: View {
    var size: CGFloat = 18
    @Environment(Player.self) private var player
    @Environment(\.album) private var album

    var body: some View {
        Image(systemName: "airplayaudio")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(player.isOnAirPlay ? AnyShapeStyle(album.accent) : AnyShapeStyle(.primary))
            .frame(width: 48, height: 48)
            .accessibilityHidden(true)
            .overlay { AirPlayPicker() }
    }
}

struct AirPlayPicker: UIViewRepresentable {
    /// What a menu's row opens the list by.
    var list: AirPlayList?

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        (view.tintColor, view.activeTintColor, view.backgroundColor) = (.clear, .clear, .clear)
        view.prioritizesVideoDevices = false
        list?.view = view
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) { list?.view = view }
}

/// A menu can't hold Apple's button, so its row presses one that waits in the player.
@MainActor
final class AirPlayList {
    weak var view: AVRoutePickerView?

    /// False when there is nothing to press.
    func open() -> Bool {
        guard let button = view?.subviews.lazy.compactMap({ $0 as? UIButton }).first else { return false }
        button.sendActions(for: .touchUpInside)
        return true
    }
}
