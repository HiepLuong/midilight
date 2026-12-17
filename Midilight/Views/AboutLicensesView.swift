import SwiftUI

/// About & Licenses view crediting all bundled and downloadable permissively-licensed SoundFonts.
struct AboutLicensesView: View {
    @Environment(\.dismiss) private var dismiss
    let pianos: [PianoPreset]
    let catalog: [SoundFontCatalogEntry]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "pianokeys.inverse")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Midilight")
                        .font(.title2.bold())
                    Text("Native macOS Piano MIDI Player & Reactive Metal Visualizer")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Version 1.0.0 · Universal Binary (Apple Silicon + Intel)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }

            Divider()

            Text("SoundFont & Asset Licenses")
                .font(.headline)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(pianos) { piano in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(piano.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                Spacer()
                                Text(piano.license)
                                    .font(.caption)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                            Text("By \(piano.author)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !piano.description.isEmpty {
                                Text(piano.description)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(8)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if !catalog.isEmpty {
                        Text("Curated Downloadable Catalog")
                            .font(.subheadline.bold())
                            .padding(.top, 6)
                        ForEach(catalog) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(entry.subtitle)
                                        .font(.system(size: 12, weight: .semibold))
                                    Spacer()
                                    Text(entry.license)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text("By \(entry.author)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            .frame(maxHeight: 240)

            HStack {
                Text("Built with native Swift, SwiftUI, AVFoundation, AudioToolbox, Accelerate, and Metal.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
        .preferredColorScheme(.dark)
    }
}
