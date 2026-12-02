import Foundation
import ImageIO
import PDFKit

struct ArXivFigureRequest: Hashable {
    let site: String
    let pdf: URL?
    let library: URL?
    let revision: Int

    init(paper: Paper, library: URL?, revision: Int) {
        self.library = library
        self.revision = revision
        site = paper.site
        pdf = library.flatMap { paper.pdfURL(in: $0) }
    }

    func load() async -> ArXivFigure? {
        let work = Task.detached(priority: .utility) {
            await ArXivFigures.load(site: site, pdf: pdf, library: library)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }
}

struct ArXivFigure {
    let image: CGImage
    let caption: String
}

enum ArXivFigures {
    struct Selection: Decodable {
        let anchor: String
        let image: URL
        let caption: String
        let source: URL
    }

    private final class Cached: NSObject {
        let figure: ArXivFigure
        init(_ figure: ArXivFigure) { self.figure = figure }
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.flatMap { ArXivFigures.allowed($0) ? request : nil })
        }
    }

    private static let cache: NSCache<NSString, Cached> = {
        let cache = NSCache<NSString, Cached>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    private static let idPattern = #"(?:[0-9]{4}\.[0-9]{4,5}|[a-z][a-z0-9.-]*/[0-9]{7})(?:v[1-9][0-9]*)?"#

    static func identifier(site: String, pdf: URL?) -> String? {
        if let site = URL(string: site.trimmingCharacters(in: .whitespacesAndNewlines)),
           ["http", "https"].contains(site.scheme?.lowercased()),
           ["arxiv.org", "www.arxiv.org", "export.arxiv.org"].contains(site.host?.lowercased()),
           let id = matches(#"^/(?:abs|pdf|html)/("# + idPattern + #")(?:\.pdf)?/?$"#, in: site.path).first?[1] {
            return id.lowercased()
        }
        guard let pdf else { return nil }
        if let id = matches("^(" + idPattern + ")$", in: pdf.deletingPathExtension().lastPathComponent).first?[1] {
            return id.lowercased()
        }
        guard let document = PDFDocument(url: pdf), let firstPage = document.page(at: 0)?.string else { return nil }
        let ids = Set(matches(#"\barxiv\s*:\s*("# + idPattern + #")(?![a-z0-9./])"#,
                              in: firstPage).map { $0[1].lowercased() })
        return ids.count == 1 ? ids.first : nil
    }

    static func load(site: String, pdf: URL?, library: URL?) async -> ArXivFigure? {
        guard !Task.isCancelled, let library, let id = identifier(site: site, pdf: pdf),
              let selected = selection(for: id, in: library) else { return nil }
        let key = (selected.source.absoluteString + "|" + selected.image.absoluteString + "|" + selected.caption) as NSString
        if let existing = cache.object(forKey: key) { return existing.figure }
        guard let (data, response) = try? await download(selected.image, limit: 8 * 1024 * 1024),
              let assetURL = response.url, isPaperAsset(assetURL, id: id),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800,
              ] as CFDictionary) else { return nil }
        let figure = ArXivFigure(image: image, caption: selected.caption)
        cache.setObject(Cached(figure), forKey: key, cost: image.bytesPerRow * image.height)
        return figure
    }

    static func selection(for id: String, in library: URL) -> Selection? {
        guard !matches("^" + idPattern + "$", in: id).isEmpty else { return nil }
        let file = LibraryLayout.catalogURL(in: library)
            .appendingPathComponent("arxiv-figures", isDirectory: true)
            .appendingPathComponent(id.replacingOccurrences(of: "/", with: "~") + ".json")
        guard let data = try? Data(contentsOf: file), data.count <= 16_384,
              let selected = try? JSONDecoder().decode(Selection.self, from: data),
              isPaperAsset(selected.image, id: id), allowed(selected.source),
              selected.source.path == "/html/" + id, selected.source.fragment == selected.anchor,
              !selected.anchor.isEmpty, !selected.caption.isEmpty else { return nil }
        return selected
    }

    private static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "arxiv.org" &&
            (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
    }

    private static func isPaperAsset(_ url: URL, id: String) -> Bool {
        guard allowed(url) else { return false }
        let base = id.replacingOccurrences(of: #"v[1-9][0-9]*$"#, with: "", options: .regularExpression)
        let pattern = #"^/html/"# + NSRegularExpression.escapedPattern(for: base) + #"(?:v[1-9][0-9]*)?/"#
        return !matches(pattern, in: url.path).isEmpty
    }

    private static func download(_ url: URL, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let (bytes, reply) = try await session.bytes(from: url)
        guard let response = reply as? HTTPURLResponse, response.statusCode == 200,
              let final = response.url, allowed(final), response.expectedContentLength <= Int64(limit)
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, response)
    }

    private static func matches(_ pattern: String, in value: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: value).map { String(value[$0]) } ?? "" }
        }
    }
}
