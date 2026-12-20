import SwiftUI
import UIKit

/// Shows the live Pyinsect site and drives it with the Siri Remote.
///
/// The site runs in UIWebView: tvOS has it in the system but hides it from apps, so it's created
/// at run time (like the tvOS Browser app does). It's driven entirely from here:
/// - Buttons mode (default): swipe or click the edges to move between buttons, click to press.
/// - Pointer mode (Play/Pause): a cursor you move on the touch surface; hold the click to drag.
/// - Menu: closes what's open or goes back; on the home page it leaves the app.
final class WebViewController: UIViewController {
    private var web: UIView?
    private let splash = SplashView()
    private let cursor = UIImageView()
    private let hint = HintView()
    private lazy var webDelegate = WebDelegate(owner: self)

    private(set) var pageReady = false
    private var pointerMode = false
    private var cursorPoint = CGPoint(x: 960, y: 540)
    private var selectHeld = false
    private var menuHandled = false
    private var panSum = CGPoint.zero
    private var panStepped = false
    private var shownHint = false

    override func loadView() {
        view = UIView()
        view.backgroundColor = Theme.night
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        splash.frame = view.bounds
        splash.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        splash.onRetry = { [weak self] in self?.reload() }
        splash.onOffline = { [weak self] in self?.openOffline() }

        guard let web = Self.makeWebView() else {
            view.addSubview(splash)
            splash.showError("This Apple TV's tvOS has no web view for apps, so the Pyinsect site can't open here.\n"
                + "You can still identify photos without the site.", canRetry: false)
            focusSplash()
            return
        }
        self.web = web
        web.frame = view.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.setValue(webDelegate, forKey: "delegate")
        view.addSubview(web)

        cursor.image = Self.cursorImage()
        cursor.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        cursor.center = cursorPoint
        cursor.isHidden = true
        view.addSubview(cursor)

        hint.frame = view.bounds
        hint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(hint)
        view.addSubview(splash)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)

        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        Autopilot.startIfAsked(self)
    }

    override var canBecomeFirstResponder: Bool { true }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        splash.superview != nil && splash.isShowingError ? splash.focusTargets : super.preferredFocusEnvironments
    }

    // MARK: The web view

    private static func makeWebView() -> UIView? {
        guard let type = NSClassFromString("UIWebView") as? NSObject.Type,
              let web = type.init() as? UIView
        else { return nil }
        web.setValue(true, forKey: "scalesPageToFit")
        web.isUserInteractionEnabled = false   // the remote drives it through tv-shim.js
        web.backgroundColor = Theme.night
        web.isOpaque = false
        if let scroll = web.value(forKey: "scrollView") as? UIScrollView {
            scroll.bounces = false
            scroll.indicatorStyle = .white
        }
        return web
    }

    func reload() {
        guard let web else { return }
        pageReady = false
        splash.showLoading()
        _ = web.perform(NSSelectorFromString("loadRequest:"), with: URLRequest(url: siteURL))
    }

    /// Runs JavaScript in the page and returns its result as text.
    @discardableResult
    func js(_ code: String) -> String {
        guard let web else { return "" }
        let result = web.perform(NSSelectorFromString("stringByEvaluatingJavaScriptFromString:"), with: code)
        return result?.takeUnretainedValue() as? String ?? ""
    }

    func pageLoaded() {
        guard !pageReady else { return }
        if js("typeof window.__tv") != "object" {
            // Another site (a link away from Pyinsect): still usable with the remote, but without the TV script.
            NSLog("Pyinsect TV: page has no TV script: %@", js("location.href"))
        }
        pageReady = true
        UIView.animate(withDuration: 0.4, animations: { self.splash.alpha = 0 }) { _ in
            self.splash.removeFromSuperview()
            self.splash.alpha = 1
        }
        if !shownHint {
            shownHint = true
            hint.show("Swipe to move  ·  Click to choose  ·  ⏯ Play/Pause for a pointer  ·  Menu to go back", seconds: 9)
        }
    }

    func pageFailed(_ error: NSError) {
        // Cancelled loads and frame changes aren't failures.
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        NSLog("Pyinsect TV: load failed: %@", error)
        guard !pageReady else { return }
        if splash.superview == nil { view.addSubview(splash) }
        splash.showError("Pyinsect couldn't reach the site.\nCheck that the Apple TV is connected to the internet.\n(\(error.localizedDescription))",
                         canRetry: true)
        focusSplash()
    }

    private func focusSplash() {
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func openOffline() {
        let offline = UIHostingController(rootView: PhotoGridView())
        offline.modalPresentationStyle = .fullScreen
        present(offline, animated: true)
    }

    // MARK: The remote

    private var canDrive: Bool { pageReady && presentedViewController == nil }

    private func tv(_ call: String) -> String {
        js("window.__tv ? String(__tv.\(call)) : ''")
    }

    func arrow(_ direction: String) {
        if pointerMode {
            let step: CGFloat = 60
            let d: CGPoint = direction == "up" ? CGPoint(x: 0, y: -step) : direction == "down" ? CGPoint(x: 0, y: step)
                : direction == "left" ? CGPoint(x: -step, y: 0) : CGPoint(x: step, y: 0)
            moveCursor(by: d)
        } else {
            tv("key('\(direction)')")
        }
    }

    func click() { tv("select()") }

    func goBack() -> Bool {
        let answer = js("window.__tv ? String(__tv.back()) : (history.length > 1 ? (history.back(), '1') : '0')")
        return answer == "1"
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard canDrive, let press = presses.first else { return super.pressesBegan(presses, with: event) }
        switch press.type {
        case .upArrow: arrow("up")
        case .downArrow: arrow("down")
        case .leftArrow: arrow("left")
        case .rightArrow: arrow("right")
        case .select:
            if pointerMode {
                selectHeld = true
                pointer("down")
            } else {
                click()
            }
        case .menu:
            menuHandled = goBack()
            if !menuHandled { super.pressesBegan(presses, with: event) }
        case .playPause:
            togglePointer()
        default:
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first else { return super.pressesEnded(presses, with: event) }
        switch press.type {
        case .select where selectHeld:
            selectHeld = false
            pointer("up")
        case .menu:
            if menuHandled { menuHandled = false } else { super.pressesEnded(presses, with: event) }
        case .upArrow, .downArrow, .leftArrow, .rightArrow, .playPause, .select:
            if !canDrive { super.pressesEnded(presses, with: event) }
        default:
            super.pressesEnded(presses, with: event)
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard canDrive else { return }
        let t = gesture.translation(in: view)
        gesture.setTranslation(.zero, in: view)
        if pointerMode {
            moveCursor(by: CGPoint(x: t.x * 1.5, y: t.y * 1.5))
            return
        }
        if gesture.state == .began {
            panSum = .zero
            panStepped = false
        }
        panSum.x += t.x
        panSum.y += t.y
        let step: CGFloat = 240
        if abs(panSum.x) > step, abs(panSum.x) > abs(panSum.y) {
            arrow(panSum.x > 0 ? "right" : "left")
            panSum = .zero
            panStepped = true
        } else if abs(panSum.y) > step {
            arrow(panSum.y > 0 ? "down" : "up")
            panSum = .zero
            panStepped = true
        }
        if gesture.state == .ended, !panStepped {
            // A quick flick counts as one step.
            let v = gesture.velocity(in: view)
            if max(abs(v.x), abs(v.y)) > 700 {
                arrow(abs(v.x) > abs(v.y) ? (v.x > 0 ? "right" : "left") : (v.y > 0 ? "down" : "up"))
            }
        }
    }

    // MARK: Pointer mode

    func togglePointer() {
        pointerMode.toggle()
        cursor.isHidden = !pointerMode
        tv("mode('\(pointerMode ? "pointer" : "focus")')")
        if pointerMode {
            cursor.center = cursorPoint
            pointer("move")
            hint.show("Pointer: move on the touch surface  ·  Click to tap  ·  Hold the click and move to drag  ·  ⏯ for buttons",
                      seconds: 6)
        } else {
            hint.show("Buttons: swipe to move  ·  Click to choose  ·  ⏯ for the pointer", seconds: 4)
        }
    }

    private func fractions(_ point: CGPoint) -> (x: CGFloat, y: CGFloat) {
        let size = web?.bounds.size ?? view.bounds.size
        return (point.x / max(size.width, 1), point.y / max(size.height, 1))
    }

    func moveCursor(by delta: CGPoint) {
        let bounds = view.bounds
        var point = CGPoint(x: cursorPoint.x + delta.x, y: cursorPoint.y + delta.y)
        // Pushing past an edge scrolls the page (in CSS pixels: the page is shown 1.5x).
        var scroll = CGPoint.zero
        if point.y < 0 { scroll.y = point.y } else if point.y > bounds.height { scroll.y = point.y - bounds.height }
        if point.x < 0 { scroll.x = point.x } else if point.x > bounds.width { scroll.x = point.x - bounds.width }
        point.x = min(max(point.x, 0), bounds.width)
        point.y = min(max(point.y, 0), bounds.height)
        cursorPoint = point
        cursor.center = point
        let f = fractions(point)
        if scroll != .zero {
            tv("scrollAt(\(f.x), \(f.y), \(scroll.x / 1.5 * 2), \(scroll.y / 1.5 * 2))")
        }
        pointer("move")
    }

    func pointer(_ kind: String) {
        let f = fractions(cursorPoint)
        tv("pointer('\(kind)', \(f.x), \(f.y))")
    }

    private static func cursorImage() -> UIImage {
        let size = CGSize(width: 44, height: 44)
        return UIGraphicsImageRenderer(size: size).image { context in
            let ring = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 3), blur: 8,
                                        color: UIColor.black.withAlphaComponent(0.5).cgColor)
            Theme.cream.withAlphaComponent(0.92).setFill()
            UIBezierPath(ovalIn: ring).fill()
            Theme.green.setStroke()
            let border = UIBezierPath(ovalIn: ring.insetBy(dx: 2, dy: 2))
            border.lineWidth = 4
            border.stroke()
            Theme.green.setFill()
            UIBezierPath(ovalIn: CGRect(x: 18, y: 18, width: 8, height: 8)).fill()
        }
    }

    /// A picture of the screen (for the self-test).
    func snapshot() -> UIImage {
        UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }
}

