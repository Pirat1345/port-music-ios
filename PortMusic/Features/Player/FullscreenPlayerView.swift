import SwiftUI
import MediaPlayer
import AVFoundation
import AVKit
import QuartzCore

private enum PortPlayerHaptics {
    @MainActor static let light: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .light)
        g.prepare()
        return g
    }()

    @MainActor static let medium: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .medium)
        g.prepare()
        return g
    }()

    @MainActor static func triggerLight() {
        light.impactOccurred()
        light.prepare()
    }

    @MainActor static func triggerMedium() {
        medium.impactOccurred()
        medium.prepare()
    }
}

private struct PortTransportButtonStyle: ButtonStyle {
    var circleSize: CGFloat = 56

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.0))
                    .frame(width: circleSize, height: circleSize)
            )
            .scaleEffect(configuration.isPressed ? 0.86 : 1.0)
            .animation(
                UIAccessibility.isReduceMotionEnabled
                    ? .easeOut(duration: 0.12)
                    : .spring(response: 0.22, dampingFraction: 0.72),
                value: configuration.isPressed
            )
            .onChange(of: configuration.isPressed) { pressed in
                if pressed {
                    PortPlayerHaptics.light.prepare()
                    PortPlayerHaptics.medium.prepare()
                }
            }
    }
}

private struct PortTrackSlideModifier: ViewModifier {
    let offsetX: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .offset(x: offsetX)
            .scaleEffect(scale)
            .opacity(opacity)
    }
}

private extension AnyTransition {
    static func portTrackSlide(direction: Int, distance: CGFloat, scale: CGFloat) -> AnyTransition {
        if UIAccessibility.isReduceMotionEnabled || direction == 0 {
            return .opacity
        }
        let sign: CGFloat = direction >= 0 ? 1.0 : -1.0
        return .asymmetric(
            insertion: .modifier(
                active: PortTrackSlideModifier(offsetX: sign * distance, scale: scale, opacity: 0.0),
                identity: PortTrackSlideModifier(offsetX: 0, scale: 1.0, opacity: 1.0)
            ),
            removal: .modifier(
                active: PortTrackSlideModifier(offsetX: -sign * distance, scale: scale, opacity: 0.0),
                identity: PortTrackSlideModifier(offsetX: 0, scale: 1.0, opacity: 1.0)
            )
        )
    }
}

private struct PortUpNextPromotionPayload: Equatable {
    let id: UUID
    let title: String
    let artist: String
    let containerWidth: CGFloat
    let dragOffset: CGFloat
}

private struct PortAppleMusicArtworkView: UIViewRepresentable {
    let image: UIImage?
    let coverURL: URL?
    let motionCoverURL: URL?
    let motionFallbackURL: URL?
    let animatedCoversEnabled: Bool
    let trackKey: String
    let transitionDirection: Int
    let isPlaying: Bool
    let cornerRadius: CGFloat
    var promotionPayload: PortUpNextPromotionPayload? = nil

    final class ArtworkHostView: UIView {
        let shadowContainer = UIView()
        let clipContainer = UIView()
        let imageView = UIImageView()
        let videoLayer = AVPlayerLayer()
        let dimOverlay = UIView()
        let placeholderView = UIImageView()

        var cornerRadius: CGFloat = 14 {
            didSet {
                if oldValue != cornerRadius {
                    clipContainer.layer.cornerRadius = cornerRadius
                    lastBounds = .zero
                    setNeedsLayout()
                }
            }
        }
        var currentTrackKey: String = ""
        var currentIsPlaying: Bool? = nil
        var currentCoverURL: URL? = nil
        var currentMotionURL: URL? = nil
        var currentMotionFallbackURL: URL? = nil
        var animatedCoversEnabled: Bool = true
        var loadTask: Task<Void, Never>? = nil
        var lastHandledPromotionId: UUID? = nil
        private var lastBounds: CGRect = .zero
        private weak var activeTransitionSnapshot: UIView? = nil
        private weak var activePromoOverlay: UIView? = nil
        private var lastTransitionAt: Double = 0
        private var motionPlayer: AVPlayer? = nil
        private var motionPlayToken: UUID = UUID()
        private var motionStatusObserver: NSKeyValueObservation? = nil
        private var motionReadyObserver: NSKeyValueObservation? = nil
        private var motionEndObserver: NSObjectProtocol? = nil
        private var motionFailObserver: NSObjectProtocol? = nil
        private var usingFallbackMotionURL: Bool = false
        private var isVideoVisible: Bool = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            clipsToBounds = false

            shadowContainer.isUserInteractionEnabled = false
            shadowContainer.backgroundColor = .clear
            shadowContainer.layer.shadowColor = UIColor.black.cgColor
            shadowContainer.layer.shadowOpacity = 0.48
            shadowContainer.layer.shadowRadius = 28
            shadowContainer.layer.shadowOffset = CGSize(width: 0, height: 16)
            addSubview(shadowContainer)

            clipContainer.isUserInteractionEnabled = false
            clipContainer.backgroundColor = UIColor(white: 0.08, alpha: 1.0)
            clipContainer.clipsToBounds = true
            clipContainer.layer.cornerRadius = cornerRadius
            clipContainer.layer.cornerCurve = .continuous
            clipContainer.layer.borderWidth = 0.5
            clipContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
            shadowContainer.addSubview(clipContainer)

            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            clipContainer.addSubview(imageView)

            videoLayer.videoGravity = .resizeAspectFill
            videoLayer.opacity = 0.0
            videoLayer.isHidden = true
            clipContainer.layer.addSublayer(videoLayer)

            let cfg = UIImage.SymbolConfiguration(pointSize: 48, weight: .regular)
            placeholderView.image = UIImage(systemName: "music.note", withConfiguration: cfg)
            placeholderView.tintColor = UIColor.white.withAlphaComponent(0.35)
            placeholderView.contentMode = .scaleAspectFit
            clipContainer.addSubview(placeholderView)

            dimOverlay.isUserInteractionEnabled = false
            dimOverlay.backgroundColor = .black
            dimOverlay.alpha = 0.0
            clipContainer.addSubview(dimOverlay)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            loadTask?.cancel()
            clearMotionVideo()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let targetBounds = bounds
            guard targetBounds != lastBounds, targetBounds.width > 0, targetBounds.height > 0 else { return }
            lastBounds = targetBounds

            let centerPt = CGPoint(x: targetBounds.midX, y: targetBounds.midY)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowContainer.bounds = targetBounds
            shadowContainer.center = centerPt
            shadowContainer.layer.shadowPath = UIBezierPath(roundedRect: targetBounds, cornerRadius: cornerRadius).cgPath
            clipContainer.frame = targetBounds
            imageView.frame = targetBounds
            videoLayer.frame = targetBounds
            dimOverlay.frame = targetBounds
            placeholderView.bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
            placeholderView.center = CGPoint(x: targetBounds.midX, y: targetBounds.midY)
            CATransaction.commit()
        }

        func clearMotionVideo() {
            motionPlayToken = UUID()
            motionStatusObserver?.invalidate()
            motionStatusObserver = nil
            motionReadyObserver?.invalidate()
            motionReadyObserver = nil
            if let obs = motionEndObserver {
                NotificationCenter.default.removeObserver(obs)
                motionEndObserver = nil
            }
            if let obs = motionFailObserver {
                NotificationCenter.default.removeObserver(obs)
                motionFailObserver = nil
            }
            motionPlayer?.pause()
            motionPlayer?.replaceCurrentItem(with: nil)
            motionPlayer = nil
            videoLayer.player = nil
            isVideoVisible = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.opacity = 0.0
            videoLayer.isHidden = true
            CATransaction.commit()
        }

        func configureMotionVideo(url: URL?, fallbackURL: URL?, enabled: Bool, isPlaying: Bool) {
            animatedCoversEnabled = enabled
            let targetURL = url
            if !enabled || targetURL == nil {
                currentMotionURL = nil
                currentMotionFallbackURL = nil
                usingFallbackMotionURL = false
                clearMotionVideo()
                return
            }
            if currentMotionURL == targetURL && currentMotionFallbackURL == fallbackURL && motionPlayer != nil {
                if isPlaying {
                    if motionPlayer?.rate == 0 {
                        motionPlayer?.play()
                    }
                } else {
                    motionPlayer?.pause()
                }
                return
            }

            currentMotionURL = targetURL
            currentMotionFallbackURL = fallbackURL
            usingFallbackMotionURL = false
            if let targetURL {
                startMotionPlayer(with: targetURL, isPlaying: isPlaying)
            }
        }

        private func revealMotionVideoLayer() {
            guard !self.isVideoVisible else { return }
            self.isVideoVisible = true
            self.videoLayer.isHidden = false
            if self.clipContainer.bounds.width > 0 && self.clipContainer.bounds.height > 0 {
                self.videoLayer.frame = self.clipContainer.bounds
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.45)
            self.videoLayer.opacity = 1.0
            CATransaction.commit()
        }

        private func fallbackOrClearMotionVideo(token: UUID, isPlaying: Bool) {
            guard self.motionPlayToken == token else { return }
            if !self.usingFallbackMotionURL, let fallback = self.currentMotionFallbackURL {
                self.usingFallbackMotionURL = true
                self.startMotionPlayer(with: fallback, isPlaying: self.currentIsPlaying ?? isPlaying)
            } else {
                self.clearMotionVideo()
            }
        }

        private func startMotionPlayer(with url: URL, isPlaying: Bool) {
            clearMotionVideo()
            let token = UUID()
            self.motionPlayToken = token

            // AVPlayerLooper unterstützt keine HLS (.m3u8) Assets und schlägt mit Status .failed fehl.
            // Apple Music editorialVideo ist immer .m3u8 -> AVPlayer + DidPlayToEndTime Loop verwenden.
            let asset = AVURLAsset(
                url: url,
                options: [AVURLAssetAllowsCellularAccessKey: PortNetworkFirewall.shared.allowsCellularTraffic]
            )
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 4.0

            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.volume = 0.0
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.automaticallyWaitsToMinimizeStalling = false
            if #available(iOS 15.0, *) {
                player.audiovisualBackgroundPlaybackPolicy = .pauses
            }

            self.motionPlayer = player
            if self.clipContainer.bounds.width > 0 && self.clipContainer.bounds.height > 0 {
                self.videoLayer.frame = self.clipContainer.bounds
            }
            self.videoLayer.player = player
            self.videoLayer.isHidden = false

