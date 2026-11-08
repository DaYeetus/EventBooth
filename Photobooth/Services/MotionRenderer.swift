import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Maakt van losse camerabeelden een GIF of een boomerang-video, met optionele overlay (PNG).
enum MotionRenderer {

    /// Beeld + overlay samenvoegen op het formaat van het beeld (overlay wordt passend uitgerekt)
    static func compose(_ frames: [CGImage], overlay: UIImage?) -> [CGImage] {
        guard let overlay else { return frames }
        return frames.compactMap { frame in
            let size = CGSize(width: frame.width, height: frame.height)
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1
            f.opaque = true
            return UIGraphicsImageRenderer(size: size, format: f).image { _ in
                UIImage(cgImage: frame).draw(in: CGRect(origin: .zero, size: size))
                overlay.draw(in: CGRect(origin: .zero, size: size))
            }.cgImage
        }
    }

    /// Bewegende GIF die eindeloos herhaalt
    static func gif(_ frames: [CGImage], frameDelay: Double) -> Data? {
        let data = NSMutableData()
        guard !frames.isEmpty,
              let dest = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames.count, nil) else { return nil }
        CGImageDestinationSetProperties(dest, [
            kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFLoopCount as String: 0],
        ] as CFDictionary)
        let frameProps = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFDelayTime as String: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime as String: frameDelay,
            ],
        ] as CFDictionary
        for f in frames {
            CGImageDestinationAddImage(dest, f, frameProps)
        }
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Volgorde voor een boomerang: heen en terug, een paar keer achter elkaar
    static func boomerangOrder(count: Int, loops: Int = 3) -> [Int] {
        guard count > 1 else { return Array(repeating: 0, count: max(1, loops)) }
        let forward = Array(0..<count)
        let back = Array((1..<(count - 1)).reversed())
        let once = forward + back
        return Array((0..<loops).map { _ in once }.joined())
    }

    /// Boomerang als mp4 (H.264), afgespeeld op `fps` beelden per seconde
    static func boomerang(_ frames: [CGImage], to url: URL, fps: Int32 = 30) async throws {
        guard let first = frames.first else { throw APIError(message: "Geen beelden opgenomen") }
        let w = first.width / 2 * 2, h = first.height / 2 * 2
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? APIError(message: "Video maken mislukt") }
        writer.startSession(atSourceTime: .zero)

        // Elk uniek beeld één keer omzetten naar een pixelbuffer
        let buffers = frames.compactMap { pixelBuffer(from: $0, width: w, height: h, pool: adaptor.pixelBufferPool) }
        guard buffers.count == frames.count else { throw APIError(message: "Video maken mislukt") }

        for (i, idx) in boomerangOrder(count: buffers.count).enumerated() {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            adaptor.append(buffers[idx], withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? APIError(message: "Video maken mislukt") }
    }

    private static func pixelBuffer(from image: CGImage, width: Int, height: Int, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        if let pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        } else {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &pb)
        }
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pb
    }
}
