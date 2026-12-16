import LocaldrumKit
import SwiftUI
import UniformTypeIdentifiers

/// Charts that don't come from a recording: a blank one to write (by hand or with the agent), or one imported
/// from MusicXML or MIDI (what notation programs and Guitar Pro export).
struct NewChartSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var bpm = 100.0
    @State private var beatsPerBar = 4
    @State private var bars = 8

    var body: some View {
        Form {
            TextField("Title", text: $title, prompt: Text("Exercise, groove or song"))
            TextField("Artist or source", text: $artist, prompt: Text("Optional"))
            Stepper("Tempo: \(Int(bpm)) BPM", value: $bpm, in: 30...300)
            Picker("Time", selection: $beatsPerBar) { ForEach(2...7, id: \.self) { Text("\($0)/4").tag($0) } }
            Stepper("Bars: \(bars)", value: $bars, in: 1...400)
            Text("A blank chart with the click as its music. Write it with the agent, or import notes later.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    model.newChart(title: title.isEmpty ? "Untitled" : title, artist: artist, bpm: bpm, beatsPerBar: beatsPerBar, bars: bars)
                    dismiss()
                }
            }
        }
    }
}

extension AppModel {
    static let importTypes: [UTType] = [UTType(filenameExtension: "musicxml") ?? .xml, .xml, .midi]

    func newChart(title: String, artist: String, bpm: Double, beatsPerBar: Int, bars: Int) {
        do {
            let f = try SongLibrary.newChart(title: title, artist: artist, bpm: bpm, beatsPerBar: beatsPerBar, bars: bars, message: "Blank")
            refreshSongs()
            selection = .song(f.url)
        } catch { importNote = "Couldn't make it: \(error.localizedDescription)" }
    }

    /// A MusicXML or MIDI file → a new chart; what couldn't be carried over is said.
    func importChart(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let c = try ChartImport.load(url)
            let f = try SongLibrary.newChart(title: c.title, artist: c.artist, bpm: c.bpm, beatsPerBar: c.beatsPerBar, bars: c.bars,
                                             notes: c.notes, message: "Imported from \(url.lastPathComponent)", source: "import", meters: c.meters, tempos: c.tempos, directions: c.directions, sections: c.sections)
            refreshSongs()
            selection = .song(f.url)
            if !c.skipped.isEmpty { importNote = "Imported. Note: " + c.skipped.joined(separator: "; ") + "." }
        } catch { importNote = "Couldn't import \(url.lastPathComponent): \(error)" }
    }
}
