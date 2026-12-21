import AppKit

extension NSDraggingItem {
    // Files dragged together, each as its picture shrunk to fit 96×60 and fanned out a little from where the drag began.
    // A caption shows along the bottom of a file's picture.
    static func files(_ urls: [URL], from start: CGPoint, image: (URL) -> NSImage, caption: (URL) -> String? = { _ in nil })
        -> [NSDraggingItem] {
        urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            var picture = image(url)
            let fit = min(96 / max(picture.size.width, 1), 60 / max(picture.size.height, 1))
            let size = CGSize(width: (picture.size.width * fit).rounded(), height: (picture.size.height * fit).rounded())
            if let caption = caption(url) {
                picture = captioned(picture, caption, size: size)
            }
            let offset = CGFloat(min(index, 4)) * 5
            item.setDraggingFrame(CGRect(x: start.x - size.width / 2 + offset, y: start.y - size.height / 2 - offset,
                                         width: size.width, height: size.height), contents: picture)
            return item
        }
    }

    private static func captioned(_ picture: NSImage, _ caption: String, size: CGSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            picture.draw(in: rect)
            let text = NSAttributedString(string: caption, attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: NSColor.white,
            ])
            let band = CGRect(x: 0, y: 0, width: rect.width, height: min(14, rect.height))
            NSColor.black.withAlphaComponent(0.7).setFill()
            band.fill()
            let textSize = text.size()
            text.draw(at: CGPoint(x: (band.width - textSize.width) / 2, y: (band.height - textSize.height) / 2))
            return true
        }
    }
}
