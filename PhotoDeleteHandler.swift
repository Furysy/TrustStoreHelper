import Combine
import Foundation
import Photos

final class PhotoDeleteHandler: ObservableObject {
    static let shared = PhotoDeleteHandler()

    struct Notice: Equatable {
        let id = UUID()
        let text: String
        let busy: Bool
        let success: Bool
    }

    @Published private(set) var notice: Notice?

    private struct Request: Decodable {
        struct Item: Decodable, Hashable {
            let filename: String
            let timestamp: TimeInterval?
            let size: Int64?
            var seconds: Double? {
                guard let t = timestamp, t.isFinite, t > 0 else { return nil }
                let value = t >= 100_000_000_000 ? t / 1000 : t
                return value < 100_000_000_000 ? value : nil
            }
        }
        let requestId: String
        let items: [Item]
    }

    private struct Response: Encodable {
        let requestId: String
        let status: String
        let deletedCount: Int
        let deletedFilenames: [String]
        let unmatchedFilenames: [String]
        let message: String
    }

    private var unmatched: [String] = []
    private var foreground = false
    private var timer: Timer?

    @MainActor func monitorDeletes(_ active: Bool) {
        worker.async { self.foreground = active }
        timer?.invalidate()
        timer = nil
        guard active else { return }
        checkAndProcessPendingDelete()
        let tick = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.checkAndProcessPendingDelete()
        }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
    }

    // Only the serial worker reads or changes the request state.
    private let worker = DispatchQueue(label: "com.truststore.companion.delete", qos: .userInitiated)
    private let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var isProcessingDelete = false
    private var incomplete: (data: Data, since: Date)?
    private var pendingResult: Response?
    private let accessMessage = "يرجى منح تطبيق TRUST STORE صلاحية الوصول الكامل للصور"

    private init() {}

    func checkAndProcessPendingDelete() {
        worker.async { self.poll() }
    }

    private func poll() {
        guard foreground, !isProcessingDelete else { return }
        if let result = pendingResult {
            publish(result)
            return
        }

        let url = documents.appendingPathComponent("delete_request.json")
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            incomplete = nil
            return
        }
        let request = try? JSONDecoder().decode(Request.self, from: data)
        if request == nil {
            // Give a USB writer time to finish a partially transferred JSON file.
            guard let last = incomplete, last.data == data else {
                incomplete = (data, Date())
                return
            }
            guard Date().timeIntervalSince(last.since) >= 2 else { return }
        }
        incomplete = nil
        isProcessingDelete = true
        unmatched = []
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let id = request?.requestId ?? (object?["requestId"] as? String) ?? ""
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            finish(id, "error", "تعذّر استلام طلب الحذف")
            return
        }
        guard let request = request, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !request.items.isEmpty, request.items.allSatisfy({ !stem($0.filename).isEmpty }) else {
            finish(id, "error", "طلب الحذف غير صالح")
            return
        }

        show("جاري حذف \(request.items.count) صورة...", busy: true)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            self.worker.async {
                guard status == .authorized else {
                    self.finish(id, "denied", self.accessMessage)
                    return
                }
                self.process(request)
            }
        }
    }

    private func stem(_ name: String) -> String {
        let key = ((name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        if key.hasPrefix("img_e"), key.count > 5, key.dropFirst(5).allSatisfy({ $0.isNumber }) {
            return "img_" + String(key.dropFirst(5))
        }
        return key
    }

    static func dcimName(_ asset: PHAsset) -> String? {
        guard asset.responds(to: Selector(("filename"))) else { return nil }
        return asset.value(forKey: "filename") as? String
    }

    private func resourceSize(_ resource: PHAssetResource) -> Int64? {
        guard resource.responds(to: Selector(("fileSize"))) else { return nil }
        return (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value
    }

    private func closest(_ candidates: [PHAsset], to item: Request.Item) -> PHAsset? {
        var matches = candidates
        if matches.count > 1, let size = item.size, size > 0 {
            let exact = matches.filter { asset in
                PHAssetResource.assetResources(for: asset).contains { resourceSize($0) == size }
            }
            if !exact.isEmpty { matches = exact }
        }
        if matches.count <= 1 { return matches.first }
        guard let t = item.seconds else { return nil }
        var best: PHAsset?
        var distance = Double.infinity
        for asset in matches {
            let dates = [asset.creationDate, asset.modificationDate].compactMap { $0 }
            guard let delta = dates.map({ abs($0.timeIntervalSince1970 - t) }).min() else { continue }
            if delta < distance {
                best = asset
                distance = delta
            } else if delta == distance {
                best = nil
            }
        }
        return best
    }

    private func process(_ request: Request) {
        let keys = request.items.map { stem($0.filename) }
        let wanted = Set(keys)
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        var groups: [String: [PHAsset]] = [:]
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            guard let name = Self.dcimName(asset) else { return }
            let key = self.stem(name)
            if wanted.contains(key) { groups[key, default: []].append(asset) }
        }

        var selected: [Int: PHAsset] = [:]
        var seen = Set<String>()
        for (i, item) in request.items.enumerated() {
            if let matches = groups[keys[i]], let asset = closest(matches, to: item),
               seen.insert(asset.localIdentifier).inserted {
                selected[i] = asset
            }
        }

        // Bound predicate complexity even when many months are represented.
        let missing = request.items.indices.filter { selected[$0] == nil && request.items[$0].seconds != nil }
        let radius: Double = 72 * 3600
        var byName: [Int: [PHAsset]] = [:]
        var bySize: [Int: [PHAsset]] = [:]
        for start in stride(from: 0, to: missing.count, by: 64) {
            let batch = missing[start..<min(start + 64, missing.count)]
            let windows = batch.compactMap { i -> NSPredicate? in
                guard let t = request.items[i].seconds else { return nil }
                return NSPredicate(format: "creationDate BETWEEN %@",
                    [Date(timeIntervalSince1970: t - radius), Date(timeIntervalSince1970: t + radius)] as NSArray)
            }
            options.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: windows)
            PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
                guard !seen.contains(asset.localIdentifier), let date = asset.creationDate else { return }
                let resources = PHAssetResource.assetResources(for: asset)
                let names = Set(resources.map { self.stem($0.originalFilename) })
                let sizes = Set(resources.compactMap { self.resourceSize($0) })
                for i in batch {
                    let item = request.items[i]
                    guard let t = item.seconds, abs(date.timeIntervalSince1970 - t) <= radius else { continue }
                    if names.contains(keys[i]) {
                        byName[i, default: []].append(asset)
                    } else if let size = item.size, size > 0, sizes.contains(size) {
                        bySize[i, default: []].append(asset)
                    }
                }
            }
        }
        // Reserve name matches before considering size-only evidence.
        for pool in [byName, bySize] {
            for i in missing where selected[i] == nil {
                guard let matches = pool[i], let asset = closest(matches, to: request.items[i]),
                      seen.insert(asset.localIdentifier).inserted else { continue }
                selected[i] = asset
            }
        }
        unmatched = request.items.indices.filter { selected[$0] == nil }.map { request.items[$0].filename }
        let id = request.requestId
        guard !selected.isEmpty else {
            finish(id, "error", "تعذّر تحديد الصور المطلوبة بدقة")
            return
        }
        let assets = Array(selected.values)
        let names = selected.keys.sorted().map { request.items[$0].filename }
        let partial = !unmatched.isEmpty
        if names.count != request.items.count {
            show("جاري حذف \(names.count) صورة...", busy: true)
        }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }, completionHandler: { success, error in
            self.worker.async {
                if success {
                    let text = partial
                        ? "تم حذف \(names.count) صورة وتعذّر تحديد البقية"
                        : "تم حذف \(names.count) صورة بنجاح"
                    self.finish(id, partial ? "error" : "ok", text, names)
                } else if (error as? PHPhotosError)?.code == .userCancelled {
                    self.finish(id, "error", "تم إلغاء الحذف")
                } else if PHPhotoLibrary.authorizationStatus(for: .readWrite) != .authorized {
                    self.finish(id, "denied", self.accessMessage)
                } else {
                    self.finish(id, "error", "تعذّر حذف الصور")
                }
            }
        })
    }

    private func finish(_ id: String, _ status: String, _ text: String, _ names: [String] = []) {
        isProcessingDelete = false
        publish(Response(requestId: id, status: status, deletedCount: names.count,
                         deletedFilenames: names, unmatchedFilenames: unmatched, message: text))
    }

    private func publish(_ result: Response) {
        do {
            let url = documents.appendingPathComponent("delete_result.json")
            try JSONEncoder().encode(result).write(to: url, options: .atomic)
            pendingResult = nil
            show(result.message, success: result.status == "ok")
        } catch {
            if pendingResult == nil { show("تعذّر حفظ نتيجة الحذف") }
            pendingResult = result
        }
    }

    private func show(_ text: String, busy: Bool = false, success: Bool = false) {
        DispatchQueue.main.async {
            let event = Notice(text: text, busy: busy, success: success)
            self.notice = event
            if !busy {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if self.notice?.id == event.id { self.notice = nil }
                }
            }
        }
    }
}
