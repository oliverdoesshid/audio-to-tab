import SwiftUI

/// A public tab is read-only on purpose: the community stores the printable
/// sheet, not the audio or note events needed to play it.
struct CommunityTabDetailView: View {
    let tab: CommunityTab

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(tab.title)
                        .font(.title2.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Shared by \(tab.author) on \(tab.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    chip("\(tab.noteCount) notes", icon: "music.note")
                    chip(tab.voiceLabel, icon: "waveform")
                    chip("\(tab.maxFret) frets", icon: "guitars")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(tab.settingsLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                ScrollView(.horizontal, showsIndicators: true) {
                    Text(tab.tabText)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("This is a read-only community sheet. Audio stays with the person who shared it.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(tab.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(
                    item: tab.tabText,
                    subject: Text(tab.title),
                    message: Text("Guitar tab shared in Audio to Tab")
                ) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share \(tab.title)")
            }
        }
    }

    private func chip(_ text: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}
