import Foundation
import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Handles the page's requests to /__tv__/... (sent by tv-shim.js).
final class Bridge {
    static let shared = Bridge()

    /// Photos picked for the page, until the next pick: id → file.
    private var photos: [String: PickedPhoto] = [:]
    private let location = LocationService()

    func handle(endpoint: String, url: URL, body: Data, done: @escaping (BridgeResponse) -> Void) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let param = { (name: String) in query.first { $0.name == name }?.value }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

        switch endpoint {
        case "model":
            NativeModels.shared.describe(param("name") ?? "") { done($0) }
        case "run":
            let dims = (param("dims") ?? "").split(separator: ",").compactMap { Int($0) }
            NativeModels.shared.run(param("model") ?? "", dims: dims, input: body) { done($0) }
        case "pick":
            DispatchQueue.main.async { self.pick(multiple: json["multiple"] as? Bool ?? false, done: done) }
        case "photo":
            DispatchQueue.main.async {
                guard let photo = self.photos[param("id") ?? ""] else { return done(.error("photo not found", status: 404)) }
                done(BridgeResponse(contentType: photo.type, body: photo.data))
            }
        case "text":
            DispatchQueue.main.async { self.editText(json, done: done) }
        case "choose":
            DispatchQueue.main.async { self.choose(json, done: done) }
        case "location":
            let timeout = (json["timeout"] as? Double ?? 15000) / 1000
            DispatchQueue.main.async { self.location.locate(timeout: timeout, done: done) }
        case "location-status":
            DispatchQueue.main.async { done(.json(["state": self.location.permissionState])) }
        case "info":
            done(.json(["app": Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?",
                        "models": Array(NativeModels.shared.names)]))
        default:
            done(.error("unknown request \(endpoint)", status: 404))
        }
    }

    // MARK: Photos

    private func pick(multiple: Bool, done: @escaping (BridgeResponse) -> Void) {
        guard let top = UIApplication.topViewController else { return done(.json([])) }
        var answered = false
        let answer = { (assets: [PHAsset]) in
            guard !answered else { return }
            answered = true
            top.dismiss(animated: true)
            if assets.isEmpty { return done(.json([])) }
            self.download(assets, done: done)
        }
        let picker = UIHostingController(rootView: PhotoPickerView(multiple: multiple, onDone: answer))
        picker.modalPresentationStyle = .fullScreen
        top.present(picker, animated: true)
    }

    /// Gets the original photo files (from iCloud if needed), shows progress over the page.
    private func download(_ assets: [PHAsset], done: @escaping (BridgeResponse) -> Void) {
        photos.removeAll()
        let hud = ProgressHUD.show(text: "Getting your photo…")
        var list: [[String: Any]] = []
        var index = 0

        func next() {
            guard index < assets.count else {
                hud.hide()
                return done(.json(list))
            }
            let asset = assets[index]
            let label = assets.count > 1 ? "Getting photo \(index + 1) of \(assets.count)" : "Getting your photo"
            hud.text = "\(label)…"
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.isNetworkAccessAllowed = true
            options.progressHandler = { progress, _, _, _ in
                DispatchQueue.main.async { hud.text = "\(label) from iCloud… \(Int(progress * 100))%" }
            }
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, _ in
                DispatchQueue.main.async {
                    if let data, let photo = PickedPhoto.make(data: data, uti: uti, asset: asset) {
                        let id = UUID().uuidString
                        self.photos[id] = photo
                        list.append(["id": id, "name": photo.name, "type": photo.type,
                                     "lastModified": Int((asset.creationDate ?? Date()).timeIntervalSince1970 * 1000)])
                    }
                    index += 1
                    next()
                }
            }
        }
        next()
    }

    // MARK: Text and lists

    private func editText(_ request: [String: Any], done: @escaping (BridgeResponse) -> Void) {
        guard let top = UIApplication.topViewController else { return done(.json(["cancel": true])) }
        let label = (request["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Type here"
        let type = request["type"] as? String ?? "text"
        let alert = UIAlertController(title: label, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = request["value"] as? String
            field.placeholder = request["placeholder"] as? String
            field.isSecureTextEntry = type == "password"
            field.keyboardType = type == "email" ? .emailAddress : type == "number" || type == "tel" ? .numbersAndPunctuation
                : type == "url" ? .URL : .default
            field.autocapitalizationType = ["email", "password", "url"].contains(type) ? .none : .sentences
            field.autocorrectionType = type == "text" ? .default : .no
        }
        alert.addAction(UIAlertAction(title: "Done", style: .default) { _ in
            done(.json(["value": alert.textFields?.first?.text ?? ""]))
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done(.json(["cancel": true])) })
        top.present(alert, animated: true)
    }

    private func choose(_ request: [String: Any], done: @escaping (BridgeResponse) -> Void) {
        guard let top = UIApplication.topViewController else { return done(.json(["index": -1])) }
        let options = request["options"] as? [String] ?? []
        let selected = request["selected"] as? Int ?? -1
        let title = (request["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (index, option) in options.enumerated() {
            sheet.addAction(UIAlertAction(title: index == selected ? "✓ \(option)" : option, style: .default) { _ in
                done(.json(["index": index]))
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done(.json(["index": -1])) })
        top.present(sheet, animated: true)
    }
}

/// A photo file ready for the page: JPEG or PNG as it is; HEIC turned into JPEG (with its EXIF),
/// because the site only takes .jpg/.png/.webp/... files.
struct PickedPhoto {
    let data: Data
    let type: String
    let name: String

    static func make(data: Data, uti: String?, asset: PHAsset) -> PickedPhoto? {
        let original = PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "photo.jpg"
        let base = (original as NSString).deletingPathExtension
        let type = uti.flatMap { UTType($0) }
        if type?.conforms(to: .jpeg) == true { return PickedPhoto(data: data, type: "image/jpeg", name: base + ".jpg") }
        if type?.conforms(to: .png) == true { return PickedPhoto(data: data, type: "image/png", name: base + ".png") }
        guard let jpeg = toJPEG(data) else { return nil }
        return PickedPhoto(data: jpeg, type: "image/jpeg", name: base + ".jpg")
    }

    private static func toJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}

extension UIApplication {
    /// The screen on top, to show pickers and keyboards over.
    static var topViewController: UIViewController? {
        let window = shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }.first
            ?? shared.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

/// A small "working on it" box in the middle of the screen.
final class ProgressHUD {
    private let view: UIView
    private let label = UILabel()

    var text: String {
        get { label.text ?? "" }
        set { label.text = newValue }
    }

    private init(view: UIView) { self.view = view }

    static func show(text: String) -> ProgressHUD {
        let box = UIView()
        let hud = ProgressHUD(view: box)
        box.backgroundColor = UIColor(red: 0.08, green: 0.14, blue: 0.11, alpha: 0.94)
        box.layer.cornerRadius = 28
        box.translatesAutoresizingMaskIntoConstraints = false
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = Theme.mint
        spinner.startAnimating()
        hud.label.text = text
        hud.label.textColor = Theme.cream
        hud.label.font = .systemFont(ofSize: 36, weight: .semibold)
        let stack = UIStackView(arrangedSubviews: [spinner, hud.label])
        stack.axis = .horizontal
        stack.spacing = 28
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        if let host = UIApplication.topViewController?.view {
            host.addSubview(box)
            NSLayoutConstraint.activate([
                box.centerXAnchor.constraint(equalTo: host.centerXAnchor),
                box.centerYAnchor.constraint(equalTo: host.centerYAnchor),
                stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 36),
                stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -36),
                stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 48),
                stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -48),
            ])
        }
        return hud
    }

    func hide() { view.removeFromSuperview() }
}
