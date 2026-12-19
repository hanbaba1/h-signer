import Foundation
import Network
import AVFoundation
import UIKit

/// Tiny HTTP server that hosts the signed IPA on the device itself so iOS
/// can OTA-install it via itms-services (the manifest is relayed over HTTPS
/// by api.palera.in, same approach Feather's semi-local mode uses).
final class LocalInstallServer {
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var ipaURL: URL?
    private var manifestData = Data()
    private var installHTML = ""
    private let queue = DispatchQueue(label: "hsigner.server")
    private var silentPlayer: AVAudioPlayer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    func start(ipa: URL, info: IPAInfo, host: String) -> String? {
        stop()
        ipaURL = ipa
        for candidate in [UInt16.random(in: 4000...8000), 0] {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let listener = try? NWListener(
                using: params,
                on: NWEndpoint.Port(rawValue: candidate) ?? .any) else { continue }
            let semaphore = DispatchSemaphore(value: 0)
            var ready = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: ready = true; semaphore.signal()
                case .failed: semaphore.signal()
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            listener.start(queue: queue)
            _ = semaphore.wait(timeout: .now() + 3)
            if ready, let actual = listener.port?.rawValue {
                self.listener = listener
                self.port = actual
                break
            }
            listener.cancel()
        }
        guard port != 0 else { return nil }

        let fetchURL = "http://\(host):\(port)/app.ipa"
        manifestData = Self.manifest(bundleID: info.bundleID, version: info.version,
                                     name: info.name, fetchURL: fetchURL)
        // Manifest must be served over HTTPS: relay it through plistserver.
        var relay = URLComponents(string: "https://api.palera.in/genPlist")!
        relay.queryItems = [
            URLQueryItem(name: "bundleid", value: info.bundleID),
            URLQueryItem(name: "name", value: info.name),
            URLQueryItem(name: "version", value: info.version),
            URLQueryItem(name: "fetchurl", value: fetchURL),
        ]
        let manifestURL = relay.url?.absoluteString ?? ""
        let encoded = manifestURL.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics) ?? manifestURL
        let itms = "itms-services://?action=download-manifest&url=\(encoded)"
        installHTML = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>安装</title></head>
        <body style="font-family:-apple-system;text-align:center;padding-top:80px">
        <p>正在唤起安装…</p>
        <p><a href="\(itms)" style="font-size:20px">没反应点这里安装</a></p>
        <script>setTimeout(function(){location.href="\(itms)";},300);</script>
        </body></html>
        """
        keepAlive()
        return "http://\(host):\(port)/install.html"
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
        silentPlayer?.stop()
        silentPlayer = nil
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    /// Keep the process (and therefore the local server) alive while iOS
    /// downloads the IPA in the background.
    private func keepAlive() {
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "hsigner-install") { [weak self] in
            self?.stop()
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, options: [.mixWithOthers])
        try? session.setActive(true)
        // 1 second of silence, looped.
        var wav = Data()
        let sampleRate: UInt32 = 8000
        let dataSize: UInt32 = sampleRate * 2
        func append32(_ v: UInt32) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 4)) }
        func append16(_ v: UInt16) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 2)) }
        wav.append(Data("RIFF".utf8)); append32(36 + dataSize)
        wav.append(Data("WAVEfmt ".utf8)); append32(16); append16(1); append16(1)
        append32(sampleRate); append32(sampleRate * 2); append16(2); append16(16)
        wav.append(Data("data".utf8)); append32(dataSize)
        wav.append(Data(count: Int(dataSize)))
        silentPlayer = try? AVAudioPlayer(data: wav)
        silentPlayer?.numberOfLoops = -1
        silentPlayer?.volume = 0
        silentPlayer?.play()
    }

    static func manifest(bundleID: String, version: String, name: String, fetchURL: String) -> Data {
        let dict: [String: Any] = [
            "items": [[
                "assets": [["kind": "software-package", "url": fetchURL]],
                "metadata": [
                    "bundle-identifier": bundleID,
                    "bundle-version": version,
                    "kind": "software",
                    "title": name,
                ],
            ]],
        ]
        return (try? PropertyListSerialization.data(
            fromPropertyList: dict, format: .xml, options: 0)) ?? Data()
    }

    static func localIP() -> String {
        var address = "127.0.0.1"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return address }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let iface = current.pointee
            if iface.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: iface.ifa_name)
                if name == "en0" || name == "pdp_ip0" {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(iface.ifa_addr, socklen_t(iface.ifa_addr.pointee.sa_len),
                                &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                    address = String(cString: host)
                    if name == "en0" { break }
                }
            }
            ptr = iface.ifa_next
        }
        return address
    }

    // MARK: HTTP handling

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data,
                  let request = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let lines = request.components(separatedBy: "\r\n")
            let path = lines.first?.components(separatedBy: " ").dropFirst().first ?? "/"
            var rangeHeader: String?
            for line in lines where line.lowercased().hasPrefix("range:") {
                rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            }
            switch path {
            case "/app.ipa":
                self.serveFile(conn, range: rangeHeader)
            case "/manifest.plist":
                self.respond(conn, body: self.manifestData, type: "text/xml")
            case "/install.html", "/install", "/":
                self.respond(conn, body: Data(self.installHTML.utf8),
                             type: "text/html; charset=utf-8")
            default:
                self.respond(conn, body: Data("not found".utf8), type: "text/plain", status: "404 Not Found")
            }
        }
    }

    private func respond(_ conn: NWConnection, body: Data, type: String,
                         status: String = "200 OK") {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func serveFile(_ conn: NWConnection, range: String?) {
        guard let ipaURL,
              let handle = try? FileHandle(forReadingFrom: ipaURL) else {
            respond(conn, body: Data("gone".utf8), type: "text/plain", status: "404 Not Found")
            return
        }
        let total = (try? handle.seekToEnd()) ?? 0
        var start: UInt64 = 0
        var end: UInt64 = total > 0 ? total - 1 : 0
        var status = "200 OK"
        if let range, range.hasPrefix("bytes=") {
            let parts = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if parts.count == 2 {
                if let s = UInt64(parts[0]) { start = min(s, end) }
                if let e = UInt64(parts[1]) { end = min(e, end) }
                status = "206 Partial Content"
            }
        }
        let length = total == 0 ? 0 : (end - start + 1)
        var head = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\n"
            + "Accept-Ranges: bytes\r\nContent-Length: \(length)\r\nConnection: close\r\n"
        if status.hasPrefix("206") {
            head += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
        }
        head += "\r\n"
        try? handle.seek(toOffset: start)
        conn.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] _ in
            self?.sendChunks(conn, handle: handle, remaining: length)
        })
    }

    private func sendChunks(_ conn: NWConnection, handle: FileHandle, remaining: UInt64) {
        if remaining == 0 {
            try? handle.close()
            conn.cancel()
            return
        }
        let chunkSize = Int(Swift.min(remaining, UInt64(256 * 1024)))
        let data = (try? handle.read(upToCount: chunkSize)) ?? nil
        guard let data, !data.isEmpty else {
            try? handle.close()
            conn.cancel()
            return
        }
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                conn.cancel()
                return
            }
            self?.sendChunks(conn, handle: handle,
                             remaining: remaining - UInt64(data.count))
        })
    }
}
