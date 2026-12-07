import AppKit
import NabCore
import SwiftUI

private struct ScrollRequest: Equatable {
    let target: TimeInterval
    let token = UUID()
}

/// The body of a thread page that shows one record itself: its transcript with find and a timeline (or its photos and
/// clips), and a 280 pt rail of cover, chips and chapters beside it.
struct RecordBody: View {
    let entry: Entry
    let model: LibraryModel
    /// ⌘F was pressed on the Answer of this record; the find field takes the keyboard once the transcript is up.
    @Binding var pendingFind: Bool
    @State private var query = ""
    @State private var search = TranscriptSearch(paragraphs: [], query: "")
    @State private var current: Int?
    /// The moment the timeline and the chapter list point at: the current hit, a citation, or a chapter just picked.
    @State private var position: TimeInterval?
    /// The passage a citation pointed at, lit for a moment.
    @State private var highlighted: TimeInterval?
    @State private var scroll: ScrollRequest?
    @State private var tokens: Int?
    @State private var copiedTranscript = false
    @FocusState private var finding: Bool
    @State private var hoveredChapter: Int?
    @State private var timelineWidth: CGFloat = 0

    #if DEBUG
        static let timelineProbe = Notification.Name("nab.timeline.probe")
    #endif

    private var capture: Capture? { entry.capture }
    private var paragraphs: [Paragraph] { capture.map { TranscriptCache.paragraphs(of: $0, id: entry.id) } ?? [] }
    private var chapters: [Chapter] { capture?.chapters ?? [] }

