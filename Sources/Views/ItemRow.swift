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

// The row every list uses: an optional number, the picture, what it is, and its buttons, in a bar that shows on
// hover. The input covers the picture and details, so a list that reorders by dragging puts its own on the picture.
struct ItemRow<Picture: View, Details: View, Input: View>: View {
    // A clip's place in the video. An empty one keeps the column, for a title card.
    var number: String?
    // Buttons under the details, outside the input so they can be clicked.
    var actions: AnyView?
    // Shows the buttons all the time, for one that stops or dismisses something.
    var keepsButtons = false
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
            if let actions {
                picture
                    .overlay(input)
                VStack(alignment: .leading, spacing: 6) {
                    details
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .overlay(input)
                    actions
                }
            } else {
                HStack(spacing: 12) {
                    picture
                    details
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .overlay(input)
            }
            if keepsButtons {
                RowButtons(buttons: buttons)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .modifier(HoverButtons(buttons: keepsButtons ? [] : buttons))
    }
}

struct RowButtons: View {
    let buttons: [RowButton]

    // How much of a row's end the bar covers on hover.
    static func barWidth(_ count: Int) -> CGFloat { CGFloat(count) * 32 + 4 }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(buttons) { button in
                Button(action: button.action) {
                    Image(systemName: button.symbol)
                        .frame(width: 30, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(button.label)
                .accessibilityLabel(button.label)
            }
        }
        .foregroundStyle(.secondary)
    }
}

// A bar of the row's buttons over its right end, once the pointer has rested there a moment, so crossing the list
// doesn't flash one on every row.
struct HoverButtons: ViewModifier {
    let buttons: [RowButton]
    @State private var isShown = false
    @State private var pending: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .trailing) {
                if isShown, !buttons.isEmpty {
                    RowButtons(buttons: buttons)
                        .padding(3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 1)
                        .transition(.opacity)
                }
            }
            .onHover { inside in
                pending?.cancel()
                guard inside else {
                    withAnimation(.easeOut(duration: 0.1)) { isShown = false }
                    return
                }
                pending = Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.15)) { isShown = true }
                }
            }
            // VoiceOver has no pointer to rest on the row.
            .accessibilityActions {
                ForEach(buttons) { button in
                    Button(button.label, action: button.action)
                }
            }
    }
}

extension ItemRow where Details == ItemText {
    init(number: String? = nil, title: String, detail: String? = nil, shorterDetails: [String] = [],
         badge: ItemBadge? = nil, progress: Double? = nil, isSaved: Bool = false, isNarrow: Bool = false,
         actions: AnyView? = nil, keepsButtons: Bool = false, buttons: [RowButton],
         @ViewBuilder picture: () -> Picture, @ViewBuilder input: () -> Input) {
        self.number = number
        self.actions = actions
        self.keepsButtons = keepsButtons
        self.buttons = buttons
        self.picture = picture()
        details = ItemText(title: title, detail: detail, shorterDetails: shorterDetails, badge: badge, progress: progress,
                           isSaved: isSaved, isNarrow: isNarrow)
        self.input = input()
    }
}

// A row's name, the line about it, and what it redacts or why it failed.
struct ItemText: View {
    // Nil while a field to rename the file takes its place.
    let title: String?
    var detail: String?
    // Said instead where the detail doesn't fit clear of the row's three buttons, longest first.
    var shorterDetails: [String] = []
    var badge: ItemBadge?
    var progress: Double?
    // Marks the video saved last.
    var isSaved = false
    var isNarrow = false

    // The names Screen Stitch gives say only when, which the details say better, so they read as what the file is.
    static func title(of file: URL) -> String {
        let name = file.deletingPathExtension().lastPathComponent
        guard (try? givenName.wholeMatch(in: name)) != nil else { return name }
        return givenTitles.first { name.hasPrefix($0.start) }?.title ?? name
    }

    private static let givenTitles = [("Screen Stitch", "Recording"), ("Screenshot", "Screenshot"), ("Stitched", "Stitched Video"),
                                      ("Compressed", "Compressed Video")].map { (start: $0.0, title: $0.1) }

    private static let givenName = try! Regex(#"(Screen Stitch|Screenshot|Stitched|Compressed) \d{4}-\d{2}-\d{2} at \d{1,2}\.\d{2}\.\d{2} [AP]M( \d+)?"#)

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
            if let title {
                Text(verbatim: title)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if progress != nil || detail != nil {
                let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    if let progress {
                        ProgressView(value: progress)
                            .controlSize(.small)
                            .frame(width: 140)
                    }
                    if let detail {
                        ViewThatFits(in: .horizontal) {
                            ForEach([detail] + shorterDetails, id: \.self) { Text(verbatim: $0).lineLimit(1) }
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .padding(.trailing, shorterDetails.isEmpty ? 0 : RowButtons.barWidth(3))
                    }
                }
            }
            if isSaved || badge != nil {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if isSaved {
                        Label {
                            Text("Saved")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        .fixedSize()
                    }
                    if let badge {
                        label(badge)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func label(_ badge: ItemBadge) -> some View {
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
