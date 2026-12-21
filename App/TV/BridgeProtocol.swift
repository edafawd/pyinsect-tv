import Foundation

/// The web address the app opens: the live Pyinsect site.
let siteURL = URL(string: "https://wizkidzai.github.io/pyinsect/")!

/// Model files the app runs natively in Core ML, by file name, and the name the page's AI shim
/// uses for each (see tv-shim.js). Any other model still downloads and runs in onnxruntime-web.
let nativeModelFiles: [String: String] = [
    "insect_model_2.8_oregon_damagefix2.onnx": "main",
    "insect_model_2.8_oregon_damagefix2_lowres.onnx": "lowres",
    "insect_finder_ssdlite_v2.onnx": "finder",
    "ai_detector.onnx.part1": "aidetect",
    "ai_detector.onnx.part2": "",
]

/// A response the app makes itself.
struct BridgeResponse {
    var status = 200
    var contentType = "application/json"
    var body = Data()

    static func json(_ object: Any) -> BridgeResponse {
        BridgeResponse(body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8))
    }

    static func error(_ message: String, status: Int = 500) -> BridgeResponse {
        BridgeResponse(status: status, contentType: "text/plain; charset=utf-8", body: Data(message.utf8))
    }
}

/// Answers some of the web view's requests in the app:
/// - the site's page: fetched, then the TV script and styles are put in its <head>
/// - model files the app has natively: a short "PYTVNATIVE:<name>" marker instead of the download
/// - /__tv__/...: the page talking to the app (Bridge)
final class BridgeProtocol: URLProtocol {
    private static let handledKey = "PyinsectTVHandled"
    private static let session = URLSession(configuration: .default)

    private enum Route {
        case page
        case placeholder(String)
        case bridge(String)
    }

    private static func route(for request: URLRequest) -> Route? {
        guard let url = request.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return nil }
        if url.path.contains("/__tv__/") {
            return .bridge(String(url.path.components(separatedBy: "/__tv__/").last ?? ""))
        }
        if (request.httpMethod ?? "GET") != "GET" { return nil }
        if let name = nativeModelFiles[url.lastPathComponent] { return .placeholder(name) }
        if url.host == siteURL.host {
            let path = url.path
            if path == "/pyinsect" || path == "/pyinsect/" || path == "/pyinsect/index.html" { return .page }
        }
        return nil
    }

    override class func canInit(with request: URLRequest) -> Bool {
        if property(forKey: handledKey, in: request) != nil { return false }
        return route(for: request) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var clientThread: Thread?
    private var fetchTask: URLSessionDataTask?
    private var stopped = false

    override func startLoading() {
        clientThread = Thread.current
        guard let route = Self.route(for: request) else { return fail(URLError(.unsupportedURL)) }
        switch route {
        case .page:
            loadPage()
        case .placeholder(let name):
            let marker = name.isEmpty ? Data() : Data("PYTVNATIVE:\(name)".utf8)
            finish(BridgeResponse(contentType: "application/octet-stream", body: marker))
        case .bridge(let endpoint):
            Bridge.shared.handle(endpoint: endpoint, url: request.url!, body: Self.body(of: request)) { [weak self] in
                self?.finish($0)
            }
        }
    }

    override func stopLoading() {
        stopped = true
        fetchTask?.cancel()
    }

    // MARK: The page

    private func loadPage() {
        guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            return fail(URLError(.badURL))
        }
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: mutable)
        mutable.cachePolicy = .reloadIgnoringLocalCacheData
        fetchTask = Self.session.dataTask(with: mutable as URLRequest) { [weak self] data, response, error in
            guard let self else { return }
            guard let data, let http = response as? HTTPURLResponse, error == nil else {
                return self.fail(error ?? URLError(.badServerResponse))
            }
            guard http.statusCode == 200, let html = String(data: data, encoding: .utf8) else {
                return self.finish(BridgeResponse(status: http.statusCode, contentType: "text/html; charset=utf-8", body: data))
            }
            self.finish(BridgeResponse(contentType: "text/html; charset=utf-8", body: Data(Self.inject(into: html).utf8)))
        }
        fetchTask?.resume()
    }

    /// Lays the page out 1280 CSS pixels wide (shown 1.5x on a 1920 TV: readable from the sofa),
    /// and adds the TV styles and script before the site's own.
    static func inject(into html: String) -> String {
        let shim = Bundle.main.url(forResource: "tv-shim", withExtension: "js").flatMap { try? String(contentsOf: $0) } ?? ""
        let css = Bundle.main.url(forResource: "tv", withExtension: "css").flatMap { try? String(contentsOf: $0) } ?? ""
        var page = html.replacingOccurrences(
            of: "<meta[^>]*name=[\"']viewport[\"'][^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
        let head = "<meta name=\"viewport\" content=\"width=1280\"><style>\(css)</style><script>\(shim)</script>"
        if let range = page.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            page.insert(contentsOf: head, at: range.upperBound)
        } else {
            page = head + page
        }
        return page
    }

    // MARK: Answering

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func finish(_ response: BridgeResponse) {
        onClientThread { [self] in
            guard !stopped, let url = request.url else { return }
            let headers = [
                "Content-Type": response.contentType,
                "Content-Length": String(response.body.count),
                "Cache-Control": "no-store",
                "Access-Control-Allow-Origin": "*",
            ]
            let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: response.body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func fail(_ error: Error) {
        onClientThread { [self] in
            guard !stopped else { return }
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    /// URLProtocol's client must be called on the thread that started the load.
    private func onClientThread(_ work: @escaping () -> Void) {
        guard let thread = clientThread, thread != Thread.current else { return work() }
        let runner = BlockRunner(work)
        runner.perform(#selector(BlockRunner.run), on: thread, with: nil, waitUntilDone: false,
                       modes: [RunLoop.Mode.default.rawValue, RunLoop.Mode.common.rawValue])
    }
}

private final class BlockRunner: NSObject {
    private let work: () -> Void
    init(_ work: @escaping () -> Void) { self.work = work }
    @objc func run() { work() }
}