/// UIWebView's delegate (its methods, found by name at run time).
final class WebDelegate: NSObject {
    private weak var owner: WebViewController?
    init(owner: WebViewController) { self.owner = owner }

    @objc(webViewDidFinishLoad:)
    func webViewDidFinishLoad(_ webView: UIView) { owner?.pageLoaded() }

    @objc(webView:didFailLoadWithError:)
    func webView(_ webView: UIView, didFailLoadWithError error: NSError) { owner?.pageFailed(error) }

    @objc(webView:shouldStartLoadWithRequest:navigationType:)
    func webView(_ webView: UIView, shouldStartLoadWith request: URLRequest, navigationType: Int) -> Bool { true }
}

/// The Pyinsect logo while the site loads, or what went wrong.
final class SplashView: UIView {
    var onRetry: () -> Void = {}
    var onOffline: () -> Void = {}
    private(set) var isShowingError = false

    private let logo = UIImageView(image: UIImage(named: "logo"))
    private let title = UILabel()
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let retry = UIButton(type: .system)
    private let offline = UIButton(type: .system)
    private let buttons = UIStackView()

    var focusTargets: [UIFocusEnvironment] { retry.isHidden ? [offline] : [retry] }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let backdrop = CAGradientLayer()
        backdrop.type = .radial
        backdrop.colors = [Theme.green.cgColor, Theme.night.cgColor]
        backdrop.startPoint = CGPoint(x: 0.2, y: 0.1)
        backdrop.endPoint = CGPoint(x: 1.2, y: 1.3)
        layer.addSublayer(backdrop)
        self.backdrop = backdrop