            let urlName = url.lastPathComponent
            self.motionReadyObserver = self.videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let isReady = layer.isReadyForDisplay
                Task { @MainActor [weak self] in
                    guard let self, self.motionPlayToken == token, let activePlayer = self.motionPlayer, isReady else { return }
                    self.revealMotionVideoLayer()
                    if self.currentIsPlaying == true && activePlayer.rate == 0 {
                        activePlayer.play()
                    }
                }
            }

            self.motionStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                let itemStatus = observedItem.status
                let errDesc = observedItem.error?.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, self.motionPlayToken == token, let activePlayer = self.motionPlayer else { return }
                    switch itemStatus {
                    case .readyToPlay:
                        DebugLogStore.shared.log(tag: "motion", category: .stream, message: "HLS Motion Cover ready: \(urlName)")
                        self.revealMotionVideoLayer()
                        if self.currentIsPlaying == true && activePlayer.rate == 0 {
                            activePlayer.play()
                        }
                    case .failed:
                        DebugLogStore.shared.log(tag: "motion", category: .stream, message: "HLS Motion Cover failed (\(urlName)): \(errDesc ?? "unbekannt")")
                        self.fallbackOrClearMotionVideo(token: token, isPlaying: isPlaying)
                    default:
                        break
                    }
                }
            }

            self.motionEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.motionPlayToken == token, let activePlayer = self.motionPlayer else { return }
                    activePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                        Task { @MainActor [weak self] in
                            guard let self, self.motionPlayToken == token, let resumedPlayer = self.motionPlayer else { return }
                            if self.currentIsPlaying == true {
                                resumedPlayer.play()
                            }
                        }
                    }
                }
            }

            self.motionFailObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] notif in
                let errDesc = (notif.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, self.motionPlayToken == token else { return }
                    DebugLogStore.shared.log(tag: "motion", category: .stream, message: "HLS Motion Cover end-fail: \(errDesc ?? "unbekannt")")
                    self.fallbackOrClearMotionVideo(token: token, isPlaying: isPlaying)
                }
            }

            if isPlaying {
                player.play()
            }
        }

        func setImage(_ img: UIImage?) {
            imageView.image = img
            placeholderView.isHidden = (img != nil)
        }

        func animateTrackTransitionIfNeeded(direction: Int) {
            activeTransitionSnapshot?.layer.removeAllAnimations()
            activeTransitionSnapshot?.removeFromSuperview()
            activeTransitionSnapshot = nil
            activePromoOverlay?.layer.removeAllAnimations()
            activePromoOverlay?.removeFromSuperview()
            activePromoOverlay = nil

            let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
            let isBurst = (lastTransitionAt > 0 && (now - lastTransitionAt) < 0.14)
            lastTransitionAt = now

            guard !UIAccessibility.isReduceMotionEnabled,
                  direction != 0,
                  !isBurst,
                  clipContainer.bounds.width > 0,
                  let snap = clipContainer.snapshotView(afterScreenUpdates: false) else {
                clipContainer.layer.removeAllAnimations()
                clipContainer.transform = .identity
                clipContainer.alpha = 1.0
                return
            }
            snap.frame = clipContainer.frame
            shadowContainer.addSubview(snap)
            activeTransitionSnapshot = snap

            let sign: CGFloat = direction >= 0 ? 1.0 : -1.0
            let dist: CGFloat = 30.0
            clipContainer.layer.removeAllAnimations()
            clipContainer.transform = CGAffineTransform(translationX: sign * dist, y: 0).scaledBy(x: 0.94, y: 0.94)
            clipContainer.alpha = 0.0

            UIView.animate(
                withDuration: 0.34,
                delay: 0,
                usingSpringWithDamping: 0.88,
                initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: {
                    self.clipContainer.transform = .identity
                    self.clipContainer.alpha = 1.0
                    snap.transform = CGAffineTransform(translationX: -sign * dist, y: 0).scaledBy(x: 0.94, y: 0.94)
                    snap.alpha = 0.0
                },
                completion: { [weak self, weak snap] _ in
                    if let snap {
                        if self?.activeTransitionSnapshot === snap {
                            self?.activeTransitionSnapshot = nil
                        }
                        snap.removeFromSuperview()
                    }
                }
            )
        }

        func animateUpNextPromotion(
            payload: PortUpNextPromotionPayload,
            targetIsPlaying: Bool,
            applyNewImage: () -> Void
        ) {
            activeTransitionSnapshot?.layer.removeAllAnimations()
            activeTransitionSnapshot?.removeFromSuperview()
            activeTransitionSnapshot = nil
            activePromoOverlay?.layer.removeAllAnimations()
            activePromoOverlay?.removeFromSuperview()
            activePromoOverlay = nil

            let effectiveBounds = bounds.width > 0 ? bounds : clipContainer.bounds
            guard effectiveBounds.width > 0, effectiveBounds.height > 0 else {
                applyNewImage()
                return
            }

            let wasPaused = (currentIsPlaying == false)
            let outgoingImg = imageView.image
            let outgoingFallbackSnap: UIView? = (outgoingImg == nil)
                ? clipContainer.snapshotView(afterScreenUpdates: false)
                : nil

            // Altes Cover als eigene Karte hinter das neue Hauptcover legen
            let outgoingHost = UIView(frame: effectiveBounds)
            outgoingHost.center = CGPoint(x: effectiveBounds.midX, y: effectiveBounds.midY)
            outgoingHost.isUserInteractionEnabled = false
            outgoingHost.backgroundColor = .clear
            outgoingHost.clipsToBounds = false
            outgoingHost.layer.shadowColor = UIColor.black.cgColor
            outgoingHost.layer.shadowOpacity = 0.45
            outgoingHost.layer.shadowRadius = 24
            outgoingHost.layer.shadowOffset = CGSize(width: 0, height: 14)
            outgoingHost.layer.shadowPath = UIBezierPath(roundedRect: effectiveBounds, cornerRadius: cornerRadius).cgPath

            let outgoingClip = UIView(frame: effectiveBounds)
            outgoingClip.backgroundColor = UIColor(white: 0.08, alpha: 1.0)
            outgoingClip.clipsToBounds = true
            outgoingClip.layer.cornerRadius = cornerRadius
            outgoingClip.layer.cornerCurve = .continuous
            outgoingClip.layer.borderWidth = 0.5
            outgoingClip.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
            outgoingHost.addSubview(outgoingClip)

            if let outgoingImg {
                let iv = UIImageView(frame: effectiveBounds)
                iv.image = outgoingImg
                iv.contentMode = .scaleAspectFill
                iv.clipsToBounds = true
                outgoingClip.addSubview(iv)
            } else if let snap = outgoingFallbackSnap {
                snap.frame = effectiveBounds
                outgoingClip.addSubview(snap)
            }

            insertSubview(outgoingHost, belowSubview: shadowContainer)
            activeTransitionSnapshot = outgoingHost

            // Neues Cover sofort in shadowContainer einsetzen
            applyNewImage()

            // "ALS NÄCHSTES"-Overlay für weiches Ausblenden während des Wachsens in die Mitte
            let overlay = UIView(frame: effectiveBounds)
            overlay.isUserInteractionEnabled = false
            overlay.backgroundColor = .clear

            let gradHeight = effectiveBounds.height * 0.56
            let gradLayer = CAGradientLayer()
            gradLayer.frame = CGRect(x: 0, y: effectiveBounds.height - gradHeight, width: effectiveBounds.width, height: gradHeight)
            gradLayer.colors = [
                UIColor.black.withAlphaComponent(0.0).cgColor,
                UIColor.black.withAlphaComponent(0.35).cgColor,
                UIColor.black.withAlphaComponent(0.84).cgColor
            ]
            gradLayer.locations = [0.0, 0.45, 1.0]
            overlay.layer.addSublayer(gradLayer)

            let badgeLabel = UILabel()
            badgeLabel.text = "ALS NÄCHSTES"
            badgeLabel.font = UIFont.systemFont(ofSize: 14.5, weight: .bold)
            badgeLabel.textColor = UIColor.white.withAlphaComponent(0.75)

            let titleLabel = UILabel()
            titleLabel.text = payload.title
            titleLabel.font = UIFont.systemFont(ofSize: 23.0, weight: .bold)
            titleLabel.textColor = .white
            titleLabel.lineBreakMode = .byTruncatingTail

            let artistLabel = UILabel()
            artistLabel.text = payload.artist
            artistLabel.font = UIFont.systemFont(ofSize: 19.5, weight: .medium)
            artistLabel.textColor = UIColor.white.withAlphaComponent(0.78)
            artistLabel.lineBreakMode = .byTruncatingTail

            let stack = UIStackView(arrangedSubviews: [badgeLabel, titleLabel, artistLabel])
            stack.axis = .vertical
            stack.spacing = 3
            stack.alignment = .leading
            stack.translatesAutoresizingMaskIntoConstraints = false
            overlay.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 19),
                stack.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -19),
                stack.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -17)
            ])

            clipContainer.addSubview(overlay)
            overlay.layoutIfNeeded()
            activePromoOverlay = overlay

            let startScaleA: CGFloat = (!UIAccessibility.isReduceMotionEnabled && wasPaused) ? (0.68 * 0.78) : 0.68
            let startXA = -effectiveBounds.width * 0.21 + payload.dragOffset * 0.65
            let startXB = effectiveBounds.width * 0.30 + payload.dragOffset * 0.35

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowContainer.layer.removeAllAnimations()
            clipContainer.layer.removeAllAnimations()
            clipContainer.transform = .identity
            clipContainer.alpha = 1.0
            outgoingHost.transform = CGAffineTransform(translationX: startXA, y: 0).scaledBy(x: startScaleA, y: startScaleA)
            outgoingHost.alpha = 1.0
            shadowContainer.transform = CGAffineTransform(translationX: startXB, y: 0).scaledBy(x: 0.58, y: 0.58)
            CATransaction.commit()

            let endScaleB: CGFloat = (!UIAccessibility.isReduceMotionEnabled && !targetIsPlaying) ? 0.78 : 1.0
            let endTransformB = CGAffineTransform(scaleX: endScaleB, y: endScaleB)
            let offscreenLeftX = -max(payload.containerWidth * 0.72, effectiveBounds.width * 1.15)
            let endTransformA = CGAffineTransform(translationX: offscreenLeftX, y: 0).scaledBy(x: 0.46, y: 0.46)

            UIView.animate(
                withDuration: 0.54,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: {
                    self.shadowContainer.transform = endTransformB
                    outgoingHost.transform = endTransformA
                    outgoingHost.alpha = 0.0
                },
                completion: { [weak self, weak outgoingHost] _ in
                    if let outgoingHost {
                        if self?.activeTransitionSnapshot === outgoingHost {
                            self?.activeTransitionSnapshot = nil
                        }
                        outgoingHost.removeFromSuperview()
                    }
                }
            )

            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                options: [.allowUserInteraction, .curveEaseOut],
                animations: {
                    overlay.alpha = 0.0
                },
                completion: { [weak self, weak overlay] _ in
                    if let overlay {
                        if self?.activePromoOverlay === overlay {
                            self?.activePromoOverlay = nil
                        }
                        overlay.removeFromSuperview()
                    }
                }
            )
        }

        func applyShadowAndDimOnly(_ playing: Bool) {
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowContainer.layer.shadowRadius = playing ? 28.0 : 7.0
            shadowContainer.layer.shadowOffset = CGSize(width: 0, height: playing ? 16.0 : 4.0)
            shadowContainer.layer.shadowOpacity = playing ? 0.48 : 0.16
            clipContainer.alpha = (reduceMotion && !playing) ? 0.84 : 1.0
            CATransaction.commit()
            dimOverlay.alpha = playing ? 0.0 : 0.08
        }

        func applyPlayState(_ playing: Bool, animated: Bool) {
            let reduceMotion = UIAccessibility.isReduceMotionEnabled
            let targetScale: CGFloat = (!reduceMotion && !playing) ? 0.78 : 1.0
            let targetRadius: CGFloat = playing ? 28.0 : 7.0
            let targetOffset = CGSize(width: 0, height: playing ? 16.0 : 4.0)
            let targetShadowOpacity: Float = playing ? 0.48 : 0.16
            let targetDimAlpha: CGFloat = playing ? 0.0 : 0.08
            let targetClipAlpha: CGFloat = (reduceMotion && !playing) ? 0.84 : 1.0

            let layer = shadowContainer.layer
            let pres = layer.presentation()

            if !animated {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                shadowContainer.transform = CGAffineTransform(scaleX: targetScale, y: targetScale)
                layer.shadowRadius = targetRadius
                layer.shadowOffset = targetOffset
                layer.shadowOpacity = targetShadowOpacity
                clipContainer.alpha = targetClipAlpha
                dimOverlay.alpha = targetDimAlpha
                CATransaction.commit()
                return
            }

            if reduceMotion {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                shadowContainer.transform = .identity
                layer.shadowRadius = targetRadius
                layer.shadowOffset = targetOffset
                layer.shadowOpacity = targetShadowOpacity
                CATransaction.commit()
                UIView.animate(withDuration: 0.16, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
                    self.clipContainer.alpha = targetClipAlpha
                    self.dimOverlay.alpha = targetDimAlpha
                }
                return
            }

            let fromScale = (pres?.value(forKeyPath: "transform.scale.x") as? CGFloat)
                ?? (layer.value(forKeyPath: "transform.scale.x") as? CGFloat)
                ?? shadowContainer.transform.a
            let fromRadius = pres?.shadowRadius ?? layer.shadowRadius
            let fromOffset = pres?.shadowOffset ?? layer.shadowOffset
            let fromOpacity = pres?.shadowOpacity ?? layer.shadowOpacity

            func makeSpring(_ keyPath: String, from: Any, to: Any) -> CASpringAnimation {
                let anim = CASpringAnimation(keyPath: keyPath)
                anim.mass = 1.0
                anim.stiffness = 280.0
                anim.damping = 17.4
                anim.initialVelocity = 0.0
                anim.fromValue = from
                anim.toValue = to
                anim.duration = anim.settlingDuration
                return anim
            }

            let scaleAnim = makeSpring("transform.scale", from: fromScale, to: targetScale)
            let radiusAnim = makeSpring("shadowRadius", from: fromRadius, to: targetRadius)
            let offsetAnim = makeSpring("shadowOffset", from: NSValue(cgSize: fromOffset), to: NSValue(cgSize: targetOffset))
            let opacityAnim = makeSpring("shadowOpacity", from: fromOpacity, to: targetShadowOpacity)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowContainer.transform = CGAffineTransform(scaleX: targetScale, y: targetScale)
            layer.shadowRadius = targetRadius
            layer.shadowOffset = targetOffset
            layer.shadowOpacity = targetShadowOpacity
            clipContainer.alpha = targetClipAlpha
            CATransaction.commit()

            layer.add(scaleAnim, forKey: "portArtworkScale")
            layer.add(radiusAnim, forKey: "portArtworkShadowRadius")
            layer.add(offsetAnim, forKey: "portArtworkShadowOffset")
            layer.add(opacityAnim, forKey: "portArtworkShadowOpacity")

            UIView.animate(withDuration: 0.24, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
                self.dimOverlay.alpha = targetDimAlpha
            }
        }
    }

    func makeUIView(context: Context) -> ArtworkHostView {
        let view = ArtworkHostView()
        view.cornerRadius = cornerRadius
        view.currentTrackKey = trackKey
        view.currentIsPlaying = isPlaying
        view.animatedCoversEnabled = animatedCoversEnabled
        applyImage(to: view)
        view.applyPlayState(isPlaying, animated: false)
        view.configureMotionVideo(url: motionCoverURL, fallbackURL: motionFallbackURL, enabled: animatedCoversEnabled, isPlaying: isPlaying)
        return view
    }

    func updateUIView(_ uiView: ArtworkHostView, context: Context) {
        uiView.cornerRadius = cornerRadius

        var didRunUpNextPromotion = false
        if uiView.currentTrackKey != trackKey {
            let oldKey = uiView.currentTrackKey
            uiView.currentTrackKey = trackKey
            uiView.clearMotionVideo()
            if !oldKey.isEmpty,
               let promo = promotionPayload,
               uiView.lastHandledPromotionId != promo.id {
                uiView.lastHandledPromotionId = promo.id
                didRunUpNextPromotion = true
                uiView.animateUpNextPromotion(payload: promo, targetIsPlaying: isPlaying) {
                    applyImage(to: uiView)
                }
            } else {
                if !oldKey.isEmpty {
                    uiView.animateTrackTransitionIfNeeded(direction: transitionDirection)
                }
                applyImage(to: uiView)
            }
        } else if let directImage = image, uiView.imageView.image !== directImage {
            uiView.loadTask?.cancel()
            uiView.loadTask = nil
            uiView.currentCoverURL = nil
            uiView.setImage(directImage)
        } else if image == nil && uiView.currentCoverURL != coverURL {
            applyImage(to: uiView)
        }

        if let prev = uiView.currentIsPlaying, prev != isPlaying {
            uiView.currentIsPlaying = isPlaying
            if didRunUpNextPromotion {
                uiView.applyShadowAndDimOnly(isPlaying)
            } else {
                uiView.applyPlayState(isPlaying, animated: true)
            }
        } else if uiView.currentIsPlaying == nil {
            uiView.currentIsPlaying = isPlaying
            uiView.applyPlayState(isPlaying, animated: false)
        }

        uiView.configureMotionVideo(
            url: motionCoverURL,
            fallbackURL: motionFallbackURL,
            enabled: animatedCoversEnabled,
            isPlaying: isPlaying
        )
    }

    private func applyImage(to view: ArtworkHostView) {
        view.loadTask?.cancel()
        view.loadTask = nil
        view.currentCoverURL = coverURL

        if let directImage = image {
            view.setImage(directImage)
            return
        }
        guard let url = coverURL else {
            view.setImage(nil)
            return
        }
        if let cached = PortImageCache.shared.imageFromMemory(for: url) {
            view.setImage(cached)
            return
        }
        view.setImage(nil)
        let targetTrack = trackKey
        view.loadTask = Task { @MainActor [weak view] in
            let loaded = await PortImageCache.shared.loadImage(for: url)
            guard !Task.isCancelled, let view = view, view.currentTrackKey == targetTrack else { return }
            if let loaded {
                view.setImage(loaded)
            }
        }
    }
}

