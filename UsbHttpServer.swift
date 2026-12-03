import Combine
import Foundation
import Network
import Photos
import UIKit

final class UsbHttpServer: ObservableObject {
    @Published var statusText = "Starting USB Bridge..."
    @Published var photoAuth = "Not Requested"
    @Published var importedCount = 0
    @Published var totalCount = 0
    @Published var lastError = ""
    @Published var pairingToken: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    @Published var acceptEnabled = false
    @Published var remainingSeconds = 0
    @Published var isScanning = false

    private var listener: NWListener?
    private let port: NWEndpoint.Port = 8765
    private let maxUploadBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GB cap
    private var countdownTimer: Timer?
    private var scanTimer: Timer?
    private let importQueue = DispatchQueue(label: "com.truststore.companion.import")
    private var batchRunning = false
    private var batchActive = false
    private var batchImported = 0
    private var batchTotal = 0
    private var hasStarted = false
    /// Failed paths are retried only after a short cooldown so a corrupt file
    /// cannot trigger a failed Photos write on every scanner tick.
    private var failedPaths: [String: Date] = [:]
    private var lastScanLogAt = Date.distantPast
    private var lastScanSignature = ""

    private static let mediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "bmp", "tif", "tiff",
        "mov", "mp4", "m4v", "3gp", "avi", "mkv"
    ]

    private var photoAuthLabel: String {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: return "Authorized"
        case .limited: return "Limited"
        case .denied, .restricted: return "Denied"
        case .notDetermined: return "Pending"
        @unknown default: return "Unknown"
        }
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        ensurePhotoAccess { granted in
            if granted {
                self.scanAndImportPendingFiles()
            }
        }
        startScanTimer()

        do {
            // Bind strictly to IPv4 loopback so only Apple usbmuxd / iproxy USB forwarding can reach :8765
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            listener = try NWListener(using: params)
            listener?.stateUpdateHandler = { state in
                DispatchQueue.main.async {
                    switch state {
                    case .ready: self.statusText = "USB Bridge Ready (127.0.0.1:8765)"
                    case .failed(let err): self.statusText = "Error: \(err.localizedDescription)"
                    default: break
                    }
                }
            }
            listener?.newConnectionHandler = { conn in
                conn.start(queue: .global(qos: .userInitiated))
                self.receiveStreamedHttp(conn: conn, hdrBuffer: Data(), bodyFile: nil, tmpUrl: nil, expectedLen: 0, writtenLen: 0, hdrStr: "", firstLine: "")
            }
            listener?.start(queue: .global(qos: .userInitiated))
        } catch {
            DispatchQueue.main.async {
                self.statusText = "Failed: \(error.localizedDescription)"
            }
        }
    }

    deinit {
        scanTimer?.invalidate()
        countdownTimer?.invalidate()
    }

    /// Periodically checks the HouseArrest-visible folders even while the app is
    /// already in the foreground, so a USB push is imported without requiring a
    /// background/foreground cycle.
    private func startScanTimer() {
        DispatchQueue.main.async {
            self.scanTimer?.invalidate()
            let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
                self?.scanAndImportPendingFiles()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.scanTimer = timer
        }
    }

    /// Called when the app is opened through `truststoreimport://` or returns to the foreground.
    func scanAndImportPendingFiles() {
        ensurePhotoAccess { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                let denied = "تم رفض إذن الوصول إلى مكتبة الصور. فعّل «الصور» من إعدادات الجهاز ثم أعد المحاولة."
                DispatchQueue.main.async {
                    if self.lastError != denied {
                        self.lastError = denied
                    }
                }
                self.publishScanState(false)
                return
            }
            self.importQueue.async { [weak self] in
                guard let self = self else { return }
                let files = self.collectPendingMedia()
                let staging = self.collectStagingMediaPaths()
                let pending = files.count + staging.count
                self.log("scan result pending=\(pending) ready=\(files.count) staging=\(staging.count)")

                if pending == 0 {
                    if !self.batchRunning {
                        self.batchActive = false
                    }
                    self.publishScanState(false)
                    return
                }
                self.publishScanState(true)
                if !self.batchActive {
                    self.batchActive = true
                    self.batchImported = 0
                }
                self.batchTotal = self.batchImported + pending
                let imported = self.batchImported
                let total = self.batchTotal
                DispatchQueue.main.async {
                    self.importedCount = imported
                    self.totalCount = total
                    if self.lastError.isEmpty {
                        self.statusText = "Importing \(imported) / \(total)"
                    }
                }

                guard !self.batchRunning, !files.isEmpty else { return }
                self.batchRunning = true
                self.importBatch(files, index: 0)
            }
        }
    }

    func handleImportURL(_ url: URL) {
        guard url.scheme?.lowercased() == "truststoreimport" else { return }
        scanAndImportPendingFiles()
    }

    func enableAcceptForTenMinutes() {
        DispatchQueue.main.async {
            self.countdownTimer?.invalidate()
            self.acceptEnabled = true
            self.remainingSeconds = 600
            self.countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
                guard let self = self else { t.invalidate(); return }
                if self.remainingSeconds > 1 {
                    self.remainingSeconds -= 1
                } else {
                    self.disableAccept()
                }
            }
        }
    }

    func disableAccept() {
        DispatchQueue.main.async {
            self.countdownTimer?.invalidate()
            self.countdownTimer = nil
            self.acceptEnabled = false
            self.remainingSeconds = 0
        }
    }

    // MARK: - Local (Documents / Inbox / app root) import

    private func scanDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs: [URL] = []
        var seen = Set<String>()
        func add(_ url: URL) {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                dirs.append(url)
            }
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            add(docs)
            add(docs.appendingPathComponent("Inbox", isDirectory: true))
        }
        // Root of the app container (HouseArrest `vend_container` fallback), plus its tmp folder.
        let root = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        add(root)
        add(root.appendingPathComponent("tmp", isDirectory: true))
        add(fm.temporaryDirectory)
        return dirs
    }

    private func log(_ message: String) {
        NSLog("[TrustStoreCompanion] %@", message)
    }

    private func publishScanState(_ scanning: Bool) {
        DispatchQueue.main.async {
            if self.isScanning != scanning {
                self.isScanning = scanning
            }
        }
    }

    /// Counts media that the desktop is still writing as `<name>.<ext>.ts_part`.
    /// Including these in the denominator makes `0 / 10` visible immediately
    /// instead of waiting for the whole USB push to finish.
    private func collectStagingMediaPaths() -> Set<String> {
        let fm = FileManager.default
        let now = Date()
        var bases = Set<String>()
        for dir in scanDirectories() {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else {
                log("staging dir missing/unreadable: \(dir.path)")
                continue
            }
            let staging = names.filter { $0.lowercased().hasSuffix(".ts_part") }
            if !staging.isEmpty {
                log("staging dir=\(dir.path) ts_part=\(staging.count)")
            }
            for name in staging {
                let base = String(name.dropLast(".ts_part".count))
                guard Self.mediaExtensions.contains((base as NSString).pathExtension.lowercased()) else {
                    continue
                }
                let path = (dir.path as NSString).appendingPathComponent(name)
                guard let attrs = try? fm.attributesOfItem(atPath: path),
                      let modified = attrs[.modificationDate] as? Date,
                      now.timeIntervalSince(modified) < 30 else {
                    continue
                }
                bases.insert((dir.path as NSString).appendingPathComponent(base))
            }
        }
        return bases
    }

    private func collectPendingMedia() -> [URL] {
        let fm = FileManager.default
        var seen = Set<String>()
        var files: [URL] = []
        let now = Date()
        var dirSummaries: [String] = []

        for dir in scanDirectories() {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                dirSummaries.append("\(dir.path) [missing]")
                continue
            }
            let contents = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            let media = contents.filter { isImportableMedia($0) }
            dirSummaries.append("\(dir.path) [\(media.count)]")
            for url in media {
                if let failedAt = failedPaths[url.path], now.timeIntervalSince(failedAt) < 60 {
                    continue
                }
                if seen.insert(url.path).inserted {
                    files.append(url)
                    log("pending media: \(url.path)")
                }
            }
        }

        let signature = dirSummaries.joined(separator: " | ")
        if signature != lastScanSignature || now.timeIntervalSince(lastScanLogAt) >= 30 {
            lastScanSignature = signature
            lastScanLogAt = now
            log("scanned dirs=\(scanDirectories().count) pending=\(files.count) :: \(signature)")
        }
        return files.sorted { $0.path < $1.path }
    }

    private func isImportableMedia(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.hasPrefix(".") { return false }
        if name.hasSuffix(".ts_part") || name.hasSuffix(".part") || name.hasSuffix(".tmp") {
            return false
        }
        guard Self.mediaExtensions.contains(url.pathExtension.lowercased()) else { return false }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
        return values?.isRegularFile == true
    }

    private func importBatch(_ files: [URL], index: Int) {
        guard index < files.count else {
            importQueue.async { [weak self] in
                guard let self = self else { return }
                self.batchRunning = false
                let pending = self.collectPendingMedia().count + self.collectStagingMediaPaths().count
                self.batchTotal = self.batchImported + pending
                if pending == 0 {
                    self.batchActive = false
                }
                self.publishScanState(pending > 0)
                let imported = self.batchImported
                let total = self.batchTotal
                self.log("batch finished imported=\(imported) total=\(total) pending=\(pending)")
                DispatchQueue.main.async {
                    self.importedCount = imported
                    self.totalCount = total
                    self.statusText = pending == 0
                        ? "Library up to date (\(imported) imported)"
                        : "Importing \(imported) / \(total)"
                }
            }
            return
        }
        let url = files[index]
        saveMedia(fileURL: url, albumName: "") { [weak self] ok, msg in
            guard let self = self else { return }
            if ok {
                try? FileManager.default.removeItem(at: url)
                self.log("saved to Photos and removed: \(url.path)")
                self.importQueue.async {
                    self.batchImported += 1
                    self.failedPaths.removeValue(forKey: url.path)
                    let imported = self.batchImported
                    let total = max(self.batchTotal, imported)
                    DispatchQueue.main.async {
                        self.importedCount = imported
                        self.totalCount = total
                        self.lastError = ""
                        self.statusText = "Importing \(imported) / \(total)"
                    }
                }
            } else {
                self.log("save failed: \(url.path) :: \(msg)")
                self.importQueue.async {
                    self.failedPaths[url.path] = Date()
                    let imported = self.batchImported
                    let total = max(self.batchTotal, imported)
                    DispatchQueue.main.async {
                        self.importedCount = imported
                        self.totalCount = total
                        self.lastError = msg
                    }
                }
            }
            self.importBatch(files, index: index + 1)
        }
    }

    private func ensurePhotoAccess(_ completion: @escaping (Bool) -> Void) {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            publishPhotoAuth()
            completion(true)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                self.publishPhotoAuth()
                completion(newStatus == .authorized || newStatus == .limited)
            }
        default:
            publishPhotoAuth()
            completion(false)
        }
    }

    private func publishPhotoAuth() {
        let label = photoAuthLabel
        DispatchQueue.main.async {
            if self.photoAuth != label {
                self.photoAuth = label
            }
        }
    }

    // MARK: - USB HTTP upload bridge

    private func receiveStreamedHttp(
        conn: NWConnection,
        hdrBuffer: Data,
        bodyFile: FileHandle?,
        tmpUrl: URL?,
        expectedLen: Int64,
        writtenLen: Int64,
        hdrStr: String,
        firstLine: String
    ) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262144) { data, _, isComplete, _ in
            var hBuf = hdrBuffer
            var fh = bodyFile
            var tUrl = tmpUrl
            var expLen = expectedLen
            var writLen = writtenLen
            var hText = hdrStr
            var fLine = firstLine

            if let chunk = data {
                if fh == nil {
                    hBuf.append(chunk)
                    if let range = hBuf.range(of: Data("\r\n\r\n".utf8)) {
                        let hdrData = hBuf.subdata(in: 0..<range.lowerBound)
                        hText = String(data: hdrData, encoding: .utf8) ?? ""
                        fLine = hText.components(separatedBy: "\r\n").first ?? ""
                        expLen = self.parseContentLength(hText)
                        if expLen > self.maxUploadBytes {
                            self.sendJson(conn: conn, status: "413 Payload Too Large", json: "{\"ok\":false,\"error\":\"Exceeds 2 GB limit\"}")
                            return
                        }
                        let target = fLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                        let filename = self.queryParam(target, key: "filename") ?? "media.jpg"
                        let ext = (filename as NSString).pathExtension.isEmpty ? "jpg" : (filename as NSString).pathExtension
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ts_\(UUID().uuidString).\(ext)")
                        FileManager.default.createFile(atPath: url.path, contents: nil)
                        fh = try? FileHandle(forWritingTo: url)
                        tUrl = url
                        let remainder = hBuf.subdata(in: range.upperBound..<hBuf.count)
                        if !remainder.isEmpty {
                            try? fh?.write(remainder)
                            writLen += Int64(remainder.count)
                        }
                        hBuf.removeAll(keepingCapacity: false)
                    }
                } else {
                    try? fh?.write(chunk)
                    writLen += Int64(chunk.count)
                }
            }

            if writLen > self.maxUploadBytes {
                try? fh?.close()
                if let u = tUrl { try? FileManager.default.removeItem(at: u) }
                self.sendJson(conn: conn, status: "413 Payload Too Large", json: "{\"ok\":false,\"error\":\"Exceeds 2 GB limit\"}")
                return
            }

            if fh != nil && writLen >= expLen {
                try? fh?.close()
                self.dispatch(hdrStr: hText, firstLine: fLine, tmpFileUrl: tUrl, conn: conn)
                return
            }

            if !isComplete {
                self.receiveStreamedHttp(conn: conn, hdrBuffer: hBuf, bodyFile: fh, tmpUrl: tUrl, expectedLen: expLen, writtenLen: writLen, hdrStr: hText, firstLine: fLine)
            } else {
                try? fh?.close()
                if let u = tUrl { try? FileManager.default.removeItem(at: u) }
                conn.cancel()
            }
        }
    }

    private func parseContentLength(_ hdr: String) -> Int64 {
        for line in hdr.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                let v = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int64(v) ?? 0
            }
        }
        return 0
    }

    private func parseHeader(_ hdr: String, name: String) -> String? {
        let target = name.lowercased() + ":"
        for line in hdr.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix(target) {
                return line.dropFirst(target.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func queryParam(_ target: String, key: String) -> String? {
        guard let comps = URLComponents(string: "http://localhost" + target) else { return nil }
        return comps.queryItems?.first(where: { $0.name == key })?.value
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        if ab.count != bb.count { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count {
            diff |= ab[i] ^ bb[i]
        }
        return diff == 0
    }

    private func dispatch(hdrStr: String, firstLine: String, tmpFileUrl: URL?, conn: NWConnection) {
        let provided = parseHeader(hdrStr, name: "X-TS-Token") ?? ""
        let tokenValid = constantTimeEquals(provided, pairingToken)
        let sessionActive = acceptEnabled && remainingSeconds > 0
        if !tokenValid && !sessionActive {
            if let u = tmpFileUrl { try? FileManager.default.removeItem(at: u) }
            sendJson(conn: conn, status: "403 Forbidden", json: "{\"ok\":false,\"error\":\"Tap Allow USB Import on iPhone or provide X-TS-Token\"}")
            return
        }
        let parts = firstLine.split(separator: " ")
        let target = parts.count > 1 ? String(parts[1]) : "/"
        if target.hasPrefix("/import"), let fileUrl = tmpFileUrl {
            let albumName = queryParam(target, key: "album")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                self.totalCount += 1
                self.statusText = "Importing \(self.importedCount) / \(self.totalCount)"
            }
            saveMedia(fileURL: fileUrl, albumName: albumName) { ok, msg in
                try? FileManager.default.removeItem(at: fileUrl)
                DispatchQueue.main.async {
                    if ok {
                        self.importedCount += 1
                        self.lastError = ""
                        self.statusText = "Importing \(self.importedCount) / \(self.totalCount)"
                    } else {
                        self.lastError = msg
                    }
                }
                let json = "{\"ok\":\(ok),\"message\":\(self.jsonString(msg))}"
                self.sendJson(conn: conn, status: ok ? "200 OK" : "500 Internal Server Error", json: json)
            }
            return
        }
        if let u = tmpFileUrl { try? FileManager.default.removeItem(at: u) }
        let info = "{\"ok\":true,\"version\":\"3.0.0\",\"device\":\(jsonString(UIDevice.current.name)),\"ios\":\(jsonString(UIDevice.current.systemVersion)),\"acceptEnabled\":\(sessionActive)}"
        sendJson(conn: conn, status: "200 OK", json: info)
    }

    private func saveMedia(fileURL: URL, albumName: String, done: @escaping (Bool, String) -> Void) {
        let ext = fileURL.pathExtension.lowercased()
        let isVideo = ["mov", "mp4", "m4v", "3gp", "avi", "mkv"].contains(ext)
        let resType: PHAssetResourceType = isVideo ? .video : .photo

        let findOrCreateAlbum: (@escaping (PHAssetCollection?) -> Void) -> Void = { cb in
            if albumName.isEmpty || albumName == "Camera Roll" {
                cb(nil)
                return
            }
            let opts = PHFetchOptions()
            opts.predicate = NSPredicate(format: "title = %@", albumName)
            let fetched = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: opts)
            if let existing = fetched.firstObject {
                cb(existing)
                return
            }
            var placeholder: PHObjectPlaceholder?
            PHPhotoLibrary.shared().performChanges({
                let createReq = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
                placeholder = createReq.placeholderForCreatedAssetCollection
            }) { ok, _ in
                if ok, let pid = placeholder?.localIdentifier {
                    let newly = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [pid], options: nil).firstObject
                    cb(newly)
                } else {
                    cb(nil)
                }
            }
        }

        findOrCreateAlbum { albumCollection in
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: resType, fileURL: fileURL, options: nil)
                if let col = albumCollection,
                   let ph = req.placeholderForCreatedAsset,
                   let albumReq = PHAssetCollectionChangeRequest(for: col) {
                    albumReq.addAssets([ph] as NSArray)
                }
            }) { ok, err in
                if ok {
                    done(true, isVideo ? "Imported Video" : "Imported Photo")
                } else {
                    done(false, err?.localizedDescription ?? "Failed to save media to the photo library")
                }
            }
        }
    }

    private func jsonString(_ value: String) -> String {
        guard
            let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
            let encoded = String(data: data, encoding: .utf8),
            encoded.count >= 2
        else {
            return "\"\""
        }
        return String(encoded.dropFirst().dropLast())
    }

    private func sendJson(conn: NWConnection, status: String = "200 OK", json: String) {
        let data = Data(json.utf8)
        let hdr = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(hdr.utf8)
        payload.append(data)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }
}