        logo.contentMode = .scaleAspectFit
        title.text = "Pyinsect"
        title.font = .systemFont(ofSize: 88, weight: .heavy)
        title.textColor = Theme.cream
        status.font = .systemFont(ofSize: 34, weight: .medium)
        status.textColor = Theme.muted
        status.numberOfLines = 0
        status.textAlignment = .center
        spinner.color = Theme.mint

        retry.setTitle("Try again", for: .normal)
        retry.addAction(UIAction { [weak self] _ in self?.onRetry() }, for: .primaryActionTriggered)
        offline.setTitle("Identify photos without the site", for: .normal)
        offline.addAction(UIAction { [weak self] _ in self?.onOffline() }, for: .primaryActionTriggered)
        buttons.axis = .horizontal
        buttons.spacing = 40
        buttons.addArrangedSubview(retry)
        buttons.addArrangedSubview(offline)

        let stack = UIStackView(arrangedSubviews: [logo, title, spinner, status, buttons])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 30
        stack.setCustomSpacing(10, after: logo)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 220),
            logo.heightAnchor.constraint(equalToConstant: 220),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8),
        ])
        showLoading()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var backdrop: CAGradientLayer?

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop?.frame = bounds
    }

    func showLoading() {
        isShowingError = false
        status.text = "Loading the Pyinsect site…"
        spinner.startAnimating()
        spinner.isHidden = false
        buttons.isHidden = true
    }

    func showError(_ text: String, canRetry: Bool) {
        isShowingError = true
        status.text = text
        status.textColor = Theme.cream
        spinner.stopAnimating()
        spinner.isHidden = true
        buttons.isHidden = false
        retry.isHidden = !canRetry
    }
}

/// A short tip at the bottom of the screen.
final class HintView: UIView {
    private let label = PaddedLabel()
    private var hideWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        label.font = .systemFont(ofSize: 28, weight: .semibold)
        label.textColor = Theme.cream
        label.backgroundColor = Theme.night.withAlphaComponent(0.92)
        label.layer.cornerRadius = 30
        label.layer.masksToBounds = true
        label.textAlignment = .center
        label.alpha = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -50),
            label.heightAnchor.constraint(equalToConstant: 60),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, seconds: Double) {
        label.text = text
        hideWork?.cancel()
        UIView.animate(withDuration: 0.25) { self.label.alpha = 1 }
        let work = DispatchWorkItem { [weak self] in UIView.animate(withDuration: 0.4) { self?.label.alpha = 0 } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

private final class PaddedLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 64, height: size.height)
    }
}
