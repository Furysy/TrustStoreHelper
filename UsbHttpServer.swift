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
    @Published var acceptEnabled = true
    @Published var isScanning = false
    /// True while an HTTP upload body is still streaming over the USB bridge.
    @Published var isReceivingUpload = false
    /// Live throughput of the current import batch (bytes/second).
    @Published var transferBytesPerSecond: Double = 0

    private var listener: NWListener?
    private let port: NWEndpoint.Port = 8765
    private var scanTimer: Timer?
    private let importQueue = DispatchQueue(label: "com.truststore.companion.import")
    private var batchRunning = false
    private var batchActive = false
    private var batchImported = 0
    private var batchTotal = 0
    /// Tracks whether the in-flight HTTP upload already entered the counters.
    private var uploadCounted = false
    private var hasStarted = false
    /// Guards against duplicate/concurrent processing of the same file path.
    private var processingPaths = Set<String>()
    /// Last observed size per path; a file is imported only after its size is stable.
    private var observedSizes: [String: (size: Int64, at: Date)] = [:]
    /// Failed paths are retried only after a short cooldown so a corrupt file
    /// cannot trigger a failed Photos write on every scanner tick.
    private var failedPaths: [String: Date] = [:]
    private var lastScanLogAt = Date.distantPast
    private var lastScanSignature = ""
    /// Byte accounting for the live MB/s readout on the companion screen.
    private var batchBytesDone: Int64 = 0
    private var batchStartedAt: Date?
    /// Throttled live-throughput sampling for the USB HTTP bridge.
    private var httpSpeedWindowStart = Date()
    private var httpSpeedWindowBytes: Int64 = 0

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
            params.allowLocalEndpointReuse = true
            if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.noDelay = true
                tcp.connectionTimeout = 15
            }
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
    }

    /// Periodically checks the HouseArrest-visible folders even while the app is
    /// already in the foreground, so a USB push is imported without requiring a
    /// background/foreground cycle.
    private func startScanTimer() {
        DispatchQueue.main.async {
            self.scanTimer?.invalidate()
            let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
                self?.scanAndImportPendingFiles()
                PhotoDeleteHandler.shared.checkAndProcessPendingDelete()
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
                        // Nothing is pending and no upload is in flight: collapse the
                        // denominator onto the imported count so a failed/skipped file
                        // can never leave the screen stuck below 100%.
                        if !self.isReceivingUpload {
                            self.batchTotal = self.batchImported
                            let imported = self.batchImported
                            DispatchQueue.main.async {
                                self.importedCount = imported
                                self.totalCount = imported
                            }
                        }
                    }
                    self.publishScanState(false)
                    return
                }
                self.publishScanState(true)
                if !self.batchActive {
                    self.batchActive = true
                    self.batchImported = 0
                    self.batchTotal = 0
                    self.batchBytesDone = 0
                    self.batchStartedAt = Date()
                    DispatchQueue.main.async { self.transferBytesPerSecond = 0 }
                }
                // Never let the denominator shrink while files are still landing;
                // `max` keeps "من 1" from getting stuck on multi-file batches.
                self.batchTotal = max(self.batchTotal, self.batchImported + pending)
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

    /// Called by the M3 permission card. Re-requests access, or deep-links to
    /// Settings when the user previously denied Photos access.
    func requestPhotoPermission() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .denied || status == .restricted {
            DispatchQueue.main.async {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            return
        }
        ensurePhotoAccess { [weak self] granted in
            if granted {
                self?.scanAndImportPendingFiles()
            }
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
                if processingPaths.contains(url.path) {
                    continue
                }
                if let failedAt = failedPaths[url.path], now.timeIntervalSince(failedAt) < 60 {
                    continue
                }
                guard isReadyToImport(url, now: now) else {
                    continue
                }
                if seen.insert(url.path).inserted {
                    files.append(url)
                    log("pending media: \(url.path)")
                }
            }
        }

        // Drop stale size observations so long-running sessions stay bounded.
        observedSizes = observedSizes.filter { now.timeIntervalSince($0.value.at) < 300 }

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

    /// A file is importable only after the desktop finished writing it: no `.ts_part`
    /// counterpart, a non-zero size and an unchanged size across two scans.
    private func isReadyToImport(_ url: URL, now: Date) -> Bool {
        let path = url.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { return false }
        let modified = attrs[.modificationDate] as? Date ?? .distantPast
        if now.timeIntervalSince(modified) < 1.0 {
            observedSizes[path] = (size, now)
            return false
        }
        if let prev = observedSizes[path], prev.size == size, now.timeIntervalSince(prev.at) >= 0.8 {
            return true
        }
        observedSizes[path] = (size, now)
        return false
    }

    private func importBatch(_ files: [URL], index: Int) {
        guard index < files.count else {
            importQueue.async { [weak self] in
                guard let self = self else { return }
                self.batchRunning = false
                let pending = self.collectPendingMedia().count + self.collectStagingMediaPaths().count
                self.batchTotal = max(self.batchTotal, self.batchImported + pending)
                if pending == 0 {
                    self.batchActive = false
                    // Completed batch with nothing pending: make the progress read 100%
                    // instead of freezing on a failed/skipped file.
                    self.batchTotal = self.batchImported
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
        importQueue.async { [weak self] in
            guard let self = self else { return }
            guard !self.processingPaths.contains(url.path) else {
                DispatchQueue.main.async { self.importBatch(files, index: index + 1) }
                return
            }
            self.processingPaths.insert(url.path)
            let fileSize = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
            self.saveMedia(fileURL: url, albumName: "") { [weak self] ok, msg in
                guard let self = self else { return }
                if ok {
                    try? FileManager.default.removeItem(at: url)
                    self.log("saved to Photos and removed: \(url.path)")
                } else {
                    self.log("save failed: \(url.path) :: \(msg)")
                }
                self.importQueue.async {
                    self.processingPaths.remove(url.path)
                    if ok {
                        self.batchImported += 1
                        self.batchBytesDone += fileSize
                        let elapsed = max(Date().timeIntervalSince(self.batchStartedAt ?? Date()), 0.25)
                        let speed = Double(self.batchBytesDone) / elapsed
                        self.failedPaths.removeValue(forKey: url.path)
                        self.observedSizes.removeValue(forKey: url.path)
                        let imported = self.batchImported
                        let total = max(self.batchTotal, imported)
                        DispatchQueue.main.async {
                            self.importedCount = imported
                            self.totalCount = total
                            self.transferBytesPerSecond = speed
                            self.lastError = ""
                            self.statusText = "Importing \(imported) / \(total)"
                        }
                    } else {
                        self.failedPaths[url.path] = Date()
                        // A failed file leaves the pending set; drop it from the
                        // denominator too so progress does not freeze mid-way.
                        self.batchTotal = max(self.batchImported, self.batchTotal - 1)
                        let imported = self.batchImported
                        let total = max(self.batchTotal, imported)
                        DispatchQueue.main.async {
                            self.importedCount = imported
                            self.totalCount = total
                            self.lastError = msg
                        }
                    }
                }
                // Process the next file immediately; no waiting for the whole batch.
                DispatchQueue.main.async {
                    self.importBatch(files, index: index + 1)
                }
            }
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
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4 * 1024 * 1024) { data, _, isComplete, _ in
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
                        let target = fLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                        let filename = self.queryParam(target, key: "filename") ?? "media.jpg"
                        let ext = (filename as NSString).pathExtension.isEmpty ? "jpg" : (filename as NSString).pathExtension
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ts_\(UUID().uuidString).\(ext)")
                        FileManager.default.createFile(atPath: url.path, contents: nil)
                        fh = try? FileHandle(forWritingTo: url)
                        tUrl = url
                        // Fresh throughput window per upload so the first MB/s
                        // sample is accurate even after a long idle period.
                        self.httpSpeedWindowStart = Date()
                        self.httpSpeedWindowBytes = 0
                        if target.hasPrefix("/import") && expLen > 0 {
                            DispatchQueue.main.async {
                                // Count the in-flight upload immediately so the halo,
                                // live MB/s and remaining counter appear while bytes
                                // are still streaming (not only after the body ends).
                                if !self.uploadCounted {
                                    self.uploadCounted = true
                                    self.isReceivingUpload = true
                                    self.batchActive = true
                                    if self.batchStartedAt == nil {
                                        self.batchStartedAt = Date()
                                    }
                                    self.totalCount += 1
                                    self.batchTotal = max(self.batchTotal, self.totalCount)
                                    self.statusText = "Importing \(self.importedCount) / \(self.totalCount)"
                                }
                            }
                        }
                        let remainder = hBuf.subdata(in: range.upperBound..<hBuf.count)
                        if !remainder.isEmpty {
                            try? fh?.write(remainder)
                            writLen += Int64(remainder.count)
                            self.noteUploadProgress(bytes: Int64(remainder.count))
                        }
                        hBuf.removeAll(keepingCapacity: false)
                    }
                } else {
                    try? fh?.write(chunk)
                    writLen += Int64(chunk.count)
                    self.noteUploadProgress(bytes: Int64(chunk.count))
                }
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
                DispatchQueue.main.async {
                    if self.uploadCounted {
                        self.uploadCounted = false
                        self.totalCount = max(self.importedCount, self.totalCount - 1)
                        self.batchTotal = max(self.batchImported, self.batchTotal - 1)
                    }
                    self.isReceivingUpload = false
                }
                conn.cancel()
            }
        }
    }

    /// Aggregates incoming bytes into a 4 Hz live MB/s readout without spamming
    /// the main thread on every 4 MB chunk.
    private func noteUploadProgress(bytes: Int64) {
        httpSpeedWindowBytes += bytes
        let elapsed = Date().timeIntervalSince(httpSpeedWindowStart)
        guard elapsed >= 0.25 else { return }
        let speed = Double(httpSpeedWindowBytes) / elapsed
        httpSpeedWindowBytes = 0
        httpSpeedWindowStart = Date()
        DispatchQueue.main.async {
            self.transferBytesPerSecond = speed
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
        let sessionActive = acceptEnabled
        if !tokenValid && !sessionActive {
            if let u = tmpFileUrl { try? FileManager.default.removeItem(at: u) }
            sendJson(conn: conn, status: "403 Forbidden", json: "{\"ok\":false,\"error\":\"Provide the X-TS-Token pairing header shown in the Trust Store companion app\"}")
            return
        }
        let parts = firstLine.split(separator: " ")
        let target = parts.count > 1 ? String(parts[1]) : "/"
        if target.hasPrefix("/import"), let fileUrl = tmpFileUrl {
            let albumName = queryParam(target, key: "album")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                if self.batchStartedAt == nil { self.batchStartedAt = Date() }
                self.batchActive = true
                // Normally counted when the body started streaming; keep a
                // zero-length upload from breaking the totals.
                if !self.uploadCounted {
                    self.uploadCounted = true
                    self.totalCount += 1
                    self.batchTotal = max(self.batchTotal, self.totalCount)
                }
                // Body fully received: stop the live transfer state, saving begins.
                self.isReceivingUpload = false
                self.statusText = "Importing \(self.importedCount) / \(self.totalCount)"
            }
            saveMedia(fileURL: fileUrl, albumName: albumName) { ok, msg in
                try? FileManager.default.removeItem(at: fileUrl)
                DispatchQueue.main.async {
                    if ok {
                        self.importedCount += 1
                        self.batchImported = max(self.batchImported, self.importedCount)
                        self.totalCount = max(self.totalCount, self.importedCount)
                        self.uploadCounted = false
                        self.lastError = ""
                        self.statusText = "Importing \(self.importedCount) / \(self.totalCount)"
                    } else {
                        if self.uploadCounted {
                            self.uploadCounted = false
                            // Drop the failed item from the denominator so the
                            // screen does not stay stuck below 100%.
                            self.totalCount = max(self.importedCount, self.totalCount - 1)
                            self.batchTotal = max(self.batchImported, self.batchTotal - 1)
                        }
                        self.lastError = msg
                    }
                }
                let json = "{\"ok\":\(ok),\"message\":\(self.jsonString(msg))}"
                self.sendJson(conn: conn, status: ok ? "200 OK" : "500 Internal Server Error", json: json)
            }
            return
        }
        if target.hasPrefix("/delete") {
            let filename = queryParam(target, key: "filename") ?? ""
            deleteMedia(filename: filename) { count, msg in
                let json = "{\"ok\":\(count > 0),\"deleted\":\(count),\"message\":\(self.jsonString(msg))}"
                self.sendJson(conn: conn, status: count > 0 ? "200 OK" : "404 Not Found", json: json)
            }
            return
        }
        if let u = tmpFileUrl { try? FileManager.default.removeItem(at: u) }
        let info = "{\"ok\":true,\"version\":\"3.0.0\",\"device\":\(jsonString(UIDevice.current.name)),\"ios\":\(jsonString(UIDevice.current.systemVersion)),\"acceptEnabled\":\(sessionActive)}"
        sendJson(conn: conn, status: "200 OK", json: info)
    }

    /// Deletes the PhotoKit asset whose original filename matches, so the stock
    /// Photos library database is updated alongside the removed AFC file.
    private func deleteMedia(filename: String, done: @escaping (Int, String) -> Void) {
        let wanted = filename.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else {
            done(0, "Missing filename")
            return
        }
        let fetch = PHAsset.fetchAssets(with: nil)
        var targets: [PHAsset] = []
        fetch.enumerateObjects { asset, _, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            if resources.contains(where: { $0.originalFilename.lowercased() == wanted }) {
                targets.append(asset)
            }
        }
        guard !targets.isEmpty else {
            done(0, "No matching photo-library asset")
            return
        }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(targets as NSArray)
        }) { ok, err in
            if ok {
                done(targets.count, "Deleted \(targets.count) asset(s)")
            } else {
                done(0, err?.localizedDescription ?? "Failed to delete photo-library assets")
            }
        }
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