private struct PortAirPlayPickerRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.backgroundColor = .clear
        picker.tintColor = UIColor.white.withAlphaComponent(0.72)
        picker.activeTintColor = UIColor.white
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private struct PortAirPlayRouteButton: View {
    @State private var isPickerMounted: Bool = false

    var body: some View {
        ZStack {
            if isPickerMounted {
                PortAirPlayPickerRepresentable()
                    .transition(.opacity)
            } else {
                Image(systemName: "airplayaudio")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.72))
            }
        }
        .onAppear {
            guard !isPickerMounted else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.easeOut(duration: 0.15)) {
                    isPickerMounted = true
                }
            }
        }
    }
}

public struct FullscreenPlayerView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var volumeManager = SystemVolumeManager.shared
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared
    @ObservedObject private var sessionManager = SessionManager.shared
    public let serverURL: String
    public let onDragProgressChanged: ((CGFloat) -> Void)?
    public let onClose: () -> Void

    @AppStorage("playback_autoplay_enabled") private var autoplayEnabled: Bool = true
    @State private var isScrubbing: Bool = false
    @State private var isAdjustingVolume: Bool = false
    @State private var showQueueSheet: Bool = false
    @State private var showAddToPlaylistSheet: Bool = false
    @State private var isFavorite: Bool = false
    @State private var showLyrics: Bool = false
    @State private var showInlineQueue: Bool = false
    @State private var isQueueCompactHeaderCollapsed: Bool = false
    @State private var sidePanelMode: SidePanelMode = .none
    @State private var dismissTrigger: Int = 0
    @State private var volume: Float = 0.7
    @State private var artworkDragOffset: CGFloat = 0.0
    @State private var orientationTick: Int = 0
    @State private var landscapeControlsVisible: Bool = true
    @State private var landscapeControlsPulse: Int = 0

    // Feature #18: Synced Lyrics State
    @State private var lyricsLines: [LyricLine] = []
    @State private var isLoadingLyrics: Bool = false
    @State private var lyricsSizeScale: CGFloat = 1.0
    @State private var loadedLyricsTrackId: String? = nil
    @State private var lyricsPendingDurationTrackId: String? = nil
    @AppStorage("player_animated_covers_enabled") private var animatedCoversEnabled: Bool = true
    @State private var motionCoverInfo: MusicService.AppleMotionCoverInfo? = nil
    @State private var motionCoverTrackId: String? = nil

    public enum SidePanelMode: Equatable {
        case none
        case lyrics
        case queue
    }

    public init(
        serverURL: String,
        initialSidePanel: SidePanelMode = .none,
        onDragProgressChanged: ((CGFloat) -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.serverURL = serverURL
        self.onDragProgressChanged = onDragProgressChanged
        self.onClose = onClose
        self._sidePanelMode = State(initialValue: initialSidePanel)
        self._showLyrics = State(initialValue: initialSidePanel == .lyrics)
        self._showInlineQueue = State(initialValue: initialSidePanel == .queue)
    }

    private var resolvedActivePanel: SidePanelMode {
        if sidePanelMode != .none { return sidePanelMode }
        if showLyrics { return .lyrics }
        if showInlineQueue { return .queue }
        return .none
    }

    private func toggleSidePanel(_ target: SidePanelMode) {
        let next: SidePanelMode = (resolvedActivePanel == target) ? .none : target
        withAnimation(.spring(response: 0.35, dampingFraction: 0.84)) {
            sidePanelMode = next
            showLyrics = (next == .lyrics)
            showInlineQueue = (next == .queue)
            landscapeControlsVisible = true
            landscapeControlsPulse &+= 1
            if next == .queue {
                isQueueCompactHeaderCollapsed = false
            }
        }
    }

    private func revealLandscapeControls(toggleIfVisible: Bool = false) {
        if toggleIfVisible && landscapeControlsVisible && player.isPlaying && !isScrubbing && !UIAccessibility.isVoiceOverRunning {
            withAnimation(.spring(response: 0.46, dampingFraction: 0.88)) {
                landscapeControlsVisible = false
            }
            return
        }
        if !landscapeControlsVisible {
            withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                landscapeControlsVisible = true
            }
        }
        landscapeControlsPulse &+= 1
    }

    private struct HardwareSafeInsets {
        let top: CGFloat
        let leading: CGFloat
        let trailing: CGFloat
        let bottom: CGFloat
    }

    private static func resolveKeyWindowInsets() -> UIEdgeInsets {
        // Immer live vom aktuellen Key-Window lesen (kein statischer Cache),
        // damit beim Drehen zwischen Hoch- und Querformat kein veraltetes top-Inset haengen bleibt.
        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = windowScene?.windows.first(where: { $0.isKeyWindow }) ?? windowScene?.windows.first
        return window?.safeAreaInsets ?? .zero
    }

    private func resolveHardwareSafeInsets(
        geo: GeometryProxy,
        fullWidth: CGFloat,
        fullHeight: CGFloat,
        isLandscape: Bool
    ) -> HardwareSafeInsets {
        let raw = Self.resolveKeyWindowInsets()

        var left = max(geo.safeAreaInsets.leading, raw.left)
        var right = max(geo.safeAreaInsets.trailing, raw.right)
        let top = max(geo.safeAreaInsets.top, raw.top)
        var bottom = max(geo.safeAreaInsets.bottom, raw.bottom)

        if isLandscape {
            let longSide = max(fullWidth, fullHeight)
            let shortSide = max(1, min(fullWidth, fullHeight))
            let isModernCutoutScreen = (longSide / shortSide) >= 1.95
            if isModernCutoutScreen {
                if left == 0 && right == 0 {
                    let orientation = UIApplication.shared.connectedScenes
                        .compactMap { ($0 as? UIWindowScene)?.interfaceOrientation }
                        .first
                    switch orientation {
                    case .landscapeRight:
                        left = 64
                    case .landscapeLeft:
                        right = 64
                    default:
                        left = 64
                        right = 64
                    }
                }
                if bottom == 0 {
                    bottom = 21
                }
            }

            // Großzügiger Abstand zur Dynamic Island (59pt bei 14/15/16, 62pt bei 16 Pro/17) & Notch
            let safeLeading = (left >= 36) ? (left + 14) : max(left + 10, 22)
            let safeTrailing = (right >= 36) ? (right + 14) : max(right + 10, 22)
            let safeBottom = max(bottom, 14)
            // Im iPhone-Querformat liegt der Ausschnitt seitlich, nicht oben (top ist dort 0pt).
            let safeLandscapeTop = min(top, 12)
            return HardwareSafeInsets(top: safeLandscapeTop, leading: safeLeading, trailing: safeTrailing, bottom: safeBottom)
        }

        return HardwareSafeInsets(
            top: max(top, deviceSafeTop),
            leading: left,
            trailing: right,
            bottom: bottom
        )
    }

    public var body: some View {
        let _ = orientationTick
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let isTablet = (UIDevice.current.userInterfaceIdiom == .pad) && (geo.size.width >= 768)
            let isPhoneLandscape = !isTablet && isLandscape
            let activePanel = resolvedActivePanel
            let fullWidth = geo.size.width
            let fullHeight = geo.size.height
            let hwInsets = resolveHardwareSafeInsets(
                geo: geo,
                fullWidth: fullWidth,
                fullHeight: fullHeight,
                isLandscape: isPhoneLandscape
            )
            let safeTop = hwInsets.top
            let landscapeLeftMaxX: CGFloat? = {
                guard isPhoneLandscape, activePanel != .none else { return nil }
                let availW = max(300, fullWidth - hwInsets.leading - hwInsets.trailing)
                let leftW = (activePanel == .lyrics)
                    ? min(max(236, availW * 0.37), 312)
                    : min(max(255, availW * 0.41), 350)
                return hwInsets.leading + leftW + 14
            }()
            let resolvedBackgroundCoverURL: URL? = {
                guard player.nowPlayingBlurredBackdrop == nil, player.nowPlayingArtwork == nil else { return nil }
                return player.currentTrack.flatMap { resolveTrackCoverURL($0, serverURL: serverURL) }
            }()

            let playerContent = ZStack(alignment: .top) {
                Color(hex: "#121215")
                    .frame(width: fullWidth, height: fullHeight)

                FullscreenBackgroundLayer(
                    blurredBackdrop: player.nowPlayingBlurredBackdrop,
                    artwork: player.nowPlayingArtwork,
                    coverURL: resolvedBackgroundCoverURL,
                    width: fullWidth,
                    height: fullHeight
                )
                .equatable()
                .animation(.easeInOut(duration: 0.40), value: player.currentTrack?.id)

                if isPhoneLandscape {
                    let closeControlsVisible = (activePanel != .lyrics) || landscapeControlsVisible || !player.isPlaying || isScrubbing || UIAccessibility.isVoiceOverRunning
                    ZStack(alignment: .topLeading) {
                        phoneLandscapeLayout(geo: geo, hwInsets: hwInsets, activePanel: activePanel)

                        // Wie Chroma/Vitrine: im Querformat kein schmaler Grab-Handle an der iOS-Randkante,
                        // sondern ein fester 44x44pt-Schliessen-Button + Pull-to-Dismiss ueber die linke Spalte.
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismissTrigger += 1
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.white.opacity(0.90))
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.16))
                                .clipShape(Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                        .accessibilityLabel("Player schließen")
                        .padding(.leading, max(hwInsets.leading - 6, 10))
                        .padding(.top, max(hwInsets.top + 8, 12))
                        .opacity(closeControlsVisible ? 1.0 : 0.0)
                        .allowsHitTesting(closeControlsVisible)
                        .animation(.easeInOut(duration: 0.28), value: closeControlsVisible)
                    }
                    .frame(width: fullWidth, height: fullHeight, alignment: .topLeading)
                } else {
                    VStack(spacing: 0) {
                        topBarSection(safeTop: safeTop, fullHeight: fullHeight, isLandscape: false)

                        if isTablet && activePanel != .none {
                            tabletSplitLayout(geo: geo, activePanel: activePanel)
                        } else if !isTablet && showLyrics {
                            phoneLyricsLayout(geo: geo)
                        } else if !isTablet && showInlineQueue {
                            phoneQueueLayout(geo: geo, fullHeight: fullHeight)
                        } else {
                            centeredPlayerLayout(geo: geo, isTablet: isTablet)
                        }
                    }
                    .frame(width: fullWidth, height: fullHeight, alignment: .top)
                }
            }
            .frame(width: fullWidth, height: fullHeight)
            .clipped()

            DraggablePlayerSheet(
                fullWidth: fullWidth,
                fullHeight: fullHeight,
                restrictDragToTopBar: (!isTablet && (activePanel == .queue || (activePanel == .lyrics && !lyricsLines.isEmpty))),
                restrictDragMaxY: isPhoneLandscape ? 0 : (safeTop + 130),
                restrictDragLeftMaxX: landscapeLeftMaxX,
                isSliderActive: isScrubbing || isAdjustingVolume,
                dismissTrigger: dismissTrigger,
                onDismiss: {
                    onDragProgressChanged?(1.0)
                    onClose()
                },
                content: playerContent
            )
            .task(id: "\(player.currentTrack?.id ?? "")|\(animatedCoversEnabled)") {
                if motionCoverTrackId != player.currentTrack?.id || !animatedCoversEnabled {
                    motionCoverInfo = nil
                    motionCoverTrackId = player.currentTrack?.id
                }
                try? await Task.sleep(nanoseconds: 160_000_000)
                if !Task.isCancelled {
                    await loadTrackExtras()
                }
            }
            .task(id: "\(isPhoneLandscape)|\(activePanel == .lyrics)|\(player.isPlaying)|\(isScrubbing)|\(landscapeControlsPulse)") {
                guard isPhoneLandscape,
                      activePanel == .lyrics,
                      player.isPlaying,
                      !isScrubbing,
                      !UIAccessibility.isVoiceOverRunning else {
                    return
                }
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.48, dampingFraction: 0.88)) {
                    landscapeControlsVisible = false
                }
            }
            .onChange(of: player.isPlaying) { playing in
                if !playing {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                        landscapeControlsVisible = true
                    }
                } else {
                    landscapeControlsPulse &+= 1
                }
            }
            .onChange(of: player.duration) { newDur in
                guard newDur > 1.0,
                      let currentId = player.currentTrack?.id,
                      currentId == lyricsPendingDurationTrackId else {
                    return
                }
                lyricsPendingDurationTrackId = nil
                Task {
                    await loadTrackExtras(forceRefresh: false)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showQueueSheet) {
            QueueSheetView(serverURL: serverURL, onClose: { showQueueSheet = false })
        }
        .sheet(isPresented: $showAddToPlaylistSheet) {
            if let current = player.currentTrack {
                AddToPlaylistSheet(track: current, serverURL: serverURL)
                    .portAddToPlaylistSheetPresentation()
            }
        }
        .onAppear {
            PortPlayerHaptics.light.prepare()
            PortPlayerHaptics.medium.prepare()
            volumeManager.syncVolume()
            self.volume = volumeManager.volume
            if let track = player.currentTrack {
                self.isFavorite = FavoritesManager.shared.isFavorite(trackId: track.id)
            }
            if sessionManager.allowsOnlineRequests && !sessionManager.isOfflineMode,
               let tok = SessionManager.shared.currentToken, !tok.isEmpty {
                let srv = serverURL
                Task {
                    _ = await MusicService.shared.fetchFavorites(
                        serverURL: srv,
                        token: tok,
                        forceRefresh: true
                    )
                }
            }
        }
        .onReceive(FavoritesManager.shared.$favoritedTrackIds) { ids in
            if let trackId = player.currentTrack?.id {
                let trimmed = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
                self.isFavorite = ids.contains(trimmed)
            }
        }
        .onReceive(volumeManager.$volume) { newVolume in
            if !isAdjustingVolume {
                self.volume = newVolume
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            orientationTick &+= 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                orientationTick &+= 1
            }
        }
    }

    // MARK: - Obere Kopfleiste (Drag-Griff zentriert zum Herunterziehen + optionaler Close-Button auf iPad)
    private func topBarSection(safeTop: CGFloat, fullHeight: CGFloat, isLandscape: Bool = false) -> some View {
        let topDistance = isLandscape ? max(safeTop, 10) : (safeTop + 8)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad

        return VStack(spacing: 0) {
            Color.clear
                .frame(height: topDistance)

            ZStack {
                // Zentrierter Drag-Griff (Pill Handle) mit grosszuegiger 44pt Hit-Zone
                pullDownHandle
                    .frame(width: 140, height: isLandscape ? 32 : 28)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissTrigger += 1
                    }

                if isPad {
                    HStack {
                        Spacer()
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismissTrigger += 1
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white.opacity(0.85))
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.14))
                                .clipShape(Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    .padding(.horizontal, 28)
                }
            }
            .padding(.bottom, isLandscape ? 4 : 8)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Safe Area Hilfswert
    private var deviceSafeTop: CGFloat {
        let top = Self.resolveKeyWindowInsets().top
        if top > 0 { return top }
        let isPad = (UIDevice.current.userInterfaceIdiom == .pad)
        return isPad ? 24 : 50
    }

    // MARK: - Drag Handle
    public var pullDownHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.62))
            .frame(width: 50, height: 5)
            .shadow(color: Color.black.opacity(0.40), radius: 2.5, y: 1)
    }

    // MARK: - IPHONE LANDSCAPE LAYOUT (Big Picture & Apple Music 2-Spalten Split)
    private func phoneLandscapeLayout(geo: GeometryProxy, hwInsets: HardwareSafeInsets, activePanel: SidePanelMode) -> some View {
        let safeLeading = hwInsets.leading
        let safeTrailing = hwInsets.trailing
        let safeBottom = hwInsets.bottom
        let topPad = max(hwInsets.top + 12, 16)
        let availHeight = max(240, geo.size.height - topPad - safeBottom)
        let availWidth = max(300, geo.size.width - safeLeading - safeTrailing)
        let compact = availHeight < 370

        return Group {
            if activePanel == .none {
                let columnGap = min(32, availWidth * 0.042)
                let artSize = min(availHeight * 0.86, availWidth * 0.40, 310)
                let controlsWidth = min(420, max(250, availWidth - artSize - columnGap))
                let stackSpacing = min(14, max(6, availHeight * 0.026))

                HStack(alignment: .center, spacing: columnGap) {
                    artworkSection(maxSize: artSize)

                    VStack(spacing: stackSpacing) {
                        trackInfoSection
                        scrubberContent(fixedWidth: controlsWidth, compact: compact)
                        playbackControlsContent(compact: compact)
                        volumeSliderSection
                        bottomActionRow(compact: compact)
                    }
                    .frame(width: controlsWidth)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                let isLyricsPanel = (activePanel == .lyrics)
                let columnGap = min(28, availWidth * (isLyricsPanel ? 0.042 : 0.032))
                let leftWidth = isLyricsPanel
                    ? min(max(236, availWidth * 0.37), 312)
                    : min(max(255, availWidth * 0.41), 350)
                let miniArt = min(max(56, availHeight * 0.21), 78)
                let controlsShown = !isLyricsPanel || landscapeControlsVisible || !player.isPlaying || isScrubbing || UIAccessibility.isVoiceOverRunning
                let activeCoverSize = min(max(110, availHeight - 184), leftWidth * 0.80, 172)
                let idleCoverSize = min(max(166, availHeight * 0.66), leftWidth * 0.94, 240)
                let heroLyricsCover = controlsShown ? activeCoverSize : idleCoverSize
                let metaWidth = controlsShown ? leftWidth : min(leftWidth, max(heroLyricsCover, 200))
                let stackSpacing: CGFloat = isLyricsPanel
                    ? (controlsShown ? (availHeight < 345 ? 4 : 6) : 12)
                    : (availHeight < 345 ? 5 : 7)

                HStack(alignment: .center, spacing: columnGap) {
                    VStack(spacing: stackSpacing) {
                        Spacer(minLength: 0)

                        if isLyricsPanel {
                            artworkSection(maxSize: heroLyricsCover)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    revealLandscapeControls(toggleIfVisible: true)
                                }

                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(player.currentTrack?.title ?? "Kein Titel")
                                        .font(.system(size: controlsShown ? 15 : 17, weight: .bold))
                                        .tracking(-0.28)
                                        .foregroundColor(.white)
                                        .lineLimit(1)

                                    artistSubtitleButton(fontSize: controlsShown ? 12.5 : 14, chevronSize: 9.5)
                                }

                                Spacer(minLength: 4)

                                if controlsShown {
                                    trackActionCircleButtons
                                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                                }
                            }
                            .frame(width: metaWidth)

                            if controlsShown {
                                scrubberContent(fixedWidth: leftWidth, compact: true)
                                    .frame(width: leftWidth)
                                    .transition(.opacity.combined(with: .move(edge: .bottom)))

                                playbackControlsContent(compact: true, onInteract: { revealLandscapeControls() })
                                    .frame(width: leftWidth)
                                    .transition(.opacity.combined(with: .move(edge: .bottom)))

                                bottomActionRow(compact: true)
                                    .frame(width: leftWidth)
                                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                            }
                        } else {
                            HStack(alignment: .center, spacing: 10) {
                                artworkSection(maxSize: miniArt)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(player.currentTrack?.title ?? "Kein Titel")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)

                                    artistSubtitleButton(fontSize: 13, chevronSize: 10)
                                }

                                Spacer(minLength: 4)

                                trackActionCircleButtons
                            }
                            .frame(width: leftWidth)

                            scrubberContent(fixedWidth: leftWidth, compact: true)
                                .frame(width: leftWidth)

                            playbackControlsContent(compact: true)
                                .frame(width: leftWidth)

                            volumeSliderSection
                                .frame(width: leftWidth)

                            bottomActionRow(compact: true)
                                .frame(width: leftWidth)
                        }

                        Spacer(minLength: 0)
                    }
                    .frame(width: leftWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isLyricsPanel {
                            revealLandscapeControls(toggleIfVisible: true)
                        }
                    }
                    .animation(.spring(response: 0.46, dampingFraction: 0.87), value: controlsShown)

                    VStack(alignment: .leading, spacing: 0) {
                        if activePanel == .lyrics {
                            tabletLyricsColumn(compact: true, isTablet: false)
                        } else if activePanel == .queue {
                            tabletQueueColumn(compact: true)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.top, topPad)
        .padding(.leading, safeLeading)
        .padding(.trailing, safeTrailing)
        .padding(.bottom, safeBottom)
        .frame(width: geo.size.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    // MARK: - TABLET / IPAD 2-SPALTEN LAYOUT (Wenn Lyrics oder Warteschlange aktiv)
    private func tabletSplitLayout(geo: GeometryProxy, activePanel: SidePanelMode) -> some View {
        HStack(alignment: .center, spacing: min(56, geo.size.width * 0.06)) {
            // LINKE SPALTE: Cover-Artwork & Bedienelemente
            VStack(spacing: 20) {
                Spacer(minLength: 6)

                // Großes Albumcover im 1:1 Apple Music Format
                artworkSection(maxSize: min(geo.size.height * 0.44, 420))

                // Titel, Interpret & Favorit
                trackInfoSection

                // Scrubber mit negativer Restzeit (-M:SS)
                scrubberSection

                // Bedienelemente
                playbackControlsSection

                // Lautstärke-Regler
                volumeSliderSection

                // Untere Aktionszeile (Lyrics, AirPlay, Shuffle, Repeat, Queue)
                bottomActionRow

                Spacer(minLength: 12)
            }
            .frame(width: min(geo.size.width * 0.44, 460))

            // RECHTE SPALTE: Synchronisierte Karaoke Lyrics oder Warteschlange
            VStack(alignment: .leading, spacing: 0) {
                if activePanel == .lyrics {
                    tabletLyricsColumn(compact: false, isTablet: true)
                } else if activePanel == .queue {
                    tabletQueueColumn
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, min(48, geo.size.width * 0.05))
        .padding(.bottom, 24)
        .frame(width: geo.size.width)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    // MARK: - PHONE PORTRAIT LYRICS MODUS (Synchronisierter Songtext über den gesamten Bildschirm)
    private func phoneLyricsLayout(geo: GeometryProxy) -> some View {
        let contentWidth = min(geo.size.width - 52, 420)
        let lyricsWidth = min(geo.size.width - 28, 456)

        return VStack(spacing: 10) {
            // Kompakte Kopfzeile mit Mini-Cover, Song-Info, Künstler-Link & Favorit/Menü
            HStack(spacing: 12) {
                artworkSection(maxSize: 52)

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.currentTrack?.title ?? "Kein Titel")
                        .font(.system(size: 16.5, weight: .bold))
                        .tracking(-0.25)
                        .foregroundColor(.white)
                        .lineLimit(1)

                    artistSubtitleButton(fontSize: 13.5, chevronSize: 10)
                }

                Spacer(minLength: 6)

                trackActionCircleButtons
            }
            .frame(width: contentWidth)
            .padding(.top, 4)

            // Synchronisierter Apple-Music-Songtext mit Blur, Hervorstehen & Auto-Scroll
            tabletLyricsColumn(compact: false, isTablet: false)
                .frame(width: lyricsWidth)

            // Scrubber, Transport-Leiste & Aktionen unten
            VStack(spacing: 8) {
                scrubberContent(fixedWidth: contentWidth)
                    .frame(width: contentWidth)
                playbackControlsSection
                    .frame(width: contentWidth)
                bottomActionRow
                    .frame(width: contentWidth)
            }
            .frame(width: contentWidth)
            .padding(.bottom, max(geo.safeAreaInsets.bottom, 20))
        }
        .frame(width: geo.size.width)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    // MARK: - PHONE INLINE APPLE MUSIC QUEUE MODUS (Wiedergabe fortsetzen)
    private func phoneQueueLayout(geo: GeometryProxy, fullHeight: CGFloat) -> some View {
        let contentWidth = min(geo.size.width - 56, 420)
        let upcomingStart = min(player.queueIndex + 1, player.queue.count)
        let upcoming = Array(player.queue[upcomingStart...])

        return VStack(spacing: 12) {
            if !isQueueCompactHeaderCollapsed {
                queueCompactTrackHeader
                    .frame(width: contentWidth)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            queueFourActionPills
                .frame(width: contentWidth)

            VStack(alignment: .leading, spacing: 2) {
                Text("Wiedergabe fortsetzen")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                Text(upcoming.isEmpty ? "Keine weiteren Titel" : "Nächste \(upcoming.count) Titel")
                    .font(.system(size: 13.5))
                    .foregroundColor(Color.white.opacity(0.50))
            }
            .frame(width: contentWidth, alignment: .leading)
            .padding(.top, 4)

            if upcoming.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "music.note.list")
                        .font(.system(size: 34))
                        .foregroundColor(Color.white.opacity(0.30))
                    Text("Keine Titel in der Warteschlange")
                        .font(.system(size: 14))
                        .foregroundColor(Color.white.opacity(0.55))
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Color.clear
                        .frame(height: 1)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                        .onDisappear {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                isQueueCompactHeaderCollapsed = true
                            }
                        }
                        .onAppear {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                isQueueCompactHeaderCollapsed = false
                            }
                        }

                    ForEach(Array(upcoming.enumerated()), id: \.offset) { offset, item in
                        upcomingQueueRow(item: item, realIndex: upcomingStart + offset)
                    }
                    .onMove { fromOffsets, toOffset in
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.moveUpcomingQueueItem(fromOffsets: fromOffsets, toOffset: toOffset)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, .constant(.active))
            }

            VStack(spacing: 12) {
                scrubberContent(fixedWidth: contentWidth)
                    .frame(width: contentWidth)
                playbackControlsSection
                    .frame(width: contentWidth)
                volumeSliderSection
                    .frame(width: contentWidth)
                bottomActionRow
                    .frame(width: contentWidth)
            }
            .frame(width: contentWidth)
            .padding(.bottom, max(geo.safeAreaInsets.bottom, 18))
        }
        .frame(width: geo.size.width)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    private func upcomingQueueRow(item: Track, realIndex: Int) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            player.playQueueItem(at: realIndex, serverURL: serverURL)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 48, height: 48)
                    let resolved = resolveTrackCoverURL(item, serverURL: serverURL)
                    PortCachedAsyncImage(url: resolved) { img in
                        img
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } placeholder: {
                        Image(systemName: "music.note")
                            .font(.system(size: 15))
                            .foregroundColor(Color.white.opacity(0.35))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(item.artist)
                        .font(.system(size: 13))
                        .foregroundColor(Color.white.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer()
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 3, leading: 22, bottom: 3, trailing: 18))
        .contextMenu {
            Button(role: .destructive) {
                player.removeUpcomingQueueItem(at: realIndex)
            } label: {
                Label("Aus Warteschlange entfernen", systemImage: "trash")
            }
        }
    }

    private var queueCompactTrackHeader: some View {
        HStack(spacing: 12) {
            artworkSection(maxSize: 50)

            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentTrack?.title ?? "Kein Titel")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(player.currentTrack?.artist ?? "Unbekannter Interpret")
                    .font(.system(size: 13.5))
                    .foregroundColor(.white.opacity(0.62))
                    .lineLimit(1)
            }

            Spacer()

            trackActionCircleButtons
        }
        .padding(.top, 2)
    }

    private var queueFourActionPills: some View {
        let isLive = (player.currentTrack?.isLive == true)
        return HStack(spacing: 10) {
            Button {
                guard !isLive else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(!isLive && player.isShuffle ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(!isLive && player.isShuffle ? Color.white.opacity(0.90) : Color.white.opacity(0.14))
                    .clipShape(Capsule())
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(isLive)

            Button {
                guard !isLive else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.toggleRepeat()
            } label: {
                Image(systemName: !isLive && player.isRepeat ? "repeat.1" : "repeat")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(!isLive && player.isRepeat ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(!isLive && player.isRepeat ? Color.white.opacity(0.90) : Color.white.opacity(0.14))
                    .clipShape(Capsule())
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(isLive)

            Button {
                guard !isLive else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                autoplayEnabled.toggle()
            } label: {
                Image(systemName: "infinity")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(!isLive && autoplayEnabled ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(!isLive && autoplayEnabled ? Color.white.opacity(0.90) : Color.white.opacity(0.14))
                    .clipShape(Capsule())
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(isLive)
        }
    }

    // MARK: - ZENTRIERTER VOLLBILD PLAYER (Big Picture Modus sowohl für Phone als auch für iPad)
    private func centeredPlayerLayout(geo: GeometryProxy, isTablet: Bool) -> some View {
        let contentWidth = min(geo.size.width - (isTablet ? 96 : 56), isTablet ? 500 : 420)
        let artworkMax = isTablet ? min(contentWidth, geo.size.height * 0.44) : min(contentWidth, geo.size.height * 0.38)

        return VStack(spacing: min(16, geo.size.height * 0.022)) {
            Spacer(minLength: 2)

            // Großes Albumcover im 1:1 Apple Music Format (mit 10s Up-Next Vorschau)
            artworkSection(maxSize: artworkMax, containerWidth: geo.size.width, enableUpNextPreview: true)

            // Titel, Interpret & runde Aktionsbuttons (Favorit & Optionen)
            trackInfoSection
                .frame(width: contentWidth)

            // Scrubber mit Qualitäts-Chip ("High") und negativer Restzeit
            scrubberContent(fixedWidth: contentWidth)
                .frame(width: contentWidth)

            // Große Transport-Bedienelemente (Vorheriger, solider weißer Play/Pause-Button, Nächster)
            playbackControlsSection
                .frame(width: contentWidth)

            // Lautstärke-Schieberegler
            volumeSliderSection
                .frame(width: contentWidth)

            // Untere Aktionszeile (Lyrics, AirPlay, Shuffle, Repeat, Queue)
            bottomActionRow
                .frame(width: contentWidth)

            Spacer(minLength: max(geo.safeAreaInsets.bottom, 16))
        }
        .frame(width: geo.size.width, alignment: .center)
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    // MARK: - Album Cover mit Feder-Animation & 1:1 Format (Apple Music Standard)
    private func artworkSection(
        maxSize: CGFloat,
        containerWidth: CGFloat? = nil,
        enableUpNextPreview: Bool = false
    ) -> some View {
        let isLarge = maxSize > 100
        let cornerRadius: CGFloat = isLarge ? 14 : 8
        let trackKey = player.currentTrack?.id ?? "none"
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let artworkSpring: Animation = reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: 0.34, dampingFraction: 0.88)

        if isLarge {
            let fallbackURL = player.nowPlayingArtwork == nil
                ? player.currentTrack.flatMap { resolveTrackCoverURL($0, serverURL: serverURL) }
                : nil
            let activeMotion = (motionCoverTrackId == trackKey) ? motionCoverInfo : nil

            let makePrimaryCover = { (promotionPayload: PortUpNextPromotionPayload?) in
                PortAppleMusicArtworkView(
                    image: player.nowPlayingArtwork,
                    coverURL: fallbackURL,
                    motionCoverURL: activeMotion?.url,
                    motionFallbackURL: activeMotion?.fallbackURL,
                    animatedCoversEnabled: animatedCoversEnabled && player.currentTrack?.isLive != true,
                    trackKey: trackKey,
                    transitionDirection: player.lastTransitionDirection,
                    isPlaying: player.isPlaying,
                    cornerRadius: cornerRadius,
                    promotionPayload: promotionPayload
                )
                .frame(width: maxSize, height: maxSize)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { val in
                            if abs(val.translation.width) > abs(val.translation.height) * 1.4 {
                                var tx = Transaction()
                                tx.animation = nil
                                withTransaction(tx) {
                                    artworkDragOffset = val.translation.width
                                }
                            }
                        }
                        .onEnded { val in
                            if abs(val.translation.width) > abs(val.translation.height) * 1.4 {
                                let dx = val.translation.width
                                let velocityX = val.predictedEndTranslation.width - val.translation.width
                                if dx < -45 || velocityX < -60 {
                                    PortPlayerHaptics.triggerMedium()
                                    player.next(serverURL: serverURL)
                                } else if dx > 45 || velocityX > 60 {
                                    PortPlayerHaptics.triggerMedium()
                                    player.previous(serverURL: serverURL)
                                }
                            }
                            if artworkDragOffset != 0 {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                                    artworkDragOffset = 0
                                }
                            }
                        }
                )
            }

            if enableUpNextPreview {
                return AnyView(
                    PortUpNextBigCoverSection(
                        maxSize: maxSize,
                        containerWidth: containerWidth ?? maxSize,
                        cornerRadius: cornerRadius,
                        trackKey: trackKey,
                        serverURL: serverURL,
                        artworkDragOffset: artworkDragOffset,
                        onSelectNext: {
                            PortPlayerHaptics.triggerMedium()
                            player.next(serverURL: serverURL)
                        },
                        primaryCover: makePrimaryCover
                    )
                )
            }

            return AnyView(
                makePrimaryCover(nil)
                    .offset(x: artworkDragOffset)
            )
        }

        return AnyView(
            ZStack(alignment: .center) {
                if let artwork = player.nowPlayingArtwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: maxSize, height: maxSize)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                } else {
                    let resolved = player.currentTrack.flatMap { resolveTrackCoverURL($0, serverURL: serverURL) }
                    PortCachedAsyncImage(url: resolved) { image in
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: maxSize, height: maxSize)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    } placeholder: {
                        ZStack {
                            Color.white.opacity(0.08)
                            Image(systemName: "music.note")
                                .font(.system(size: 20))
                                .foregroundColor(Color.white.opacity(0.35))
                        }
                        .frame(width: maxSize, height: maxSize)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    }
                }
            }
            .id("artwork_\(trackKey)")
            .transition(.opacity)
            .animation(artworkSpring, value: trackKey)
            .frame(width: maxSize, height: maxSize)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
            )
        )
    }

    // MARK: - Titel, Interpret, Qualitäts-Chip & Favorit
    public var trackInfoSection: some View {
        let trackKey = player.currentTrack?.id ?? "none"
        let metaSpring: Animation = UIAccessibility.isReduceMotionEnabled
            ? .easeOut(duration: 0.14)
            : .spring(response: 0.30, dampingFraction: 0.90)

        return HStack(alignment: .center, spacing: 14) {
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(player.currentTrack?.title ?? "Kein Titel")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(-0.35)
                        .foregroundColor(Color.white)
                        .lineLimit(1)

                    artistSubtitleButton(fontSize: 16, chevronSize: 11)
                }
                .id("track_meta_\(trackKey)")
                .transition(.portTrackSlide(direction: player.lastTransitionDirection, distance: 18, scale: 0.98))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .animation(metaSpring, value: trackKey)

            // Runde Aktionsbuttons rechts: Favorit & Optionen (Apple Music Kreis-Stil)
            trackActionCircleButtons
        }
        .frame(maxWidth: .infinity)
    }

    private var trackActionCircleButtons: some View {
        let isDeviceLocal = (player.currentTrack?.isDeviceLocal == true)

        return HStack(spacing: 10) {
            if player.currentTrack?.isLive != true && !isDeviceLocal {
                Button(action: {
                    guard let track = player.currentTrack else { return }
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.impactOccurred()
                    isFavorite.toggle()
                    let targetState = isFavorite
                    FavoritesManager.shared.enqueueMutation(track: track, isFavorite: targetState)
                    Task {
                        let token = SessionManager.shared.currentToken
                        _ = await MusicService.shared.toggleFavorite(
                            track: track,
                            desiredState: targetState,
                            serverURL: serverURL,
                            token: token
                        )
                    }
                }) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                            .frame(width: 34, height: 34)

                        Image(systemName: isFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(isFavorite ? Color(hex: "#fc3c44") : Color.white)
                    }
                }
                .buttonStyle(PlainButtonStyle())
            }

            Menu {
                if let current = player.currentTrack {
                    if current.isDeviceLocal {
                        Label("Lokale Handy-Datei (nur Gerät)", systemImage: "iphone")
                    } else {
                        if offlineManager.isDownloaded(trackId: current.id) {
                            Button(role: .destructive, action: {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                offlineManager.removeDownload(trackId: current.id)
                            }) {
                                Label("Offline-Download entfernen", systemImage: "trash")
                            }
                        } else if offlineManager.isDownloading(trackId: current.id) {
                            Button(action: {}) {
                                Label("Wird heruntergeladen...", systemImage: "arrow.down.circle")
                            }
                            .disabled(true)
                        } else if !current.isLive {
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task {
                                    await offlineManager.downloadTrack(
                                        track: current,
                                        serverURL: serverURL,
                                        token: SessionManager.shared.currentToken
                                    )
                                }
                            }) {
                                Label("Offline speichern", systemImage: "arrow.down.circle")
                            }
                        }

                        Divider()
                    }
                }

                if let cur = player.currentTrack, !cur.isLive, !cur.isDeviceLocal {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await loadTrackExtras(forceRefresh: true) }
                    }) {
                        Label("Songtext neu laden", systemImage: "arrow.clockwise")
                    }

                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showAddToPlaylistSheet = true
                    }) {
                        Label("Zu Playlist hinzufügen", systemImage: "text.badge.plus")
                    }
                }

                if let cur = player.currentTrack, !cur.isLive, !cur.isDeviceLocal {
                    let resolvedArtists = cur.resolvedArtists
                    if resolvedArtists.count == 1, let singleArtist = resolvedArtists.first {
                        Button(action: {
                            navigateToArtist(singleArtist)
                        }) {
                            Label("Zum Künstler: \(singleArtist)", systemImage: "person.fill")
                        }
                    } else if resolvedArtists.count > 1 {
                        Menu {
                            ForEach(resolvedArtists, id: \.self) { artistName in
                                Button(action: {
                                    navigateToArtist(artistName)
                                }) {
                                    Label(artistName, systemImage: "person.fill")
                                }
                            }
                        } label: {
                            Label("Zum Künstler", systemImage: "person.2.fill")
                        }
                    }
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 34, height: 34)

                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(Color.white)
                }
            }
            .buttonStyle(PlainButtonStyle())
        }
    }

    // MARK: - Scrubber mit negativer Restzeit (-M:SS)
    public var scrubberSection: some View {
        scrubberContent(fixedWidth: nil)
    }

    @ViewBuilder
    private func scrubberContent(fixedWidth: CGFloat?, compact: Bool = false) -> some View {
        FullscreenScrubberView(
            isScrubbing: $isScrubbing,
            fixedWidth: fixedWidth,
            serverURL: serverURL,
            compactLandscape: compact
        )
    }

    // MARK: - Playback Controls (Exakt wie im Screenshot media_1794856506477_d5bf729e.jpg)
    public var playbackControlsSection: some View {
        playbackControlsContent(compact: false)
    }

    private func playbackControlsContent(compact: Bool, onInteract: (() -> Void)? = nil) -> some View {
        let skipSize: CGFloat = compact ? 21 : 28
        let playSize: CGFloat = compact ? 31 : 42

        return HStack(spacing: 0) {
            // 1. Vorheriger Song (|◀◀ mit Apple-Highlight & Federdruck)
            Button(action: {
                PortPlayerHaptics.triggerLight()
                onInteract?()
                player.previous(serverURL: serverURL)
            }) {
                Image(systemName: "backward.fill")
                    .font(.system(size: skipSize, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: compact ? 38 : 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PortTransportButtonStyle(circleSize: compact ? 42 : 56))

            // 2. Play / Pause Haupt-Button (weicher Symbol-Wechsel + Druckfeedback)
            Button(action: {
                PortPlayerHaptics.triggerMedium()
                onInteract?()
                player.togglePlayPause()
            }) {
                ZStack {
                    if player.isBuffering {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(compact ? 1.0 : 1.2)
                            .transition(.opacity)
                    } else {
                        playPauseSymbol(size: playSize, isPlaying: player.isPlaying)
                            .offset(x: player.isPlaying ? 0 : 2)
                            .animation(.spring(response: 0.28, dampingFraction: 0.68), value: player.isPlaying)
                    }
                }
                .animation(.easeOut(duration: 0.16), value: player.isBuffering)
                .frame(maxWidth: .infinity)
                .frame(height: compact ? 42 : 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(PortTransportButtonStyle(circleSize: compact ? 48 : 68))

            // 3. Nächster Song (▶▶| mit Apple-Highlight & Federdruck)
            Button(action: {
                PortPlayerHaptics.triggerLight()
                onInteract?()
                player.next(serverURL: serverURL)
            }) {
                Image(systemName: "forward.fill")
                    .font(.system(size: skipSize, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: compact ? 38 : 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PortTransportButtonStyle(circleSize: compact ? 42 : 56))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? 0 : 4)
    }

    @ViewBuilder
    private func playPauseSymbol(size: CGFloat, isPlaying: Bool) -> some View {
        if #available(iOS 17.0, *) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size, weight: .bold))
                .foregroundColor(.white)
                .contentTransition(.symbolEffect(.replace))
        } else {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size, weight: .bold))
                .foregroundColor(.white)
        }
    }

    // MARK: - Untere Aktionsleiste (Apple Music: Lyrics, AirPlay, Queue)
    public var bottomActionRow: some View {
        bottomActionRow(compact: false)
    }

    private func bottomActionRow(compact: Bool) -> some View {
        let isLyricsDisabled = (player.currentTrack?.isLive == true || player.currentTrack?.isDeviceLocal == true)
        let activePanel = resolvedActivePanel
        let isLyricsActive = !isLyricsDisabled && activePanel == .lyrics
        let isQueueActive = activePanel == .queue
        let btnSide: CGFloat = compact ? 34 : 40
        let iconSize: CGFloat = compact ? 17 : 19

        return HStack(spacing: 0) {
            // 1. Lyrics Toggle (quote.bubble)
            Button(action: {
                guard !isLyricsDisabled else { return }
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
                toggleSidePanel(.lyrics)
            }) {
                Image(systemName: isLyricsActive ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundColor(isLyricsActive ? .white : Color.white.opacity(isLyricsDisabled ? 0.25 : 0.68))
                    .frame(width: btnSide, height: btnSide)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(isLyricsActive ? 0.22 : 0.0))
                    )
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .disabled(isLyricsDisabled)

            // 2. Native AirPlay Audio-Picker
            PortAirPlayRouteButton()
                .frame(width: btnSide, height: btnSide)
                .frame(maxWidth: .infinity)

            // 3. Queue Toggle (list.bullet - Apple Music Inline Queue)
            Button(action: {
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
                toggleSidePanel(.queue)
            }) {
                Image(systemName: "list.bullet")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundColor(isQueueActive ? .white : Color.white.opacity(0.68))
                    .frame(width: btnSide, height: btnSide)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(isQueueActive ? 0.22 : 0.0))
                    )
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? 1 : 6)
    }

    // MARK: - Lautstärke-Regler mit Lautsprecher-Icon (Apple Music Stil ohne Knopf)
    public var volumeSliderSection: some View {
        HStack(spacing: 12) {
            Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                .font(.system(size: 13))
                .foregroundColor(Color.white.opacity(0.55))
                .frame(width: 20)

            GeometryReader { vGeo in
                let vWidth = vGeo.size.width
                let vPct = CGFloat(max(0.0, min(1.0, volume)))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 5)

                    Capsule()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: max(0, vWidth * vPct), height: 5)
                }
                .frame(height: 20)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { val in
                            isAdjustingVolume = true
                            let pct = Float(max(0.0, min(1.0, val.location.x / vWidth)))
                            volume = pct
                            volumeManager.setVolume(pct)
                        }
                        .onEnded { _ in
                            isAdjustingVolume = false
                        }
                )
            }
            .frame(height: 20)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 13))
                .foregroundColor(Color.white.opacity(0.55))
                .frame(width: 20)
        }
    }

    // MARK: - Tablet / Landscape Rechte Spalte: Synchronisierte Karaoke Lyrics
    private var tabletLyricsColumn: some View {
        tabletLyricsColumn(compact: false, isTablet: false)
    }

    private func tabletLyricsColumn(compact: Bool, isTablet: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            if isLoadingLyrics {
                VStack(spacing: 12) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    Text("Lade Songtext...")
                        .font(.system(size: compact ? 13 : 14))
                        .foregroundColor(Color.white.opacity(0.50))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lyricsLines.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: compact ? 30 : 38))
                        .foregroundColor(Color.white.opacity(0.30))
                    Text("Keine Lyrics für diesen Song gefunden")
                        .font(.system(size: compact ? 14 : 16, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                    if let cur = player.currentTrack, !cur.isLive, !cur.isDeviceLocal, !sessionManager.isOfflineMode {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task { await loadTrackExtras(forceRefresh: true) }
                        }) {
                            Label("Erneut suchen", systemImage: "arrow.clockwise")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Color.white.opacity(0.85))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.12))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PortAppleMusicLyricsView(
                    lyricsLines: lyricsLines,
                    lyricsSizeScale: lyricsSizeScale,
                    compact: compact,
                    isTablet: isTablet,
                    onSeek: { player.seek(to: $0) }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Tablet / Landscape Rechte Spalte: Warteschlange
    private var tabletQueueColumn: some View {
        tabletQueueColumn(compact: false)
    }

    private func tabletQueueColumn(compact: Bool) -> some View {
        let coverSide: CGFloat = compact ? 38 : 44

        return VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            Text("Warteschlange")
                .font(.system(size: compact ? 16.5 : 19, weight: .bold))
                .foregroundColor(.white)
                .padding(.top, compact ? 0 : 4)

            queueFourActionPills

            if player.queue.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: compact ? 30 : 38))
                        .foregroundColor(Color.white.opacity(0.30))
                    Text("Keine Titel in der Warteschlange")
                        .font(.system(size: compact ? 13 : 14))
                        .foregroundColor(Color.white.opacity(0.50))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: compact ? 6 : 8) {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { index, item in
                            let isCurrent = (index == player.queueIndex)
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.playQueueItem(at: index, serverURL: serverURL)
                            }) {
                                HStack(spacing: compact ? 10 : 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(Color.white.opacity(0.08))
                                            .frame(width: coverSide, height: coverSide)

                                        let resolved = resolveTrackCoverURL(item, serverURL: serverURL)
                                        PortCachedAsyncImage(url: resolved) { img in
                                            img.resizable().aspectRatio(contentMode: .fill)
                                                .frame(width: coverSide, height: coverSide)
                                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                        } placeholder: {
                                            Image(systemName: "music.note")
                                                .font(.system(size: 14))
                                                .foregroundColor(Color.white.opacity(0.40))
                                        }
                                    }
                                    .frame(width: coverSide, height: coverSide)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: compact ? 13.5 : 14, weight: isCurrent ? .bold : .medium))
                                            .foregroundColor(Color.white)
                                            .lineLimit(1)
                                        Text(item.artist)
                                            .font(.system(size: compact ? 11.5 : 12))
                                            .foregroundColor(Color.white.opacity(0.60))
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    if isCurrent {
                                        Image(systemName: "waveform")
                                            .font(.system(size: compact ? 13 : 14, weight: .bold))
                                            .foregroundColor(Color.white)
                                    }
                                }
                                .padding(compact ? 8 : 10)
                                .background(Color.white.opacity(isCurrent ? 0.12 : 0.04))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                    .padding(.vertical, compact ? 4 : 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Phone Lyrics Section (Unten im Scrollbereich des Handys)
    private var phoneLyricsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Songtext")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(Color.white.opacity(0.85))

                Spacer()

                if !lyricsLines.isEmpty {
                    Text("\(lyricsLines.count) Zeilen")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.45))
                }

                if let cur = player.currentTrack, !cur.isLive, !cur.isDeviceLocal, !sessionManager.isOfflineMode {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await loadTrackExtras(forceRefresh: true) }
                    }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.55))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(isLoadingLyrics)
                }
            }

            if isLoadingLyrics {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    Text("Lade Songtext...")
                        .font(.system(size: 13))
                        .foregroundColor(Color.white.opacity(0.50))
                }
                .padding(.vertical, 16)
            } else if lyricsLines.isEmpty {
                Text("Keine Lyrics für diesen Song gefunden")
                    .font(.system(size: 13))
                    .foregroundColor(Color.white.opacity(0.50))
                    .padding(.vertical, 16)
            } else {
                FullscreenSyncedLyricsCompactList(
                    lyricsLines: lyricsLines,
                    onSeek: { player.seek(to: $0) }
                )
                .padding(.vertical, 8)
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func loadTrackExtras(forceRefresh: Bool = false) async {
        guard let track = player.currentTrack else { return }
        let isSameTrack = (self.loadedLyricsTrackId == track.id)

        if track.isDeviceLocal {
            await MainActor.run {
                self.isFavorite = false
                self.lyricsLines = []
                self.loadedLyricsTrackId = track.id
                self.lyricsPendingDurationTrackId = nil
                self.isLoadingLyrics = false
            }
            return
        }

        // Favoriten-Status (inkl. Offline-Vormerkung) sofort synchronisieren
        let localFav = FavoritesManager.shared.isFavorite(trackId: track.id)
        await MainActor.run {
            self.isFavorite = localFav
            if !isSameTrack {
                self.loadedLyricsTrackId = track.id
                self.lyricsPendingDurationTrackId = nil
                self.lyricsLines = []
            }
        }

        // Lokal gespeicherte Offline-Lyrics off-MainActor ohne Main-Thread-I/O laden
        let lyricsCandidateURLs = OfflineDownloadManager.shared.localLyricsCandidateURLs(for: track.id)
        let cachedLocalLrc: String? = forceRefresh ? nil : await Task.detached(priority: .utility) {
            for url in lyricsCandidateURLs {
                if let content = try? String(contentsOf: url, encoding: .utf8),
                   !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return content
                }
            }
            return nil
        }.value
        guard !Task.isCancelled, self.player.currentTrack?.id == track.id else { return }
        if let localRaw = cachedLocalLrc {
            let parsedLocal = await Task.detached(priority: .utility) {
                parseLRC(localRaw)
            }.value
            guard !Task.isCancelled, self.player.currentTrack?.id == track.id else { return }
            await MainActor.run {
                self.lyricsLines = parsedLocal
                self.lyricsPendingDurationTrackId = nil
                self.isLoadingLyrics = false
            }
        }

        let token = SessionManager.shared.currentToken
        if sessionManager.isOfflineMode {
            if cachedLocalLrc == nil && !isSameTrack {
                await MainActor.run {
                    self.lyricsLines = []
                    self.isLoadingLyrics = false
                }
            }
            return
        }

        async let serverFavTask = MusicService.shared.checkIsFavorite(
            trackId: track.id,
            serverURL: serverURL,
            token: token,
            forceRefresh: true
        )
        let shouldLoadMotion = animatedCoversEnabled && !track.isLive && !track.isDeviceLocal
        async let motionCoverTask: MusicService.AppleMotionCoverInfo? = shouldLoadMotion
            ? MusicService.shared.fetchMotionCover(for: track, serverURL: serverURL, token: token)
            : nil

        if cachedLocalLrc != nil {
            let (serverFav, resolvedMotion) = await (serverFavTask, motionCoverTask)
            guard !Task.isCancelled, self.player.currentTrack?.id == track.id else { return }
            await MainActor.run {
                self.isFavorite = serverFav
                self.motionCoverTrackId = track.id
                self.motionCoverInfo = resolvedMotion
            }
            return
        }

        let effectiveDuration: Double? = await MainActor.run {
            let raw = track.durationSeconds > 0 ? track.durationSeconds : (player.duration > 1.0 ? player.duration : 0.0)
            return raw > 1.0 ? raw : nil
        }

        await MainActor.run {
            self.isLoadingLyrics = true
            if !forceRefresh && effectiveDuration == nil {
                self.lyricsPendingDurationTrackId = track.id
            } else {
                self.lyricsPendingDurationTrackId = nil
            }
        }
        async let lyricsTask = MusicService.shared.fetchLyrics(
            trackId: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationSeconds: effectiveDuration,
            forceRefresh: forceRefresh,
            serverURL: serverURL,
            token: token
        )
        let (serverFav, rawLrc, resolvedMotion) = await (serverFavTask, lyricsTask, motionCoverTask)
        guard !Task.isCancelled, self.player.currentTrack?.id == track.id else { return }
        await MainActor.run {
            self.isFavorite = serverFav
            self.motionCoverTrackId = track.id
            self.motionCoverInfo = resolvedMotion
        }

        if let rawLrc {
            let parsed = parseLRC(rawLrc)
            if !parsed.isEmpty {
                if OfflineDownloadManager.shared.isDownloaded(trackId: track.id) {
                    OfflineDownloadManager.shared.saveLyrics(rawLrc, for: track.id)
                }
                await MainActor.run {
                    self.lyricsLines = parsed
                }
            } else if !isSameTrack && !forceRefresh {
                await MainActor.run {
                    self.lyricsLines = []
                }
            }
        } else if !isSameTrack && !forceRefresh {
            await MainActor.run {
                self.lyricsLines = []
            }
        }
        await MainActor.run {
            self.isLoadingLyrics = false
        }
    }

    @ViewBuilder
    private func artistSubtitleButton(fontSize: CGFloat, chevronSize: CGFloat) -> some View {
        let artists: [String] = {
            guard let cur = player.currentTrack, !cur.isLive, !cur.isDeviceLocal else { return [] }
            return cur.resolvedArtists
        }()

        let labelContent = HStack(spacing: 4) {
            Text(player.currentTrack?.artist ?? "Unbekannter Interpret")
                .font(.system(size: fontSize, weight: .regular))
                .foregroundColor(Color.white.opacity(0.75))
                .lineLimit(1)
            if !artists.isEmpty {
                Image(systemName: "chevron.right")
                    .font(.system(size: chevronSize, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.45))
            }
        }

        if let cur = player.currentTrack, !cur.isLive, !cur.isDeviceLocal {
            if artists.count > 1 {
                Menu {
                    ForEach(artists, id: \.self) { artistName in
                        Button(action: {
                            navigateToArtist(artistName)
                        }) {
                            Label(artistName, systemImage: "person.fill")
                        }
                    }
                } label: {
                    labelContent
                }
                .buttonStyle(PlainButtonStyle())
            } else {
                Button(action: {
                    if let single = artists.first {
                        navigateToArtist(single)
                    }
                }) {
                    labelContent
                }
                .buttonStyle(PlainButtonStyle())
            }
        } else {
            labelContent
        }
    }

    private func navigateToArtist(_ artistName: String) {
        guard let cur = player.currentTrack, !cur.isLive else { return }
        let name = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.lowercased() != "unbekannter interpret" else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onClose()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NotificationCenter.default.post(
                name: .portMusicNavigateToArtist,
                object: nil,
                userInfo: ["name": name]
            )
        }
    }
}

