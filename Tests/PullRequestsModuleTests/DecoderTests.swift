import Foundation
import NotchCore
import Testing
@testable import PullRequestsModule

/// Reading gh's answers, and what gh's exit status and output mean.
@Suite struct DecoderTests {
    @Test func readsTheRecordedAnswer() throws {
        let snapshot = try PullRequestDecoder.snapshot(Data(Recorded.list.utf8))
        #expect(snapshot.viewer == "you")
        #expect(snapshot.rateLimit?.remaining == 4978)
        #expect(snapshot.rateLimit?.resetAt == Date(timeIntervalSince1970: 1_772_362_844))

        let authored = try #require(snapshot.authored)
        // The null node and the issue are left out; the count is GitHub's.
        #expect(authored.pullRequests.map(\.number) == [7, 12])
        #expect(authored.total == 31)
        let cancelled = authored.pullRequests[0]
        #expect(cancelled.id == "PR_kwAAAA001")
        #expect(cancelled.title == "Show delivery dates in the basket")
        #expect(cancelled.url == URL(string: "https://github.com/acme/storefront/pull/7"))
        #expect(cancelled.repository == "acme/storefront")
        #expect(cancelled.reference == "acme/storefront #7")
        #expect(cancelled.headCommit == "aaaaaaa111")
        #expect(cancelled.checks == .cancelled)
        // A change request whose commit was not read, and requests whose reviewers were not: GitHub's word stands.
        #expect(cancelled.review == .changesRequested)
        #expect(cancelled.mergeable == .mergeable)
        #expect(cancelled.pendingReviewRequests == 1)
        #expect(cancelled.comments.map(\.id) == ["PRR_kwAAAA01", "IC_kwAAAA02"])
        #expect(cancelled.comments.map(\.isVerdict) == [true, false], "a review asking for changes is a verdict, a comment is not")
        #expect(cancelled.comments.map(\.isReview) == [true, false])
        #expect(cancelled.comments.map(\.author) == ["sam", "you"])
        #expect(PullRequestStatus.headline(cancelled, in: .authored) == .changesRequested)

        let passing = authored.pullRequests[1]
        #expect(passing.checks == .passed)
        #expect(passing.mergeable == .unknown)
        #expect(passing.review == .required)
        #expect(passing.comments.isEmpty)
    }

    /// The shapes not seen in the owner's data.
    /// An organisation restricting OAuth apps leaves its pull requests out and names itself in `errors`; the rest is
    /// read as usual, and other errors name nobody.
    @Test func namesTheOrganisationsThatRestrictOAuthApps() throws {
        let snapshot = try PullRequestDecoder.snapshot(Data(GraphQL.restricted(["globex", "acme", "acme"], authored: [PRJSON(number: 1)]).utf8))
        #expect(snapshot.restrictedOrganizations == ["acme", "globex"])
        #expect(snapshot.authored?.pullRequests.map(\.number) == [1])

        let saml = #"{"data":{"viewer":{"login":"you"}},"errors":[{"type":"FORBIDDEN","message":"Resource protected by organization SAML enforcement. You must grant your OAuth token access to this organization."}]}"#
        #expect(try PullRequestDecoder.snapshot(Data(saml.utf8)).restrictedOrganizations.isEmpty)
        let otherType = #"{"data":{"viewer":{"login":"you"}},"errors":[{"type":"NOT_FOUND","message":"the `acme` organization has enabled OAuth App access restrictions"}]}"#
        #expect(try PullRequestDecoder.snapshot(Data(otherType.utf8)).restrictedOrganizations.isEmpty)
        #expect(try PullRequestDecoder.snapshot(Data(Recorded.list.utf8)).restrictedOrganizations.isEmpty)
    }

