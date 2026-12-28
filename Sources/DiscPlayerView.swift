import UIKit

/// Giao diện mâm đĩa CD / Vinyl xoay lấy cảm hứng từ Sonic Atlas & MD Vinyl:
/// - 4 chất liệu đĩa: Vinyl đen cổ điển, CD bạc cầu vồng, Vinyl màu trong suốt, Picture Disc
/// - Hiệu ứng vỏ bìa trượt đĩa ra (Sonic Atlas sleeve slide)
/// - Cần gạt kim loại tự di chuyển theo tiến độ bài hát (0% -> 100%), kéo trực tiếp để tua nhạc
/// - Chạm để phát/tạm dừng, nhấn giữ trên mặt đĩa để hãm đĩa (brake) như mâm đĩa thật
final class DiscPlayerView: UIView, UIGestureRecognizerDelegate {
    var onTap: (() -> Void)?
    var onScrub: ((Double, Bool) -> Void)?

    /// Cho phép hiện vỏ bìa trượt sang trái (tắt ở chế độ xoay ngang cho gọn).
    var allowsSleeve: Bool = true {
        didSet {
            if allowsSleeve != oldValue { setNeedsLayout() }
        }
    }

    private let platterGroup = UIView()
    private let shadowView = UIView()
    private let discHolder = UIView()
    private let discImageView = UIImageView()
    private let sheenImageView = UIImageView()
    private let sleeveShadow = UIView()
    private let sleeveView = UIImageView()
    private let sleeveSpine = UIView()
    private let tonearmView = TonearmView()

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var angle: CGFloat = 0
    private var velocity: CGFloat = 0
    private let targetVelocity: CGFloat = 0.58

    private var isPlayingState = false
    private var isActive = false
    private var isBraking = false
    private var isScrubbingArm = false
    private var trackProgress: Double = 0

    private var currentVideoId: String?
    private var currentImage: UIImage?
    private var currentTitle: String = ""
    private var currentAccent: UIColor = UIColor(red: 0.78, green: 0.27, blue: 0.16, alpha: 1)
    private var currentStyle: DiscStyle = AppSettings.discStyle
    private var lastBakedRadius: CGFloat = 0
    private var lastSheenRadius: CGFloat = 0
    private var lastSheenStyle: DiscStyle = .vinyl
    private var bakeToken: Int = 0

    private var discRestCenter = CGPoint.zero
    private var discOutCenter = CGPoint.zero
    private var currentDiscRadius: CGFloat = 0

    private var tapGesture: UITapGestureRecognizer!
    private var brakeGesture: UILongPressGestureRecognizer!
    private var armPanGesture: UIPanGestureRecognizer!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        platterGroup.backgroundColor = .clear
        platterGroup.isUserInteractionEnabled = false
        addSubview(platterGroup)

        shadowView.isUserInteractionEnabled = false
        shadowView.backgroundColor = UIColor(white: 0.04, alpha: 1)
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.56
        shadowView.layer.shadowOffset = CGSize(width: 4, height: 16)
        shadowView.layer.shadowRadius = 24
        platterGroup.addSubview(shadowView)

        discHolder.isUserInteractionEnabled = false
        discHolder.backgroundColor = .clear
        platterGroup.addSubview(discHolder)

        discImageView.contentMode = .scaleAspectFit
        discImageView.isUserInteractionEnabled = false
        discHolder.addSubview(discImageView)

        sheenImageView.contentMode = .scaleAspectFit
        sheenImageView.isUserInteractionEnabled = false
        sheenImageView.alpha = 0.90
        platterGroup.addSubview(sheenImageView)

        // Vỏ bìa đĩa (nằm trên đĩa ở bên trái để tạo cảm giác đĩa trượt ra từ trong vỏ).
        sleeveShadow.isUserInteractionEnabled = false
        sleeveShadow.backgroundColor = UIColor(white: 0.08, alpha: 1)
        sleeveShadow.layer.cornerRadius = 5
        sleeveShadow.layer.shadowColor = UIColor.black.cgColor
        sleeveShadow.layer.shadowOpacity = 0.48
        sleeveShadow.layer.shadowOffset = CGSize(width: 8, height: 14)
        sleeveShadow.layer.shadowRadius = 18
        addSubview(sleeveShadow)

        sleeveView.isUserInteractionEnabled = false
        sleeveView.contentMode = .scaleAspectFill
        sleeveView.clipsToBounds = true
        sleeveView.layer.cornerRadius = 5
        sleeveView.backgroundColor = UIColor(white: 0.12, alpha: 1)
        sleeveView.layer.borderColor = UIColor(white: 1, alpha: 0.14).cgColor
        sleeveView.layer.borderWidth = 0.6
        addSubview(sleeveView)

        sleeveSpine.isUserInteractionEnabled = false
        sleeveSpine.backgroundColor = UIColor(white: 1, alpha: 0.16)
        sleeveView.addSubview(sleeveSpine)

        tonearmView.isUserInteractionEnabled = false
        addSubview(tonearmView)

        tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tapGesture)

        brakeGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleBrake(_:)))
        brakeGesture.minimumPressDuration = 0.22
        brakeGesture.delegate = self
        addGestureRecognizer(brakeGesture)

        armPanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleArmPan(_:)))
        armPanGesture.delegate = self
        addGestureRecognizer(armPanGesture)

        NotificationCenter.default.addObserver(self, selector: #selector(appearanceChanged), name: .discAppearanceChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        stopDisplayLink()
    }

    // MARK: - API công khai

    func configure(videoId: String? = nil, image: UIImage?, title: String, accent: UIColor?) {
        let switchedTrack = (videoId != nil && currentVideoId != nil && videoId != currentVideoId)
        if let vid = videoId { currentVideoId = vid }

        let sameImage = (currentImage === image)
        let sameTitle = (currentTitle == title)
        let newAccent = accent ?? UIColor(red: 0.78, green: 0.27, blue: 0.16, alpha: 1)
        currentImage = image
        currentTitle = title
        currentAccent = newAccent

        if let img = image {
            if sleeveView.image !== img {
                UIView.transition(with: sleeveView, duration: 0.35, options: .transitionCrossDissolve, animations: {
                    self.sleeveView.image = img
                }, completion: nil)
            }
        } else {
            sleeveView.image = nil
        }

        if switchedTrack && showsSleeve && isActive {
            animateSleeveSwap()
        }

        if !sameImage || !sameTitle || discImageView.image == nil {
            rebakeDiscIfNeeded(force: true)
        }
    }

    func setPlaying(_ playing: Bool, animated: Bool = true) {
        let wasPlaying = isPlayingState
        isPlayingState = playing
        if playing && !wasPlaying && isActive {
            VinylSoundFX.shared.playNeedleDrop()
        }
        tonearmView.setEngaged(playing, progress: trackProgress, animated: animated)
        updatePlatterSlide(animated: animated)
        updateDisplayLinkState()
    }

    func setProgress(_ fraction: Double) {
        let clamped = max(0, min(1, fraction))
        trackProgress = clamped
        if !isScrubbingArm && isPlayingState {
            tonearmView.setProgress(clamped, animated: false)
        }
    }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            currentStyle = AppSettings.discStyle
            rebakeDiscIfNeeded(force: false)
            rebakeSheenIfNeeded(force: false)
        }
        updateDisplayLinkState()
    }

    @objc private func appearanceChanged() {
        let newStyle = AppSettings.discStyle
        let styleChanged = newStyle != currentStyle
        currentStyle = newStyle
        setNeedsLayout()
        if styleChanged {
            rebakeDiscIfNeeded(force: true)
            rebakeSheenIfNeeded(force: true)
        }
    }

    private var showsSleeve: Bool {
        return allowsSleeve && AppSettings.discSleeve && bounds.width >= 260
    }

    // MARK: - Bố cục

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 40 && h > 40 else { return }

        let useSleeve = showsSleeve
        sleeveView.isHidden = !useSleeve
        sleeveShadow.isHidden = !useSleeve

        let discDiameter: CGFloat
        let cx: CGFloat
        let cy: CGFloat

        if useSleeve {
            // Bố cục Sonic Atlas: vỏ bìa vuông bên trái, đĩa trượt ra bên phải ~48% bề rộng.
            let sleeveSize = floor(min(w * 0.54, h * 0.78))
            discDiameter = floor(sleeveSize * 0.94)
            let totalW = sleeveSize + discDiameter * 0.56
            let leftX = floor((w - totalW) * 0.44)
            let topY = floor((h - sleeveSize) * 0.52)

            let sleeveFrame = CGRect(x: leftX, y: topY, width: sleeveSize, height: sleeveSize)
            sleeveView.frame = sleeveFrame
            sleeveShadow.frame = sleeveFrame
            sleeveShadow.layer.shadowPath = UIBezierPath(roundedRect: sleeveShadow.bounds, cornerRadius: 5).cgPath
            sleeveSpine.frame = CGRect(x: 0, y: 0, width: 3, height: sleeveSize)

            cy = sleeveFrame.midY
            discRestCenter = CGPoint(x: sleeveFrame.midX + sleeveSize * 0.14, y: cy)
            discOutCenter = CGPoint(x: sleeveFrame.midX + sleeveSize * 0.55, y: cy)
            cx = isPlayingState ? discOutCenter.x : discRestCenter.x
        } else {
            discDiameter = floor(min(w * 0.80, h * 0.84))
            cx = w * 0.47
            cy = h * 0.52
            discRestCenter = CGPoint(x: cx, y: cy)
            discOutCenter = CGPoint(x: cx, y: cy)
        }

        currentDiscRadius = discDiameter / 2
        platterGroup.bounds = CGRect(x: 0, y: 0, width: discDiameter, height: discDiameter)
        platterGroup.center = CGPoint(x: cx, y: cy)

        shadowView.frame = platterGroup.bounds.insetBy(dx: 5, dy: 5)
        shadowView.layer.cornerRadius = shadowView.bounds.width / 2
        shadowView.layer.shadowPath = UIBezierPath(ovalIn: shadowView.bounds).cgPath

        discHolder.bounds = platterGroup.bounds
        discHolder.center = CGPoint(x: discDiameter / 2, y: discDiameter / 2)
        discImageView.frame = discHolder.bounds
        sheenImageView.frame = platterGroup.bounds

        tonearmView.frame = bounds
        tonearmView.updateGeometry(discCenter: discOutCenter, discRadius: currentDiscRadius)
        tonearmView.setEngaged(isPlayingState, progress: trackProgress, animated: false)

        rebakeDiscIfNeeded(force: false)
        rebakeSheenIfNeeded(force: false)
    }

    private func updatePlatterSlide(animated: Bool) {
        guard showsSleeve, discOutCenter != .zero else { return }
        let target = isPlayingState ? discOutCenter : discRestCenter
        let changes = { self.platterGroup.center = target }
        if animated {
            UIView.animate(withDuration: 0.62, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.2,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes, completion: nil)
        } else {
            changes()
        }
    }

    /// Chuyển bài khi có vỏ bìa: thu đĩa nhẹ vào vỏ rồi trượt đĩa mới ra mượt mà.
    private func animateSleeveSwap() {
        guard showsSleeve, discRestCenter != .zero else { return }
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseIn, .allowUserInteraction], animations: {
            self.platterGroup.center = self.discRestCenter
        }, completion: { _ in
            UIView.animate(withDuration: 0.58, delay: 0.05, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.25,
                           options: [.allowUserInteraction], animations: {
                self.platterGroup.center = self.isPlayingState ? self.discOutCenter : self.discRestCenter
            }, completion: nil)
        })
    }

    // MARK: - Tương tác (Chạm, Giữ để hãm đĩa, Kéo cần gạt để tua)

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === armPanGesture {
            let loc = gestureRecognizer.location(in: self)
            let vel = armPanGesture.velocity(in: self)
            // Chỉ bắt kéo ngang trên nửa phải / vùng cần gạt để không cản cử chỉ kéo xuống đóng màn hình.
            let nearArm = loc.x >= discOutCenter.x - currentDiscRadius * 0.25
            let horizontal = abs(vel.x) > abs(vel.y) * 1.15
            return nearArm && horizontal
        }
        return true
    }

    @objc private func handleTap() {
        UIView.animate(withDuration: 0.11, animations: {
            self.discHolder.transform = CGAffineTransform(rotationAngle: self.angle).scaledBy(x: 0.97, y: 0.97)
        }, completion: { _ in
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0.4, options: [], animations: {
                self.discHolder.transform = CGAffineTransform(rotationAngle: self.angle)
            }, completion: nil)
        })
        onTap?()
    }

    @objc private func handleBrake(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            isBraking = true
            Haptics.tap()
            UIView.animate(withDuration: 0.15) {
                self.discHolder.transform = CGAffineTransform(rotationAngle: self.angle).scaledBy(x: 0.982, y: 0.982)
            }
        case .ended, .cancelled, .failed:
            isBraking = false
            updateDisplayLinkState()
        default:
            break
        }
    }

    @objc private func handleArmPan(_ gesture: UIPanGestureRecognizer) {
        let loc = gesture.location(in: self)
        // Kéo đầu kim từ mép ngoài đĩa vào tâm đĩa tương ứng 0% -> 100% bài hát.
        let dx = loc.x - discOutCenter.x
        let dy = loc.y - discOutCenter.y
        let dist = sqrt(dx * dx + dy * dy)
        let outerR = max(1, currentDiscRadius * 0.96)
        let innerR = max(1, currentDiscRadius * 0.36)
        let raw = 1.0 - Double((dist - innerR) / max(1, outerR - innerR))
        let frac = max(0, min(1, raw))

        switch gesture.state {
        case .began:
            isScrubbingArm = true
            Haptics.tap()
            tonearmView.setEngaged(true, progress: frac, animated: false)
            onScrub?(frac, false)
        case .changed:
            tonearmView.setProgress(frac, animated: false)
            onScrub?(frac, false)
        case .ended, .cancelled:
            isScrubbingArm = false
            trackProgress = frac
            tonearmView.setEngaged(isPlayingState, progress: frac, animated: true)
            onScrub?(frac, true)
        default:
            break
        }
    }

    // MARK: - Xoay đĩa mượt bằng CADisplayLink

    private func updateDisplayLinkState() {
        let wantsSpin = isPlayingState && !isBraking
        let shouldRun = isActive && (wantsSpin || velocity > 0.005)
        if shouldRun {
            if displayLink == nil {
                lastTimestamp = 0
                let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            stopDisplayLink()
        }
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            return
        }
        let dt = CGFloat(min(0.05, max(0.0, link.timestamp - lastTimestamp)))
        lastTimestamp = link.timestamp

        let wantsSpin = isPlayingState && !isBraking
        let target: CGFloat = wantsSpin ? targetVelocity : 0
        let rate: CGFloat = isBraking ? 9.5 : (wantsSpin ? 3.2 : 2.6)
        velocity += (target - velocity) * min(1, dt * rate)

        if !wantsSpin && velocity < 0.004 {
            velocity = 0
            stopDisplayLink()
            return
        }

        angle += velocity * dt
        if angle > .pi * 2 { angle -= .pi * 2 }
        discHolder.transform = CGAffineTransform(rotationAngle: angle)
    }

    // MARK: - Dựng ảnh đĩa (4 chất liệu)

    private func rebakeDiscIfNeeded(force: Bool) {
        let radius = floor(discHolder.bounds.width / 2)
        guard radius > 24 else { return }
        if !force && abs(radius - lastBakedRadius) < 1 && discImageView.image != nil { return }
        lastBakedRadius = radius

        bakeToken += 1
        let token = bakeToken
        let img = currentImage
        let title = currentTitle
        let accent = currentAccent
        let style = currentStyle
        let scale = UIScreen.main.scale

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rendered = DiscPlayerView.renderDiscImage(radius: radius, scale: scale, artwork: img, title: title, accent: accent, style: style)
            DispatchQueue.main.async {
                guard let self = self, self.bakeToken == token else { return }
                self.discImageView.image = rendered
            }
        }
    }

    private func rebakeSheenIfNeeded(force: Bool) {
        let radius = floor(sheenImageView.bounds.width / 2)
        guard radius > 24 else { return }
        if !force && abs(radius - lastSheenRadius) < 1 && lastSheenStyle == currentStyle && sheenImageView.image != nil { return }
        lastSheenRadius = radius
        lastSheenStyle = currentStyle
        sheenImageView.image = DiscPlayerView.renderSheenImage(radius: radius, scale: UIScreen.main.scale, style: currentStyle)
    }

    private static func renderDiscImage(radius R: CGFloat, scale: CGFloat, artwork: UIImage?, title: String, accent: UIColor, style: DiscStyle) -> UIImage {
        let size = CGSize(width: R * 2, height: R * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let cx = R, cy = R
            let center = CGPoint(x: cx, y: cy)
            let space = CGColorSpaceCreateDeviceRGB()

            cg.saveGState()
            cg.addEllipse(in: CGRect(x: 0, y: 0, width: R * 2, height: R * 2))
            cg.clip()

            switch style {
            case .vinyl:
                let colors = [
                    UIColor(red: 0.11, green: 0.115, blue: 0.13, alpha: 1).cgColor,
                    UIColor(red: 0.055, green: 0.058, blue: 0.068, alpha: 1).cgColor,
                    UIColor(red: 0.085, green: 0.09, blue: 0.105, alpha: 1).cgColor,
                    UIColor(red: 0.04, green: 0.042, blue: 0.05, alpha: 1).cgColor
                ] as CFArray
                if let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.45, 0.82, 1]) {
                    cg.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: R, options: [])
                }

            case .silverCD:
                let colors = [
                    UIColor(red: 0.90, green: 0.92, blue: 0.95, alpha: 1).cgColor,
                    UIColor(red: 0.76, green: 0.79, blue: 0.84, alpha: 1).cgColor,
                    UIColor(red: 0.88, green: 0.90, blue: 0.94, alpha: 1).cgColor,
                    UIColor(red: 0.68, green: 0.71, blue: 0.77, alpha: 1).cgColor
                ] as CFArray
                if let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.42, 0.78, 1]) {
                    cg.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: R, options: [])
                }

            case .translucent:
                var rC: CGFloat = 0.5, gC: CGFloat = 0.2, bC: CGFloat = 0.2, aC: CGFloat = 1
                accent.getRed(&rC, green: &gC, blue: &bC, alpha: &aC)
                let c1 = UIColor(red: rC * 0.55 + 0.08, green: gC * 0.55 + 0.08, blue: bC * 0.55 + 0.08, alpha: 0.92).cgColor
                let c2 = UIColor(red: rC * 0.35 + 0.04, green: gC * 0.35 + 0.04, blue: bC * 0.35 + 0.04, alpha: 0.84).cgColor
                let c3 = UIColor(red: rC * 0.65 + 0.08, green: gC * 0.65 + 0.08, blue: bC * 0.65 + 0.08, alpha: 0.90).cgColor
                let c4 = UIColor(red: rC * 0.25, green: gC * 0.25, blue: bC * 0.25, alpha: 0.96).cgColor
                if let g = CGGradient(colorsSpace: space, colors: [c1, c2, c3, c4] as CFArray, locations: [0, 0.45, 0.82, 1]) {
                    cg.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: R, options: [])
                }

            case .picture:
                cg.setFillColor(UIColor(white: 0.08, alpha: 1).cgColor)
                cg.fill(CGRect(x: 0, y: 0, width: R * 2, height: R * 2))
                if let art = artwork {
                    let imgSize = art.size
                    let side = min(imgSize.width, imgSize.height)
                    if side > 0 {
                        let sc = (R * 2) / side
                        let dw = imgSize.width * sc, dh = imgSize.height * sc
                        art.draw(in: CGRect(x: cx - dw / 2, y: cy - dh / 2, width: dw, height: dh))
                    }
                }
                // Viền tối nhẹ ở mép ngoài để đĩa có chiều sâu.
                let vig = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.38).cgColor] as CFArray
                if let g = CGGradient(colorsSpace: space, colors: vig, locations: [0.76, 1.0]) {
                    cg.drawRadialGradient(g, startCenter: center, startRadius: R * 0.72, endCenter: center, endRadius: R, options: [])
                }
            }

            // Rãnh đĩa đồng tâm + khoảng nghỉ giữa các track.
            let trackGaps: [CGFloat] = [0.50, 0.67, 0.83]
            let step = max(1.1, R / 115.0)
            let startFrac: CGFloat = (style == .picture) ? 0.22 : 0.385
            let grooveWhite: CGFloat = (style == .silverCD) ? 0.15 : 1.0
            let grooveScale: CGFloat = (style == .picture) ? 0.55 : ((style == .silverCD) ? 0.7 : 1.0)
            var r = R * startFrac
            var idx = 0
            while r <= R * 0.962 {
                let frac = r / R
                var inGap = false
                for g in trackGaps {
                    if abs(frac - g) < 0.011 { inGap = true; break }
                }
                if !inGap {
                    let pulse = CGFloat((idx * 37 + 13) % 100) / 100.0
                    let alpha = (0.030 + pulse * 0.052) * grooveScale
                    cg.setStrokeColor(UIColor(white: grooveWhite, alpha: alpha).cgColor)
                    cg.setLineWidth(max(0.45, step * 0.48))
                    cg.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                }
                r += step
                idx += 1
            }

            if style != .silverCD {
                for g in trackGaps {
                    let gr = R * g
                    cg.setStrokeColor(UIColor(white: 0, alpha: style == .picture ? 0.22 : 0.42).cgColor)
                    cg.setLineWidth(R * 0.011)
                    cg.strokeEllipse(in: CGRect(x: cx - gr, y: cy - gr, width: gr * 2, height: gr * 2))
                }
            }

            // Viền sáng mép ngoài.
            let outerR = R * 0.985
            cg.setStrokeColor(UIColor(white: 1, alpha: style == .silverCD ? 0.55 : 0.18).cgColor)
            cg.setLineWidth(max(1.0, R * 0.012))
            cg.strokeEllipse(in: CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2))

            // Nhãn trung tâm (trừ Picture Disc đã phủ full ảnh).
            let lr = R * 0.36
            if style != .picture {
                let runoutR = R * 0.372
                cg.setStrokeColor(UIColor(white: style == .silverCD ? 0.25 : 1, alpha: 0.22).cgColor)
                cg.setLineWidth(max(0.8, R * 0.008))
                cg.strokeEllipse(in: CGRect(x: cx - runoutR, y: cy - runoutR, width: runoutR * 2, height: runoutR * 2))

                if style == .silverCD {
                    // Vòng nhựa acrylic trong mờ đặc trưng ở tâm đĩa CD.
                    cg.setFillColor(UIColor(white: 0.95, alpha: 0.55).cgColor)
                    cg.fillEllipse(in: CGRect(x: cx - lr, y: cy - lr, width: lr * 2, height: lr * 2))
                } else {
                    cg.setFillColor(accent.cgColor)
                    cg.fillEllipse(in: CGRect(x: cx - lr, y: cy - lr, width: lr * 2, height: lr * 2))
                }

                cg.saveGState()
                cg.addEllipse(in: CGRect(x: cx - lr, y: cy - lr, width: lr * 2, height: lr * 2))
                cg.clip()
                let shadeColors = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.30).cgColor] as CFArray
                if let lGrad = CGGradient(colorsSpace: space, colors: shadeColors, locations: [0.55, 1.0]) {
                    cg.drawRadialGradient(lGrad, startCenter: center, startRadius: lr * 0.55, endCenter: center, endRadius: lr, options: [])
                }
                cg.restoreGState()

                let artR = lr * 0.72
                if let art = artwork {
                    cg.saveGState()
                    cg.addEllipse(in: CGRect(x: cx - artR, y: cy - artR, width: artR * 2, height: artR * 2))
                    cg.clip()
                    let imgSize = art.size
                    let side = min(imgSize.width, imgSize.height)
                    if side > 0 {
                        let drawScale = (artR * 2) / side
                        let drawW = imgSize.width * drawScale
                        let drawH = imgSize.height * drawScale
                        art.draw(in: CGRect(x: cx - drawW / 2, y: cy - drawH / 2, width: drawW, height: drawH))
                    }
                    cg.restoreGState()
                }

                cg.setStrokeColor(UIColor(white: 1, alpha: 0.88).cgColor)
                cg.setLineWidth(max(1.0, lr * 0.024))
                cg.strokeEllipse(in: CGRect(x: cx - artR, y: cy - artR, width: artR * 2, height: artR * 2))

                // Chữ vòng tròn chạy quanh vành nhãn.
                let shortTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let clipped = shortTitle.isEmpty ? "NOW PLAYING" : String(shortTitle.prefix(18))
                let speedLabel = (style == .silverCD) ? "COMPACT DISC" : "33⅓ RPM"
                let ringText = "MOCHY  ·  \(clipped)  ·  \(speedLabel)  ·  "
                let chars = Array(ringText)
                if !chars.isEmpty {
                    let fontSize = max(5.5, lr * 0.112)
                    let font = UIFont(name: "Menlo-Bold", size: fontSize) ?? UIFont.systemFont(ofSize: fontSize, weight: .semibold)
                    var rC: CGFloat = 0, gC: CGFloat = 0, bC: CGFloat = 0, aC: CGFloat = 0
                    accent.getRed(&rC, green: &gC, blue: &bC, alpha: &aC)
                    let luma = (style == .silverCD) ? 0.85 : (0.299 * rC + 0.587 * gC + 0.114 * bC)
                    let textColor = luma > 0.66 ? UIColor(white: 0.08, alpha: 0.88) : UIColor(white: 1.0, alpha: 0.90)
                    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
                    let textRad = lr * 0.855
                    let totalArc = CGFloat.pi * 2 * 0.96
                    let stepA = totalArc / CGFloat(chars.count)
                    let startA = -CGFloat.pi / 2 - totalArc / 2 + stepA / 2

                    for (i, ch) in chars.enumerated() {
                        let a = startA + CGFloat(i) * stepA
                        let s = String(ch) as NSString
                        let sz = s.size(withAttributes: attrs)
                        cg.saveGState()
                        cg.translateBy(x: cx + cos(a) * textRad, y: cy + sin(a) * textRad)
                        cg.rotate(by: a + CGFloat.pi / 2)
                        s.draw(at: CGPoint(x: -sz.width / 2, y: -sz.height / 2), withAttributes: attrs)
                        cg.restoreGState()
                    }
                }
            } else {
                // Picture Disc: vòng kính mờ nhỏ ở tâm để lỗ trục nổi bật.
                let hubR = R * 0.14
                cg.setFillColor(UIColor(white: 0.08, alpha: 0.55).cgColor)
                cg.fillEllipse(in: CGRect(x: cx - hubR, y: cy - hubR, width: hubR * 2, height: hubR * 2))
                cg.setStrokeColor(UIColor(white: 1, alpha: 0.55).cgColor)
                cg.setLineWidth(max(1.0, R * 0.008))
                cg.strokeEllipse(in: CGRect(x: cx - hubR, y: cy - hubR, width: hubR * 2, height: hubR * 2))
            }

            // Lỗ trục giữa đĩa (Spindle hole).
            let holeR = max(4.5, lr * (style == .silverCD ? 0.22 : 0.11))
            cg.setFillColor(UIColor(white: style == .silverCD ? 0.18 : 0.88, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2))
            cg.setStrokeColor(UIColor(white: style == .silverCD ? 1 : 0, alpha: 0.55).cgColor)
            cg.setLineWidth(max(1.0, holeR * 0.20))
            cg.strokeEllipse(in: CGRect(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2))

            let pinR = holeR * 0.44
            cg.setFillColor(UIColor(white: 0.10, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: cx - pinR, y: cy - pinR, width: pinR * 2, height: pinR * 2))

            cg.restoreGState()
        }
    }

    /// Ánh sáng phản chiếu hình cánh quạt tĩnh (trắng cho Vinyl / cầu vồng holographic cho CD bạc).
    private static func renderSheenImage(radius R: CGFloat, scale: CGFloat, style: DiscStyle) -> UIImage {
        let size = CGSize(width: R * 2, height: R * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: R, y: R)

            let innerFrac: CGFloat = (style == .picture) ? 0.15 : 0.365
            let ring = UIBezierPath(arcCenter: center, radius: R * 0.98, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            ring.append(UIBezierPath(arcCenter: center, radius: R * innerFrac, startAngle: 0, endAngle: .pi * 2, clockwise: false))
            ring.addClip()

            let peaks: [CGFloat] = [-2.18, 0.96]
            let slices = 48
            let halfSpread: CGFloat = (style == .silverCD) ? 0.78 : 0.56
            for peak in peaks {
                for i in 0..<slices {
                    let t0 = -1.0 + 2.0 * CGFloat(i) / CGFloat(slices)
                    let t1 = -1.0 + 2.0 * CGFloat(i + 1) / CGFloat(slices)
                    let mid = (t0 + t1) * 0.5
                    let c = max(0, cos(mid * .pi * 0.5))
                    let intensity = c * c * c * (style == .silverCD ? 0.38 : (style == .picture ? 0.20 : 0.26))
                    if intensity < 0.004 { continue }

                    let a0 = peak + t0 * halfSpread
                    let a1 = peak + t1 * halfSpread
                    let wedge = UIBezierPath()
                    wedge.move(to: center)
                    wedge.addArc(withCenter: center, radius: R, startAngle: a0, endAngle: a1, clockwise: true)
                    wedge.close()

                    if style == .silverCD {
                        // Phản xạ tán sắc 7 màu cầu vồng đặc trưng của đĩa CD bạc.
                        let hue = fmod(max(0, (mid + 1.0) * 0.5) * 0.85 + 0.52, 1.0)
                        let col = UIColor(hue: hue, saturation: 0.72, brightness: 1.0, alpha: intensity)
                        cg.setFillColor(col.cgColor)
                    } else {
                        cg.setFillColor(UIColor(red: 0.92, green: 0.95, blue: 1.0, alpha: intensity).cgColor)
                    }
                    cg.addPath(wedge.cgPath)
                    cg.fillPath()
                }
            }
        }
    }

    /// Nền gỗ óc chó ấm + ánh sáng phòng nghe kiểu Sonic Atlas (cho chế độ nền Mâm gỗ ấm).
    static func makeWoodBackdrop(size: CGSize) -> UIImage {
        let w = max(64, floor(size.width))
        let h = max(64, floor(size.height))
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h))
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            let baseColors = [
                UIColor(red: 0.23, green: 0.16, blue: 0.11, alpha: 1).cgColor,
                UIColor(red: 0.16, green: 0.11, blue: 0.075, alpha: 1).cgColor,
                UIColor(red: 0.09, green: 0.06, blue: 0.045, alpha: 1).cgColor
            ] as CFArray
            if let g = CGGradient(colorsSpace: space, colors: baseColors, locations: [0, 0.55, 1]) {
                cg.drawLinearGradient(g, start: CGPoint(x: 0, y: 0), end: CGPoint(x: w * 0.25, y: h), options: [])
            }
            // Vân gỗ dọc tinh tế.
            var y: CGFloat = 0
            var idx = 0
            while y < h {
                let pulse = CGFloat((idx * 53 + 17) % 100) / 100.0
                cg.setStrokeColor(UIColor(red: 0.35, green: 0.24, blue: 0.16, alpha: 0.04 + pulse * 0.05).cgColor)
                cg.setLineWidth(1.5 + pulse * 3.0)
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addQuadCurve(to: CGPoint(x: w, y: y + (pulse - 0.5) * 14), control: CGPoint(x: w * 0.5, y: y + (0.5 - pulse) * 18))
                cg.strokePath()
                y += 7
                idx += 1
            }
            // Quầng đèn ấm nhẹ từ trên xuống mâm đĩa.
            let glow = [UIColor(red: 1.0, green: 0.86, blue: 0.68, alpha: 0.14).cgColor, UIColor(white: 0, alpha: 0).cgColor] as CFArray
            if let rg = CGGradient(colorsSpace: space, colors: glow, locations: [0, 1]) {
                let c = CGPoint(x: w * 0.5, y: h * 0.32)
                cg.drawRadialGradient(rg, startCenter: c, startRadius: 10, endCenter: c, endRadius: max(w, h) * 0.55, options: [])
            }
        }
    }
}