    var body: some View {
        Group {
            if capture?.isMedia == true {
                HStack(spacing: Space.s) {
                    aside.frame(width: LibraryMetrics.railWidth).libraryCell()
                    MediaGallery(entry: entry, center: model.center).libraryCell(reading: true)
                }
            } else {
                GeometryReader { proxy in playerLayout(in: proxy.size) }
            }
        }
        .task(id: entry.id) { await loadTokens() }
        // A window that opens focuses its first text field, which would light the find field whenever a video is
        // opened from outside the library. Find takes focus only when asked: ⌘F or a click.
        .task(id: entry.id) {
            try? await Task.sleep(for: .milliseconds(120))
            finding = false
            guard pendingFind else { return }
            pendingFind = false
            finding = true
        }
        // Searching runs off the main thread after a short pause; the key also covers the paragraph list itself, so a
        // search never outlives the paragraphs its hits point into.
        .task(
            id: SearchKey(
                query: query, paragraphs: paragraphs.count, chapters: chapters.count,
                segments: capture?.transcript?.segments.count)
        ) {
            await refreshSearch()
        }
        // `initial` because a page opened by a transcript hit or a citation is created with the focus already set.
        .onChange(of: model.focus, initial: true) { _, focus in
            guard let focus, focus.entryID == entry.id,
                let target = paragraphs.last(where: { $0.start <= focus.seconds + 0.5 })?.start
            else { return }
            position = focus.seconds
            withAnimation(Motion.snap) { highlighted = target }
            // Used: another visit to this record must not scroll to it again.
            model.focus = nil
            Task {
                // The list is only just on screen when the page opens on a hit; let it lay out before scrolling.
                try? await Task.sleep(for: .milliseconds(80))
                scroll = ScrollRequest(target: target)
                try? await Task.sleep(for: .seconds(2.2))
                if highlighted == target { withAnimation(Motion.highlightFade) { highlighted = nil } }
            }
        }
        .onChange(of: model.findRequest) { finding = true }
        #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: Self.timelineProbe)) {
                if let fraction = $0.object as? Double { jump(toX: fraction * timelineWidth) }
            }
        #endif
        .background {
            Button("Find in transcript") { finding = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func loadTokens() async {
        guard let capture else {
            tokens = nil
            return
        }
        tokens = await Task.detached { TokenEstimates.shared.tokens(for: capture) }.value
    }

    // MARK: Player column (T8.2)

    /// The player's column beside the transcript, or the player above it when the page is narrow.
    @ViewBuilder private func playerLayout(in size: CGSize) -> some View {
        switch ThreadLayout.arrangement(
            width: size.width, windowHeight: size.height, gap: Space.s, padding: LibraryMetrics.playerPadding)
        {
        case .beside(let column):
            HStack(spacing: Space.s) {
                VStack(alignment: .leading, spacing: 14) {
                    playerView.frame(width: column - 2 * LibraryMetrics.playerPadding)
                    lower
                }
                .padding(LibraryMetrics.playerPadding)
                .frame(width: column)
                .frame(maxHeight: .infinity, alignment: .top)
                .libraryCell()
                transcriptSection.libraryCell(reading: true)
            }
        case .above(let player, let leftover):
            VStack(spacing: Space.s) {
                HStack(alignment: .top, spacing: LibraryMetrics.playerPadding) {
                    playerView.frame(width: player.width)
                    if leftover > 0 { lower.frame(width: leftover, height: player.height) }
                    Spacer(minLength: 0)
                }
                .padding(LibraryMetrics.playerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .libraryCell()
                transcriptSection.libraryCell(reading: true)
            }
        }
    }

    private var playerView: some View {
        Group {
            if RecordActions.isEmbedded(playing: MiniPlayer.shared.embeddedVideoID, entryID: entry.id) {
                EmbeddedPlayer()
            } else if playable {
                VideoCover(entry: entry, onClipboard: model.center.copiedIDs.contains(entry.id))
                    .dragSource(entry, onMissing: model.center.noteMissing)
            } else {
                RecordCover(entry: entry)
                    .dragSource(entry, onMissing: model.center.noteMissing)
            }
        }
    }

    /// Under the player: the chips, then the moments of the answers, which scroll on their own.
    private var lower: some View {
        VStack(alignment: .leading, spacing: 14) {
            chips
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    momentList
                    if !chapters.isEmpty { chapterList }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
    }

    private var moments: [ThreadLayout.Moment] {
        ThreadLayout.moments(in: model.assistant.conversation([entry.id])?.messages ?? [])
    }

    @ViewBuilder private var momentList: some View {
        let moments = moments
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                Text("Moments")
                Spacer()
                if !moments.isEmpty { Text("\(moments.count)").fontWeight(.regular) }
            }
            .font(Typeface.label)
            .foregroundStyle(Palette.inkTertiary)
            if moments.isEmpty {
                HStack(spacing: Space.s) {
                    Text("No answer yet").font(Typeface.meta).foregroundStyle(Palette.inkSecondary)
                    Spacer(minLength: Space.s)
                    NabButton("Summarize") { model.answerRequest += 1 }
                }
            } else {
                ForEach(moments) { moment in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        TimecodeChip(moment.seconds, active: position == moment.seconds) {
                            position = moment.seconds
                            PlaybackRouter.shared.play(entryID: entry.id, at: moment.seconds)
                        }
                        .frame(width: ChipMetrics.blockColumn, alignment: .leading)
                        Text(moment.sentence)
                            .font(Typeface.meta)
                            .foregroundStyle(Palette.inkSecondary)
                            .lineLimit(ThreadLayout.sentenceLines)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    // MARK: Left column

    private var aside: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if RecordActions.isEmbedded(playing: MiniPlayer.shared.embeddedVideoID, entryID: entry.id) {
                    EmbeddedPlayer()
                } else if playable {
                    VideoCover(entry: entry, onClipboard: model.center.copiedIDs.contains(entry.id))
                        .dragSource(entry, onMissing: model.center.noteMissing)
                } else {
                    // Photos and clips, and anything not yet read: a cover that does not claim to play.
                    RecordCover(entry: entry)
                        .dragSource(entry, onMissing: model.center.noteMissing)
                }
                chips
                if !chapters.isEmpty { chapterList }
            }
            .padding(Space.l)
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder private var chips: some View {
        if let transcript = capture?.transcript {
            FlowRow(spacing: 6) {
                InfoChip(text: transcript.languageName ?? transcript.languageCode)
                if transcript.isGenerated { InfoChip(text: "auto-generated") }
                if let tokens { InfoChip(text: RackText.tokens(tokens)) }
            }
        }
    }

    private var isMedia: Bool { capture?.isMedia == true }

    /// A video read as text that the player can play. Not while the capture has yet to say what it is.
    private var playable: Bool {
        capture != nil && !isMedia && PlaybackRouter.canPlay(entryID: entry.id)
    }

    private func flash(_ flag: Binding<Bool>) {
        withAnimation(Motion.snap) { flag.wrappedValue = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(Motion.settle) { flag.wrappedValue = false }
        }
    }

    private var chapterList: some View {
        let active = position.flatMap { TranscriptSearch.chapterIndex(at: $0, in: chapters) }
        return VStack(spacing: 2) {
            HStack {
                Text("Chapters")
                Spacer()
                Text("\(chapters.count)").fontWeight(.regular)
            }
            .font(Typeface.label)
            .foregroundStyle(Palette.inkTertiary)
            .padding(.horizontal, Space.s)
            .padding(.bottom, 6)
            ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                ChapterRow(
                    chapter: chapter, hits: search.count(inChapter: index), current: index == active
                ) {
                    if !NSEvent.modifierFlags.contains(.command) {
                        PlaybackRouter.shared.play(entryID: entry.id, at: chapter.start)
                    } else if let target = paragraphs.last(where: { $0.start <= chapter.start + 0.5 })?.start {
                        position = chapter.start
                        scroll = ScrollRequest(target: target)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: Right column

    private var transcriptSection: some View {
        VStack(spacing: 0) {
            header
            if capture?.transcript != nil {
                timeline
                transcriptBody
            } else {
                emptyBody
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Transcript").font(Typeface.title).foregroundStyle(Palette.ink)
            if let transcript = capture?.transcript {
                Text(transcript.languageName ?? transcript.languageCode)
                    .font(Typeface.meta)
                    .foregroundStyle(Palette.inkSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Palette.raised, in: .capsule)
                    .overlay(Capsule().strokeBorder(Palette.line))
            }
            Spacer(minLength: Space.s)
            if capture?.transcript != nil {
                findField
                NabButton(copiedTranscript ? "Copied" : "Copy") {
                    Pasteboard.copy(TranscriptText.plain(paragraphs))
                    flash($copiedTranscript)
                }
                .help("Copy the transcript")
            }
        }
        .padding(.leading, 32)
        .padding(.trailing, 20)
        .frame(height: 60)
    }

    private var findField: some View {
        TranscriptFindField(
            query: $query, focus: $finding, search: search, current: current, width: 250
        ) { step(forward: $0) }
    }

    private struct SearchKey: Equatable {
        let query: String
        let paragraphs: Int
        let chapters: Int
        let segments: Int?
    }

    private func refreshSearch() async {
        let query = query
        let paragraphs = paragraphs
        let chapters = chapters
        let typed = search.query != query.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed, !query.isEmpty { try? await Task.sleep(for: .milliseconds(80)) }
        guard !Task.isCancelled else { return }
        let found = await TranscriptSearch.run(paragraphs: paragraphs, chapters: chapters, query: query)
        guard !Task.isCancelled else { return }
        search = found
        if typed {
            current = found.index(after: nil)
            if let current { reveal(current) } else { position = nil }
        } else if let current, current >= found.matches.count {
            self.current = nil
        }
    }

    private func step(forward: Bool) {
        guard search.isActive else { return }
        current = forward ? search.index(after: current) : search.index(before: current)
        if let current { reveal(current) }
    }

    private func reveal(_ index: Int) {
        guard let match = search.match(at: index, paragraphCount: paragraphs.count) else { return }
        position = match.time
        scroll = ScrollRequest(target: paragraphs[match.paragraph].start)
    }

    // MARK: Timeline

    private var total: TimeInterval {
        max(capture?.duration ?? 0, paragraphs.last?.start ?? 0, chapters.last?.start ?? 0, 1)
    }

    private var timeline: some View {
        let active = position.flatMap { TranscriptSearch.chapterIndex(at: $0, in: chapters) }
        return VStack(alignment: .leading, spacing: Space.s) {
            // Without chapters there is no band to point at, unless find has hits to mark on it (U-21).
            if !chapters.isEmpty || !search.matches.isEmpty { band(active: active) }
            HStack {
                if !chapters.isEmpty {
                    Text(chapterLine).font(Typeface.meta).foregroundStyle(Palette.inkTertiary).lineLimit(1)
                }
                Spacer(minLength: Space.m)
                Text(timeLine).font(Typeface.mono).foregroundStyle(Palette.inkTertiary)
            }
        }
        .padding(.leading, 32)
        .padding(.trailing, 20)
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chapters.isEmpty ? "Timeline: \(timeLine)" : "Timeline: \(chapterLine), \(timeLine)")
    }

    /// The chapter bars and find's hits; a click scrolls the transcript to that moment.
    private func band(active: Int?) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                HStack(spacing: 2) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                        Capsule()
                            .fill(
                                segment.chapter.map { $0 == active || $0 == hoveredChapter } == true
                                    ? Palette.accent
                                    : segment.chapter.map { $0 <= (active ?? -1) } ?? (position != nil)
                                        ? Palette.inkSecondary : Palette.lineStrong
                            )
                            .frame(height: 3)
                            .frame(maxWidth: .infinity)
                            .layoutPriority(segment.length)
                            .frame(width: max(2, segment.length / total * proxy.size.width - 2))
                    }
                }
                .offset(y: 8)
                // One drawing for every hit: a common word has thousands, and a view each would stall the page.
                Canvas { context, size in
                    for (index, match) in search.matches.enumerated() where index != current {
                        let x = min(match.time / total, 1) * (size.width - 2)
                        context.fill(
                            Path(roundedRect: CGRect(x: x, y: 3, width: 2, height: 13), cornerRadius: 1),
                            with: .color(Palette.accentSoft))
                    }
                    if let current, search.matches.indices.contains(current) {
                        let x = min(search.matches[current].time / total, 1) * (size.width - 2)
                        context.fill(
                            Path(roundedRect: CGRect(x: x, y: 3, width: 2, height: 13), cornerRadius: 1),
                            with: .color(Palette.accent))
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .frame(height: 18)
        .contentShape(.rect)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hoveredChapter = chapter(atFraction: point.x, in: timelineWidth)
            case .ended: hoveredChapter = nil
            }
        }
        .onTapGesture { point in jump(toX: point.x) }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            timelineWidth = $0
        }
    }

    /// A click on the timeline: the transcript scrolls to the passage at that moment, which the bars then point at.
    private func jump(toX x: CGFloat) {
        guard let time = TranscriptSearch.moment(atX: Double(x), width: Double(timelineWidth), total: total),
            let target = (paragraphs.last { $0.start <= time + 0.5 } ?? paragraphs.first)?.start
        else { return }
        position = time
        scroll = ScrollRequest(target: target)
        UIProbe.log("timeline jump at=\(Int(time)) paragraph=\(Int(target))")
    }

    /// Bars of the timeline: one per chapter, or a single one.
    private var segments: [(chapter: Int?, length: TimeInterval)] {
        guard !chapters.isEmpty else { return [(nil, total)] }
        return chapters.indices.map { index in
            let end = index + 1 < chapters.count ? chapters[index + 1].start : total
            return (index, max(end - chapters[index].start, 1))
        }
    }

    private func chapter(atFraction x: CGFloat, in width: CGFloat) -> Int? {
        guard !chapters.isEmpty, width > 0 else { return nil }
        let time = TimeInterval(x / width) * total
        return TranscriptSearch.chapterIndex(at: time, in: chapters)
    }

    private var chapterLine: String {
        guard !chapters.isEmpty else { return "No chapters" }
        guard let position, let index = TranscriptSearch.chapterIndex(at: position, in: chapters) else {
            return "\(chapters.count) chapters"
        }
        return "Chapter \(index + 1) of \(chapters.count) · \(chapters[index].title)"
    }

    private var timeLine: String {
        let end = Timecode.string(capture?.duration ?? total)
        return position.map { "\(Timecode.string($0)) / \(end)" } ?? end
    }

    // MARK: Transcript

    private var transcriptBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(paragraphs.enumerated()), id: \.element.id) { index, paragraph in
                        VStack(alignment: .leading, spacing: 14) {
                            if let chapter = paragraph.chapter {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    TimecodeChip(paragraph.start) {
                                        if capture != nil {
                                            PlaybackRouter.shared.play(entryID: entry.id, at: paragraph.start)
                                        }
                                    }
                                    .frame(width: ChipMetrics.blockColumn, alignment: .leading)
                                    Text(chapter).font(Typeface.heading).foregroundStyle(Palette.ink)
                                }
                                .padding(.top, Space.m)
                            }
                            ParagraphRow(
                                paragraph: paragraph, entryID: capture == nil ? nil : entry.id,
                                matches: search.matches(inParagraph: index), current: current,
                                lit: highlighted == paragraph.start)
                        }
                        .id(paragraph.start)
                    }
                }
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollProbe("transcript.scroll")
            .onChange(of: scroll) { _, request in
                guard let request else { return }
                withAnimation(Motion.settle) { proxy.scrollTo(request.target, anchor: .center) }
            }
        }
    }