    @Test func readsTheUnobservedShapes() throws {
        let snapshot = try PullRequestDecoder.snapshot(Data(Recorded.list.utf8))
        let pr = try #require(snapshot.toReview?.pullRequests.first)
        #expect(pr.url == nil, "only https addresses are kept")
        #expect(pr.isDraft)
        #expect(pr.checks == .failed, "a status context in error is a failure")
        #expect(pr.review == .approved, "no decision: the approval speaks")
        #expect(pr.mergeable == .conflicting)
        #expect(pr.isBehind)
        #expect(pr.pendingReviewRequests == 2)
        #expect(pr.isTeamReviewRequest, "requested from kim and a team, not from you")
        #expect(pr.author == "alex")
        #expect(abs(pr.updatedAt.timeIntervalSince1970 - 1_772_352_000.123) < 0.001, "fractional seconds")
        // The bot's comment is kept and marked; a review still being written is not a comment yet.
        #expect(pr.comments == [PullRequestComment(id: "IC_kwAAAA04", at: Date(timeIntervalSince1970: 1_772_351_940), author: "deploy-preview", isBot: true)])
    }

    /// A reviewer still asked who wrote a plain comment since the last commit: "Feedback", not "Review requested".
    @Test func aReviewInACommentIsReadAsFeedback() throws {
        func headline(committed: String?) throws -> Headline {
            var pr = PRJSON(number: 2518)
            pr.requested = ["drgsh"]; pr.comments = [("C1", "drgsh", 45, false)]; pr.committed = committed
            let read = try #require(try PullRequestDecoder.snapshot(Data(GraphQL.list(viewer: "you", authored: [pr], toReview: []).utf8)).authored?.pullRequests.first)
            return PullRequestStatus.headline(read, in: .authored)
        }
        #expect(try headline(committed: "2026-03-01T09:30:00Z") == .feedback)
        #expect(try headline(committed: "2026-03-01T10:27:00Z") == .waitingForReview, "a commit since: waiting again")
        #expect(try headline(committed: nil) == .feedback)
    }

    /// As observed: the reviewer who asked for changes was asked again, so the row waits on them. Logins compare
    /// without case.
    @Test func aReRequestedReviewerIsWaitedOn() throws {
        let pr = try #require(try PullRequestDecoder.snapshot(Data(Recorded.reRequested.utf8)).authored?.pullRequests.first)
        #expect(pr.review == .reReviewRequested)
        #expect(PullRequestStatus.headline(pr, in: .authored) == .waitingForReReview)
    }

    /// What the author did about changes requested, read from the reviews, the requests and the head commit.
    @Test func changesRequestedAreReadForWhatCameAfter() throws {
        func review(_ pr: PRJSON) throws -> ReviewState {
            let answer = GraphQL.list(viewer: "you", authored: [pr], toReview: nil)
            return try #require(try PullRequestDecoder.snapshot(Data(answer.utf8)).authored?.pullRequests.first).review
        }
        let asked = PRJSON(number: 1, head: "new", reviewDecision: "CHANGES_REQUESTED", reviews: [("sam", "CHANGES_REQUESTED", "old")])
        var reRequested = asked
        reRequested.requested = ["sam"]
        #expect(try review(reRequested) == .reReviewRequested, "re-requested: waiting")
        #expect(try review(asked) == .changesPushed, "pushed, not re-requested: re-request")
        var untouched = asked
        untouched.head = "old"
        #expect(try review(untouched) == .changesRequested, "neither")
        var unknownCommit = asked
        unknownCommit.reviews = [("sam", "CHANGES_REQUESTED", nil)]
        #expect(try review(unknownCommit) == .changesRequested, "the review's commit unread: nothing is assumed pushed")

        var two = asked
        two.reviews = [("sam", "CHANGES_REQUESTED", "old"), ("kim", "CHANGES_REQUESTED", "old"), ("lee", "APPROVED", "old")]
        two.requested = ["sam", nil]
        #expect(try review(two) == .changesPushed, "two asked for changes, only one asked again, a team besides")
        two.requested = ["sam", "kim"]
        #expect(try review(two) == .reReviewRequested, "both asked again; the approval is not waited on")
        two.head = "old"
        two.requested = ["sam"]
        #expect(try review(two) == .changesRequested, "one asked again, nothing pushed")
        var anotherRound = asked
        anotherRound.reviews = [("sam", "CHANGES_REQUESTED", "old"), ("kim", "CHANGES_REQUESTED", "new")]
        #expect(try review(anotherRound) == .changesRequested, "a change request on the head itself: nothing pushed since")

        // A decision of changes requested with no change request among the reviews read: as GitHub says.
        #expect(try review(PRJSON(number: 1, head: "new", reviewDecision: "CHANGES_REQUESTED", requested: ["sam"])) == .changesRequested)
        // Only changes requested are read so: a review requested again after an approval is still waiting for review.
        #expect(try review(PRJSON(number: 1, reviewDecision: "REVIEW_REQUIRED", reviews: [("sam", "COMMENTED", "old")], requested: ["sam"])) == .required)
    }

