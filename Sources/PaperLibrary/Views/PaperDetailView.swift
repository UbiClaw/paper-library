import AppKit
import SwiftUI

struct PaperDetailView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var loadedFigure: (ArXivFigureRequest, ArXivFigure)?
    let paper: Paper
    let edit: () -> Void
    let delete: () -> Void
    let summarize: () -> Void
    let enlargeFigure: (ArXivFigure) -> Void
    @AppStorage("showKeyFigure") private var showKeyFigure = true

    var body: some View {
        let input = ArXivFigureRequest(paper: paper, library: store.libraryURL, revision: store.figureRevision)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 15) {
                    VStack(alignment: .leading, spacing: 9) {
                        classification
                        Text(paper.title)
                            .font(.system(size: 26, weight: .regular, design: .serif))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    authorDetails.id(paper.id)
                    paperActions
                }

                if showKeyFigure, let (source, figure) = loadedFigure, source == input {
                    PaperFigurePreview(figure: figure) { enlargeFigure(figure) }
                }

                DetailSection(title: "Summary", systemImage: "text.alignleft") {
                    if paper.summary.trimmed.isEmpty {
                        Text("No summary yet.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else if let outline = paper.summaryOutline {
                        summaryPart("Problem", text: outline.problem)
                        summaryPart("Approach", text: outline.approach)
                    } else {
                        PaperProse(paper.summary)
                    }
                }

                if !paper.novelty.isEmpty {
                    DetailSection(title: "What’s new", systemImage: "sparkles") {
                        PaperProse(paper.novelty)
                    }
                }

                if [paper.venue, paper.year, paper.track, paper.workshop, paper.presentation].contains(where: { !$0.trimmed.isEmpty }) {
                    DetailSection(title: "Publication", systemImage: "building.columns") {
                        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                            metadataRow("Venue", paper.venue)
                            metadataRow("Year", paper.year)
                            metadataRow("Track", paper.track)
                            metadataRow("Workshop", paper.workshop)
                            metadataRow("Presentation", paper.presentationLabel)
                        }
                    }
                }

                DetailSection(title: "Library", systemImage: "archivebox") {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                        metadataRow("Added", paper.addedAt)
                        metadataRow("File", paper.file)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 27).padding(.vertical, 22)
        }
        .task(id: showKeyFigure ? input : nil) {
            guard showKeyFigure else { loadedFigure = nil; return }
            if loadedFigure?.0 != input { loadedFigure = nil }
            if let figure = await input.load(), !Task.isCancelled {
                loadedFigure = (input, figure)
            }
        }
    }

    @ViewBuilder
    private var classification: some View {
        let category = Text(paper.categoryPath)
            .font(.callout.weight(.medium))
            .foregroundStyle(LibraryStyle.accent)
            .lineLimit(1)
        let venueLine = paper.venueLine
        let badge = paper.presentationBadge
        if venueLine.isEmpty && badge.isEmpty {
            category
        } else {
            let publication = HStack(spacing: 6) {
                if !venueLine.isEmpty {
                    Text(venueLine)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(LibraryStyle.citation)
                        .lineLimit(1)
                }
                PresentationBadge(presentation: badge)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    category.fixedSize(horizontal: true, vertical: false)
                    publication.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 5) {
                    category
                    publication
                }
            }
        }
    }

    @ViewBuilder
    private var authorDetails: some View {
        if !paper.authors.trimmed.isEmpty || !paper.affiliation.trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !paper.authors.trimmed.isEmpty {
                    ExpandablePaperCredit(text: paper.authors, showTitle: "Show all authors", hideTitle: "Show fewer authors")
                        .font(.body)
                }
                if !paper.affiliation.trimmed.isEmpty {
                    ExpandablePaperCredit(text: paper.affiliation, showTitle: "Show all affiliations",
                                          hideTitle: "Show fewer affiliations")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private static let actionSpacing: CGFloat = 5

    private var paperActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Self.actionSpacing) {
                paperLinks
                paperEditingActions
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: Self.actionSpacing) {
                HStack(spacing: Self.actionSpacing) { paperLinks }
                HStack(spacing: Self.actionSpacing) { paperEditingActions }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(LibraryActionStyle(compact: true))
        .labelStyle(PaperActionLabelStyle())
    }

    @ViewBuilder
    private var paperLinks: some View {
        Button("Open PDF", systemImage: "doc.richtext") { store.openPDF(paper) }
            .buttonStyle(LibraryActionStyle(prominent: true, compact: true))
        Button("Finder", systemImage: "folder") { store.revealPDF(paper) }
            .help("Show PDF in Finder")
        if !paper.site.isEmpty {
            Button("Site", systemImage: "arrow.up.right") { store.openSite(paper) }
                .help("Open paper website")
        }
    }

    @ViewBuilder
    private var paperEditingActions: some View {
        Button("Edit", systemImage: "pencil", action: edit)
            .disabled(!store.summarizingFiles.isEmpty)
        Button("Delete", systemImage: "trash", role: .destructive, action: delete)
            .accessibilityLabel("Delete paper")
            .disabled(!store.summarizingFiles.isEmpty)
        summarizeAction
    }

    private var summarizeAction: some View {
        let isSummarizing = store.summarizingFiles.contains(paper.file)
        let title = paper.summary.trimmed.isEmpty ? "Summarize" : "Summarize Again"
        let provider = store.organizerStatus.provider.name
        return Button(action: summarize) {
            if isSummarizing {
                Label {
                    Text("Summarizing…")
                } icon: {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                }
            } else {
                Label(title, systemImage: "sparkles")
            }
        }
        .buttonStyle(LibraryActionStyle(tint: LibraryStyle.citation, compact: true))
        .help("Update the summary, metadata, and key figure with \(provider)")
        .disabled(store.isOrganizerWorking || store.isUpdatingCLI)
    }

    private func summaryPart(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
            PaperProse(text)
        }
    }

    @ViewBuilder
    private func metadataRow(_ label: String, _ value: String) -> some View {
        if !value.trimmed.isEmpty {
            GridRow {
                Text(label)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct PaperProse: View {
    private let content: AttributedString

    init(_ source: String) {
        var content = (try? AttributedString(markdown: source, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        ))) ?? AttributedString(source)
        for run in content.runs {
            if let url = run.link, !["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                content[run.range].link = nil
            }
        }
        self.content = content
    }

    var body: some View {
        if content.runs.contains(where: { $0.link != nil }) {
            SelectablePaperLinks(content: content)
        } else {
            Text(content)
                .font(.system(size: 14))
                .lineSpacing(4)
                .textSelection(.enabled)
        }
    }
}

private struct SelectablePaperLinks: NSViewRepresentable {
    let content: AttributedString
    @Environment(\.self) private var environment

    func makeNSView(context: Context) -> LinkTextView {
        let view = LinkTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        return view
    }

    func updateNSView(_ view: LinkTextView, context: Context) {
        let accent = NSColor(Color(LibraryStyle.accent.resolve(in: environment)))
        if view.linkTextAttributes?[.foregroundColor] as? NSColor != accent {
            view.linkTextAttributes = [.foregroundColor: accent, .underlineStyle: NSUnderlineStyle.single.rawValue]
        }
        guard view.markdown != content else { return }
        view.markdown = content
        let prose = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        for run in content.runs {
            let style = run.inlinePresentationIntent ?? []
            var font = style.contains(.code) ? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular) : .systemFont(ofSize: 14)
            if style.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if style.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
            if let link = run.link { attributes[.link] = link }
            if style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            prose.append(NSAttributedString(string: String(content[run.range].characters), attributes: attributes))
        }
        view.textStorage?.setAttributedString(prose)
        view.window?.invalidateCursorRects(for: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: LinkTextView, context: Context) -> CGSize? {
        guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
        container.size = CGSize(width: proposal.width ?? .greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: proposal.width ?? ceil(used.width), height: ceil(used.height))
    }

    final class LinkTextView: NSTextView {
        var markdown = AttributedString()

        override func resetCursorRects() {
            super.resetCursorRects()
            guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return }
            layout.ensureLayout(for: container)
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { link, range, _ in
                guard link != nil else { return }
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                               in: container) { rect, _ in
                    let hit = rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y)
                        .intersection(self.visibleRect)
                    if !hit.isEmpty { self.addCursorRect(hit, cursor: .pointingHand) }
                }
            }
        }
    }
}

