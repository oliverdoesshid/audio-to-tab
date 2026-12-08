// A compile-only stand-in for the YTDLP package. The Sideload app links the
// real ytdlp-apple package; macOS CI compiles this stub as its own module so
// the extractor can be typechecked and its fake-runner tests can run without
// embedded Python. Keep the signatures in sync with the pinned package
// (ytdlp-apple 0.1.1).
//
// This file is intentionally not part of either app target.

import Foundation

public final class YTDLP: @unchecked Sendable {
    public static let shared = YTDLP()

    private init() {}

    public struct Output: Decodable, Sendable {
        /// The exit code yt-dlp would have returned (0 = success, 130 = cancelled).
        public let code: Int32
        public let stdout: String
        public let stderr: String

        /// The last "ERROR:" line, for showing to people.
        public var errorMessage: String? {
            stderr.split(whereSeparator: \.isNewline).last(where: { $0.contains("ERROR") }).map(String.init)
                ?? (code == 0 ? nil : stderr.split(whereSeparator: \.isNewline).last.map(String.init))
        }
    }

    /// Stops a run started with this id; it returns with code 130.
    public func cancel(id: String) {
        _ = id
    }

    /// Runs yt-dlp. `onLine` receives each progress line.
    @discardableResult
    public func run(
        _ arguments: [String],
        id: String? = nil,
        onLine: ((String, _ isError: Bool) -> Void)? = nil
    ) throws -> Output {
        _ = arguments
        _ = id
        _ = onLine
        throw StubError()
    }
}

private struct StubError: Error {}
