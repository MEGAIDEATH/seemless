import SwiftUI
import MediaPlayer
import AVKit

/// The system volume slider (it moves the iPhone's volume, as the hardware buttons do; in the
/// Simulator it shows no slider). Tinted to sit on the Now Playing background.
struct SystemVolumeSlider: UIViewRepresentable {
    var tint: UIColor = .white
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero)
        v.showsVolumeSlider = true
        v.setRouteButtonImage(nil, for: .normal)
        v.tintColor = tint
        return v
    }
    func updateUIView(_ v: MPVolumeView, context: Context) { v.tintColor = tint }
}

/// The system's audio output button (AirPlay, Bluetooth, the iPhone's speaker).
struct OutputPickerButton: UIViewRepresentable {
    var tint: UIColor = .white
    var active: UIColor = .white
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView(frame: .zero)
        v.prioritizesVideoDevices = false
        v.tintColor = tint
        v.activeTintColor = active
        v.accessibilityLabel = "Audio Output"
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) { v.tintColor = tint; v.activeTintColor = active }
}
