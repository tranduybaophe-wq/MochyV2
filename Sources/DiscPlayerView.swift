import UIKit

/// Giao diện đĩa CD / Vinyl xoay lấy cảm hứng từ Sonic Atlas:
/// đĩa rãnh tròn có nhãn ảnh bìa + chữ vòng tròn, lớp ánh sáng phản chiếu tĩnh (sheen),
/// và cần gạt kim loại (tonearm) tự hạ xuống khi phát / nhấc lên khi tạm dừng.
final class DiscPlayerView: UIView {
    /// Gọi khi người dùng chạm vào đĩa (thường dùng để phát/tạm dừng).
    var onTap: (() -> Void)?

    private let shadowView = UIView()
    private let discHolder = UIView()
    private let discImageView = UIImageView()
    private let sheenImageView = UIImageView()
    private let tonearmView = TonearmView()

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var angle: CGFloat = 0
    private var velocity: CGFloat = 0
    private let targetVelocity: CGFloat = 0.58   // ~33 1/3 RPM cảm giác mượt mắt trên di động

    private var isPlayingState = false
    private var isActive = false

    private var currentImage: UIImage?
    private var currentTitle: String = ""
    private var currentAccent: UIColor = UIColor(red: 0.78, green: 0.27, blue: 0.16, alpha: 1)
    private var lastBakedRadius: CGFloat = 0
    private var lastSheenRadius: CGFloat = 0
    private var bakeToken: Int = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = true

