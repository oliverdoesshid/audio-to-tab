import Foundation

// The library backup test compiles the storage code without the SwiftUI app
// target. These two UI-facing declarations are supplied in their storage-only
// shape, so the test exercises the real library and archive code.

enum TabVoice: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case fullMix
    case melody

    var id: Self { self }
}

enum SongArtworkLimits {
    static let maxBytes = 8 * 1024 * 1024
}
