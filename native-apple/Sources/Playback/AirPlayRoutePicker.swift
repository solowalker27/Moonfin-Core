#if os(iOS)
import AVKit
import SwiftUI

struct AirPlayRoutePicker: UIViewRepresentable {
    let prioritizesVideo: Bool

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .systemBlue
        picker.accessibilityIdentifier = "playback.airPlay"
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        picker.prioritizesVideoDevices = prioritizesVideo
    }
}
#endif
