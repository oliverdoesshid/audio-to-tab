import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// A `.mid` file for `ShareLink`. The system receives a real file URL rather
/// than a bare byte blob, so the share sheet keeps the MIDI filename and type.
struct MidiExportFile: Transferable, Sendable {
    let data: Data
    let fileName: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .midi) { (item: MidiExportFile) in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(item.fileName, isDirectory: false)
            try item.data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}