private func formatPlayerSeconds(_ seconds: Double) -> String {
    let sec = Int(max(0, seconds))
    let m = sec / 60
    let s = sec % 60
    return String(format: "%d:%02d", m, s)
}

private func activeLyricLineId(in lines: [LyricLine], at time: Double) -> String? {
    guard let idx = portActiveLyricIndex(in: lines, at: time) else {
        return nil
    }
    return lines[idx].id
}

// MARK: - Weichgezeichneter Album-Hintergrund (Vorgerendert + Equatable isoliert: 0 Live-Blur-Stall beim Öffnen)
private struct FullscreenBackgroundLayer: View, Equatable {
    let blurredBackdrop: UIImage?
    let artwork: UIImage?
    let coverURL: URL?
    let width: CGFloat
    let height: CGFloat

    static func == (lhs: FullscreenBackgroundLayer, rhs: FullscreenBackgroundLayer) -> Bool {
        lhs.blurredBackdrop === rhs.blurredBackdrop &&
        lhs.artwork === rhs.artwork &&
        lhs.coverURL == rhs.coverURL &&
        lhs.width == rhs.width &&
        lhs.height == rhs.height
    }

    var body: some View {
        ZStack {
            Color(hex: "#121215")
                .frame(width: width, height: height)

            if !UIAccessibility.isReduceTransparencyEnabled {
                Group {
                    if let blurredBackdrop {
                        Image(uiImage: blurredBackdrop)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: width, height: height)
                            .opacity(0.62)
                    } else if let artwork = artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: width, height: height)
                            .opacity(0.24)
                    } else {
                        PortCachedAsyncImage(url: coverURL) { image in
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: width, height: height)
                                .opacity(0.24)
                        } placeholder: {
                            Color.clear
                        }
                    }
                }
                .frame(width: width, height: height)
                .clipped()
            }

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.28), location: 0.0),
                    .init(color: Color.black.opacity(0.42), location: 0.48),
                    .init(color: Color.black.opacity(0.76), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .clipped()
    }
}

