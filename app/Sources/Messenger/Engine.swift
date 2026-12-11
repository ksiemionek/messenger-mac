import Foundation
import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Runs the bundled Go engine as a child process and talks to it over localhost HTTP + WebSocket.
@MainActor
final class Engine {
    static let shared = Engine()

    private(set) var baseURL: URL?
    let token: String = UUID().uuidString + UUID().uuidString
    private var process: Process?
    private var stdinPipe: Pipe?
    private var readyContinuation: CheckedContinuation<URL, Error>?

    let dataDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("local.messenger.native", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var enginePath: String? {
        if let env = ProcessInfo.processInfo.environment["MX_ENGINE_PATH"] { return env }
        return Bundle.main.url(forAuxiliaryExecutable: "messenger-engine")?.path
    }

    func start() async throws -> URL {
        if let baseURL { return baseURL }
        guard let path = enginePath, FileManager.default.isExecutableFile(atPath: path) else {
            throw NSError(domain: "Engine", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Nie znaleziono silnika (messenger-engine)")])
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-data", dataDir.path]
        var env = ProcessInfo.processInfo.environment
        env["MX_ENGINE_TOKEN"] = token
        p.environment = env
        let out = Pipe()
        let input = Pipe()
        p.standardOutput = out
        p.standardInput = input
        p.standardError = FileHandle.nullDevice
        stdinPipe = input
        p.terminationHandler = { proc in
            Task { @MainActor in
                Engine.shared.handleTermination(status: proc.terminationStatus)
            }
        }
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") where line.hasPrefix("READY ") {
                if let port = Int(line.dropFirst(6).trimmingCharacters(in: .whitespaces)) {
                    let url = URL(string: "http://127.0.0.1:\(port)")!
                    Task { @MainActor in Engine.shared.ready(url) }
                }
            }
        }
        try p.run()
        process = p
        return try await withCheckedThrowingContinuation { cont in
            self.readyContinuation = cont
        }
    }

    private func ready(_ url: URL) {
        baseURL = url
        readyContinuation?.resume(returning: url)
        readyContinuation = nil
    }

    private func handleTermination(status: Int32) {
        process = nil
        baseURL = nil
        if let c = readyContinuation {
            readyContinuation = nil
            c.resume(throwing: NSError(domain: "Engine", code: Int(status), userInfo: [NSLocalizedDescriptionKey: String(localized: "Silnik zakończył działanie (kod \(status))")]))
        }
        NotificationCenter.default.post(name: .engineDied, object: nil)
    }

    func stop() {
        try? stdinPipe?.fileHandleForWriting.close()
        process?.terminate()
    }

    // MARK: - HTTP

    func url(_ path: String, query: [String: String] = [:]) -> URL? {
        guard let baseURL else { return nil }
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // keep room IDs (with ! and :) safely encoded
        comps.percentEncodedPath = path.split(separator: "/", omittingEmptySubsequences: false).map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? String($0)
        }.joined(separator: "/")
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return comps.url
    }

    /// URL for media paths returned by the engine (e.g. "/media/abc").
    func mediaURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("https://") { return URL(string: path) }
        guard let baseURL else { return nil }
        return URL(string: baseURL.absoluteString + path + "?token=" + token)
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func request<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil, as type: T.Type = T.self, timeout: TimeInterval = 30) async throws -> T {
        guard let u = url(path, query: query) else { throw URLError(.notConnectedToInternet) }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw NSError(domain: "Engine", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg.map(loc) ?? String(localized: "Błąd \(http.statusCode)")])
        }
        return try Engine.decoder.decode(T.self, from: data)
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any] = [:], timeout: TimeInterval = 30) async throws -> JSONValue {
        try await request("POST", path, body: body, as: JSONValue.self, timeout: timeout)
    }

    func upload(roomID: String, fileURL: URL, replyTo: String?, extra: [String: String] = [:]) async throws {
        var fields = extra
        if let replyTo { fields["reply_to"] = replyTo }
        if let t = UTType(filenameExtension: fileURL.pathExtension), t.conforms(to: .movie) {
            fields.merge(await Engine.videoInfo(fileURL)) { a, _ in a }
        }
        try await uploadFile("/api/rooms/\(roomID)/upload", fileURL: fileURL, fields: fields)
    }

    /// Messenger's phone apps show a video as unavailable unless it comes with a thumbnail and its size,
    /// so the first frame (as JPEG), the dimensions and the length go along with the upload.
    static func videoInfo(_ url: URL) async -> [String: String] {
        let asset = AVURLAsset(url: url)
        var out: [String: String] = [:]
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let r = CGRect(origin: .zero, size: size).applying(transform)
            out["width"] = String(Int(abs(r.width).rounded()))
            out["height"] = String(Int(abs(r.height).rounded()))
        }
        if let d = try? await asset.load(.duration), d.isNumeric {
            out["duration_ms"] = String(Int(d.seconds * 1000))
        }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        if let (cg, _) = try? await gen.image(at: .zero) {
            let rep = NSBitmapImageRep(cgImage: cg)
            if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
                out["thumbnail"] = jpg.base64EncodedString()
                out["thumbnail_width"] = String(cg.width)
                out["thumbnail_height"] = String(cg.height)
            }
        }
        return out
    }

    /// Sends a file (and form fields) as multipart/form-data.
    func uploadFile(_ path: String, fileURL: URL, fields: [String: String] = [:]) async throws {
        guard let u = url(path) else { return }
        let boundary = "mx-\(UUID().uuidString)"
        var body = Data()
        let filename = fileURL.lastPathComponent
        let data = try Data(contentsOf: fileURL)
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        for (k, v) in fields { field(k, v) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: u, timeoutInterval: 300)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (respData, resp) = try await URLSession.shared.upload(for: req, from: body)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = (try? JSONSerialization.jsonObject(with: respData) as? [String: Any])?["error"] as? String
            throw NSError(domain: "Engine", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg.map(loc) ?? String(localized: "Błąd wysyłania")])
        }
    }

    // MARK: - WebSocket

    func events() -> AsyncStream<(String, [String: Any])> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                while !Task.isCancelled {
                    guard let u = self.url("/api/ws", query: ["token": self.token]) else {
                        try? await Task.sleep(for: .seconds(1)); continue
                    }
                    var wsURL = URLComponents(url: u, resolvingAgainstBaseURL: false)!
                    wsURL.scheme = "ws"
                    let ws = URLSession.shared.webSocketTask(with: wsURL.url!)
                    ws.maximumMessageSize = 16 << 20
                    ws.resume()
                    continuation.yield(("ws_connected", [:]))
                    while !Task.isCancelled {
                        do {
                            let msg = try await ws.receive()
                            var data: Data?
                            switch msg {
                            case .string(let s): data = s.data(using: .utf8)
                            case .data(let d): data = d
                            @unknown default: break
                            }
                            if let data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                               let type = obj["type"] as? String {
                                continuation.yield((type, obj["data"] as? [String: Any] ?? [:]))
                            }
                        } catch {
                            break
                        }
                    }
                    ws.cancel(with: .goingAway, reason: nil)
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension Notification.Name {
    static let engineDied = Notification.Name("mx.engineDied")
}

/// Minimal JSON value for responses we don't model.
enum JSONValue: Decodable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var number: Double? { if case .number(let n) = self { return n }; return nil }
}
