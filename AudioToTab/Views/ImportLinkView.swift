import SwiftUI
import UIKit

/// Small sheet for pasting a public audio link. Validation that needs no
/// network runs here so a typo or a YouTube watch URL does not start a job that
/// immediately fails behind the sheet.
struct ImportLinkView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var link = ""
    @State private var notice: String?
    @AppStorage("AudioLinkResolverURL") private var resolver = ""
    @FocusState private var isFocused: Bool

    private var cleanLink: String {
        link.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The normal build can use a direct file or a page that publishes one; the
    /// personal sideload build also reads YouTube and the other media hosts.
    private var intro: String {
        if AudioLinkImporter.supportsYouTubeExtraction {
            return "Paste a YouTube or other media page link, a direct audio link, or a page that publishes an audio file. The audio is downloaded to this iPhone and transcribed on-device."
        }
        return "Paste a direct audio link, or a page that publishes an audio file such as og:audio. The file is downloaded to this iPhone and transcribed on-device."
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Import from link")
                            .font(.title2.weight(.bold))
                        Text(intro)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        TextField("https://example.com/song.mp3", text: $link)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($isFocused)
                            .submitLabel(.go)
                            .onSubmit(submit)
                            .onChange(of: link) { _, _ in notice = nil }

                        Button("Paste") {
                            if let pasted = UIPasteboard.general.string {
                                link = pasted
                            }
                        }
                        .buttonStyle(.bordered)
                    }

                    if let notice {
                        Label(notice, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button(action: submit) {
                        Label("Download and transcribe", systemImage: "arrow.down.circle.fill")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(cleanLink.isEmpty)

                    DisclosureGroup("YouTube resolver (optional)") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("A YouTube watch link doesn't contain an audio file. If you run an HTTPS resolver that accepts ?url=<the video link> and returns audio, enter it here. It is stored on this iPhone only.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            TextField("https://your-resolver.example/resolve", text: $resolver)
                                .textFieldStyle(.roundedBorder)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            if !resolver.isEmpty {
                                Button("Clear resolver", role: .destructive) { resolver = "" }
                                    .font(.caption)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.caption)

                    if AudioLinkImporter.supportsYouTubeExtraction {
                        Label(
                            "This personal sideload build can read YouTube and some other media pages on-device. Only download audio you have the right to use.",
                            systemImage: "music.note"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("MP3, M4A, MP4, MOV, WAV, AIFF or FLAC · up to 8 minutes · HTTPS only")
                        Text("Only import audio you have the right to use.")
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear { isFocused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private func submit() {
        guard !cleanLink.isEmpty else { return }
        guard let url = AudioLinkImporter.parse(cleanLink) else {
            if let parsed = URL(string: cleanLink), parsed.scheme?.lowercased() == "http" {
                notice = AudioLinkError.insecureLink.localizedDescription
            } else {
                notice = AudioLinkError.invalidLink.localizedDescription
            }
            return
        }
        if AudioLinkImporter.isYouTube(url),
           AudioLinkImporter.bundleResolverURL == nil,
           !AudioLinkImporter.supportsYouTubeExtraction {
            notice = AudioLinkError.youtubeNeedsResolver.localizedDescription
            return
        }

        dismiss()
        model.importLink(url)
    }
}