    /// One reviewer approved while another is still asked: "1 of 2 approved", in place of "Review requested". A team's
    /// request counts as one; an approver asked again counts as waiting; once all approved, it is ready to merge.
    @Test func readsHowManyApproved() throws {
        func read(_ pr: PRJSON) throws -> PullRequest {
            let answer = GraphQL.list(viewer: "you", authored: [pr], toReview: nil)
            return try #require(try PullRequestDecoder.snapshot(Data(answer.utf8)).authored?.pullRequests.first)
        }
        func label(_ pr: PullRequest) -> String { PullRequestStatus.label(PullRequestStatus.headline(pr, in: .authored), for: pr) }

        let half = try read(PRJSON(number: 1, reviewDecision: "REVIEW_REQUIRED", reviews: [("sam", "APPROVED", "c0ffee")], requested: ["kim"]))
        #expect(label(half) == "1 of 2 approved")
        let team = try read(PRJSON(number: 2, reviewDecision: "REVIEW_REQUIRED", reviews: [("sam", "APPROVED", "c0ffee"), ("lee", "APPROVED", "c0ffee")], requested: [nil]))
        #expect(label(team) == "2 of 3 approved", "a team's request counts as one")
        let again = try read(PRJSON(number: 3, reviewDecision: "REVIEW_REQUIRED", reviews: [("sam", "APPROVED", "old"), ("lee", "APPROVED", "c0ffee")], requested: ["sam", "kim"]))
        #expect(label(again) == "1 of 3 approved", "sam, asked again, is waited on")
        let none = try read(PRJSON(number: 4, reviewDecision: "REVIEW_REQUIRED", requested: ["kim", "sam"]))
        #expect(label(none) == "Review requested", "no approval yet: nothing to count")
        let all = try read(PRJSON(number: 5, reviewDecision: "APPROVED", reviews: [("sam", "APPROVED", "c0ffee"), ("kim", "APPROVED", "c0ffee")]))
        #expect(label(all) == "Ready to merge")
    }

    /// That a review was asked for, never of whom by name; and whether anyone but you reviewed, known only from a
    /// timeline read whole.
    @Test func readsThatAReviewIsAskedAndWhetherAnyoneReviewed() throws {
        func read(_ pr: PRJSON) throws -> PullRequest {
            let answer = GraphQL.list(viewer: "you", authored: [pr], toReview: nil)
            return try #require(try PullRequestDecoder.snapshot(Data(answer.utf8)).authored?.pullRequests.first)
        }
        let requested = try read(PRJSON(number: 1, reviewDecision: nil, requested: ["emil", "kim", nil], filteredCount: 0))
        #expect(requested.pendingReviewRequests == 3)
        #expect(requested.isUnreviewed, "no review yet: the request is what the row says")
        #expect(PullRequestStatus.headline(requested, in: .authored) == .waitingForReview)
        #expect(PullRequestStatus.label(.waitingForReview, for: requested) == "Review requested")
        #expect(!PullRequestsCLI.listQuery.contains("name }"), "no reviewer's name is asked for")

        let none = try read(PRJSON(number: 2, comments: [("IC_1", "sam", 5, false)], filteredCount: 1))
        #expect(none.isUnreviewed, "a comment is not a review")
        #expect(none.pendingReviewRequests == 0)
        #expect(PullRequestStatus.headline(none, in: .authored) == .noReviewer, "a review is required, and no one asked")
        let optional = try read(PRJSON(number: 9, reviewDecision: nil, filteredCount: 0))
        #expect(optional.isUnreviewed)
        #expect(PullRequestStatus.headline(optional, in: .authored) == .readyToMerge, "no review rule: no review to ask for")

        let commented = try read(PRJSON(number: 3, reviewDecision: nil, timelineReviews: [("sam", "COMMENTED")], filteredCount: 1))
        #expect(!commented.isUnreviewed, "a review that only commented, its request gone with it")
        #expect(PullRequestStatus.headline(commented, in: .authored) == .readyToMerge)
        let approved = try read(PRJSON(number: 4, reviewDecision: "APPROVED", reviews: [("sam", "APPROVED", "c0ffee")], filteredCount: 0))
        #expect(!approved.isUnreviewed)
        #expect(PullRequestStatus.headline(approved, in: .authored) == .readyToMerge)
        let yours = try read(PRJSON(number: 5, reviewDecision: nil, timelineReviews: [("you", "COMMENTED"), ("sam", "PENDING")], filteredCount: 2))
        #expect(yours.isUnreviewed, "your own replies and a review still being written are no one's review")

        #expect(!(try read(PRJSON(number: 6, reviewDecision: nil, filteredCount: 12))).isUnreviewed, "cut at its last 10: cannot tell")
        #expect(!(try read(PRJSON(number: 7, reviewDecision: nil))).isUnreviewed, "no count: cannot tell")

        var draft = PRJSON(number: 8, reviewDecision: nil, filteredCount: 0)
        draft.isDraft = true
        let drafted = try read(draft)
        #expect(drafted.isUnreviewed)
        #expect(PullRequestStatus.headline(drafted, in: .authored) == .draft, "a draft is not nagged")
    }

