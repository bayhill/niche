import Foundation
import NotchCore
import Testing
@testable import PullRequestsModule

/// From a round's events to what is said beside the notch.
@Suite struct DigestTests {
    private func event(_ kind: PullRequestEvent.Kind, _ number: Int, title: String = "Tidy the build script", updated: TimeInterval = 0) -> PullRequestEvent {
        PullRequestEvent(kind, makePR(number, title: title, updated: updated))
    }

    @Test func oneEventNamesItsPullRequest() throws {
        let words = try #require(PullRequestDigest.announcement(for: [event(.checksFailed, 4)], gap: false, showTitles: true))
        #expect(words.pullRequestID == "PR_4")
        #expect(words.glyph == .mark(Headline.checksFailed.mark))
        #expect(words.leadingText == "Tidy the build script")
        #expect(words.trailingText == "Checks failed")
        #expect(words.needsYou)
        #expect(words.accessibilityLabel == "Checks failed: Tidy the build script, acme/widget #4")

        let good = try #require(PullRequestDigest.announcement(for: [event(.approved, 4)], gap: false, showTitles: true))
        #expect(!good.needsYou)
        let review = try #require(PullRequestDigest.announcement(for: [event(.reviewRequested, 4)], gap: false, showTitles: true))
        #expect(review.glyph == .mark(Headline.reviewRequested.mark) && review.needsYou)
    }

    /// The wing's glyph flies into the row's mark, so it is that mark: the row's headline's shape and colour, while
    /// the words stay the event's own.
    @Test func theWingWearsTheRowsMark() throws {
        let announced = PullRequestEvent.Kind.allCases.filter(\.announces)
        for kind in announced {
            let words = try #require(PullRequestDigest.announcement(for: [event(kind, 4)], gap: false, showTitles: true))
            #expect(words.trailingText == kind.label, "\(kind)")
            if let headline = kind.headline {
                #expect(words.glyph == .mark(headline.mark), "\(kind) with no row: the headline it leaves")
            }
            for headline in Headline.allCases {
                let onRow = try #require(PullRequestDigest.announcement(
                    for: [event(kind, 4)], gap: false, showTitles: true, headlines: ["PR_4": headline]
                ))
                #expect(onRow.glyph == .mark(headline.mark), "\(kind) on a \(headline) row")
                #expect(onRow.trailingText == kind.label)
            }
        }
        // Merged keeps its purple in the row, and takes success's green on the wing, which takes only the kit's roles;
        // running checks are the pulsing amber dot.
        #expect(Headline.merged.mark.tint == .merged)
        #expect(PullRequestAnnouncement.Glyph.mark(Headline.merged.mark).activityGlyph
            == .symbol("arrow.triangle.merge", tint: .success))
        #expect(PullRequestAnnouncement.Glyph.mark(Headline.checksRunning.mark).activityGlyph
            == .symbol("circle.fill", tint: .warning, pulse: true))
    }

    /// Closed by someone else, with no row left and no headline of its own: a grey ring with a cross.
    @Test func closedHasAGreyCross() throws {
        let words = try #require(PullRequestDigest.announcement(for: [event(.closed, 4)], gap: false, showTitles: true))
        #expect(words.glyph == .symbol("xmark.circle", .secondary))
        #expect(words.trailingText == "Closed")
    }

    /// With titles off, a count stands where the title was, and the spoken label does not name it either.
    @Test func titlesOffShowACount() throws {
        let words = try #require(PullRequestDigest.announcement(for: [event(.checksFailed, 4)], gap: false, showTitles: false))
        #expect(words.leadingText == "1 pull request")
        #expect(words.trailingText == "Checks failed")
        #expect(!words.accessibilityLabel.contains("Tidy"))
    }

    /// Several fold into a count; what needs you leads, then the newest.
    @Test func severalFoldIntoOne() throws {
        let events = [
            event(.approved, 1, updated: 300), event(.checksFailed, 2, title: "Fix the login", updated: 10),
            event(.changesRequested, 3, title: "Add a cache", updated: 20), event(.firstSeen, 4),
        ]
        let words = try #require(PullRequestDigest.announcement(for: events, gap: false, showTitles: true))
        #expect(words.leadingText == "3 pull requests", "the mark-only event is not counted")
        #expect(words.trailingText == "Changes requested")
        #expect(words.pullRequestID == "PR_3")
        #expect(words.needsYou)

        let news = try #require(PullRequestDigest.announcement(for: [event(.approved, 1, updated: 10), event(.approved, 2, updated: 20)], gap: false, showTitles: true))
        #expect(news.pullRequestID == "PR_2", "the newest")
        #expect(!news.needsYou)
    }

    @Test func afterAGapOneSummary() throws {
        let words = try #require(PullRequestDigest.announcement(for: [event(.checksFailed, 1), event(.approved, 2)], gap: true, showTitles: true))
        #expect(words.leadingText == "2 pull requests")
        #expect(words.trailingText == "Updated")
        #expect(words.pullRequestID == nil)
        #expect(words.needsYou)
        let one = try #require(PullRequestDigest.announcement(for: [event(.approved, 2)], gap: true, showTitles: true))
        #expect(one.leadingText == "1 pull request" && one.trailingText == "Updated" && !one.needsYou)
    }

    @Test func marksAloneSayNothing() {
        let marks: [PullRequestEvent] = [event(.botComment, 1), event(.checksStarted, 2), event(.firstSeen, 3), event(.fellBehind, 4), event(.draftChanged, 5)]
        #expect(PullRequestDigest.announcement(for: marks, gap: false, showTitles: true) == nil)
        #expect(PullRequestDigest.announcement(for: marks, gap: true, showTitles: true) == nil)
        #expect(PullRequestDigest.announcement(for: [], gap: false, showTitles: true) == nil)
        #expect(PullRequestDigest.announcement(for: marks + [event(.comment, 6)], gap: false, showTitles: true)?.trailingText == "New comment")
    }
}
