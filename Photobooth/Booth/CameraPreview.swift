import SwiftUI
import AVFoundation

/// Live beeld van de selfiecamera. Er is steeds één actief voorbeeld (photobooth óf beheer).
struct CameraPreview: UIViewRepresentable {
    let camera: CameraController
    var active = true
    var fill = true

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.backgroundColor = .black
        v.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        if active { camera.attach(previewLayer: v.previewLayer) }
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        if active && !camera.isAttached(uiView.previewLayer) {
            camera.attach(previewLayer: uiView.previewLayer)
        }
    }
}
