import Foundation

@main
struct CommunitySubmissionTests {
    static func main() {
        do {
            try run()
            print("PASS  community submission validation and public fields")
        } catch {
            fatalError("Community submission rules failed: \(error)")
        }
    }

    private static func run() throws {
        let valid = try CommunitySubmission(
            title: "  Midnight Riff  ",
            author: "   ",
            tabText: "e|--0--|\nB|--1--|",
            capo: 2,
            transpose: 3,
            maxFret: 17,
            voice: "fullMix",
            noteCount: 2
        )
        try expect(valid.title == "Midnight Riff", "title should be trimmed")
        try expect(valid.author == "Anonymous", "blank author should be anonymous")
        try expect(valid.capo == 2 && valid.transpose == 3, "settings should be preserved")
        try expect(valid.noteCount == 2, "note count should be preserved")
        try expect(valid.voice == "fullMix", "voice should be preserved")

        try expectError(.emptyTitle) {
            _ = try submission(title: "   ")
        }
        try expectError(.titleTooLong) {
            _ = try submission(title: String(repeating: "a", count: CommunityLimits.maxTitleCharacters + 1))
        }
        try expectError(.authorTooLong) {
            _ = try submission(author: String(repeating: "a", count: CommunityLimits.maxAuthorCharacters + 1))
        }
        let family = "👨‍👩‍👧‍👦"
        let scalarTitle = String(repeating: family, count: 12)
        try expect(scalarTitle.count == 12, "the fixture should be twelve grapheme clusters")
        try expect(CommunityLimits.characterCount(scalarTitle) == 84,
                   "the fixture should be 84 Unicode scalars")
        try expectError(.titleTooLong) {
            _ = try submission(title: scalarTitle)
        }
        try expectError(.authorTooLong) {
            _ = try submission(author: String(repeating: family, count: 6))
        }
        try expectError(.emptyTab) {
            _ = try submission(tabText: "  \n ")
        }
        try expectError(.emptyTab) {
            _ = try submission(noteCount: 0)
        }
        try expectError(.tabTooLarge) {
            _ = try submission(tabText: String(repeating: "a", count: CommunityLimits.maxTabBytes + 1))
        }
        try expectError(.invalidSettings) {
            _ = try submission(capo: CommunityLimits.maximumCapo + 1)
        }
        try expectError(.invalidSettings) {
            _ = try submission(transpose: -1)
        }
        try expectError(.invalidSettings) {
            _ = try submission(maxFret: 11)
        }

        let largest = try submission(tabText: String(repeating: "a", count: CommunityLimits.maxTabBytes))
        try expect(largest.tabText.utf8.count == CommunityLimits.maxTabBytes,
                   "the byte limit should be inclusive")

        let payload = CommunityPayload.text(
            title: "Edited title",
            tuning: "Standard tuning · E A D G B E",
            settings: "Capo 2",
            voice: "Melody line",
            noteCount: 2,
            systems: ["e|--0--|", "e|--2--|"]
        )
        try expect(payload.contains("Edited title"), "the edited title should head the public sheet")
        try expect(!payload.contains("Original title"), "a stale title must not be published")
        try expect(!payload.contains("Dropped notes:"), "the local drop audit must not be published")
        try expect(!payload.contains("MIDI"), "raw note detail must not be published")
    }

    private static func submission(
        title: String = "Song",
        author: String = "",
        tabText: String = "e|--0--|",
        capo: Int = 0,
        transpose: Int = 0,
        maxFret: Int = 17,
        voice: String = "fullMix",
        noteCount: Int = 1
    ) throws -> CommunitySubmission {
        try CommunitySubmission(
            title: title,
            author: author,
            tabText: tabText,
            capo: capo,
            transpose: transpose,
            maxFret: maxFret,
            voice: voice,
            noteCount: noteCount
        )
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw TestFailure(message: message) }
    }

    private static func expectError(
        _ expected: CommunityError,
        _ body: () throws -> Void
    ) throws {
        do {
            try body()
            throw TestFailure(message: "expected \(expected), but validation succeeded")
        } catch let error as CommunityError {
            if error != expected {
                throw TestFailure(message: "expected \(expected), got \(error)")
            }
        }
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
