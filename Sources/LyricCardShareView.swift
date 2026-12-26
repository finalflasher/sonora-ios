import SwiftUI
import UIKit

struct LyricCardShareView: View {
    @Environment(\.dismiss) var dismiss
    let track: Track
    let lines: [String]
    let palette: [Color]

    @State private var selectedIndices: [Int] = []
    @State private var shareImage: UIImage?
    @State private var showShareSheet = false

    private var selectedLines: [String] {
        let sorted = selectedIndices.sorted()
        let picked = sorted.compactMap { lines.indices.contains($0) ? lines[$0] : nil }
        return picked.isEmpty ? Array(lines.prefix(2)) : picked
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                lyricCardPreview
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                Text("Tap up to 4 lyric lines to include")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                            let isSelected = selectedIndices.contains(idx)
                            Button {
                                toggleIndex(idx)
                            } label: {
                                HStack {
                                    Text(line)
                                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
                                        .multilineTextAlignment(.leading)
                                    Spacer()
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color(red: 0.98, green: 0.18, blue: 0.28))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(
                                    isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }

                Button {
                    renderAndShare()
                } label: {
                    Label("Share Lyric Card", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            .background(Color(red: 0.05, green: 0.05, blue: 0.07).ignoresSafeArea())
            .navigationTitle("Lyric Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let img = shareImage {
                    ActivityShareSheet(items: [img])
                }
            }
        }
    }

    private var lyricCardPreview: some View {
        let c0 = palette.indices.contains(0) ? palette[0] : Color(red: 0.92, green: 0.16, blue: 0.30)
        let c1 = palette.indices.contains(1) ? palette[1] : Color(red: 0.22, green: 0.12, blue: 0.44)

        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ArtworkImageView(url: track.highResArtworkURL, cornerRadius: 10)
                    .frame(width: 48, height: 48)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(selectedLines, id: \.self) { l in
                    Text(l)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Image(systemName: "music.note")
                    .font(.caption2.bold())
                Text("SONORA")
                    .font(.caption2.weight(.heavy))
                    .tracking(2)
                Spacer()
            }
            .foregroundStyle(.white.opacity(0.65))
        }
        .padding(22)
        .background(
            LinearGradient(
                colors: [c0.opacity(0.95), c1.opacity(0.95), Color.black.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(.white.opacity(0.20), lineWidth: 1)
        )
        .shadow(color: c0.opacity(0.35), radius: 18, y: 8)
    }

    private func toggleIndex(_ idx: Int) {
        if let existing = selectedIndices.firstIndex(of: idx) {
            selectedIndices.remove(at: existing)
        } else if selectedIndices.count < 4 {
            selectedIndices.append(idx)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @MainActor
    private func renderAndShare() {
        let renderer = ImageRenderer(content: lyricCardPreview.frame(width: 360).padding(16).background(Color.black))
        renderer.scale = 3.0
        if let uiImg = renderer.uiImage {
            shareImage = uiImg
            showShareSheet = true
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