    @ViewBuilder private var emptyBody: some View {
        VStack(spacing: Space.m) {
            switch entry.phase {
            case .fetching, .saving:
                ProgressView().controlSize(.small)
                Text("Fetching…").font(Typeface.body).foregroundStyle(Palette.inkSecondary)
            case .failed:
                Text(entry.failure ?? "Something went wrong.")
                    .font(Typeface.body)
                    .foregroundStyle(Palette.error)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            case .ready:
                Text("This item has no captions.").font(Typeface.heading).foregroundStyle(Palette.ink)
                Text("\(entry.source.displayName) has none to give. Its details are still in the context pack.")
                    .font(Typeface.body)
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
        .padding(Space.xxl)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Pieces

/// A timecode and its passage. Find hits are washed and the current one filled; a cited passage is lit.
private struct ParagraphRow: View {
    let paragraph: Paragraph
    let entryID: String?
    let matches: [(index: Int, match: TranscriptMatch)]
    let current: Int?
    let lit: Bool

    private var hasCurrent: Bool { matches.contains { $0.index == current } }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            TimecodeChip(paragraph.start, active: lit || hasCurrent) {
                if let entryID { PlaybackRouter.shared.play(entryID: entryID, at: paragraph.start) }
            }
            .frame(width: ChipMetrics.blockColumn, alignment: .leading)
            Text(TranscriptText.marked(paragraph.text, matches: matches, current: current))
                .font(Typeface.reading)
                .lineSpacing(Typeface.readingLineSpacing)
                .foregroundStyle(Palette.inkSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .background {
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(Palette.accentWash)
                .padding(.vertical, -6)
                .padding(.horizontal, -8)
                .opacity(lit ? 1 : 0)
        }
    }
}

private struct ChapterRow: View {
    let chapter: Chapter
    let hits: Int
    let current: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                TimecodeChip(chapter.start, active: current, hot: hovering, interactive: false)
                    .frame(width: ChipMetrics.blockColumn, alignment: .leading)
                Text(chapter.title)
                    .font(current ? Typeface.rowTitle : Typeface.body)
                    .foregroundStyle(current ? Palette.ink : Palette.inkSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hits > 0 {
                    Text("\(hits)")
                        .font(Typeface.chip)
                        .foregroundStyle(Palette.accentInk)
                        .padding(.horizontal, 5)
                        .background(Palette.accentWash, in: .rect(cornerRadius: 5, style: .continuous))
                }
            }
            .padding(.horizontal, Space.s)
            .frame(height: 28)
            .background(
                current ? Palette.selected : (hovering ? Palette.hover : .clear),
                in: .rect(cornerRadius: Radius.row - 2, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .help("Play from here (⌘-click shows it in the transcript)")
        .accessibilityLabel("\(chapter.title), \(Timecode.string(chapter.start))")
    }
}

private struct InfoChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Typeface.meta)
            .foregroundStyle(Palette.inkSecondary)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Palette.raised, in: .capsule)
            .overlay(Capsule().strokeBorder(Palette.line))
    }
}

/// Chips that wrap onto further lines.
private struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }
}

