import SwiftUI
import SwiftData
import UIKit

enum ItemDateText {
    static func edited(_ date: Date) -> String {
        if abs(date.timeIntervalSinceNow) < 60 { return "Just now" }
        return date.formatted(.relative(presentation: .named))
    }
}

struct ThumbnailView: View {
    let name: String?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color(uiColor: Theme.dynamic(0xFBFAF6, 0x1B1B1F))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "pencil.and.outline")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Color.textSecondary.opacity(0.4))
            }
        }
        .task(id: name) {
            guard let name else {
                image = nil
                return
            }
            image = BoardStore.shared.thumbnailImage(named: name)
        }
    }
}

struct BoardCardView: View {
    let item: FileItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ThumbnailView(name: item.thumbnailName)
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.panelBorder, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.06), radius: 10, x: 0, y: 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(Theme.uiFont(16, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                Text(ItemDateText.edited(item.updatedAt))
                    .font(Theme.uiFont(13))
                    .foregroundStyle(Color.textSecondary)
            }
            .padding(.horizontal, 2)
            .padding(.trailing, 34)
        }
        .contentShape(Rectangle())
    }
}

struct FolderCardView: View {
    let name: String
    let itemCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.accentSoft)
                Image(systemName: "folder.fill")
                    .font(.system(size: 52, weight: .medium))
                    .foregroundStyle(Color.accent)
            }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.panelBorder, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(Theme.uiFont(16, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                Text(itemCount == 1 ? "1 item" : "\(itemCount) items")
                    .font(Theme.uiFont(13))
                    .foregroundStyle(Color.textSecondary)
            }
            .padding(.horizontal, 2)
            .padding(.trailing, 34)
        }
        .contentShape(Rectangle())
    }
}