    /// `mergeStateStatus` tells a blocked merge and a branch behind its base.
    /// A dismissed review was a verdict, so it never reads as "New comment"; every review, commented-only included,
    /// is a review, which a plain comment is not.
    @Test func readsWhichItemsAreReviews() throws {
        let pr = PRJSON(number: 1, comments: [("IC_1", "kim", 5, false)], timelineReviews: [("sam", "DISMISSED"), ("kim", "COMMENTED")])
        let answer = GraphQL.list(viewer: "you", authored: [pr], toReview: nil)
        let read = try #require(try PullRequestDecoder.snapshot(Data(answer.utf8)).authored?.pullRequests.first)
        #expect(read.comments.map(\.id) == ["IC_1", "PRR_0", "PRR_1"])
        #expect(read.comments.map(\.isVerdict) == [false, true, false])
        #expect(read.comments.map(\.isReview) == [false, true, true])

        var tracker = PullRequestTracker()
        _ = tracker.observe(snapshot(authored: [makePR(1)], toReview: []), left: [])
        let dismissed = PRJSON(number: 1, timelineReviews: [("sam", "DISMISSED")])
        let next = try PullRequestDecoder.snapshot(Data(GraphQL.list(viewer: "you", authored: [dismissed], toReview: nil).utf8))
        #expect(!tracker.observe(next, left: []).contains { $0.kind == .comment }, "not a new comment")
        #expect(tracker.unreadComments.isEmpty)
    }

    @Test func readsWhetherTheMergeIsBlocked() throws {
        func read(_ state: String) throws -> PullRequest {
            var pr = PRJSON(number: 1, reviewDecision: "APPROVED")
            pr.mergeState = state
            let answer = GraphQL.list(viewer: "you", authored: [pr], toReview: nil)
            return try #require(try PullRequestDecoder.snapshot(Data(answer.utf8)).authored?.pullRequests.first)
        }
        let blocked = try read("BLOCKED"), behind = try read("BEHIND"), clean = try read("CLEAN")
        #expect(blocked.isBlocked && !blocked.isBehind)
        #expect(behind.isBehind && !behind.isBlocked)
        #expect(!clean.isBlocked && !clean.isBehind)
        #expect(PullRequestStatus.headline(blocked, in: .authored) == .mergeBlocked)
    }

