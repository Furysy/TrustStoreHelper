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
        }
        let requestId: String
        let items: [Item]
    }

    private struct Response: Encodable {
        let requestId: String
        let status: String
        let deletedCount: Int
        let deletedFilenames: [String]
        let message: String
    }

    private struct Candidate {
        let asset: PHAsset
        let filename: String
    }

    // Only the serial worker reads or changes the request state.
    private let worker = DispatchQueue(label: "com.truststore.companion.delete", qos: .utility)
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
        guard !isProcessingDelete else { return }
        if let result = pendingResult {
            publish(result)
            return
        }

        let url = documents.appendingPathComponent("delete_request.json")
        guard let data = try? Data(contentsOf: url) else {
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

        show("جاري حذف \(request.items.count) صور...", busy: true)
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
        ((name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
    }

    private func process(_ request: Request) {
        let wanted = Set(request.items.map { stem($0.filename) })
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        var groups: [String: [Candidate]] = [:]
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            autoreleasepool {
                guard let name = PHAssetResource.assetResources(for: asset).first?.originalFilename else { return }
                let key = self.stem(name)
                if wanted.contains(key) {
                    groups[key, default: []].append(Candidate(asset: asset, filename: name))
                }
            }
        }

        var selected: [Candidate] = []
        var seen = Set<String>()
        for item in request.items {
            guard let matches = groups[stem(item.filename)],
                  let target = closest(matches, timestamp: item.timestamp) else { continue }
            if seen.insert(target.asset.localIdentifier).inserted { selected.append(target) }
        }

        let id = request.requestId
        guard !selected.isEmpty else {
            finish(id, "error", "تعذّر تحديد الصور المطلوبة بدقة")
            return
        }
        let assets = selected.map(\.asset)
        let names = selected.map(\.filename)
        let partial = names.count < Set(request.items).count
        if names.count != request.items.count {
            show("جاري حذف \(names.count) صور...", busy: true)
        }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }, completionHandler: { success, error in
            self.worker.async {
                if success {
                    let text = partial
                        ? "تم حذف \(names.count) صور وتعذّر تحديد البقية"
                        : "تم حذف \(names.count) صور بنجاح"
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

    // Never guess when two photos are equally plausible.
    private func closest(_ matches: [Candidate], timestamp: TimeInterval?) -> Candidate? {
        if matches.count == 1 { return matches.first }
        guard let timestamp = timestamp else { return nil }
        var best: Candidate?
        var distance = Double.infinity
        for match in matches {
            guard let date = match.asset.creationDate else { continue }
            let delta = abs(date.timeIntervalSince1970 - timestamp)
            if delta < distance {
                best = match
                distance = delta
            } else if delta == distance {
                best = nil
            }
        }
        return best
    }

    private func finish(_ id: String, _ status: String, _ text: String, _ names: [String] = []) {
        isProcessingDelete = false
        publish(Response(requestId: id, status: status, deletedCount: names.count,
                         deletedFilenames: names, message: text))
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