        shadowView.isUserInteractionEnabled = false
        shadowView.backgroundColor = UIColor(white: 0.04, alpha: 1)
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.58
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 18)
        shadowView.layer.shadowRadius = 26
        addSubview(shadowView)

        discHolder.isUserInteractionEnabled = false
        discHolder.backgroundColor = .clear
        addSubview(discHolder)

        discImageView.contentMode = .scaleAspectFit
        discImageView.isUserInteractionEnabled = false
        discHolder.addSubview(discImageView)

        sheenImageView.contentMode = .scaleAspectFit
        sheenImageView.isUserInteractionEnabled = false
        sheenImageView.alpha = 0.88
        addSubview(sheenImageView)

        tonearmView.isUserInteractionEnabled = false
        addSubview(tonearmView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        stopDisplayLink()
    }

    // MARK: - API công khai

    func configure(image: UIImage?, title: String, accent: UIColor?) {
        let sameImage = (currentImage === image)
        let sameTitle = (currentTitle == title)
        let newAccent = accent ?? UIColor(red: 0.78, green: 0.27, blue: 0.16, alpha: 1)
        currentImage = image
        currentTitle = title
        currentAccent = newAccent
        if !sameImage || !sameTitle || discImageView.image == nil {
            rebakeDiscIfNeeded(force: true)
        }
    }

    func setPlaying(_ playing: Bool, animated: Bool = true) {
        isPlayingState = playing
        tonearmView.setEngaged(playing, animated: animated)
        updateDisplayLinkState()
    }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            rebakeDiscIfNeeded(force: false)
            rebakeSheenIfNeeded()
        }
        updateDisplayLinkState()
    }

    // MARK: - Bố cục

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let h = bounds.height
        guard w > 40 && h > 40 else { return }

        // Kích thước đĩa: đủ lớn để nổi bật, chừa khoảng cho cần gạt phía góc trên phải.
        let discDiameter = floor(min(w * 0.82, h * 0.86))
        let cx = w * 0.48
        let cy = h * 0.52
        let discFrame = CGRect(x: cx - discDiameter / 2, y: cy - discDiameter / 2,
                               width: discDiameter, height: discDiameter)

        shadowView.frame = discFrame.insetBy(dx: 6, dy: 6)
        shadowView.layer.cornerRadius = shadowView.bounds.width / 2
        shadowView.layer.shadowPath = UIBezierPath(ovalIn: shadowView.bounds).cgPath

        discHolder.bounds = CGRect(x: 0, y: 0, width: discDiameter, height: discDiameter)
        discHolder.center = CGPoint(x: cx, y: cy)
        discImageView.frame = discHolder.bounds

        sheenImageView.frame = discFrame

        tonearmView.frame = bounds
        tonearmView.updateGeometry(discCenter: CGPoint(x: cx, y: cy), discRadius: discDiameter / 2)

        rebakeDiscIfNeeded(force: false)
        rebakeSheenIfNeeded()
    }

    // MARK: - Tương tác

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

    // MARK: - Xoay đĩa mượt bằng CADisplayLink

    private func updateDisplayLinkState() {
        let shouldRun = isActive && (isPlayingState || velocity > 0.005)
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

        let target: CGFloat = isPlayingState ? targetVelocity : 0
        // Quán tính khởi động và dừng êm như mâm đĩa thật.
        let rate: CGFloat = isPlayingState ? 3.2 : 2.6
        velocity += (target - velocity) * min(1, dt * rate)

        if !isPlayingState && velocity < 0.004 {
            velocity = 0
            stopDisplayLink()
            return
        }

        angle += velocity * dt
        if angle > .pi * 2 { angle -= .pi * 2 }
        discHolder.transform = CGAffineTransform(rotationAngle: angle)
    }

    // MARK: - Dựng ảnh đĩa độ phân giải cao (rãnh, nhãn bìa, chữ vòng tròn, lỗ trục)

    private func rebakeDiscIfNeeded(force: Bool) {
        let radius = floor(discHolder.bounds.width / 2)
        guard radius > 30 else { return }
        if !force && abs(radius - lastBakedRadius) < 1 && discImageView.image != nil { return }
        lastBakedRadius = radius

        bakeToken += 1
        let token = bakeToken
        let img = currentImage
        let title = currentTitle
        let accent = currentAccent
        let scale = UIScreen.main.scale

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let rendered = DiscPlayerView.renderDiscImage(radius: radius, scale: scale, artwork: img, title: title, accent: accent)
            DispatchQueue.main.async {
                guard let self = self, self.bakeToken == token else { return }
                self.discImageView.image = rendered
            }
        }
    }

    private func rebakeSheenIfNeeded() {
        let radius = floor(sheenImageView.bounds.width / 2)
        guard radius > 30 else { return }
        if abs(radius - lastSheenRadius) < 1 && sheenImageView.image != nil { return }
        lastSheenRadius = radius
        sheenImageView.image = DiscPlayerView.renderSheenImage(radius: radius, scale: UIScreen.main.scale)
    }

    private static func renderDiscImage(radius R: CGFloat, scale: CGFloat, artwork: UIImage?, title: String, accent: UIColor) -> UIImage {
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

            // 1. Thân đĩa đen nhám có sắc độ hướng tâm.
            cg.saveGState()
            cg.addEllipse(in: CGRect(x: 0, y: 0, width: R * 2, height: R * 2))
            cg.clip()

            let bodyColors = [
                UIColor(red: 0.11, green: 0.115, blue: 0.13, alpha: 1).cgColor,
                UIColor(red: 0.055, green: 0.058, blue: 0.068, alpha: 1).cgColor,
                UIColor(red: 0.085, green: 0.09, blue: 0.105, alpha: 1).cgColor,
                UIColor(red: 0.04, green: 0.042, blue: 0.05, alpha: 1).cgColor
            ] as CFArray
            let bodyLocs: [CGFloat] = [0.0, 0.45, 0.82, 1.0]
            if let grad = CGGradient(colorsSpace: space, colors: bodyColors, locations: bodyLocs) {
                cg.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: R, options: [])
            }

            // 2. Các rãnh đĩa đồng tâm + khoảng nghỉ giữa các track (giống Sonic Atlas).
            let trackGaps: [CGFloat] = [0.50, 0.67, 0.83]
            let step = max(1.1, R / 115.0)
            var r = R * 0.385
            var idx = 0
            while r <= R * 0.962 {
                let frac = r / R
                var inGap = false
                for g in trackGaps {
                    if abs(frac - g) < 0.011 { inGap = true; break }
                }
                if !inGap {
                    // Dao động nhẹ độ sáng từng rãnh để nhìn tự nhiên.
                    let pulse = CGFloat((idx * 37 + 13) % 100) / 100.0
                    let alpha = 0.032 + pulse * 0.055
                    cg.setStrokeColor(UIColor(white: 1, alpha: alpha).cgColor)
                    cg.setLineWidth(max(0.45, step * 0.48))
                    cg.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
                }
                r += step
                idx += 1
            }

            // Khoảng trống phân tách track tối hơn nhẹ.
            for g in trackGaps {
                let gr = R * g
                cg.setStrokeColor(UIColor(white: 0, alpha: 0.45).cgColor)
                cg.setLineWidth(R * 0.012)
                cg.strokeEllipse(in: CGRect(x: cx - gr, y: cy - gr, width: gr * 2, height: gr * 2))
            }

            // Viền sáng mép ngoài & viền rãnh trong.
            let outerR = R * 0.985
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.16).cgColor)
            cg.setLineWidth(max(1.0, R * 0.012))
            cg.strokeEllipse(in: CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2))

            let runoutR = R * 0.372
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.14).cgColor)
            cg.setLineWidth(max(0.8, R * 0.007))
            cg.strokeEllipse(in: CGRect(x: cx - runoutR, y: cy - runoutR, width: runoutR * 2, height: runoutR * 2))

            // 3. Nhãn trung tâm (Center Label).
            let lr = R * 0.36
            cg.setFillColor(accent.cgColor)
            cg.fillEllipse(in: CGRect(x: cx - lr, y: cy - lr, width: lr * 2, height: lr * 2))

            // Đổ bóng nhẹ quanh mép nhãn.
            cg.saveGState()
            cg.addEllipse(in: CGRect(x: cx - lr, y: cy - lr, width: lr * 2, height: lr * 2))
            cg.clip()
            let shadeColors = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.34).cgColor] as CFArray
            if let lGrad = CGGradient(colorsSpace: space, colors: shadeColors, locations: [0.55, 1.0]) {
                cg.drawRadialGradient(lGrad, startCenter: center, startRadius: lr * 0.55, endCenter: center, endRadius: lr, options: [])
            }
            cg.restoreGState()

            // Ảnh bìa cắt tròn ở giữa nhãn.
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

            // Viền trắng quanh ảnh bìa.
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.88).cgColor)
            cg.setLineWidth(max(1.0, lr * 0.024))
            cg.strokeEllipse(in: CGRect(x: cx - artR, y: cy - artR, width: artR * 2, height: artR * 2))

            // 4. Chữ vòng tròn chạy quanh vành nhãn (giống Sonic Atlas).
            let shortTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let clipped = shortTitle.isEmpty ? "NOW PLAYING" : String(shortTitle.prefix(18))
            let ringText = "MOCHY  ·  \(clipped)  ·  33⅓ RPM  ·  "
            let chars = Array(ringText)
            if !chars.isEmpty {
                let fontSize = max(5.5, lr * 0.115)
                let font = UIFont(name: "Menlo-Bold", size: fontSize) ?? UIFont.systemFont(ofSize: fontSize, weight: .semibold)
                var rC: CGFloat = 0, gC: CGFloat = 0, bC: CGFloat = 0, aC: CGFloat = 0
                accent.getRed(&rC, green: &gC, blue: &bC, alpha: &aC)
                let luma = 0.299 * rC + 0.587 * gC + 0.114 * bC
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

            // 5. Lỗ trục giữa đĩa (Spindle hole) với viền kim loại.
            let holeR = max(4.0, lr * 0.11)
            cg.setFillColor(UIColor(white: 0.88, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2))
            cg.setStrokeColor(UIColor(white: 0, alpha: 0.55).cgColor)
            cg.setLineWidth(max(1.0, holeR * 0.24))
            cg.strokeEllipse(in: CGRect(x: cx - holeR, y: cy - holeR, width: holeR * 2, height: holeR * 2))

            let pinR = holeR * 0.42
            cg.setFillColor(UIColor(white: 0.12, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: cx - pinR, y: cy - pinR, width: pinR * 2, height: pinR * 2))

            cg.restoreGState()
        }
    }

    /// Ánh sáng phản chiếu hình cánh quạt tĩnh (anisotropic sheen) phủ trên bề mặt rãnh đĩa.
    private static func renderSheenImage(radius R: CGFloat, scale: CGFloat) -> UIImage {
        let size = CGSize(width: R * 2, height: R * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: R, y: R)

            // Chỉ hiện phản chiếu trong vùng rãnh đĩa (từ nhãn ra tới viền ngoài).
            let ring = UIBezierPath(arcCenter: center, radius: R * 0.98, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            ring.append(UIBezierPath(arcCenter: center, radius: R * 0.365, startAngle: 0, endAngle: .pi * 2, clockwise: false))
            ring.addClip()

            // Vẽ hai chùm sáng đối xứng theo góc chéo ~ -125° và +55° bằng nhiều lát mỏng để mượt trên iOS 12+.
            let peaks: [CGFloat] = [-2.18, 0.96]
            let slices = 44
            let halfSpread: CGFloat = 0.56
            for peak in peaks {
                for i in 0..<slices {
                    let t0 = -1.0 + 2.0 * CGFloat(i) / CGFloat(slices)
                    let t1 = -1.0 + 2.0 * CGFloat(i + 1) / CGFloat(slices)
                    let mid = (t0 + t1) * 0.5
                    // Đường cong cosine mũ 3 tạo vệt sáng sắc ở tâm, mờ dần ra hai bên.
                    let c = max(0, cos(mid * .pi * 0.5))
                    let intensity = c * c * c * 0.24
                    if intensity < 0.004 { continue }

                    let a0 = peak + t0 * halfSpread
                    let a1 = peak + t1 * halfSpread
                    let wedge = UIBezierPath()
                    wedge.move(to: center)
                    wedge.addArc(withCenter: center, radius: R, startAngle: a0, endAngle: a1, clockwise: true)
                    wedge.close()
                    cg.setFillColor(UIColor(red: 0.92, green: 0.95, blue: 1.0, alpha: intensity).cgColor)
                    cg.addPath(wedge.cgPath)
                    cg.fillPath()
                }
            }
        }
    }
}

