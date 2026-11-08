import SwiftUI
import AVFoundation

/// Speelt een video (startscherm) zonder geluid eindeloos af, schermvullend.
@MainActor
struct LoopingVideoView: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var looper: AVPlayerLooper?
        var currentURL: URL?
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspectFill
        start(url, in: v)
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        if v.currentURL != url { start(url, in: v) }
    }

    static func dismantleUIView(_ v: PlayerView, coordinator: ()) {
        v.playerLayer.player?.pause()
        v.looper = nil
        v.playerLayer.player = nil
    }

    private func start(_ url: URL, in v: PlayerView) {
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        v.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        v.playerLayer.player = player
        v.currentURL = url
        player.play()
    }
}
