import Foundation

/// Files that are uploaded one after another, each as a book, all by the person
/// who chose them: signing out ends it.
struct UploadBatch {
    let files: [URL]
    var title: String?
    var author: String?
    var narrator: String?

    /// `onProgress` gets the part of the whole batch that is done. The error is
    /// that of the last file that failed.
    @MainActor
    func upload(to api: SapphoAPI, onProgress: @escaping @MainActor (Double) -> Void) async -> (uploaded: Int, error: String?) {
        var uploaded = 0
        var failure: String?
        do {
            try await api.asOneJob {
                for (index, file) in files.enumerated() {
                    do {
                        try await upload(file, to: api) { onProgress((Double(index) + $0) / Double(files.count)) }
                        uploaded += 1
                    } catch APIError.notAuthenticated {
                        throw APIError.notAuthenticated
                    } catch {
                        try Task.checkCancellation()
                        failure = "Failed to upload \(file.lastPathComponent): \(error.localizedDescription)"
                    }
                }
            }
        } catch {
            failure = "The upload ended because you were signed out."
        }
        return (uploaded, failure)
    }

    @MainActor
    private func upload(_ file: URL, to api: SapphoAPI, onProgress: @escaping @MainActor (Double) -> Void) async throws {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        // Read off the main actor: M4B files can be hundreds of MB and a
        // synchronous read here would freeze the UI.
        let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file) }.value
        _ = try await api.uploadAudiobook(
            fileData: data,
            fileName: file.lastPathComponent,
            mimeType: Self.mimeType(for: file.pathExtension),
            title: title,
            author: author,
            narrator: narrator,
            onProgress: onProgress
        )
    }

    private static func mimeType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a", "m4b": return "audio/mp4"
        case "flac": return "audio/flac"
        case "ogg": return "audio/ogg"
        case "wav": return "audio/wav"
        default: return "audio/mpeg"
        }
    }
}
