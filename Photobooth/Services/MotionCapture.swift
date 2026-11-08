import AVFoundation
import CoreImage
import UIKit

/// Ontvangt beelden (en geluid) van de camera. Wordt alleen op de frame-queue van de camera aangeroepen.
protocol FrameSink: AnyObject {
    func handle(_ sample: CMSampleBuffer, isAudio: Bool)
}

/// Schaalt een camerabeeld naar een CGImage met de langste zijde maximaal `maxSide`.
enum FrameScaler {
    static let context = CIContext(options: [.cacheIntermediates: false])

    static func image(from sample: CMSampleBuffer, maxSide: CGFloat) -> CGImage? {
        guard let pb = CMSampleBufferGetImageBuffer(sample) else { return nil }
        var img = CIImage(cvPixelBuffer: pb)
        let longest = max(img.extent.width, img.extent.height)
        if longest > maxSide {
            let s = maxSide / longest
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        return context.createCGImage(img, from: img.extent.integral)
    }
}

/// Pakt beelden uit de camerastroom voor GIF (vaste tussenpozen) of boomerang (doorlopend).
final class FrameGrabber: FrameSink {
    enum Plan {
        case interval(count: Int, every: Double)       // GIF: N beelden, elke X seconden
        case continuous(duration: Double, fps: Double)  // boomerang: X seconden op Y beelden per seconde
    }

    private let plan: Plan
    private let maxSide: CGFloat
    private var startTime: Double?
    private var nextTime: Double = 0
    private var finished = false
    private(set) var frames: [CGImage] = []
    /// Wordt (op de frame-queue) aangeroepen na elk gepakt beeld, met het aantal tot nu toe
    var onFrame: ((Int) -> Void)?
    /// Wordt één keer aangeroepen als het plan klaar is
    var onDone: (([CGImage]) -> Void)?

    init(plan: Plan, maxSide: CGFloat) {
        self.plan = plan
        self.maxSide = maxSide
    }

    func handle(_ sample: CMSampleBuffer, isAudio: Bool) {
        guard !isAudio, !finished else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if startTime == nil {
            startTime = t
            nextTime = t
        }
        guard t >= nextTime, let img = FrameScaler.image(from: sample, maxSide: maxSide) else { return }
        frames.append(img)
        onFrame?(frames.count)
        switch plan {
        case .interval(let count, let every):
            nextTime += every
            if frames.count >= count { finish() }
        case .continuous(let duration, let fps):
            nextTime += 1 / fps
            if t - (startTime ?? t) >= duration { finish() }
        }
    }

    /// Ook te gebruiken als vangnet bij een time-out
    func finish() {
        guard !finished else { return }
        finished = true
        onDone?(frames)
    }
}

/// Neemt video (en eventueel geluid) op naar een mp4-bestand met AVAssetWriter.
final class VideoFileRecorder: FrameSink {
    let url: URL
    private let withAudio: Bool
    private let maxSide: CGFloat
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var stopped = false
    private(set) var poster: CGImage?

    init(url: URL, withAudio: Bool, maxSide: CGFloat = 1280) {
        self.url = url
        self.withAudio = withAudio
        self.maxSide = maxSide
    }

    func handle(_ sample: CMSampleBuffer, isAudio: Bool) {
        guard !stopped else { return }
        if writer == nil {
            guard !isAudio else { return }   // beginnen bij het eerste beeld
            setUp(firstFrame: sample)
        }
        guard let writer, writer.status == .writing else { return }
        if isAudio {
            if let a = audioInput, a.isReadyForMoreMediaData { a.append(sample) }
        } else if let v = videoInput, v.isReadyForMoreMediaData {
            v.append(sample)
        }
    }

    private func setUp(firstFrame sample: CMSampleBuffer) {
        guard let pb = CMSampleBufferGetImageBuffer(sample) else { return }
        let w = CGFloat(CVPixelBufferGetWidth(pb)), h = CGFloat(CVPixelBufferGetHeight(pb))
        let s = min(1, maxSide / max(w, h))
        let outW = Int((w * s / 2).rounded()) * 2, outH = Int((h * s / 2).rounded()) * 2
        try? FileManager.default.removeItem(at: url)
        guard let wr = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
        wr.shouldOptimizeForNetworkUse = true
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outW,
            AVVideoHeightKey: outH,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 5_000_000],
        ])
        v.expectsMediaDataInRealTime = true
        if wr.canAdd(v) { wr.add(v) }
        if withAudio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 44_100,
                AVEncoderBitRateKey: 96_000,
            ])
            a.expectsMediaDataInRealTime = true
            if wr.canAdd(a) { wr.add(a); audioInput = a }
        }
        _ = wr.startWriting()
        wr.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
        writer = wr
        videoInput = v
        poster = FrameScaler.image(from: sample, maxSide: 1280)
    }

    /// Opname afronden; geeft het bestand terug als het gelukt is
    func finish(_ completion: @escaping (URL?) -> Void) {
        stopped = true
        guard let writer, writer.status == .writing else {
            completion(nil)
            return
        }
        videoInput?.markAsFinished()
        audioInput?.markAsFinished()
        let url = self.url
        writer.finishWriting {
            completion(writer.status == .completed ? url : nil)
        }
    }
}