// MARK: - GPU-isolierter Drag-to-Dismiss Container (O(1) Transform ohne Content- oder TabView-Redraw)
private struct DraggablePlayerSheet<Content: View>: View {
    let fullWidth: CGFloat
    let fullHeight: CGFloat
    let restrictDragToTopBar: Bool
    let restrictDragMaxY: CGFloat
    var restrictDragLeftMaxX: CGFloat? = nil
    let isSliderActive: Bool
    let dismissTrigger: Int
    let onDismiss: () -> Void
    let content: Content

    private enum AxisLock {
        case undecided
        case vertical
        case ignored
    }

    @State private var dragOffset: CGFloat = 0.0
    @State private var isDismissing: Bool = false
    @State private var axisLock: AxisLock = .undecided
    @State private var anchorOffsetY: CGFloat = 0.0

    private func performDismiss() {
        guard !isDismissing else { return }
        isDismissing = true
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
            dragOffset = fullHeight + 48
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onDismiss()
        }
    }

    var body: some View {
        let isActivelyPulled = dragOffset > 0.5
        let backdropProgress = min(1.0, max(0.0, dragOffset / max(1.0, fullHeight * 0.65)))
        let backdropOpacity = isActivelyPulled ? (0.48 * Double(1.0 - backdropProgress)) : 0.0

        ZStack(alignment: .top) {
            Color.black
                .opacity(backdropOpacity)
                .frame(width: fullWidth, height: fullHeight)
                .allowsHitTesting(false)

            content
                .frame(width: fullWidth, height: fullHeight)
                .modifier(ConditionalDragCornerRadiusModifier(active: isActivelyPulled, radius: 40.0))
                .offset(y: max(0.0, dragOffset))
        }
        .frame(width: fullWidth, height: fullHeight)
        .simultaneousGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { val in
                    guard !isDismissing else { return }
                    if isSliderActive {
                        axisLock = .ignored
                        return
                    }

                    let dx = val.translation.width
                    let dy = val.translation.height

                    if axisLock == .undecided {
                        let inTopZone = val.startLocation.y <= restrictDragMaxY
                        let inLeftZone = restrictDragLeftMaxX.map { val.startLocation.x <= $0 } ?? false
                        if restrictDragToTopBar && !inTopZone && !inLeftZone {
                            axisLock = .ignored
                            return
                        }
                        let dist = hypot(dx, dy)
                        guard dist >= 10 else { return }
                        if dy > 0 && abs(dy) > abs(dx) * 1.15 {
                            axisLock = .vertical
                            anchorOffsetY = dy
                        } else {
                            axisLock = .ignored
                            return
                        }
                    }

                    guard axisLock == .vertical else { return }
                    let adjusted = max(0.0, dy - anchorOffsetY)
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        dragOffset = adjusted
                    }
                }
                .onEnded { val in
                    defer {
                        axisLock = .undecided
                        anchorOffsetY = 0.0
                    }
                    guard !isDismissing, axisLock == .vertical else { return }
                    let dy = max(0.0, val.translation.height - anchorOffsetY)
                    let velocityY = val.predictedEndTranslation.height - val.translation.height
                    if dy > 110 || (dy > 48 && velocityY > 140) {
                        performDismiss()
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            dragOffset = 0.0
                        }
                    }
                }
        )
        .onChange(of: dismissTrigger) { _ in
            performDismiss()
        }
        .onAppear {
            dragOffset = 0.0
            isDismissing = false
            axisLock = .undecided
            anchorOffsetY = 0.0
        }
    }
}