/// The video's cover at column width; a click opens the video. Takes the largest cover the source has.
private struct VideoCover: View {
    let entry: Entry
    let onClipboard: Bool
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Button {
            PlaybackRouter.shared.play(entryID: entry.id, at: 0)
        } label: {
            Palette.well
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let image = CoverCache.cached(entry) ?? image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                    }
                }
                .overlay {
                    Image(systemName: "play.fill")
                        .font(Typeface.iconMark)
                        .foregroundStyle(Palette.onScrim)
                        .frame(width: 48, height: 48)
                        .background(Palette.scrimStrong, in: .circle)
                        .opacity(hovering ? 1 : 0)
                        .scaleEffect(hovering ? 1 : 0.85)
                }
                .overlay(alignment: .topLeading) { if onClipboard { ClipboardBadge().padding(8) } }
                .overlay(alignment: .bottomTrailing) {
                    if !entry.durationText.isEmpty {
                        Text(entry.durationText)
                            .font(Typeface.mono)
                            .foregroundStyle(Palette.onScrim)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Palette.scrimBadge, in: .rect(cornerRadius: Radius.chip, style: .continuous)
                            )
                            .padding(8)
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line))
                .contentShape(.rect)
        }
        .buttonStyle(PressableStyle(scale: 0.99))
        .onHover { over in withAnimation(Motion.snap) { hovering = over } }
        .help("Play the video")
        .accessibilityLabel("Play the video")
        .task(id: entry.id) {
            guard CoverCache.cached(entry) == nil else { return }
            let loaded = await CoverCache.image(for: entry)
            withAnimation(Motion.settle) { image = loaded }
        }
    }
}