    @Test func missingFieldsMakeAQuieterRow() throws {
        let json = #"{"data":{"viewer":{"login":"you"},"authored":{"nodes":[{"id":"PR_1","number":3}]}}}"#
        let snapshot = try PullRequestDecoder.snapshot(Data(json.utf8))
        let pr = try #require(snapshot.authored?.pullRequests.first)
        #expect(pr.title == "" && pr.url == nil && pr.checks == ChecksState.none && pr.review == ReviewState.none)
        #expect(pr.mergeable == .unknown)
        #expect(pr.pendingReviewRequests == 0 && !pr.isUnreviewed, "nothing read: no request, no nag")
        #expect(snapshot.authored?.total == 1)
        #expect(snapshot.toReview == nil, "a list not asked for")
        #expect(snapshot.rateLimit == nil)
    }

    @Test func anAnswerWithoutDataIsUnreadable() {
        #expect(throws: PullRequestDecoder.Failure.self) { try PullRequestDecoder.snapshot(Data(Recorded.errorsOnly.utf8)) }
        #expect(throws: PullRequestDecoder.Failure.self) { try PullRequestDecoder.snapshot(Data("not json".utf8)) }
        #expect(throws: PullRequestDecoder.Failure.self) { try PullRequestDecoder.snapshot(Data(#"{"data":{"viewer":null}}"#.utf8)) }
        #expect(PullRequestDecoder.firstError(Data(Recorded.errorsOnly.utf8)) == "Field 'loginx' doesn't exist on type 'User'")
    }

    /// Team only when every request was read, one is to a team, and none names you; anything less sure is yours.
    @Test func aReviewRequestIsToYouOrOnlyToYourTeam() throws {
        func teamOnly(_ json: String, viewer: String = "you") throws -> Bool {
            let requests = try JSONDecoder().decode(PullRequestDecoder.ReviewRequests.self, from: Data(json.utf8))
            return PullRequestDecoder.isTeamRequestOnly(requests, viewer: viewer)
        }
        let team = #"{"requestedReviewer":{"__typename":"Team"}}"#
        let you = #"{"requestedReviewer":{"__typename":"User","login":"You"}}"#
        let sam = #"{"requestedReviewer":{"__typename":"User","login":"sam"}}"#
        #expect(try teamOnly(#"{"totalCount":1,"nodes":[\#(team)]}"#), "a team alone")
        #expect(try teamOnly(#"{"totalCount":2,"nodes":[\#(sam),\#(team)]}"#), "a team and someone else")
        #expect(try teamOnly(#"{"totalCount":1,"nodes":[{"requestedReviewer":{"__typename":"EnterpriseTeam"}}]}"#))
        #expect(try !teamOnly(#"{"totalCount":1,"nodes":[\#(you)]}"#), "you by name, whatever the case")
        #expect(try !teamOnly(#"{"totalCount":2,"nodes":[\#(team),\#(you)]}"#), "you and your team: yours")
        #expect(try !teamOnly(#"{"totalCount":11,"nodes":[\#(team)]}"#), "cut at its first page: you may be further on")
        #expect(try !teamOnly(#"{"totalCount":1,"nodes":[{"requestedReviewer":null}]}"#), "a reviewer hidden from you")
        #expect(try !teamOnly(#"{"totalCount":1}"#), "no reviewers asked for")
        #expect(try !teamOnly(#"{"totalCount":1,"nodes":[\#(sam)]}"#), "no team at all: the search found you another way")
        #expect(!PullRequestDecoder.isTeamRequestOnly(nil, viewer: "you"))
    }

    @Test func readsTheLookup() throws {
        let left = try PullRequestDecoder.leftPullRequests(Data(Recorded.lookup.utf8))
        #expect(left == [
            LeftPullRequest(id: "PR_kwAAAA009", outcome: .merged(by: "you"), mergedAt: Date(timeIntervalSince1970: 1_772_357_400)),
            LeftPullRequest(id: "PR_kwAAAA008", outcome: .closed(by: "sam")),
            LeftPullRequest(id: "PR_kwAAAA007", outcome: .open),
        ])
    }

    @Test func onlyGitHubAddressesOverHttps() {
        #expect(PullRequestDecoder.webURL("https://github.com/acme/widget/pull/1") != nil)
        #expect(PullRequestDecoder.webURL("http://github.com/acme/widget/pull/1") == nil)
        #expect(PullRequestDecoder.webURL("https://example.com/acme/widget/pull/1") == nil)
        #expect(PullRequestDecoder.webURL("file:///etc/hosts") == nil)
        #expect(PullRequestDecoder.webURL("javascript:alert(1)") == nil)
    }
}