// MARK: - 10s Up-Next Big Cover Vorschau (Chroma-Stil, isoliert für Progress-Ticks)
private struct PortUpNextCoverCardView: View {
    let track: Track
    let coverURL: URL?
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        let resolvedImage = coverURL.flatMap { PortImageCache.shared.imageFromMemory(for: $0) }
        ZStack(alignment: .bottomLeading) {
            if let img = resolvedImage {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                PortCachedAsyncImage(url: coverURL) { image in
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipped()
                } placeholder: {
                    ZStack {
                        Color(white: 0.12)
                        Image(systemName: "music.note")
                            .font(.system(size: 46))
                            .foregroundColor(.white.opacity(0.35))
                    }
                    .frame(width: size, height: size)
                }
            }

            LinearGradient(
                gradient: Gradient(colors: [
                    Color.black.opacity(0.0),
                    Color.black.opacity(0.35),
                    Color.black.opacity(0.84)
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: size * 0.56)

            VStack(alignment: .leading, spacing: 3) {
                Text("ALS NÄCHSTES")
                    .font(.system(size: 14.5, weight: .bold))
                    .tracking(1.9)
                    .foregroundColor(.white.opacity(0.75))

                Text(track.title)
                    .font(.system(size: 23.0, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text(track.artist)
                    .font(.system(size: 19.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.78))
                    .lineLimit(1)
            }
            .padding(.horizontal, 19)
            .padding(.bottom, 17)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.white.opacity(0.22), lineWidth: 1.0)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 26, x: -4, y: 14)
    }
}

private struct PortUpNextBigCoverSection<PrimaryCover: View>: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var progress = AudioPlayerProgress.shared
    @AppStorage("player_upnext_cover_preview_enabled") private var upNextCoverPreviewEnabled: Bool = true

    let maxSize: CGFloat
    let containerWidth: CGFloat
    let cornerRadius: CGFloat
    let trackKey: String
    let serverURL: String
    let artworkDragOffset: CGFloat
    let onSelectNext: () -> Void
    let primaryCover: (_ promotionPayload: PortUpNextPromotionPayload?) -> PrimaryCover

    @State private var isPreviewActive: Bool = false
    @State private var pinnedPreviewTrack: Track? = nil
    @State private var lastSeenTrackKey: String = ""
    @State private var upcomingPromotionId: UUID = UUID()
    @State private var activePromotionPayload: PortUpNextPromotionPayload? = nil
    @State private var lastDiagKey: String = ""

    private var upcomingTrack: Track? {
        player.upcomingPreviewTrack
    }

    private func computeCanUsePreview() -> Bool {
        upNextCoverPreviewEnabled &&
        !UIAccessibility.isReduceMotionEnabled &&
        player.currentTrack?.isLive != true &&
        player.duration >= 18.0 &&
        upcomingTrack != nil
    }

    private func computeShouldPreparePreview(currentTime: Double) -> Bool {
        guard computeCanUsePreview(), currentTime >= 1.0 else {
            return false
        }
        let remaining = max(0.0, player.duration - currentTime)
        return remaining <= 14.0
    }

    private func computeShouldShowPreview(currentTime: Double) -> Bool {
        guard computeCanUsePreview(), currentTime >= 1.0 else {
            return false
        }
        let remaining = max(0.0, player.duration - currentTime)
        if isPreviewActive {
            return remaining <= 10.8
        }
        return remaining <= 10.0
    }

    private func logUpNextOnce(key: String, message: String) {
        guard lastDiagKey != key else { return }
        lastDiagKey = key
        DebugLogStore.shared.log(tag: "upnext", category: .stream, message: message)
    }

    private func logBlockedReasonIfNearEnd(currentTime: Double) {
        guard player.duration > 0, player.currentTrack?.isLive != true else { return }
        let remaining = max(0.0, player.duration - currentTime)
        guard remaining <= 11.5 else { return }

        if !upNextCoverPreviewEnabled {
            logUpNextOnce(key: "\(trackKey)|disabled", message: "Vorschau aus (Einstellung deaktiviert)")
        } else if UIAccessibility.isReduceMotionEnabled {
            logUpNextOnce(key: "\(trackKey)|reduceMotion", message: "Vorschau aus (iOS Bewegung reduzieren aktiv)")
        } else if player.duration < 18.0 {
            logUpNextOnce(key: "\(trackKey)|short", message: "Vorschau übersprungen: Dauer \(String(format: "%.1f", player.duration))s < 18s")
        } else if upcomingTrack == nil {
            logUpNextOnce(
                key: "\(trackKey)|nilUpcoming",
                message: "Vorschau übersprungen (upcoming=nil): qIdx=\(player.queueIndex)/\(player.queue.count) shuffle=\(player.isShuffle) repeat=\(player.isRepeat) jam=\(JamManager.shared.isInJam) offline=\(SessionManager.shared.isOfflineMode) online=\(SessionManager.shared.allowsOnlineRequests)"
            )
        }
    }

    private func syncTrackChange(to newKey: String) {
        let promotedTarget = (isPreviewActive && pinnedPreviewTrack?.id == newKey) ? pinnedPreviewTrack : nil
        let promoPayload: PortUpNextPromotionPayload? = promotedTarget.map {
            PortUpNextPromotionPayload(
                id: upcomingPromotionId,
                title: $0.title,
                artist: $0.artist,
                containerWidth: containerWidth,
                dragOffset: artworkDragOffset
            )
        }

        var tx = Transaction()
        tx.disablesAnimations = true
        tx.animation = nil
        withTransaction(tx) {
            lastSeenTrackKey = newKey
            activePromotionPayload = promoPayload
            isPreviewActive = false
            pinnedPreviewTrack = nil
            lastDiagKey = ""
        }

        if let promo = promoPayload {
            DebugLogStore.shared.log(tag: "upnext", category: .stream, message: "Cover-Promotion gestartet -> '\(promo.title)'")
        }
    }

    private func evaluatePreviewState(at newTime: Double) {
        if trackKey != lastSeenTrackKey {
            syncTrackChange(to: trackKey)
        }

        let shouldShow = computeShouldShowPreview(currentTime: newTime)
        if shouldShow {
            if pinnedPreviewTrack == nil, let candidate = upcomingTrack {
                var tx = Transaction()
                tx.disablesAnimations = true
                tx.animation = nil
                withTransaction(tx) {
                    pinnedPreviewTrack = candidate
                    upcomingPromotionId = UUID()
                    activePromotionPayload = nil
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    if self.computeShouldShowPreview(currentTime: self.progress.currentTime),
                       let activeCandidate = self.pinnedPreviewTrack {
                        let rem = max(0.0, self.player.duration - self.progress.currentTime)
                        self.logUpNextOnce(
                            key: "\(self.trackKey)|shown|\(activeCandidate.id)",
                            message: "10s-Vorschau aktiv -> '\(activeCandidate.title)' (rest=\(String(format: "%.1f", rem))s, dur=\(String(format: "%.1f", self.player.duration))s)"
                        )
                        withAnimation(.spring(response: 0.56, dampingFraction: 0.84)) {
                            self.isPreviewActive = true
                        }
                    }
                }
                return
            } else if let candidate = upcomingTrack, pinnedPreviewTrack?.id != candidate.id {
                pinnedPreviewTrack = candidate
            }
        } else if computeShouldPreparePreview(currentTime: newTime) {
            if let candidate = upcomingTrack, pinnedPreviewTrack?.id != candidate.id {
                var tx = Transaction()
                tx.disablesAnimations = true
                tx.animation = nil
                withTransaction(tx) {
                    pinnedPreviewTrack = candidate
                    upcomingPromotionId = UUID()
                    activePromotionPayload = nil
                }
            }
        } else {
            logBlockedReasonIfNearEnd(currentTime: newTime)
            if !isPreviewActive && pinnedPreviewTrack != nil && max(0.0, player.duration - newTime) > 15.0 {
                var tx = Transaction()
                tx.disablesAnimations = true
                tx.animation = nil
                withTransaction(tx) {
                    pinnedPreviewTrack = nil
                }
            }
        }

        let targetActive = shouldShow && pinnedPreviewTrack != nil
        if targetActive != isPreviewActive {
            if targetActive, let activeCandidate = pinnedPreviewTrack {
                upcomingPromotionId = UUID()
                activePromotionPayload = nil
                let rem = max(0.0, player.duration - newTime)
                logUpNextOnce(
                    key: "\(trackKey)|shown|\(activeCandidate.id)",
                    message: "10s-Vorschau aktiv -> '\(activeCandidate.title)' (rest=\(String(format: "%.1f", rem))s, dur=\(String(format: "%.1f", player.duration))s)"
                )
            }
            withAnimation(.spring(response: 0.56, dampingFraction: 0.84)) {
                isPreviewActive = targetActive
            }
        }
    }

    var body: some View {
        let sameTrackPass = (trackKey == lastSeenTrackKey)
        let isInlinePromotion = isPreviewActive && !sameTrackPass && pinnedPreviewTrack?.id == trackKey
        let inlinePromoPayload: PortUpNextPromotionPayload? = isInlinePromotion
            ? pinnedPreviewTrack.map {
                PortUpNextPromotionPayload(
                    id: upcomingPromotionId,
                    title: $0.title,
                    artist: $0.artist,
                    containerWidth: containerWidth,
                    dragOffset: artworkDragOffset
                )
            }
            : nil
        let effectivePromoPayload = activePromotionPayload ?? inlinePromoPayload

        let showPreviewLayout = isPreviewActive && sameTrackPass && !isInlinePromotion && pinnedPreviewTrack != nil

        let previewScale: CGFloat = 0.58
        let hiddenScale: CGFloat = 0.49
        let restOffsetX = maxSize * 0.30
        let hiddenRightOffsetX = max(containerWidth * 0.58, maxSize * 0.92)

        ZStack {
            primaryCover(effectivePromoPayload)
                .scaleEffect(showPreviewLayout ? 0.68 : 1.0)
                .offset(x: (showPreviewLayout ? -maxSize * 0.21 : 0.0) + artworkDragOffset * (showPreviewLayout ? 0.65 : 1.0))
                .zIndex(1)

            if sameTrackPass, !isInlinePromotion, let nextTrack = pinnedPreviewTrack {
                let previewVisible = showPreviewLayout
                Button(action: onSelectNext) {
                    PortUpNextCoverCardView(
                        track: nextTrack,
                        coverURL: resolveTrackCoverURL(nextTrack, serverURL: serverURL),
                        size: maxSize,
                        cornerRadius: cornerRadius
                    )
                    .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
                .id("preview-\(nextTrack.id)")
                .buttonStyle(PlainButtonStyle())
                .scaleEffect(previewVisible ? previewScale : hiddenScale)
                .offset(x: (previewVisible ? restOffsetX : hiddenRightOffsetX) + artworkDragOffset * 0.35)
                .opacity(previewVisible ? 1.0 : 0.0)
                .allowsHitTesting(previewVisible)
                .accessibilityLabel("Nächster Song: \(nextTrack.title) von \(nextTrack.artist)")
                .zIndex(2)
            }
        }
        .frame(width: containerWidth, height: maxSize)
        .task(id: upcomingTrack?.id) {
            guard upNextCoverPreviewEnabled,
                  let next = upcomingTrack,
                  let url = resolveTrackCoverURL(next, serverURL: serverURL) else {
                return
            }
            if PortImageCache.shared.imageFromMemory(for: url) == nil {
                _ = await PortImageCache.shared.loadImage(for: url)
            }
        }
        .onAppear {
            lastSeenTrackKey = trackKey
            activePromotionPayload = nil
            upcomingPromotionId = UUID()
            lastDiagKey = ""
            let nowTime = progress.currentTime
            let shouldShow = computeShouldShowPreview(currentTime: nowTime)
            if shouldShow || computeShouldPreparePreview(currentTime: nowTime) {
                pinnedPreviewTrack = upcomingTrack
            } else {
                pinnedPreviewTrack = nil
            }
            isPreviewActive = shouldShow && pinnedPreviewTrack != nil
        }
        .onChange(of: progress.currentTime) { newTime in
            evaluatePreviewState(at: newTime)
        }
        .onChange(of: player.duration) { _ in
            evaluatePreviewState(at: progress.currentTime)
        }
        .onChange(of: upcomingTrack?.id) { _ in
            evaluatePreviewState(at: progress.currentTime)
        }
        .onChange(of: trackKey) { newKey in
            syncTrackChange(to: newKey)
        }
        .onChange(of: upNextCoverPreviewEnabled) { enabled in
            if !enabled {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    isPreviewActive = false
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    if !upNextCoverPreviewEnabled {
                        pinnedPreviewTrack = nil
                    }
                }
            }
        }
    }
}

private struct ConditionalDragCornerRadiusModifier: ViewModifier {
    let active: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        if active {
            content.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            content
        }
    }
}

