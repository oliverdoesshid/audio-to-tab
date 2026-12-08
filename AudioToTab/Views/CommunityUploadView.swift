import SwiftUI

struct CommunityUploadView: View {
    let document: TabDocument

    @Environment(CommunityModel.self) private var community
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var author = ""

    init(document: TabDocument) {
        self.document = document
        _title = State(initialValue: document.title)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Anyone can read this", systemImage: "globe")
                        .font(.subheadline.weight(.semibold))

                    Text(publicRecordDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Section("Sheet") {
                    TextField("Song title", text: $title)
                        .textInputAutocapitalization(.sentences)

                    TextField("Display name (optional)", text: $author)
                        .textInputAutocapitalization(.words)

                    Text("Leave the name blank to appear as Anonymous.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Section("Publishing") {
                    LabeledContent("Notes", value: "\(document.noteCount)")
                    LabeledContent("Voice", value: document.voice == .melody ? "Melody" : "Full mix")
                    LabeledContent("Fret range", value: "\(document.fretboard.maxFret) frets")
                    LabeledContent("Settings", value: document.settingsLine)

                    Text("Only share tabs you made and have the rights to publish.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if let message = community.uploadError {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let message = validationMessage {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Section {
                    Button {
                        Task {
                            let uploaded = await community.upload(
                                title: title,
                                author: author,
                                document: document
                            )
                            if uploaded {
                                dismiss()
                            }
                        }
                    } label: {
                        if community.isUploading {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Sharing…")
                            }
                            .frame(maxWidth: .infinity)
                        } else {
                            Label("Share publicly", systemImage: "person.2.fill")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canUpload)
                } header: {
                    EmptyView()
                } footer: {
                    Text("Community sheets can be read by anyone with the app. This cannot be undone from this build.")
                }
            }
            .navigationTitle("Share to community")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(community.isUploading)
                }
            }
            .onAppear {
                community.clearUploadError()
            }
            .interactiveDismissDisabled(community.isUploading)
        }
    }

    private var publicRecordDescription: String {
        #if SIDELOAD
        "The public record includes the title, display name, tab text, note count, creation date, capo, transpose, maximum fret and voice. Your audio and the raw note events — including the dropped-note audit with MIDI numbers and timestamps — are not uploaded. No iCloud account is needed for this free build."
        #else
        "The public record includes the title, display name, tab text, note count, creation date, capo, transpose, maximum fret, voice and the iCloud identity CloudKit attaches to the upload. Your audio and the raw note events — including the dropped-note audit with MIDI numbers and timestamps — are not uploaded."
        #endif
    }

    private var validationMessage: String? {
        CommunityValidation.error(
            title: title,
            author: author,
            noteCount: document.noteCount
        )?.localizedDescription
    }

    private var canUpload: Bool {
        !community.isUploading && validationMessage == nil
    }
}
