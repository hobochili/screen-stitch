import SwiftUI

struct RowButton: Identifiable {
    let symbol: String
    let label: String
    let action: () -> Void
    var id: String { symbol + label }
}

struct ItemBadge {
    enum Kind {
        case redacts
        case warns
        case busy
    }

    let text: String
    var kind = Kind.redacts
}

// The row every list uses: an optional number, the picture, what it is, and its buttons stacked in a column on the
// right. The input covers the picture and details, so a list that reorders by dragging puts its own on the picture.
struct ItemRow<Picture: View, Details: View, Input: View>: View {
    // A clip's place in the video. An empty one keeps the column, for a title card.
    var number: String?
    let buttons: [RowButton]
    @ViewBuilder let picture: Picture
    @ViewBuilder let details: Details
    @ViewBuilder let input: Input

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Text(verbatim: number)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 18, alignment: .trailing)
            }
            HStack(spacing: 12) {
                picture
                details
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .overlay(input)
            VStack(spacing: 1) {
                ForEach(buttons) { button in
                    Button(action: button.action) {
                        Image(systemName: button.symbol)
                            .frame(width: 26, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(button.label)
                    .accessibilityLabel(button.label)
                }
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

extension ItemRow where Details == ItemText {
    init(number: String? = nil, title: String, detail: String? = nil, badge: ItemBadge? = nil, progress: Double? = nil,
         buttons: [RowButton], @ViewBuilder picture: () -> Picture, @ViewBuilder input: () -> Input) {
        self.number = number
        self.buttons = buttons
        self.picture = picture()
        details = ItemText(title: title, detail: detail, badge: badge, progress: progress)
        self.input = input()
    }
}

// A row's name, the line about it, and what it redacts or why it failed.
struct ItemText: View {
    let title: String
    var detail: String?
    var badge: ItemBadge?
    var progress: Double?

    // The names Screen Stitch gives say only when, which the details say better, so they read as what the file is.
    static func title(of file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        guard (try? givenName.wholeMatch(in: name)) != nil else { return name }
        return name.hasPrefix("Screenshot") ? "Screenshot" : "Recording"
    }

    private static let givenName = try! Regex(#"(Screen Stitch|Screenshot) \d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2} [AP]M( \d+)?"#)

    // "9:30 AM" today, and "Yesterday at 4:52 PM" or "Dec 3, 2026 at 4:52 PM" before.
    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : relativeDate.string(from: date)
    }

    private static let relativeDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.middle)
            if progress != nil || detail != nil {
                HStack(spacing: 8) {
                    if let progress {
                        ProgressView(value: progress)
                            .controlSize(.small)
                            .frame(width: 140)
                    }
                    if let detail {
                        Text(verbatim: detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
            if let badge {
                Label {
                    Text(verbatim: badge.text)
                        .lineLimit(2)
                } icon: {
                    switch badge.kind {
                    case .redacts:
                        Image(systemName: "text.redaction")
                    case .warns:
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    case .busy:
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

// A picture cropped to fill its box, with a video's length in the corner, as Photos shows it.
struct ItemPicture: View {
    let image: NSImage?
    var duration: Double?
    var dims = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Color.black
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: Self.width, height: Self.height)
                }
                if dims {
                    Color.black.opacity(0.35)
                }
            }
            .frame(width: Self.width, height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            if let duration, duration > 0 {
                Text(verbatim: formatDuration(duration))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(4)
            }
        }
        .frame(width: Self.width, height: Self.height)
    }

    static let width: CGFloat = 100, height: CGFloat = 56
}