// MARK: - Isolierter Scrubber (Progress-Ticks triggern nur diese kleine Teilansicht)
private struct FullscreenScrubberView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var progress = AudioPlayerProgress.shared
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared

    @ObservedObject private var sessionManager = SessionManager.shared
    @AppStorage("player_digit_roll_enabled") private var digitRollEnabled: Bool = true
    @Binding var isScrubbing: Bool
    @State private var scrubPosition: Double = 0.0
    let fixedWidth: CGFloat?
    let serverURL: String
    var compactLandscape: Bool = false

    private var activeProgress: Double {
        isScrubbing ? scrubPosition : progress.currentTime
    }

    var body: some View {
        if player.currentTrack?.isLive == true {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Rectangle()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 1.5)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(hex: "#ff3b30"))
                            .frame(width: 7, height: 7)
                            .shadow(color: Color(hex: "#ff3b30").opacity(0.75), radius: 4)

                        Text("LIVE")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .tracking(1.6)
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.12))
                            .overlay(
                                Capsule()
                                    .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
                            )
                    )

                    Rectangle()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 1.5)
                }

                let subtitle = player.currentTrack?.album?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                Text(subtitle.isEmpty || subtitle == "Radio" ? "Live-Übertragung" : subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.62))
                    .lineLimit(1)
            }
            .frame(width: fixedWidth)
            .padding(.vertical, 2)
        } else {
            VStack(spacing: compactLandscape ? 3 : 8) {
                if let w = fixedWidth {
                    scrubberBar(width: w)
                } else {
                    GeometryReader { geo in
                        scrubberBar(width: geo.size.width)
                    }
                    .frame(height: compactLandscape ? 16 : 24)
                }

                ZStack(alignment: .center) {
                    HStack {
                        PortDigitRollText(
                            text: formatPlayerSeconds(activeProgress),
                            font: .monospacedDigitSystemFont(ofSize: compactLandscape ? 11 : 12, weight: .medium),
                            color: UIColor.white.withAlphaComponent(0.60),
                            alignment: .left,
                            animated: digitRollEnabled
                        )

                        Spacer()

                        let remaining = max(0, player.duration - activeProgress)
                        PortDigitRollText(
                            text: "-" + formatPlayerSeconds(remaining),
                            font: .monospacedDigitSystemFont(ofSize: compactLandscape ? 11 : 12, weight: .medium),
                            color: UIColor.white.withAlphaComponent(0.60),
                            alignment: .right,
                            animated: digitRollEnabled
                        )
                    }

                    if !compactLandscape {
                        let qualityTitle: String = {
                            if let current = player.currentTrack, current.isDeviceLocal {
                                return "Lokal"
                            }
                            if let current = player.currentTrack,
                               player.isPlayingOffline || offlineManager.isDownloaded(trackId: current.id) {
                                let offlineQ = offlineManager.resolvedAudioQuality(for: current.id)
                                return offlineQ == "low" ? "Low" : "High"
                            }
                            if sessionManager.isDataSaverActive {
                                return "Low · Sparmodus"
                            }
                            return sessionManager.effectiveAudioQuality == "low" ? "Low" : "High"
                        }()
                        Text(qualityTitle)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundColor(Color.white.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.14))
                                    .overlay(
                                        Capsule()
                                            .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
                                    )
                            )
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(width: fixedWidth)
        }
    }

    private func scrubberBar(width: CGFloat) -> some View {
        let maxDur = max(player.duration, 1.0)
        let pct = min(1.0, max(0.0, activeProgress / maxDur))
        let baseH: CGFloat = compactLandscape ? 4.5 : 6
        let scrubH: CGFloat = compactLandscape ? 7.5 : 9
        let barHeight: CGFloat = isScrubbing ? scrubH : baseH

        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.white.opacity(0.22))
                .frame(height: barHeight)

            Capsule()
                .fill(Color.white.opacity(0.92))
                .frame(width: max(0, width * CGFloat(pct)), height: barHeight)
        }
        .animation(.easeOut(duration: 0.14), value: isScrubbing)
        .frame(width: width, height: compactLandscape ? 16 : 24)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { val in
                    isScrubbing = true
                    let progressRatio = max(0.0, min(1.0, Double(val.location.x / width)))
                    scrubPosition = progressRatio * maxDur
                }
                .onEnded { val in
                    let progressRatio = max(0.0, min(1.0, Double(val.location.x / width)))
                    let target = progressRatio * maxDur
                    player.seek(to: target)
                    isScrubbing = false
                }
        )
    }
}

