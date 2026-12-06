import Foundation

/// Which audio the result transport plays while the tab highlight follows it.
enum PlaybackMode: String, CaseIterable, Identifiable, Sendable {
    case tab
    case original

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tab: return "Tab"
        case .original: return "Original"
        }
    }
}