private struct PaperActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.frame(width: 12)
            configuration.title
        }
    }
}

private struct ExpandablePaperCredit: View {
    let text: String
    let showTitle: LocalizedStringKey
    let hideTitle: LocalizedStringKey
    @State private var isExpanded = false
    @State private var previewHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var hasOverflow: Bool { previewHeight > 0 && fullHeight > previewHeight + 0.5 }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            creditText(lineLimit: isExpanded ? nil : 2)
                .textSelection(.enabled)
            if hasOverflow {
                Button {
                    isExpanded.toggle()
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LibraryStyle.accent)
                        .frame(width: 24, height: 23)
                        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(isExpanded ? hideTitle : showTitle))
                .accessibilityLabel(Text(isExpanded ? hideTitle : showTitle))
            }
        }
        .background(alignment: .topLeading) {
            // Measure at the row width so showing the control cannot change whether it is needed.
            ZStack(alignment: .topLeading) {
                creditText(lineLimit: 2)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                creditText(lineLimit: nil)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
            .hidden()
            .accessibilityHidden(true)
        }
    }

    private func creditText(lineLimit: Int?) -> some View {
        Text(text)
            .lineLimit(lineLimit)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DetailSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LibraryStyle.citation)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 20, design: .serif))
            }
            content
        }
    }
}

