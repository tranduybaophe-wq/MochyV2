import Foundation
import AVFoundation

/// Hiệu ứng âm thanh đĩa than nhẹ (tự tổng hợp PCM WAV trong bộ nhớ, không cần tệp ngoài):
/// - Tiếng hạ kim êm (needle drop) khi bắt đầu phát
/// - Tiếng nổ lách tách nhẹ (warm vinyl crackle) lặp mượt trong lúc phát khi người dùng bật.
final class VinylSoundFX {
    static let shared = VinylSoundFX()

    private var cracklePlayer: AVAudioPlayer?
    private var needlePlayer: AVAudioPlayer?
    private var lastNeedleTime: Date = .distantPast
    private let queue = DispatchQueue(label: "mochy.vinylfx", qos: .utility)

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(playerChanged), name: .playerStateChanged, object: nil)
    }

    @objc private func playerChanged() {
        syncWithPlayer()
    }

    func syncWithPlayer() {
        let on = AppSettings.vinylAudioFX && AppSettings.cdDiscMode && PlayerEngine.shared.isPlaying
        queue.async { [weak self] in
            guard let self = self else { return }
            if on {
                self.ensureCracklePlayer()
                if let p = self.cracklePlayer, !p.isPlaying {
                    p.volume = 0.14
                    p.play()
                }
            } else {
                self.cracklePlayer?.pause()
            }
        }
    }

    func playNeedleDrop() {
        guard AppSettings.vinylAudioFX && AppSettings.cdDiscMode else { return }
        let now = Date()
        guard now.timeIntervalSince(lastNeedleTime) > 0.6 else { return }
        lastNeedleTime = now
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.needlePlayer == nil {
                let data = VinylSoundFX.makeNeedleDropWAV()
                self.needlePlayer = try? AVAudioPlayer(data: data)
                self.needlePlayer?.prepareToPlay()
            }
            self.needlePlayer?.currentTime = 0
            self.needlePlayer?.volume = 0.28
            self.needlePlayer?.play()
        }
    }

    private func ensureCracklePlayer() {
        guard cracklePlayer == nil else { return }
        let data = VinylSoundFX.makeCrackleLoopWAV()
        if let p = try? AVAudioPlayer(data: data) {
            p.numberOfLoops = -1
            p.volume = 0.14
            p.prepareToPlay()
            cracklePlayer = p
        }
    }

    // MARK: - Tổng hợp WAV 16-bit mono 22050 Hz

    private static func makeNeedleDropWAV() -> Data {
        let sr = 22050
        let count = Int(Double(sr) * 0.22)
        var samples = [Int16](repeating: 0, count: count)
        var seed: UInt32 = 0x5EED1234
        var lp: Double = 0
        for i in 0..<count {
            let t = Double(i) / Double(sr)
            seed = seed &* 1664525 &+ 1013904223
            let white = (Double(seed >> 16) / 32768.0) - 1.0
            lp = lp * 0.88 + white * 0.12
            // Tiếng "bụp" trầm của đầu kim chạm mặt đĩa + chút ma sát ngắn.
            let thump = sin(2.0 * Double.pi * (88.0 - t * 140.0) * t) * exp(-t * 24.0) * 0.65
            let click = (t > 0.012 && t < 0.017) ? white * 0.55 : 0.0
            let hiss = lp * exp(-t * 14.0) * 0.22
            let v = max(-0.95, min(0.95, thump + click + hiss))
            samples[i] = Int16(v * 32767.0)
        }
        return encodeWAV(samples: samples, sampleRate: sr)
    }

    private static func makeCrackleLoopWAV() -> Data {
        let sr = 22050
        let count = sr * 4
        var samples = [Int16](repeating: 0, count: count)
        var seed: UInt32 = 0xC0FFEE99
        var b0 = 0.0, b1 = 0.0, b2 = 0.0
        var popDecay = 0.0
        for i in 0..<count {
            seed = seed &* 1664525 &+ 1013904223
            let u = Double(seed >> 16) / 65535.0
            let white = u * 2.0 - 1.0
            // Lọc nhiễu hồng êm nhẹ (warm dust floor).
            b0 = 0.99 * b0 + white * 0.045
            b1 = 0.95 * b1 + white * 0.06
            b2 = 0.72 * b2 + white * 0.09
            let floorNoise = (b0 + b1 + b2) * 0.14

            // Thỉnh thoảng có hạt nổ lách tách rất nhỏ.
            seed = seed &* 1664525 &+ 1013904223
            let rPop = Double(seed & 0xFFFF) / 65535.0
            if rPop > 0.99945 {
                popDecay = (rPop > 0.99985 ? 0.52 : 0.26) * (white >= 0 ? 1.0 : -1.0)
            }
            let pop = popDecay
            popDecay *= 0.84

            // Làm mượt 20ms đầu/cuối để vòng lặp không bị "cụp".
            let fadeLen = 440
            var env = 1.0
            if i < fadeLen { env = Double(i) / Double(fadeLen) }
            else if i > count - fadeLen { env = Double(count - i) / Double(fadeLen) }

            let v = max(-0.9, min(0.9, (floorNoise + pop) * env))
            samples[i] = Int16(v * 32767.0)
        }
        return encodeWAV(samples: samples, sampleRate: sr)
    }

    private static func encodeWAV(samples: [Int16], sampleRate: Int) -> Data {
        let dataSize = samples.count * 2
        var d = Data(capacity: 44 + dataSize)
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            d.append(UnsafeBufferPointer(start: &le, count: 1))
        }
        func appendU16(_ v: UInt16) {
            var le = v.littleEndian
            d.append(UnsafeBufferPointer(start: &le, count: 1))
        }
        d.append(contentsOf: "RIFF".utf8)
        appendU32(UInt32(36 + dataSize))
        d.append(contentsOf: "WAVE".utf8)
        d.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1)                    // PCM
        appendU16(1)                    // Mono
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * 2))
        appendU16(2)
        appendU16(16)
        d.append(contentsOf: "data".utf8)
        appendU32(UInt32(dataSize))
        samples.withUnsafeBufferPointer { ptr in
            d.append(ptr)
        }
        return d
    }
}
