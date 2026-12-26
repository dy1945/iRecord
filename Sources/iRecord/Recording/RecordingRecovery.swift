import AVFoundation
import Foundation

/// Recordings are written to a private folder and leave it only when they are
/// exported or discarded. Whatever is still there at launch was cut off by a
/// crash, a power loss or quitting before export, so it is moved to the user's
/// recording folder.
enum RecordingRecovery {
    static let directory: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base.appendingPathComponent("iRecord/Unsaved Recordings", isDirectory: true)
    }()

    static func makeURL() -> URL {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let dir = fm.isWritableFile(atPath: directory.path) ? directory : fm.temporaryDirectory
        return dir.appendingPathComponent("iRecord-\(UUID().uuidString).mov")
    }

    /// True when the file opens and contains video, even if it was cut short.
    static func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
              let duration = try? await asset.load(.duration) else { return false }
        return duration.seconds > 0
    }

    /// Recordings left behind by an earlier run. Call before this run can
    /// start recording, so its own file is never in the list.
    static func leftovers() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "mov" }
    }

    /// Moves `files` into `folder` and returns their new locations. Files that
    /// can't be opened or moved stay where they are.
    static func recover(_ files: [URL], into folder: URL) async -> [URL] {
        var recovered: [URL] = []
        for file in files {
            guard await isPlayable(file) else { continue }
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()
            if let saved = try? RecordingExportDestination.save(
                file, in: folder, baseName: RecordingController.recordingBaseName(date: date),
                extension: "mov") {
                recovered.append(saved)
            }
        }
        return recovered
    }
}
