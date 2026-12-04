import LocaldrumKit
import SwiftUI

/// Which pad sends which note. Hit a pad to see what it sends; "Learn pads" walks through the kit.
struct KitView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                monitor
                if let piece = model.learning { learnPrompt(piece) }
                pieces
            }
            .padding(24)
        }
        .navigationTitle("Kit")
        .toolbar {
            ToolbarItemGroup {
                Menu("Preset") {
                    ForEach(KitMap.allPresets(), id: \.name) { p in
                        Button(p.name) { model.useKitPreset(p) }
                    }
                }
                Button(model.learning == nil ? "Learn Pads" : "Stop Learning") {
                    model.learning == nil ? model.startLearning() : model.stopLearning()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.kitConnected)
            }
        }
    }

    /// The last thing the kit sent.
    private var monitor: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.deviceName ?? "No drum kit connected")
                    .font(.title2.weight(.semibold))
                Text("Map: \(model.settings.kit.name)").foregroundStyle(.secondary)
            }
            Spacer()
            if let h = model.lastHit {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(h.piece.name).font(.title.weight(.semibold))
                    Text("note \(h.note) · velocity \(h.velocity)").monospacedDigit().foregroundStyle(.secondary)
                }
                .id(h.id)
                .transition(.opacity)
            } else {
                Text("Hit a pad to see what it sends.").foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
        .animation(.snappy, value: model.lastHit?.id)
    }

    private func learnPrompt(_ piece: DrumPiece) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "hand.tap.fill").font(.largeTitle).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text("Hit the \(piece.name.lowercased())").font(.title.weight(.semibold))
                Text("The next note your kit sends is assigned to it.").foregroundStyle(.secondary)
            }
            Spacer()
            if !model.learnQueue.isEmpty {
                Button("Skip") { model.skipLearning() }
            }
            Button("Done") { model.stopLearning() }
                .buttonStyle(.borderedProminent)
        }
        .padding(18)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private var pieces: some View {
        let confirmed = DrumPiece.learnOrder.filter { model.isConfirmed($0) }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Pads").font(.title3.weight(.semibold))
                Spacer()
                Text("\(confirmed) of \(DrumPiece.learnOrder.count) confirmed")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                ForEach(DrumPiece.learnOrder) { p in
                    let ok = model.isConfirmed(p)
                    let notes = model.settings.kit.notes(for: p)
                    GridRow {
                        Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(ok ? Color.green : Color.secondary)
                            .accessibilityLabel(ok ? "Confirmed" : "Not confirmed")
                        Text(p.name)
                            .fontWeight(model.learning == p ? .semibold : .regular)
                            .foregroundStyle(ok ? .primary : .secondary)
                        Text(notes.isEmpty ? "—" : notes.map(String.init).joined(separator: ", "))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(ok ? "Received from your kit" : notes.isEmpty ? "Not assigned" : "From the preset — hit it to confirm")
                            .font(.callout)
                            .foregroundStyle(ok ? .secondary : .tertiary)
                        Button(model.learning == p ? "Waiting…" : "Assign") { model.learn(p) }
                            .disabled(!model.kitConnected)
                            .buttonStyle(.borderless)
                    }
                }
            }
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
            if !model.unassignedNotes.isEmpty { unassigned }
            Text("Hit every pad once: each one your kit really sends gets a check. If a pad shows up as the wrong drum, use Assign (or Learn Pads) and hit it. A pad can send more than one note (head and rim); choosing a preset starts over.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Notes the kit sent that no pad has — they count as "Other" until assigned.
    private var unassigned: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Your kit sent notes the map doesn't know", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.headline)
            ForEach(model.unassignedNotes, id: \.self) { n in
                HStack {
                    Text("Note \(n)").monospacedDigit()
                    Menu("Assign to…") {
                        ForEach(DrumPiece.learnOrder) { p in
                            Button(p.name) { model.assign(note: n, toPiece: p) }
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .padding(16)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
    }
}
