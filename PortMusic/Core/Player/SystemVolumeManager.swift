import Foundation
import MediaPlayer
import AVFoundation
import Combine

@MainActor
public final class SystemVolumeManager: ObservableObject {
    public static let shared = SystemVolumeManager()

    @Published public var volume: Float = 0.5
    private var volumeView: MPVolumeView?
    private var volumeSlider: UISlider?
    private var cancellables = Set<AnyCancellable>()
    private var outputVolumeObservation: NSKeyValueObservation?

    private init() {
        let session = AVAudioSession.sharedInstance()
        self.volume = session.outputVolume

        // Retain hidden MPVolumeView so programmatic slider changes remain connected
        let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
        volumeView.showsRouteButton = false
        volumeView.alpha = 0.0001
        self.volumeView = volumeView
        for subview in volumeView.subviews {
            if let slider = subview as? UISlider {
                self.volumeSlider = slider
                break
            }
        }

        // Reliable KVO observation for hardware volume buttons (+ / -)
        self.outputVolumeObservation = session.observe(\.outputVolume, options: [.initial, .new]) { [weak self] audioSession, change in
            let updated = change.newValue ?? audioSession.outputVolume
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.volumeSlider != nil {
                    AudioPlayerManager.shared.setVolume(1.0)
                }
                if abs(self.volume - updated) > 0.001 {
                    self.volume = updated
                }
            }
        }

        // Secondary system notification fallback for hardware volume button presses
        NotificationCenter.default.publisher(for: NSNotification.Name("AVSystemController_SystemVolumeDidChangeNotification"))
            .receive(on: RunLoop.main)
            .sink { [weak self] notif in
                guard let self = self else { return }
                if self.volumeSlider != nil {
                    AudioPlayerManager.shared.setVolume(1.0)
                }
                let updated = (notif.userInfo?["AVSystemController_AudioVolumeNotificationParameter"] as? Float)
                    ?? AVAudioSession.sharedInstance().outputVolume
                if abs(self.volume - updated) > 0.001 {
                    self.volume = updated
                }
            }
            .store(in: &cancellables)
    }

    public func syncVolume() {
        self.volume = AVAudioSession.sharedInstance().outputVolume
    }

    public func setVolume(_ newVolume: Float) {
        let clamped = max(0.0, min(1.0, newVolume))
        self.volume = clamped
        if let slider = volumeSlider {
            slider.value = clamped
            slider.sendActions(for: .valueChanged)
        } else {
            let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
            volumeView.showsRouteButton = false
            for subview in volumeView.subviews {
                if let slider = subview as? UISlider {
                    self.volumeSlider = slider
                    slider.value = clamped
                    slider.sendActions(for: .valueChanged)
                    break
                }
            }
        }
        #if targetEnvironment(simulator)
        AudioPlayerManager.shared.setVolume(clamped)
        #else
        if volumeSlider != nil {
            AudioPlayerManager.shared.setVolume(1.0)
        } else {
            AudioPlayerManager.shared.setVolume(clamped)
        }
        #endif
    }
}
