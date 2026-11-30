import Combine
import AVFoundation
import UIKit

/// Selfiecamera van de iPad met handmatige witbalans, belichting en zoom.
/// De AVCaptureSession draait op een eigen queue; gepubliceerde waarden worden op main gezet.
final class CameraController: NSObject, ObservableObject {
    struct Ranges: Equatable {
        var minISO: Float = 25
        var maxISO: Float = 1600
        var minShutter: Double = 15       // 1/15 s
        var maxShutter: Double = 8000     // 1/8000 s
        var minBias: Float = -3
        var maxBias: Float = 3
        var maxZoom: CGFloat = 3
        var supportsManualExposure = false
        var supportsLockedWhiteBalance = false
    }

    let session = AVCaptureSession()
    @Published private(set) var authorized: Bool?
    @Published private(set) var running = false
    @Published private(set) var ranges = Ranges()
    @Published private(set) var errorText: String? {
        didSet { if let e = errorText, e != oldValue { PrintLog.shared.add("camera", e) } }
    }
    /// Huidige automatische waarden, handig om handmatige instellingen op te baseren
    @Published private(set) var currentISO: Float = 0
    @Published private(set) var currentShutter: Double = 0
    @Published private(set) var currentTemperature: Float = 0

    private let queue = DispatchQueue(label: "photobooth.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var configured = false
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var pendingCapture: ((UIImage?) -> Void)?
    private var mirrorPreview = true
    private var mirrorPhoto = false
    private var statsTimer: Timer?

    // Bewegende opnames (GIF, boomerang, video)
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let audioDataOutput = AVCaptureAudioDataOutput()
    private var audioInput: AVCaptureDeviceInput?
    private let frameQueue = DispatchQueue(label: "photobooth.frames")
    private var sink: FrameSink?            // alleen gebruiken op frameQueue
    private var lastTuning: CameraTuning?

    // MARK: Opstarten

    func requestAccessAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            DispatchQueue.main.async { self.authorized = true }
            start()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { self.authorized = ok }
                if ok { self.start() }
            }
        default:
            DispatchQueue.main.async { self.authorized = false }
        }
    }

    private func start() {
        queue.async {
            if !self.configured { self.configure() }
            if !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.running = running
                self.startStatsTimer()
            }
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async { self.running = false }
        }
    }

    private func configure() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInTrueDepthCamera],
                                                         mediaType: .video, position: .front)
        guard let cam = discovery.devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? discovery.devices.first,
              let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.errorText = "Selfiecamera niet gevonden." }
            return
        }
        session.addInput(input)
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        // Beeldstroom voor GIF/boomerang/video; staat uit tot er opgenomen wordt
        videoDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.setSampleBufferDelegate(self, queue: frameQueue)
        if session.canAddOutput(videoDataOutput) {
            session.addOutput(videoDataOutput)
            videoDataOutput.connection(with: .video)?.isEnabled = false
        }
        audioDataOutput.setSampleBufferDelegate(self, queue: frameQueue)
        photoOutput.maxPhotoQualityPrioritization = .quality
        if let dims = cam.activeFormat.supportedMaxPhotoDimensions.last {
            photoOutput.maxPhotoDimensions = dims
        }
        session.commitConfiguration()
        device = cam
        configured = true
        if let t = lastTuning { applyOnQueue(t) }

        var r = Ranges()
        r.minISO = cam.activeFormat.minISO
        r.maxISO = cam.activeFormat.maxISO
        r.minShutter = 1 / max(cam.activeFormat.maxExposureDuration.seconds, 1 / 8000)
        r.maxShutter = 1 / max(cam.activeFormat.minExposureDuration.seconds, 1 / 100_000)
        r.minBias = cam.minExposureTargetBias
        r.maxBias = cam.maxExposureTargetBias
        r.maxZoom = min(cam.activeFormat.videoMaxZoomFactor, 4)
        r.supportsManualExposure = cam.isExposureModeSupported(.custom)
        r.supportsLockedWhiteBalance = cam.isWhiteBalanceModeSupported(.locked)
        let finalRanges = r
        DispatchQueue.main.async {
            self.ranges = finalRanges
            if let layer = self.previewLayer { self.attach(previewLayer: layer) }
        }
    }

    /// Kleurtemperatuur van de huidige witbalans, zonder ooit een uitzondering te veroorzaken
    static func safeTemperature(_ d: AVCaptureDevice) -> Float? {
        let g = d.deviceWhiteBalanceGains
        let maxG = d.maxWhiteBalanceGain
        guard maxG >= 1, g.redGain.isFinite, g.greenGain.isFinite, g.blueGain.isFinite,
              g.redGain > 0, g.greenGain > 0, g.blueGain > 0 else { return nil }
        let c = AVCaptureDevice.WhiteBalanceGains(redGain: min(max(g.redGain, 1), maxG),
                                                  greenGain: min(max(g.greenGain, 1), maxG),
                                                  blueGain: min(max(g.blueGain, 1), maxG))
        let t = d.temperatureAndTintValues(for: c).temperature
        return t.isFinite ? t : nil
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, let d = self.device else { return }
            self.currentISO = d.iso
            self.currentShutter = d.exposureDuration.seconds > 0 ? 1 / d.exposureDuration.seconds : 0
            // iOS gooit een fout (en sluit de app) als de gains buiten 1...max liggen; dat gebeurt
            // o.a. vlak na het starten of als de camera even onderbroken is. Daarom eerst begrenzen.
            guard self.session.isRunning, !self.session.isInterrupted else { return }
            if let t = Self.safeTemperature(d) { self.currentTemperature = t }
        }
    }

    // MARK: Voorbeeldbeeld en draaiing

    /// Koppel een preview-laag. De draaiing volgt automatisch de stand van de iPad.
    func isAttached(_ layer: AVCaptureVideoPreviewLayer) -> Bool {
        previewLayer === layer && layer.session != nil
    }

    func attach(previewLayer layer: AVCaptureVideoPreviewLayer) {
        if let old = previewLayer, old !== layer { old.session = nil }
        previewLayer = layer
        layer.session = session
        guard let device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        rotationCoordinator = coordinator
        applyPreviewRotation(coordinator.videoRotationAngleForHorizonLevelPreview)
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] c, _ in
            DispatchQueue.main.async { self?.applyPreviewRotation(c.videoRotationAngleForHorizonLevelPreview) }
        }
        applyMirroring()
    }

    private func applyPreviewRotation(_ angle: CGFloat) {
        guard let conn = previewLayer?.connection, conn.isVideoRotationAngleSupported(angle) else { return }
        conn.videoRotationAngle = angle
    }

    func setMirroring(preview: Bool, photo: Bool) {
        mirrorPreview = preview
        mirrorPhoto = photo
        applyMirroring()
    }

    private func applyMirroring() {
        if let conn = previewLayer?.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = mirrorPreview
        }
        let photoMirror = mirrorPhoto
        queue.async {
            if let conn = self.photoOutput.connection(with: .video), conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = photoMirror
            }
        }
    }

    // MARK: Afstelling

    func apply(_ t: CameraTuning) {
        queue.async {
            self.lastTuning = t
            self.applyOnQueue(t)
        }
    }

    /// Moet op `queue` draaien
    private func applyOnQueue(_ t: CameraTuning) {
        do {
            guard let d = self.device else { return }
            try d.lockForConfiguration()
            defer { d.unlockForConfiguration() }

            // Witbalans
            if t.whiteBalanceAuto || !d.isWhiteBalanceModeSupported(.locked) {
                if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            } else {
                let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: min(max(t.temperature, 2000), 10000),
                                                                             tint: min(max(t.tint, -150), 150))
                var gains = d.deviceWhiteBalanceGains(for: tt)
                let maxG = d.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), maxG)
                gains.greenGain = min(max(gains.greenGain, 1), maxG)
                gains.blueGain = min(max(gains.blueGain, 1), maxG)
                d.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            }

            // Belichting
            switch t.exposureMode {
            case .manual where d.isExposureModeSupported(.custom):
                let f = d.activeFormat
                let seconds = 1 / max(t.shutterDenominator, 1)
                let clamped = min(max(seconds, f.minExposureDuration.seconds), f.maxExposureDuration.seconds)
                let duration = CMTime(seconds: clamped, preferredTimescale: 1_000_000)
                let iso = min(max(t.iso, f.minISO), f.maxISO)
                d.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
            default:
                if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                let bias = t.exposureMode == .bias ? min(max(t.bias, d.minExposureTargetBias), d.maxExposureTargetBias) : 0
                d.setExposureTargetBias(bias, completionHandler: nil)
            }

            // Zoom (inzoomen om de kadering te verbeteren)
            d.videoZoomFactor = min(max(t.zoom, 1), min(d.activeFormat.videoMaxZoomFactor, 4))
        } catch {
            DispatchQueue.main.async { self.errorText = "Camera-instelling mislukt: \(error.localizedDescription)" }
        }
    }

    // MARK: Foto maken

    @MainActor
    func capture() async -> UIImage? {
        await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
            let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture
            queue.async {
                guard self.session.isRunning, self.pendingCapture == nil else {
                    cont.resume(returning: nil)
                    return
                }
                if let conn = self.photoOutput.connection(with: .video) {
                    if let angle, conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
                }
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.photoQualityPrioritization = .balanced   // snel genoeg om binnen de flits te vallen
                settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
                self.pendingCapture = { img in cont.resume(returning: img) }
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }
}

