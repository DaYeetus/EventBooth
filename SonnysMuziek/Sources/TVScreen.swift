import Combine
import SwiftUI
import UIKit

/// Het eigen scherm op de tv: alleen de songtekst, gelijk met de iPad.
final class TVViewController: UIViewController {
    private let stage = UIView()      // gedraaid vlak, als de tv op zijn kant hangt
    private let column = UIView()     // breedte van de tekst
    private let logo = UIImageView(image: UIImage(named: "Logo")?.withRenderingMode(.alwaysTemplate))
    private var pages: SongPagesView?
    private var pagesHeight: CGFloat = 0
    private var shownDrawings = true
    private var bag = Set<AnyCancellable>()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        column.clipsToBounds = true
        logo.tintColor = UIColor(white: 0.55, alpha: 1)
        logo.contentMode = .scaleAspectFit
        view.addSubview(stage); stage.addSubview(logo); stage.addSubview(column)

        let session = PlaySession.shared
        session.$document.receive(on: DispatchQueue.main).sink { [weak self] d in self?.show(d) }.store(in: &bag)
        session.viewport.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.follow() }.store(in: &bag)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if shownDrawings != UserDefaults.standard.bool(forKey: Pref.drawing) { show(PlaySession.shared.document) }
                view.setNeedsLayout()
            }
            .store(in: &bag)
    }

    private func show(_ doc: SongDocument?) {
        pages?.removeFromSuperview(); pages = nil
        logo.isHidden = doc != nil
        guard let doc else { return }
        shownDrawings = UserDefaults.standard.bool(forKey: Pref.drawing)
        let p = SongPagesView(document: doc, drawings: shownDrawings)
        p.layer.anchorPoint = .zero
        pages = p
        column.addSubview(p)
        view.setNeedsLayout(); view.layoutIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        guard b.width > 0, b.height > 0 else { return }
        let turn = UserDefaults.standard.integer(forKey: Pref.tvRotation)
        let sideways = turn % 180 != 0
        let size = sideways ? CGSize(width: b.height, height: b.width) : b.size
        stage.transform = .identity
        stage.bounds = CGRect(origin: .zero, size: size)
        stage.center = CGPoint(x: b.midX, y: b.midY)
        stage.transform = CGAffineTransform(rotationAngle: CGFloat(turn) * .pi / 180)

        let part = min(1, max(0.4, UserDefaults.standard.double(forKey: Pref.tvSize)))
        let w = (size.width * part).rounded()
        column.frame = CGRect(x: ((size.width - w) / 2).rounded(), y: 0, width: w, height: size.height)
        logo.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height).insetBy(dx: size.width * 0.28, dy: 0)
        if let pages {
            pages.transform = .identity
            pagesHeight = pages.layoutPages(width: w)
            pages.bounds = CGRect(x: 0, y: 0, width: w, height: pagesHeight)
        }
        let aspect = size.height / w
        if PlaySession.shared.tvAspect != aspect { PlaySession.shared.tvAspect = aspect }
        follow()
    }

    private func follow() {
        guard let pages, column.bounds.width > 0 else { return }
        let v = PlaySession.shared.viewport.value
        let w = column.bounds.width * v.zoom
        pages.transform = CGAffineTransform(scaleX: v.zoom, y: v.zoom)
        pages.layer.position = CGPoint(x: -v.x * w, y: -v.y * w)
        let visible = CGRect(x: 0, y: v.y * column.bounds.width, width: column.bounds.width, height: column.bounds.height / v.zoom)
        pages.update(visible: visible, scale: max(1, traitCollection.displayScale) * (v.zoom > 1.2 ? 1.5 : 1))
    }
}

/// Krijgt de tv van iPadOS zodra de kabel (of AirPlay) aangesloten is.
final class TVSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene, session.role == .windowExternalDisplayNonInteractive else { return }
        let w = UIWindow(windowScene: scene)
        w.rootViewController = TVViewController()
        w.isHidden = false
        window = w
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        window = nil
        PlaySession.shared.tvAspect = nil
    }
}

/// Vanaf iPadOS 27 krijgt een app de tv alleen nog als hij daar zelf om vraagt,
/// vanuit een scherm dat zichtbaar is. Daarom zit dit onzichtbaar achter het hoofdscherm.
struct TVRegistrar: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        #if !OLD_SDK
        if #available(iOS 27.0, *) { return TVRegistrarController() }
        #endif
        return UIViewController()
    }
    func updateUIViewController(_ vc: UIViewController, context: Context) {}
}

#if !OLD_SDK
@available(iOS 27.0, *)
private final class TVRegistrarController: UIViewController {
    private var registration: UISceneAccessoryRegistration?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        let config = UISceneConfiguration(name: "Tv", sessionRole: .windowExternalDisplayNonInteractive)
        config.delegateClass = TVSceneDelegate.self
        registration = registerSceneAccessory(UISceneAccessory.externalNonInteractive(sceneConfiguration: config))
    }
}
#endif

#if DEBUG
/// Alleen om te testen zonder tv
struct TVPreview: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> TVViewController { TVViewController() }
    func updateUIViewController(_ vc: TVViewController, context: Context) {}
}
#endif