private struct FullscreenSyncedLyricsCompactList: View {
    @ObservedObject private var progress = AudioPlayerProgress.shared
    let lyricsLines: [LyricLine]
    let onSeek: (Double) -> Void

    var body: some View {
        let activeIdx = portActiveLyricIndex(in: lyricsLines, at: progress.currentTime)
        let hasTimed = lyricsLines.contains { $0.isTimed }
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(lyricsLines.enumerated()), id: \.element.id) { index, line in
                let isCurrent = (activeIdx == index)
                let dist = activeIdx.map { abs(index - $0) }
                let rowOpacity: Double = !hasTimed ? 0.85 : (isCurrent ? 1.0 : (dist == 1 ? 0.48 : 0.28))
                let rowBlur: CGFloat = (!hasTimed || isCurrent || UIAccessibility.isReduceTransparencyEnabled)
                    ? 0.0
                    : min(3.0, CGFloat(dist ?? 1) * 0.9)
                Text(line.text)
                    .font(.system(size: 19, weight: isCurrent ? .bold : .semibold))
                    .tracking(-0.3)
                    .foregroundColor(.white)
                    .opacity(rowOpacity)
                    .scaleEffect(isCurrent && hasTimed ? 1.03 : 0.96, anchor: .leading)
                    .blur(radius: rowBlur)
                    .lineSpacing(4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if line.isTimed {
                            onSeek(line.time)
                        }
                    }
                    .animation(.spring(response: 0.45, dampingFraction: 0.86), value: isCurrent)
                    .animation(.easeInOut(duration: 0.35), value: rowBlur)
            }
        }
    }
}

// MARK: - Queue Sheet
public struct QueueSheetView: View {
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared
    @ObservedObject private var sessionManager = SessionManager.shared
    public let serverURL: String
    public let onClose: () -> Void

    private var hasNonDownloadedQueueItems: Bool {
        player.queue.contains { !offlineManager.isDownloaded(trackId: $0.id) && !$0.isDeviceLocal }
    }

    public var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Warteschlange")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(PortColors.textPrimary)
                        if sessionManager.isOfflineMode {
                            Text("Offline: nicht geladene Songs werden übersprungen")
                                .font(.system(size: 11.5))
                                .foregroundColor(PortColors.accentOrange)
                        }
                    }

                    Spacer()

                    if sessionManager.isOfflineMode && hasNonDownloadedQueueItems {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.pruneQueueToDownloadedOnly()
                        }) {
                            Text("Bereinigen")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }

                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 24))
                            .foregroundColor(Color.white.opacity(0.70))
                    }
                }
                .padding(20)

                if player.queue.isEmpty {
                    emptyQueueView
                } else {
                    List {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { index, item in
                            queueRow(index: index, item: item)
                        }
                    }
                    .listStyle(PlainListStyle())
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var emptyQueueView: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.system(size: 40))
                .foregroundColor(Color.white.opacity(0.35))
            Text("Keine Titel in der Warteschlange")
                .font(.system(size: 14))
                .foregroundColor(PortColors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func queueRow(index: Int, item: Track) -> some View {
        let isCurrent = (index == player.queueIndex)
        let isDeviceLocal = item.isDeviceLocal
        let isDownloaded = !isDeviceLocal && offlineManager.isDownloaded(trackId: item.id)
        let isUnavailableOffline = sessionManager.isOfflineMode && !isDownloaded && !isDeviceLocal && !isCurrent

        Button(action: {
            guard !isUnavailableOffline else { return }
            player.playQueueItem(at: index, serverURL: serverURL)
        }) {
            HStack(spacing: 12) {
                Text("\(index + 1)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(isCurrent ? Color.white : Color.white.opacity(0.40))
                    .frame(width: 24)

                queueCoverImage(track: item)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 14, weight: isCurrent ? .bold : .medium))
                        .foregroundColor(isCurrent ? Color.white : PortColors.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        if isDeviceLocal {
                            Image(systemName: "iphone")
                                .font(.system(size: 10.5))
                                .foregroundColor(Color.white.opacity(0.60))
                        } else if isDownloaded {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(Color(hex: "#00d26a"))
                        } else if sessionManager.isOfflineMode {
                            Image(systemName: "wifi.slash")
                                .font(.system(size: 11))
                                .foregroundColor(PortColors.accentOrange.opacity(0.85))
                        }
                        Text(item.artist)
                            .font(.system(size: 12))
                            .foregroundColor(Color.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }

                Spacer()

                if isCurrent {
                    Image(systemName: "waveform")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(Color.white)
                }
            }
            .padding(.vertical, 4)
            .opacity(isUnavailableOffline ? 0.38 : 1.0)
        }
        .disabled(isUnavailableOffline)
        .listRowBackground(Color.white.opacity(isCurrent ? 0.12 : 0.04))
    }

    @ViewBuilder
    private func queueCoverImage(track: Track) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.08))
                .frame(width: 38, height: 38)

            let resolved = resolveTrackCoverURL(track, serverURL: serverURL)
            PortCachedAsyncImage(url: resolved) { image in
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } placeholder: {
                Image(systemName: "music.note")
                    .font(.system(size: 14))
                    .foregroundColor(Color.white.opacity(0.40))
            }
        }
        .frame(width: 38, height: 38)
    }
}
