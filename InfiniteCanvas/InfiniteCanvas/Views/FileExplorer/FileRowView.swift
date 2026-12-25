import SwiftUI

struct FileRowContent: View {
    let title: String
    let subtitle: String
    let detail: String?
    let thumbnailName: String?
    let isFolder: Bool

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isFolder ? Color.accentSoft : Color(uiColor: Theme.dynamic(0xF3F1EC, 0x26262B)))
                if isFolder {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Color.accent)
                } else {
                    ThumbnailView(name: thumbnailName)
                }
            }
            .frame(width: 84, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.panelBorder, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Theme.uiFont(16, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(Theme.uiFont(13))
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let detail {
                Text(detail)
                    .font(Theme.uiFont(13, weight: .medium))
                    .foregroundStyle(Color.textSecondary)
            }
        }
        .padding(12)
        .padding(.trailing, 40)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
