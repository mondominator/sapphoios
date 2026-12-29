import SwiftUI
import UniformTypeIdentifiers

struct UploadView: View {
    @Environment(\.sapphoAPI) private var api
    @Environment(\.dismiss) private var dismiss

    @State private var selectedFiles: [URL] = []
    @State private var title = ""
    @State private var author = ""
    @State private var narrator = ""
    @State private var isUploading = false
    @State private var uploadProgress: Double = 0
    @State private var uploadResult: String?
    @State private var uploadError: String?
    @State private var showFilePicker = false

    private let supportedTypes: [UTType] = [.audio, .mpeg4Audio, .mp3]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Supported formats
                    Text("Supported: MP3, M4A, M4B, FLAC, OGG, WAV")
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTextMuted)

                    // File picker button
                    Button {
                        showFilePicker = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.sapphoSubheadline)
                            Text("Select Files")
                                .font(.sapphoSubheadline)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .adaptiveHeight(44)
                        .background(Color.sapphoPrimaryFill)
                        .cornerRadius(8)
                    }

                    // Selected files
                    if !selectedFiles.isEmpty {
                        HStack {
                            Text("\(selectedFiles.count) file(s) selected")
                                .font(.sapphoBody)
                                .foregroundColor(.sapphoSuccess)
                            Spacer()
                            Button {
                                selectedFiles = []
                            } label: {
                                Text("Clear")
                                    .font(.sapphoSmall)
                                    .growTapArea(10, 15)
                            }
                            .trimTapArea(10, 15)
                            .accessibilityLabel("Clear selected files")
                            .foregroundColor(.sapphoError)
                        }

                        ForEach(selectedFiles.prefix(5), id: \.absoluteString) { url in
                            HStack(spacing: 8) {
                                Image(systemName: "music.note")
                                    .font(.sapphoDetail)
                                    .foregroundColor(.sapphoTextMuted)
                                    .accessibilityHidden(true)
                                Text(url.lastPathComponent)
                                    .font(.sapphoSmall)
                                    .foregroundColor(.sapphoTextHigh)
                                    .adaptiveLineLimit(1)
                            }
                        }

                        if selectedFiles.count > 5 {
                            Text("...and \(selectedFiles.count - 5) more")
                                .font(.sapphoSmall)
                                .foregroundColor(.sapphoTextMuted)
                        }

                        // Metadata fields
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Optional metadata (leave blank to auto-detect)")
                                .font(.sapphoSmall)
                                .foregroundColor(.sapphoTextMuted)
                        }

                        VStack(spacing: 12) {
                            UploadTextField(label: "Title", text: $title)
                            UploadTextField(label: "Author", text: $author)
                            UploadTextField(label: "Narrator", text: $narrator)
                        }
                    }

                    // Upload progress
                    if isUploading {
                        VStack(spacing: 8) {
                            ProgressView(value: uploadProgress)
                                .tint(.sapphoPrimary)
                                .accessibilityHidden(true)
                            Text("Uploading... \(Int(uploadProgress * 100))%")
                                .font(.sapphoSmall)
                                .foregroundColor(.sapphoTextMuted)
                        }
                    }

                    // Result message
                    if let result = uploadResult {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.sapphoSuccess)
                                .accessibilityHidden(true)
                            Text(result)
                                .font(.sapphoBody)
                                .foregroundColor(.sapphoSuccess)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.sapphoSuccess.opacity(0.1))
                        .cornerRadius(8)
                        .announces(result)
                    }

                    if let error = uploadError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundColor(.sapphoError)
                                .accessibilityHidden(true)
                            Text(error)
                                .font(.sapphoBody)
                                .foregroundColor(.sapphoError)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.sapphoError.opacity(0.1))
                        .cornerRadius(8)
                        .announces(error)
                    }
                }
                .padding(16)
            }
            .background(Color.sapphoBackground)
            .navigationTitle("Upload Audiobooks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.sapphoSurface, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") {
                        Task { await uploadFiles() }
                    }
                    .disabled(selectedFiles.isEmpty || isUploading)
                }
            }
            .fileImporter(
                isPresented: $showFilePicker,
                allowedContentTypes: supportedTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    selectedFiles = urls
                case .failure(let error):
                    uploadError = error.localizedDescription
                }
            }
        }
    }

    private func uploadFiles() async {
        guard let api else { return }
        isUploading = true
        uploadError = nil
        uploadResult = nil

        let batch = UploadBatch(
            files: selectedFiles,
            title: title.isEmpty ? nil : title,
            author: author.isEmpty ? nil : author,
            narrator: narrator.isEmpty ? nil : narrator
        )
        let result = await batch.upload(to: api) { uploadProgress = $0 }

        uploadProgress = 1.0
        isUploading = false
        uploadError = result.error
        if result.uploaded > 0 {
            uploadResult = "Successfully uploaded \(result.uploaded) file(s)"
        }
    }
}

// MARK: - Upload Text Field
struct UploadTextField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.sapphoSmall)
                .foregroundColor(.sapphoTextMuted)
                .accessibilityHidden(true)
            TextField("", text: $text)
                .accessibilityLabel(label)
                .font(.sapphoBody)
                .foregroundColor(.sapphoTextHigh)
                .fieldPadding(10)
                .background(Color.sapphoSurface)
                .cornerRadius(8)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.sapphoTextMuted.opacity(0.3), lineWidth: 1)
                )
        }
    }
}
