import PhotosUI
import SwiftUI
import UIKit

/// The song identity at the top of the result screen. It always offers an edit
/// affordance, including when recognition found nothing or got the wrong track.
struct SongDetailsCard: View {
    let song: SongMetadata
    let artworkData: Data?
    let recognitionMessage: String?
    /// False when there is no saved record to update, which hides the pencil.
    let canEdit: Bool
    /// True while the catalog lookup for this saved tab is still running.
    let isIdentifying: Bool
    let onEdit: () -> Void
    /// Non-nil only for an open saved tab whose title still comes from the
    /// filename and has not been corrected by hand.
    let onIdentify: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SongArtworkView(data: artworkData)
                .frame(width: 60, height: 60)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .truncationMode(.tail)

                if let artist = song.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let detail = detailLine {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let source = sourceLabel {
                    Label(source, systemImage: sourceIcon)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                }

                if isIdentifying {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Identifying song…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 1)
                } else if let recognitionMessage {
                    Text(recognitionMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 1)
                }

                if let onIdentify, !isIdentifying {
                    Button(action: onIdentify) {
                        Label("Identify with Shazam", systemImage: "waveform")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 2)
                    .accessibilityHint("Matches the saved audio with Shazam.")
                }
            }

            Spacer(minLength: 0)

            if canEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Edit song details")
            }
        }
    }

    /// Album and release date on one line, so the card stays the height of its
    /// cover instead of growing a row per field.
    private var detailLine: String? {
        let album = song.album?.isEmpty == false ? song.album : nil
        let parts = [album, SongReleaseDate.display(song.releaseDate)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var sourceLabel: String? {
        if song.isUserEdited { return "Details edited" }
        switch song.source {
        case .shazam:
            return "Matched with Shazam"
        case .manual:
            return "Details added"
        case .filename:
            return onIdentify == nil ? nil : "Not identified"
        }
    }

    private var sourceIcon: String {
        if song.isUserEdited { return "pencil" }
        if song.source == .filename { return "questionmark.circle" }
        return "checkmark.seal"
    }
}

/// Correcting a match, or filling in details when nothing matched. The photo is
/// copied into the library as a normalized JPEG; the tab's own audio is never
/// touched.
struct SongDetailsEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var releaseDate: String
    @State private var artworkData: Data?
    @State private var photoItem: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(song: SongMetadata, artworkData initialArtwork: Data?) {
        _title = State(initialValue: song.title)
        _artist = State(initialValue: song.artist ?? "")
        _album = State(initialValue: song.album ?? "")
        _releaseDate = State(initialValue: song.releaseDate ?? "")
        _artworkData = State(initialValue: initialArtwork)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Cover") {
                    HStack(alignment: .top, spacing: 14) {
                        SongArtworkView(data: artworkData)
                            .frame(width: 92, height: 92)

                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $photoItem, matching: .images) {
                                Label(artworkData == nil ? "Choose photo" : "Change photo",
                                      systemImage: "photo")
                            }
                            .buttonStyle(.bordered)
                            .disabled(isLoadingPhoto || isSaving)

                            if isLoadingPhoto {
                                ProgressView()
                                    .controlSize(.small)
                            }

                            if artworkData != nil {
                                Button("Remove photo", role: .destructive) {
                                    artworkData = nil
                                }
                                .font(.caption)
                                .disabled(isLoadingPhoto || isSaving)
                            }

                            Text("Choose your own image if the cover is wrong or missing.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    TextField("Song name", text: $title)
                        .textInputAutocapitalization(.words)
                    TextField("Artist", text: $artist)
                        .textInputAutocapitalization(.words)
                    TextField("Album", text: $album)
                        .textInputAutocapitalization(.words)
                    TextField("Release date", text: $releaseDate)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Song")
                } footer: {
                    Text("Release date can be a year, a year and month, or a full date: 1991, 1991-09 or 1991-09-10.")
                }

                if let validationMessage {
                    Section {
                        Text(validationMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Song details")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onChange(of: photoItem) { _, item in
                loadPhoto(item)
            }
            .overlay {
                if isSaving {
                    Color.black.opacity(0.06)
                        .ignoresSafeArea()
                }
            }
        }
    }

    private var titleIsValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.count <= SongMetadata.maxTitleLength
    }

    private var dateIsValid: Bool {
        let trimmed = releaseDate.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || SongReleaseDate.normalized(trimmed) != nil
    }

    private var creditsFit: Bool {
        artist.count <= SongMetadata.maxCreditLength
            && album.count <= SongMetadata.maxCreditLength
    }

    private var canSave: Bool {
        titleIsValid && dateIsValid && creditsFit && !isLoadingPhoto && !isSaving
    }

    private var validationMessage: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Add a song name."
        }
        if title.count > SongMetadata.maxTitleLength {
            return "The song name is too long."
        }
        if artist.count > SongMetadata.maxCreditLength || album.count > SongMetadata.maxCreditLength {
            return "Keep the artist and album under \(SongMetadata.maxCreditLength) characters."
        }
        if !dateIsValid {
            return "Use a release date in the form YYYY, YYYY-MM or YYYY-MM-DD."
        }
        return nil
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        isLoadingPhoto = true
        errorMessage = nil

        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw SongArtwork.ArtworkError.unreadable
                }
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try SongArtwork.prepare(data)
                }.value
                artworkData = prepared
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoadingPhoto = false
            photoItem = nil
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        errorMessage = nil

        Task {
            do {
                try await model.saveSongDetails(
                    title: title,
                    artist: artist,
                    album: album,
                    releaseDate: releaseDate,
                    artworkData: artworkData
                )
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}