/// Cần gạt kim loại (chrome tonearm) với đế tròn, đối trọng, ống kim loại và đầu kim.
private final class TonearmView: UIView {
    private let plinthView = UIView()
    private let armImageView = UIImageView()

    private var pivot = CGPoint.zero
    private var discRadius: CGFloat = 0
    private var engaged = false

    // Góc nghỉ (nằm ngoài mép đĩa) và góc phát (hạ kim lên rãnh đĩa).
    private let restAngle: CGFloat = 0.06
    private let playAngle: CGFloat = 0.42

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
        guard R > 30 else { return }
        let needsRedraw = abs(R - discRadius) >= 1
        discRadius = R

        // Đặt trục xoay ở góc trên phải của đĩa, luôn nằm gọn trong khung nhìn.
        let px = min(bounds.width - R * 0.22, discCenter.x + R * 0.92)
        let py = max(R * 0.22, discCenter.y - R * 0.88)
        pivot = CGPoint(x: px, y: py)

        let plinthD = R * 0.34
        plinthView.frame = CGRect(x: px - plinthD / 2, y: py - plinthD / 2, width: plinthD, height: plinthD)
        plinthView.layer.cornerRadius = plinthD / 2
        plinthView.backgroundColor = UIColor(red: 0.16, green: 0.165, blue: 0.185, alpha: 1)
        plinthView.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
        plinthView.layer.borderWidth = 1.0