@Suite struct CLITests {
    /// Every argument is a constant; a list that is off is not asked for.
    @Test func theListArgumentsAreConstants() {
        let since = Date(timeIntervalSince1970: 1_772_359_200)  // 2026-03-01T10:00:00Z
        let arguments = PullRequestsCLI.listArguments(authored: true, toReview: false, mergedSince: since)
        #expect(arguments.prefix(4) == ["api", "graphql", "--hostname", "github.com"])
        #expect(arguments.contains("authored=is:pr is:open author:@me archived:false sort:updated-desc"))
        #expect(arguments.contains("toReview=is:pr is:open review-requested:@me archived:false sort:updated-desc"))
        #expect(arguments.suffix(4) == ["-F", "withAuthored=true", "-F", "withToReview=false"])
        #expect(arguments.contains("merged=is:pr author:@me is:merged merged:>=2026-03-01T10:00:00Z"), "the date, never other text")
        #expect(arguments.contains("query=\(PullRequestsCLI.listQuery)"))
        #expect(PullRequestsCLI.listArguments(authored: false, toReview: true, mergedSince: since).suffix(3) == ["withAuthored=false", "-F", "withToReview=true"])
    }

    /// Node ids are the one thing from GitHub that becomes an argument: checked, and after `ids[]=`.
    @Test func theLookupTakesOnlyNodeIDs() {
        #expect(PullRequestsCLI.lookupArguments(ids: ["PR_kwDOA-b_c="])?.suffix(2) == ["-f", "ids[]=PR_kwDOA-b_c="])
        #expect(PullRequestsCLI.lookupArguments(ids: ["PR_1", "PR_2"])?.filter { $0.hasPrefix("ids[]=") } == ["ids[]=PR_1", "ids[]=PR_2"])
        #expect(PullRequestsCLI.lookupArguments(ids: []) == nil)
        #expect(PullRequestsCLI.lookupArguments(ids: ["PR_1", "--hostname=evil.example"]) == nil)
        #expect(PullRequestsCLI.lookupArguments(ids: ["@/etc/passwd"]) == nil)
        #expect(PullRequestsCLI.lookupArguments(ids: ["PR 1"]) == nil)
        #expect(PullRequestsCLI.lookupArguments(ids: [String(repeating: "a", count: 101)]) == nil)
    }

    @Test func interpretsEachAnswer() {
        func result(_ status: Int32, _ out: String = "", _ err: String = "", timedOut: Bool = false) -> Result<Data, FetchProblem> {
            PullRequestsCLI.interpret(CommandResult(status: status, stdout: Data(out.utf8), stderr: Data(err.utf8), timedOut: timedOut))
        }
        let data = #"{"data":{"viewer":{"login":"you"}}}"#
        #expect(result(0, data) == .success(Data(data.utf8)))
        #expect(result(0, data, timedOut: true) == .failure(.timedOut))
        #expect(result(4, "", "To get started with GitHub CLI, please run:  gh auth login") == .failure(.signedOut))
        // As observed with a refused token.
        #expect(result(1, #"{"message":"Bad credentials","status":"401"}"#, "gh: Bad credentials (HTTP 401)") == .failure(.signedOut))
        // As observed for a field the schema lacks.
        #expect(result(1, Recorded.errorsOnly, "gh: Field 'loginx' doesn't exist on type 'User'") == .failure(.failed))
        // Not observed: data and errors together, as single sign-on gives. The data is used.
        let both = #"{"data":{"viewer":{"login":"you"}},"errors":[{"message":"Resource protected by organization SAML enforcement."}]}"#
        #expect(result(1, both, "gh: Resource protected by organization SAML enforcement.") == .success(Data(both.utf8)))
        #expect(result(0, "not json") == .failure(.unreadable))
        #expect(result(0, #"{"data":null}"#) == .failure(.unreadable))
        #expect(result(-1, "", "launch failed") == .failure(.failed))
        #expect(result(2, data) == .failure(.failed))
    }
}
