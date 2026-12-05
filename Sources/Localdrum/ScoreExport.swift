import AppKit
import LocaldrumKit
import PDFKit
import UniformTypeIdentifiers
import WebKit

/// Charts out of the app: a PDF laid out on pages by the same page that draws the score on screen (so print and
/// screen never disagree), and MusicXML for notation programs.
@MainActor enum ScoreExport {
    enum Failure: Error { case page, render }

    /// The whole chart for paper: every bar, the heading, section marks.
    static func payload(song: Song, chart: Chart, mine: Bool, transcriber: String?) -> NotationView.Payload {
        NotationView.Payload(bars: NotationView.bars(chart: chart, song: song, pending: [], trouble: []), beatsPerBar: song.beatsPerBar,
                             selected: nil, width: paper.width, beats: song.beats,
                             info: NotationView.info(song: song, transcriber: transcriber),
                             sections: ScoreMarks.sections(chart, beatsPerBar: song.beatsPerBar, barCount: song.barCount), print: nil)
    }

    /// "Title – Drums": a chart to hand to someone, without the app's bookkeeping
    static func fileName(song: Song, chart: Chart, mine: Bool) -> String {
        "\(song.title) – Drums".replacingOccurrences(of: "/", with: "-")
    }

    /// Ask where, then write the chart as a PDF or MusicXML.
    static func export(_ kind: UTType, song: Song, chart: Chart, mine: Bool, transcriber: String?) {
        let p = payload(song: song, chart: chart, mine: mine, transcriber: transcriber)
        save(kind, suggested: fileName(song: song, chart: chart, mine: mine) + (kind == .pdf ? ".pdf" : ".musicxml")) { url in
            if kind == .pdf { try await pdf(p, to: url) }
            else { try musicXML(chart: chart, info: p.info!, barCount: song.barCount, sections: p.sections, to: url) }
        }
    }

    static let musicXMLType = UTType(filenameExtension: "musicxml") ?? .xml

    /// Letter in the US (and places that use it), A4 elsewhere — in CSS pixels at 96 per inch.
    static var paper: (width: Double, height: Double) {
        Locale.current.region.map { ["US", "CA", "MX", "PH", "CL", "CO", "VE"].contains($0.identifier) } == true ? (816, 1056) : (794, 1123)
    }

    /// The chart as a PDF: page boxes rendered in an off-screen web view, each made a PDF page, scaled to paper
    /// size in points (vector throughout).
    static func pdf(_ payload: NotationView.Payload, to url: URL) async throws {
        let (pw, ph) = paper
        var p = payload
        p.print = .init(pageWidth: pw, pageHeight: ph, margin: 48)
        p.width = pw
        p.selected = nil
        p.bars = p.bars.map { var b = $0; b.state = nil; return b }          // no review tints on paper
        let loader = PageLoader()
        let web = try await loader.load(width: pw, height: ph)
        guard let json = try? String(data: JSONEncoder().encode(p), encoding: .utf8) else { throw Failure.render }
        let pages = (try await web.evaluateJavaScript("render(\(json))") as? Int) ?? 0
        guard pages > 0 else { throw Failure.render }
        web.frame = CGRect(x: 0, y: 0, width: pw, height: ph * Double(pages))
        try await Task.sleep(for: .milliseconds(150))                          // let it lay out at the new size
        // one PDF per page box, then drawn into a document of paper size (CSS px → points: × 0.75)
        var media = CGRect(x: 0, y: 0, width: pw * 0.75, height: ph * 0.75)
        guard let out = CGContext(url as CFURL, mediaBox: &media, [kCGPDFContextCreator: "localdrum",
                                                                    kCGPDFContextTitle: payload.info?.title ?? "Drums"] as CFDictionary)
        else { throw Failure.render }
        for i in 0..<pages {
            let cfg = WKPDFConfiguration()
            cfg.rect = CGRect(x: 0, y: ph * Double(i), width: pw, height: ph)
            let data = try await web.pdf(configuration: cfg)
            guard let page = PDFDocument(data: data)?.page(at: 0) else { continue }
            out.beginPDFPage(nil)
            out.scaleBy(x: 0.75, y: 0.75)
            page.draw(with: .mediaBox, to: out)
            out.endPDFPage()
        }
        out.closePDF()
        _ = loader                                                              // kept alive until done
    }

    static func musicXML(chart: Chart, info: ScoreInfo, barCount: Int, sections: [Int], to url: URL) throws {
        try MusicXML.document(chart: chart, info: info, barCount: barCount, sections: sections).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Ask where to save, then write. PDFs open when done; MusicXML is shown in Finder.
    static func save(_ kind: UTType, suggested name: String, write: @escaping (URL) async throws -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [kind]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                try await write(url)
                if kind == .pdf { NSWorkspace.shared.open(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } catch {
                let a = NSAlert()
                a.messageText = "Couldn't export the chart"
                a.informativeText = String(describing: error)
                a.runModal()
            }
        }
    }

    /// Loads notation.html into an off-screen web view and waits for the page to say it's ready.
    final class PageLoader: NSObject, WKScriptMessageHandler {
        private var ready: CheckedContinuation<Void, Never>?
        private var web: WKWebView?

        @MainActor func load(width: Double, height: Double) async throws -> WKWebView {
            let cfg = WKWebViewConfiguration()
            cfg.userContentController.add(self, name: "ready")
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: height), configuration: cfg)
            self.web = web
            guard let url = Bundle.main.resourceURL?.appending(path: "notation/notation.html") ?? NotationView.devURL else { throw Failure.page }
            guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.page }
            var loaded = false
            await withCheckedContinuation { c in
                ready = c
                web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
                Task { @MainActor in                                  // never wait forever
                    try? await Task.sleep(for: .seconds(15))
                    self.ready?.resume(); self.ready = nil
                }
            }
            loaded = (try? await web.evaluateJavaScript("typeof render === 'function'") as? Bool) ?? false
            guard loaded else { throw Failure.page }
            return web
        }

        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            MainActor.assumeIsolated {
                if m.name == "ready" { ready?.resume(); ready = nil }
            }
        }
    }
}
