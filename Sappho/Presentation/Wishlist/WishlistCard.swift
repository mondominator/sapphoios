import SwiftUI

/// The wishlist among the collections: marked as one, with no covers.
struct WishlistCard: View {
    let wishlist: Wishlist

    var body: some View {
        AdaptiveStack(spacing: 16) {
            Image(systemName: "checklist")
                .font(.sapphoIconMedium)
                .foregroundColor(.sapphoRating)
                .frame(width: 70, height: 56)

            VStack(alignment: .leading, spacing: 6) {
                Text(wishlist.name)
                    .font(.sapphoSubheadline)
                    .foregroundColor(.sapphoTextHigh)
                    .adaptiveLineLimit(2)

                AdaptiveStack(spacing: 8, verticalSpacing: 4) {
                    WishlistTag(text: "Wishlist", color: .sapphoRating)
                    WishlistTag(text: wishlist.isPublic ? "Public" : "Private", color: .sapphoTextMedium)
                    Text("\(wishlist.items.count) \(wishlist.items.count == 1 ? "line" : "lines")")
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTextMuted)
                }

                if !wishlist.items.isEmpty {
                    Text(wishlist.items.prefix(5).map(\.text).joined(separator: " · "))
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTextMuted)
                        .adaptiveLineLimit(1)
                }
            }

            UsualSizeOnly {
                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.sapphoDetail)
                    .foregroundColor(.sapphoTextMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.sapphoSurface)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.sapphoRating.opacity(0.35), lineWidth: 1)
        )
        .spoken(as: SpokenText.wishlist(wishlist))
    }
}

struct WishlistTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.sapphoTinySemibold)
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18))
            .cornerRadius(4)
    }
}
