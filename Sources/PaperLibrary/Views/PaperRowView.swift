import SwiftUI

struct PaperRowView: View {
    let paper: Paper

    var body: some View {
        let metadataFont = Font.system(size: 11)

        VStack(alignment: .leading, spacing: 4) {
            if !paper.venueLine.isEmpty {
                Text(paper.venueLine)
                    .font(metadataFont.weight(.medium))
                    .lineLimit(1)
            }
            Text(paper.title)
                .font(.system(size: 14, weight: .medium, design: .serif))
                .lineLimit(3)
            if !paper.authors.isEmpty || !paper.presentationBadge.isEmpty {
                HStack(spacing: 6) {
                    Text(paper.authors)
                        .font(metadataFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    PresentationBadge(presentation: paper.presentationBadge, font: metadataFont)
                }
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

struct ProcessingPaperRowView: View {
    let paper: ProcessingPaperStatus

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            ProgressView()
                .controlSize(.small)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text(paper.displayTitle)
                    .font(.headline)
                    .lineLimit(3)

                if paper.hasResolvedTitle {
                    Text(paper.filename)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text("Processing paper…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.blue)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

struct PresentationBadge: View {
    let presentation: String
    var font: Font = .caption2

    var body: some View {
        if !presentation.trimmed.isEmpty {
            let colors = palette
            Text(presentation)
                .font(font.weight(.semibold))
                .foregroundStyle(colors.ink)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(colors.fill, in: Capsule())
        }
    }

    private var palette: (ink: Color, fill: Color) {
        switch presentation {
        case "Oral": LibraryStyle.oralBadge
        case "Spotlight": LibraryStyle.spotlightBadge
        case "Poster": (.blue, Color.blue.opacity(0.13))
        default: (.secondary, Color.secondary.opacity(0.13))
        }
    }
}