private struct PaperFigurePreview: View {
    let figure: ArXivFigure
    let enlarge: () -> Void

    var body: some View {
        DetailSection(title: "Key figure", systemImage: "chart.bar.xaxis") {
            Button(action: enlarge) {
                Image(decorative: figure.image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 460, maxHeight: 215)
                    .padding(8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(white: 0.22))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.95), in: RoundedRectangle(cornerRadius: 5))
                            .padding(6)
                            .accessibilityHidden(true)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Enlarge key figure")
            .help("Enlarge key figure")
            Text(figure.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 476, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}

struct PaperFigureLightbox: View {
    let figure: ArXivFigure
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var closeFocused: Bool
    @State private var zoom = PaperFigureZoom()

    var body: some View {
        GeometryReader { space in
            let width = min(1600, space.size.width * 0.96)
            let height = min(1050, space.size.height * 0.94)
            let isDark = colorScheme == .dark
            Button(action: dismiss) {
                VStack(spacing: 12) {
                    Image(decorative: figure.image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .background(.white)
                        .clipShape(.rect(cornerRadius: 3))

                    Text(figure.caption)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(isDark ? Color.white : Color.black)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: min(width, 860))
                        .layoutPriority(1)
                }
                .frame(width: width, height: height)
                .scaleEffect(zoom.magnification)
                .offset(x: zoom.offset.width * space.size.width, y: zoom.offset.height * space.size.height)
                .frame(width: space.size.width, height: space.size.height)
                .clipped()
                .background((isDark ? Color.black.opacity(0.46) : Color.white.opacity(0.58)).ignoresSafeArea())
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .focused($closeFocused)
            .focusEffectDisabled()
            .accessibilityLabel("Close figure preview")
            .accessibilityValue(figure.caption)
            .accessibilityHint("Scroll to zoom in or out.")
            .accessibilityAddTraits(.isModal)
            .onAppear { closeFocused = true }
            .background {
                PaperFigureWheelInput { factor, cursor in
                    zoom.change(by: factor, at: cursor)
                }
                .allowsHitTesting(false)
            }
        }
    }
}

private struct PaperFigureZoom {
    private(set) var magnification: CGFloat = 1
    private(set) var offset: CGSize = .zero

    mutating func change(by factor: CGFloat, at cursor: UnitPoint) {
        let next = min(4, max(1, magnification * factor))
        guard next != magnification else { return }
        let ratio = next / magnification
        let x = cursor.x - 0.5
        let y = cursor.y - 0.5
        let limit = (next - 1) / 2
        // Offsets are fractions of the viewport, so resizing preserves the viewed region.
        offset = CGSize(
            width: min(limit, max(-limit, x + (offset.width - x) * ratio)),
            height: min(limit, max(-limit, y + (offset.height - y) * ratio))
        )
        magnification = next
    }
}

private struct PaperFigureWheelInput: NSViewRepresentable {
    let onZoom: (CGFloat, UnitPoint) -> Void

    func makeNSView(context: Context) -> WheelView { WheelView() }

    func updateNSView(_ view: WheelView, context: Context) {
        view.onZoom = onZoom
    }

    static func dismantleNSView(_ view: WheelView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class WheelView: NSView {
        var onZoom: ((CGFloat, UnitPoint) -> Void)?
        private var monitor: Any?
        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let location = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(location) else { return event }
                let delta = event.scrollingDeltaY
                if delta != 0, event.momentumPhase.isEmpty {
                    let step: CGFloat = event.hasPreciseScrollingDeltas ? 0.009 : 0.13
                    let factor = exp(min(0.3, max(-0.3, delta * step)))
                    self.onZoom?(factor, UnitPoint(x: location.x / self.bounds.width,
                                                   y: location.y / self.bounds.height))
                }
                return nil
            }
        }

        func stopMonitoring() {
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
