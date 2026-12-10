#if os(macOS)
import SwiftUI

/// "Mezclador": one strip per source (microphone, screen audio) with volume, mute and meter,
/// and the output's meter (what is recorded and streamed) with a clipping warning.
struct MixerCard: View {
    @ObservedObject var sources: AudioSources

    var body: some View {
        Card(title: "Mezclador") {
            TimelineView(.periodic(from: .now, by: 0.08)) { _ in
                let m = sources.mixer.meters
                VStack(alignment: .leading, spacing: 12) {
                    strip(name: micName, symbol: sources.micMuted ? "mic.slash.fill" : "mic.fill",
                          reading: m.mic, volume: $sources.micVolume, muted: $sources.micMuted,
                          note: sources.source == .none ? String(localized: "Sin micrófono: elige uno abajo") : nil)
                    strip(name: String(localized: "Audio de la pantalla"), symbol: sources.screenMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                          reading: m.app, volume: $sources.screenVolume, muted: $sources.screenMuted,
                          note: sources.screenAudioActive ? nil : String(localized: "Actívalo abajo, en «Audio de la pantalla»"))
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Salida", systemImage: "waveform").font(.callout.weight(.semibold))
                            Spacer()
                            if m.clipped {
                                Text("Saturando: baja algún volumen").font(.caption.weight(.semibold)).foregroundStyle(.red)
                            } else {
                                Text(m.output.rms > -100 ? String(format: "%.0f dB", m.output.rms) : "silencio")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        PeakMeter(reading: m.output, clipped: m.clipped)
                    }
                }
            }
            Text("Lo que suena en «Salida» es lo que se graba, se emite y llega al micrófono virtual.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var micName: String {
        switch sources.source {
        case .phone: return String(localized: "Micrófono del iPhone")
        case .mac: return sources.selected?.name ?? String(localized: "Micrófono de la Mac")
        case .none: return String(localized: "Micrófono")
        }
    }

    private func strip(name: String, symbol: String, reading: AudioMixer.Reading, volume: Binding<Float>, muted: Binding<Bool>, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(muted.wrappedValue ? Color.red : Color.secondary)
                Text(name).lineLimit(1).truncationMode(.tail)
                Spacer()
                Text("\(Int((volume.wrappedValue * 100).rounded())) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { muted.wrappedValue.toggle() } label: {
                    Text(muted.wrappedValue ? "Silenciado" : "Silenciar").font(.caption)
                }
                .buttonStyle(.bordered)
                .tint(muted.wrappedValue ? .red : nil)
            }
            PeakMeter(reading: muted.wrappedValue ? AudioMixer.Reading() : reading, clipped: false)
            Slider(value: volume, in: 0...1.5)
                .controlSize(.small)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .opacity(note == nil ? 1 : 0.6)
    }
}

/// Level bar (RMS) with a peak line, -60…0 dBFS; red past -6 dB.
struct PeakMeter: View {
    let reading: AudioMixer.Reading
    var clipped = false

    var body: some View {
        GeometryReader { g in
            let rms = CGFloat(min(max((reading.rms + 60) / 60, 0), 1))
            let peak = CGFloat(min(max((reading.peak + 60) / 60, 0), 1))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.1))
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(stops: [.init(color: .green, location: 0), .init(color: .green, location: 0.75),
                                                 .init(color: .yellow, location: 0.85), .init(color: .red, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
                    .mask(alignment: .leading) { Rectangle().frame(width: g.size.width * rms) }
                if reading.peak > -60 {
                    Rectangle().fill(Color.white.opacity(0.9)).frame(width: 2).offset(x: max(g.size.width * peak - 2, 0))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.red, lineWidth: clipped ? 1.5 : 0))
        }
        .frame(height: 8)
        .accessibilityLabel(String(format: String(localized: "Nivel %.0f dB, pico %.0f dB"), reading.rms, reading.peak))
    }
}
#endif