/// Cần gạt kim loại (chrome tonearm) có đế tròn, đối trọng, ống kim loại và đầu kim.
/// Góc cần tự quét theo tiến độ bài hát (0% ở mép ngoài -> 100% ở gần tâm đĩa).
private final class TonearmView: UIView {
    private let plinthView = UIView()
    private let armImageView = UIImageView()

    private var pivot = CGPoint.zero
    private var discRadius: CGFloat = 0
    private var engaged = false
    private var progress: Double = 0

    private let restAngle: CGFloat = 0.05
    private let playStartAngle: CGFloat = 0.34
    private let playEndAngle: CGFloat = 0.62

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false

        plinthView.layer.shadowColor = UIColor.black.cgColor
        plinthView.layer.shadowOpacity = 0.45
        plinthView.layer.shadowOffset = CGSize(width: 2, height: 5)
        plinthView.layer.shadowRadius = 7
        addSubview(plinthView)

        armImageView.contentMode = .scaleToFill
        armImageView.layer.shadowColor = UIColor.black.cgColor
        armImageView.layer.shadowOpacity = 0.42
        armImageView.layer.shadowOffset = CGSize(width: 4, height: 8)
        armImageView.layer.shadowRadius = 6
        addSubview(armImageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateGeometry(discCenter: CGPoint, discRadius R: CGFloat) {
        guard R > 24 else { return }
        let needsRedraw = abs(R - discRadius) >= 1
        discRadius = R

        let px = min(bounds.width - R * 0.22, discCenter.x + R * 0.90)
        let py = max(R * 0.22, discCenter.y - R * 0.88)
        pivot = CGPoint(x: px, y: py)

        let plinthD = R * 0.34
        plinthView.frame = CGRect(x: px - plinthD / 2, y: py - plinthD / 2, width: plinthD, height: plinthD)
        plinthView.layer.cornerRadius = plinthD / 2
        plinthView.backgroundColor = UIColor(red: 0.16, green: 0.165, blue: 0.185, alpha: 1)
        plinthView.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
        plinthView.layer.borderWidth = 1.0

        let armW = R * 0.48
        let armH = R * 1.48
        let pivotFracX: CGFloat = 0.56
        let pivotFracY: CGFloat = 0.22

        if needsRedraw {
            armImageView.image = TonearmView.renderArmImage(size: CGSize(width: armW, height: armH),
                                                            radius: R,
                                                            pivotFrac: CGPoint(x: pivotFracX, y: pivotFracY),
                                                            scale: UIScreen.main.scale)
        }

        armImageView.layer.anchorPoint = CGPoint(x: pivotFracX, y: pivotFracY)
        armImageView.bounds = CGRect(x: 0, y: 0, width: armW, height: armH)
        armImageView.center = pivot
        applyAngle(animated: false)
    }

    func setEngaged(_ on: Bool, progress: Double, animated: Bool) {
        engaged = on
        self.progress = max(0, min(1, progress))
        applyAngle(animated: animated)
    }

    func setProgress(_ fraction: Double, animated: Bool) {
        progress = max(0, min(1, fraction))
        if engaged { applyAngle(animated: animated) }
    }

    private func applyAngle(animated: Bool) {
        let playAngle = playStartAngle + CGFloat(progress) * (playEndAngle - playStartAngle)
        let targetAngle = engaged ? playAngle : restAngle
        let liftScale: CGFloat = engaged ? 1.0 : 1.025
        let transform = CGAffineTransform(rotationAngle: targetAngle).scaledBy(x: liftScale, y: liftScale)
        let shadowOffset = engaged ? CGSize(width: 4, height: 7) : CGSize(width: 8, height: 14)

        let changes = {
            self.armImageView.transform = transform
            self.armImageView.layer.shadowOffset = shadowOffset
        }
        if animated {
            UIView.animate(withDuration: 0.52, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.2,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes, completion: nil)
        } else {
            changes()
        }
    }

    private static func renderArmImage(size: CGSize, radius R: CGFloat, pivotFrac: CGPoint, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            let px = size.width * pivotFrac.x
            let py = size.height * pivotFrac.y

            let chromeColors = [
                UIColor(white: 0.36, alpha: 1).cgColor,
                UIColor(white: 0.88, alpha: 1).cgColor,
                UIColor(white: 1.0, alpha: 1).cgColor,
                UIColor(white: 0.55, alpha: 1).cgColor,
                UIColor(white: 0.28, alpha: 1).cgColor
            ] as CFArray
            let chromeLocs: [CGFloat] = [0.0, 0.28, 0.46, 0.74, 1.0]

            let steelColors = [
                UIColor(white: 0.14, alpha: 1).cgColor,
                UIColor(white: 0.52, alpha: 1).cgColor,
                UIColor(white: 0.74, alpha: 1).cgColor,
                UIColor(white: 0.22, alpha: 1).cgColor
            ] as CFArray
            let steelLocs: [CGFloat] = [0.0, 0.32, 0.5, 1.0]

            func fillHorizontalGradient(_ rect: CGRect, corner: CGFloat, colors: CFArray, locs: [CGFloat]) {
                cg.saveGState()
                let path = UIBezierPath(roundedRect: rect, cornerRadius: corner)
                cg.addPath(path.cgPath)
                cg.clip()
                if let g = CGGradient(colorsSpace: space, colors: colors, locations: locs) {
                    cg.drawLinearGradient(g,
                                          start: CGPoint(x: rect.minX, y: rect.midY),
                                          end: CGPoint(x: rect.maxX, y: rect.midY),
                                          options: [])
                }
                cg.restoreGState()
            }

            let cwW = R * 0.13
            let cwH = R * 0.19
            fillHorizontalGradient(CGRect(x: px - cwW / 2, y: py - R * 0.30, width: cwW, height: cwH),
                                   corner: R * 0.02, colors: steelColors, locs: steelLocs)

            let tubeW = max(3.5, R * 0.048)
            let tubeLen = R * 0.92
            fillHorizontalGradient(CGRect(x: px - tubeW / 2, y: py - R * 0.14, width: tubeW, height: tubeLen + R * 0.14),
                                   corner: tubeW / 2, colors: chromeColors, locs: chromeLocs)

            cg.saveGState()
            cg.translateBy(x: px, y: py + tubeLen)
            cg.rotate(by: 0.34)

            let colW = R * 0.072
            let colH = R * 0.045
            fillHorizontalGradient(CGRect(x: -colW / 2, y: -colH * 0.5, width: colW, height: colH),
                                   corner: R * 0.012, colors: steelColors, locs: steelLocs)

            let liftPath = UIBezierPath()
            liftPath.move(to: CGPoint(x: colW * 0.4, y: R * 0.04))
            liftPath.addQuadCurve(to: CGPoint(x: R * 0.11, y: R * 0.12), controlPoint: CGPoint(x: R * 0.095, y: R * 0.06))
            cg.setStrokeColor(UIColor(white: 0.80, alpha: 1).cgColor)
            cg.setLineWidth(max(1.5, R * 0.017))
            cg.setLineCap(.round)
            cg.addPath(liftPath.cgPath)
            cg.strokePath()

            let hsW = R * 0.105
            let hsH = R * 0.195
            fillHorizontalGradient(CGRect(x: -hsW / 2, y: R * 0.01, width: hsW, height: hsH),
                                   corner: R * 0.02, colors: chromeColors, locs: chromeLocs)

            let cartRect = CGRect(x: -hsW * 0.36, y: R * 0.045, width: hsW * 0.72, height: hsH * 0.72)
            cg.setFillColor(UIColor(red: 0.08, green: 0.085, blue: 0.10, alpha: 1).cgColor)
            cg.addPath(UIBezierPath(roundedRect: cartRect, cornerRadius: R * 0.012).cgPath)
            cg.fillPath()

            let screwR = max(1.2, R * 0.013)
            cg.setFillColor(UIColor(white: 0.90, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: -R * 0.022 - screwR, y: R * 0.095 - screwR, width: screwR * 2, height: screwR * 2))
            cg.fillEllipse(in: CGRect(x: R * 0.022 - screwR, y: R * 0.095 - screwR, width: screwR * 2, height: screwR * 2))

            cg.restoreGState()

            let gR = R * 0.098
            let gRect = CGRect(x: px - gR, y: py - gR, width: gR * 2, height: gR * 2)
            cg.saveGState()
            cg.addEllipse(in: gRect)
            cg.clip()
            if let g = CGGradient(colorsSpace: space, colors: chromeColors, locations: chromeLocs) {
                cg.drawLinearGradient(g,
                                      start: CGPoint(x: gRect.minX, y: gRect.minY),
                                      end: CGPoint(x: gRect.maxX, y: gRect.maxY),
                                      options: [])
            }
            cg.restoreGState()
            cg.setStrokeColor(UIColor(white: 0, alpha: 0.35).cgColor)
            cg.setLineWidth(1.0)
            cg.strokeEllipse(in: gRect)

            let capR = R * 0.038
            cg.setFillColor(UIColor(white: 0.22, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: px - capR, y: py - capR, width: capR * 2, height: capR * 2))
        }
    }
}