// MARK: - Bewegende opnames

extension CameraController {
    /// Beelden (en eventueel geluid) doorsturen naar `sink` tot `stopStream()`
    @MainActor
    func startStream(to sink: FrameSink) {
        let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture
        let mirror = mirrorPhoto
        queue.async {
            if let conn = self.videoDataOutput.connection(with: .video) {
                if let angle, conn.isVideoRotationAngleSupported(angle) { conn.videoRotationAngle = angle }
                if conn.isVideoMirroringSupported {
                    conn.automaticallyAdjustsVideoMirroring = false
                    conn.isVideoMirrored = mirror
                }
                conn.isEnabled = true
            }
            self.frameQueue.async { self.sink = sink }
        }
    }

    func stopStream() {
        frameQueue.async { self.sink = nil }
        queue.async { self.videoDataOutput.connection(with: .video)?.isEnabled = false }
    }

    /// Microfoon aan of uit zetten voor video met geluid. Geeft true als geluid beschikbaar is.
    func setAudio(_ on: Bool) async -> Bool {
        if on {
            let granted: Bool
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: granted = true
            case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .audio)
            default: granted = false
            }
            if !granted { return false }
        }
        return await withCheckedContinuation { cont in
            queue.async {
                self.session.beginConfiguration()
                defer { self.session.commitConfiguration() }
                if on {
                    if self.audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
                       let input = try? AVCaptureDeviceInput(device: mic), self.session.canAddInput(input) {
                        self.session.addInput(input)
                        self.audioInput = input
                    }
                    if !self.session.outputs.contains(self.audioDataOutput), self.session.canAddOutput(self.audioDataOutput) {
                        self.session.addOutput(self.audioDataOutput)
                    }
                    cont.resume(returning: self.audioInput != nil)
                } else {
                    if let input = self.audioInput { self.session.removeInput(input) }
                    self.audioInput = nil
                    if self.session.outputs.contains(self.audioDataOutput) { self.session.removeOutput(self.audioDataOutput) }
                    cont.resume(returning: false)
                }
            }
        }
    }

    /// Video-opname afronden: eerst de stroom stoppen, dan (op dezelfde queue) het bestand afsluiten
    func finishRecording(_ recorder: VideoFileRecorder) async -> URL? {
        queue.async { self.videoDataOutput.connection(with: .video)?.isEnabled = false }
        return await withCheckedContinuation { cont in
            frameQueue.async {
                self.sink = nil
                recorder.finish { url in cont.resume(returning: url) }
            }
        }
    }

    /// Beelden pakken volgens een plan (GIF of boomerang). `onFrame` krijgt het aantal tot nu toe.
    @MainActor
    func grabFrames(_ plan: FrameGrabber.Plan, maxSide: CGFloat, onFrame: @escaping @MainActor (Int) -> Void) async -> [CGImage] {
        let grabber = FrameGrabber(plan: plan, maxSide: maxSide)
        let limit: Double
        switch plan {
        case .interval(let count, let every): limit = Double(count) * every + 3
        case .continuous(let duration, _): limit = duration + 3
        }
        let frames: [CGImage] = await withCheckedContinuation { cont in
            grabber.onFrame = { n in Task { @MainActor in onFrame(n) } }
            grabber.onDone = { frames in cont.resume(returning: frames) }
            startStream(to: grabber)
            // Vangnet: komen er geen beelden (camera hapert), dan stoppen met wat er is
            frameQueue.asyncAfter(deadline: .now() + limit) { grabber.finish() }
        }
        stopStream()
        return frames
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        sink?.handle(sampleBuffer, isAudio: output === audioDataOutput)
    }
}

extension CameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        var image: UIImage?
        if error == nil, let data = photo.fileDataRepresentation() {
            image = UIImage(data: data)
        }
        let done = pendingCapture
        pendingCapture = nil
        done?(image)
    }
}
