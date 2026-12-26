import SwiftUI

/// A book a notification is about: only its id is known.
struct NotifiedBookView: View {
    @Environment(\.sapphoAPI) private var api
    let id: Int

    var body: some View {
        NotifiedView(load: { try await api?.getAudiobook(id: id) }) { AudiobookDetailView(audiobook: $0) }
    }
}

struct NotifiedCollectionView: View {
    @Environment(\.sapphoAPI) private var api
    let id: Int

    var body: some View {
        NotifiedView(load: { try await api?.getCollection(id: id).summary }) { CollectionDetailView(collection: $0) }
    }
}

private struct NotifiedView<Item, Content: View>: View {
    let load: () async throws -> Item?
    @ViewBuilder let content: (Item) -> Content

    @State private var item: Item?
    @State private var error: String?

    var body: some View {
        if let item {
            content(item)
        } else if let error {
            ErrorView(message: error) {
                self.error = nil
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            LoadingView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    do {
                        item = try await load()
                    } catch APIError.httpError(statusCode: 404, _, _) {
                        error = "This is no longer on the server."
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
        }
    }
}
