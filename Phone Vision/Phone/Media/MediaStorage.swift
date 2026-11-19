#if os(iOS)
import Foundation
import Photos

/// A file the desktop can fetch with FileRequest.
struct MediaRef {
    let id: String
    let url: URL
    let name: String
    /// "photo" or "video" (where the desktop stores it).
    let kind: String
    /// Temporary copy for the desktop only: deleted once sent.
    let deleteAfterSend: Bool
}

/// Photos and recordings on the phone. Kept files live in Documents/PhoneVision (visible in
/// the Files app) and are also added to the Photos library; the file name is the id, so a
/// transfer can resume even after the app restarts.
final class MediaStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var temporary: [String: MediaRef] = [:]
    let directory: URL
    private let tempDirectory: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = docs.appendingPathComponent("PhoneVision", isDirectory: true)
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("pv-out", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    static func timestampName(_ prefix: String, _ ext: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return "\(prefix)_\(f.string(from: Date())).\(ext)"
    }

    /// Saves a JPEG. `keepOnPhone` → Documents + Photos; otherwise a temporary copy for sending.
    func savePhoto(_ jpeg: Data, keepOnPhone: Bool) throws -> MediaRef {
        let name = Self.timestampName("PV", "jpg")
        if keepOnPhone {
            let url = directory.appendingPathComponent(name)
            try jpeg.write(to: url)
            addToPhotos(url, video: false)
            return MediaRef(id: name, url: url, name: name, kind: "photo", deleteAfterSend: false)
        }
        let id = UUID().uuidString
        let url = tempDirectory.appendingPathComponent(id + ".jpg")
        try jpeg.write(to: url)
        let ref = MediaRef(id: id, url: url, name: name, kind: "photo", deleteAfterSend: true)
        lock.lock(); temporary[id] = ref; lock.unlock()
        return ref
    }

    func newVideoURL(ext: String = "mp4") -> URL {
        directory.appendingPathComponent(Self.timestampName("PV_VID", ext))
    }

    /// Registers a finished recording and adds it to Photos.
    func finishVideo(_ url: URL) -> MediaRef {
        addToPhotos(url, video: true)
        return MediaRef(id: url.lastPathComponent, url: url, name: url.lastPathComponent, kind: "video", deleteAfterSend: false)
    }

    func find(_ id: String) -> MediaRef? {
        lock.lock()
        if let t = temporary[id] { lock.unlock(); return t }
        lock.unlock()
        // Kept files: the id is the file name (never a path).
        guard !id.isEmpty, !id.contains("/"), !id.hasPrefix(".") else { return nil }
        let url = directory.appendingPathComponent(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let kind = ["mp4", "mov"].contains(url.pathExtension.lowercased()) ? "video" : "photo"
        return MediaRef(id: id, url: url, name: id, kind: kind, deleteAfterSend: false)
    }

    func size(_ ref: MediaRef) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: ref.url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    func forget(_ id: String) {
        lock.lock()
        let ref = temporary.removeValue(forKey: id)
        lock.unlock()
        if let ref { try? FileManager.default.removeItem(at: ref.url) }
    }

    func freeBytes() -> Int64 {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func addToPhotos(_ url: URL, video: Bool) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = false
                request.addResource(with: video ? .video : .photo, fileURL: url, options: options)
            } completionHandler: { ok, error in
                if !ok { Log.error("Photos: \(error?.localizedDescription ?? "?")") }
            }
        }
    }
}
#endif
