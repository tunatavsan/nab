import NabCore
import SwiftUI

/// A chat's small preview: the cover of its first record (36 × 20), and a second one behind it when it has several.
/// Covers come from `ThumbnailCache`, the loader every other thumbnail uses.
struct PreviewThumbs: View {
    /// The covers of each record to show, in `PreviewRow.thumbnailIDs` order; the first is in front.
    let covers: [[URL]]

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ForEach(Array(covers.enumerated().reversed()), id: \.offset) { index, urls in
                PreviewThumb(covers: urls)
                    .offset(x: CGFloat(index) * PreviewMetrics.stackX, y: -CGFloat(index) * PreviewMetrics.stackY)
            }
        }
        .frame(width: PreviewMetrics.slotWidth, height: PreviewMetrics.slotHeight, alignment: .bottomLeading)
        .accessibilityHidden(true)
    }
}

private struct PreviewThumb: View {
    let covers: [URL]
    @State private var loaded: NSImage?

    var body: some View {
        ZStack {
            Palette.well
            if let image = ThumbnailCache.cached(covers) ?? loaded {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: PreviewMetrics.width, height: PreviewMetrics.height)
        .clipShape(.rect(cornerRadius: Radius.chip, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous).strokeBorder(Palette.line))
        .task(id: covers) {
            guard ThumbnailCache.cached(covers) == nil else { return }
            loaded = await ThumbnailCache.image(covers)
        }
    }
}

extension PreviewRow {
    /// The covers of the records a chat's preview shows, for the records still in the library.
    @MainActor static func covers(of entryIDs: [String], in byID: [String: Entry]) -> [[URL]] {
        thumbnailIDs(entryIDs, exists: { byID[$0] != nil }).compactMap { byID[$0]?.cardCovers }
    }

    /// The record a chat is about, named as its second line starts.
    @MainActor static func recordName(of entryIDs: [String], in byID: [String: Entry]) -> (name: String, more: Int) {
        let entries = entryIDs.compactMap { byID[$0] }
        return recordName(
            firstName: entryIDs.first.flatMap { byID[$0]?.title }, count: entryIDs.count,
            counted: RackText.count(Tally(entries)))
    }

    /// "5 min. ago", "yesterday": the same wording `Recent` has always used.
    static func when(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}

/// The preview drawn into an image, for a menu row: a menu shows an image but not a view.
@MainActor enum PreviewImage {
    static func render(covers: [[URL]], scheme: ColorScheme) -> NSImage? {
        // Only what is already in memory can be drawn; the menu asks `ThumbnailCache` to load the rest first.
        let view = PreviewThumbs(covers: covers).environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.nsImage
    }
}