        // Ảnh cần gạt vẽ dọc hướng xuống dưới; anchorPoint đặt đúng tâm trục xoay.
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

    func setEngaged(_ on: Bool, animated: Bool) {
        engaged = on
        applyAngle(animated: animated)
    }

    private func applyAngle(animated: Bool) {
        let targetAngle = engaged ? playAngle : restAngle
        let liftScale: CGFloat = engaged ? 1.0 : 1.025
        let transform = CGAffineTransform(rotationAngle: targetAngle).scaledBy(x: liftScale, y: liftScale)
        let shadowOffset = engaged ? CGSize(width: 4, height: 7) : CGSize(width: 8, height: 14)

        let changes = {
            self.armImageView.transform = transform
            self.armImageView.layer.shadowOffset = shadowOffset
        }
        if animated {
            UIView.animate(withDuration: 0.55, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.2,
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

            // 1. Đối trọng phía sau trục (Counterweight).
            let cwW = R * 0.13
            let cwH = R * 0.19
            let cwRect = CGRect(x: px - cwW / 2, y: py - R * 0.30, width: cwW, height: cwH)
            fillHorizontalGradient(cwRect, corner: R * 0.02, colors: steelColors, locs: steelLocs)

            // 2. Ống cần kim loại (Chrome tube) chạy từ trục xuống đầu kim.
            let tubeW = max(3.5, R * 0.048)
            let tubeLen = R * 0.92
            let tubeRect = CGRect(x: px - tubeW / 2, y: py - R * 0.14, width: tubeW, height: tubeLen + R * 0.14)
            fillHorizontalGradient(tubeRect, corner: tubeW / 2, colors: chromeColors, locs: chromeLocs)

            // 3. Đầu kim (Headshell) hơi nghiêng vào trong tâm đĩa.
            cg.saveGState()
            cg.translateBy(x: px, y: py + tubeLen)
            cg.rotate(by: 0.34)

            // Cổ nối thép.
            let colW = R * 0.072
            let colH = R * 0.045
            fillHorizontalGradient(CGRect(x: -colW / 2, y: -colH * 0.5, width: colW, height: colH),
                                   corner: R * 0.012, colors: steelColors, locs: steelLocs)

            // Thanh gạt tay nhỏ (finger lift).
            let liftPath = UIBezierPath()
            liftPath.move(to: CGPoint(x: colW * 0.4, y: R * 0.04))
            liftPath.addQuadCurve(to: CGPoint(x: R * 0.11, y: R * 0.12), controlPoint: CGPoint(x: R * 0.095, y: R * 0.06))
            cg.setStrokeColor(UIColor(white: 0.80, alpha: 1).cgColor)
            cg.setLineWidth(max(1.5, R * 0.017))
            cg.setLineCap(.round)
            cg.addPath(liftPath.cgPath)
            cg.strokePath()

            // Thân đầu kim.
            let hsW = R * 0.105
            let hsH = R * 0.195
            let hsRect = CGRect(x: -hsW / 2, y: R * 0.01, width: hsW, height: hsH)
            fillHorizontalGradient(hsRect, corner: R * 0.02, colors: chromeColors, locs: chromeLocs)

            // Cartridge đen bên trong + 2 ốc bạc.
            let cartRect = CGRect(x: -hsW * 0.36, y: R * 0.045, width: hsW * 0.72, height: hsH * 0.72)
            cg.setFillColor(UIColor(red: 0.08, green: 0.085, blue: 0.10, alpha: 1).cgColor)
            cg.addPath(UIBezierPath(roundedRect: cartRect, cornerRadius: R * 0.012).cgPath)
            cg.fillPath()

            let screwR = max(1.2, R * 0.013)
            cg.setFillColor(UIColor(white: 0.90, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: -R * 0.022 - screwR, y: R * 0.095 - screwR, width: screwR * 2, height: screwR * 2))
            cg.fillEllipse(in: CGRect(x: R * 0.022 - screwR, y: R * 0.095 - screwR, width: screwR * 2, height: screwR * 2))

            cg.restoreGState()

            // 4. Khớp trục xoay (Gimbal) ở tâm pivot.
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