@MainActor
enum CoverCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func cached(_ entry: Entry) -> NSImage? { cache.object(forKey: entry.id as NSString) }

    /// maxresdefault is missing on some videos (YouTube answers 404 with a tiny placeholder), so
    /// each candidate is checked for status and size before falling back.
    static func image(for entry: Entry) async -> NSImage? {
        if let hit = cache.object(forKey: entry.id as NSString) { return hit }
        for url in entry.coverURLs {
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                (response as? HTTPURLResponse)?.statusCode == 200,
                let image = NSImage(data: data), image.size.width > 200
            else { continue }
            cache.setObject(image, forKey: entry.id as NSString)
            return image
        }
        return nil
    }
}

/// A photo's or clip's cover at column width, fitted whole, from the file saved on this Mac.
private struct RecordCover: View {
    let entry: Entry
    @State private var image: NSImage?

    var body: some View {
        Palette.well
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image = ThumbnailCache.cached(entry.cardCovers) ?? image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).transition(.opacity)
                }
            }
            .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line))
            .accessibilityLabel(entry.title)
            .task(id: entry.cardCovers) {
                guard ThumbnailCache.cached(entry.cardCovers) == nil else { return }
                let loaded = await ThumbnailCache.image(entry.cardCovers)
                withAnimation(Motion.settle) { image = loaded }
            }
    }
}
