import Foundation

/// The list query's answer in the shape GitHub gave it on 2026-12-07, with every name, id, title and address made up.
/// Its first two nodes are as observed: a pull request whose only check run was cancelled (rolled up to `FAILURE`)
/// with changes requested, and one with checks passing waiting for review. The rest are shapes that were not seen in
/// the owner's data and follow GitHub's schema: a `null` node, an issue (`{}`), a To review node with a status context
/// failing, a bot's comment, an approval with no review decision, an address that is not https, and review requests
/// read with their reviewers by type and login (one to a person, one to a team, checked against the schema on 2026-12-07).
enum Recorded {
    static let list = #"""
    {
      "data": {
        "viewer": { "login": "you" },
        "rateLimit": { "cost": 2, "remaining": 4978, "resetAt": "2026-03-01T11:00:44Z" },
        "authored": {
          "issueCount": 31,
          "nodes": [
            {
              "id": "PR_kwAAAA001", "number": 7, "title": "Show delivery dates in the basket",
              "url": "https://github.com/acme/storefront/pull/7", "isDraft": false, "updatedAt": "2026-03-01T09:40:11Z",
              "author": { "login": "you" }, "repository": { "nameWithOwner": "acme/storefront" },
              "headRefOid": "aaaaaaa111", "reviewDecision": "CHANGES_REQUESTED", "mergeable": "MERGEABLE",
              "mergeStateStatus": "UNSTABLE", "reviewRequests": { "totalCount": 1 },
              "latestOpinionatedReviews": { "nodes": [ { "state": "CHANGES_REQUESTED", "author": { "login": "sam" } } ] },
              "commits": { "nodes": [ { "commit": { "statusCheckRollup": { "state": "FAILURE", "contexts": {
                "checkRunCountsByState": [
                  { "state": "ACTION_REQUIRED", "count": 0 }, { "state": "CANCELLED", "count": 1 },
                  { "state": "COMPLETED", "count": 0 }, { "state": "FAILURE", "count": 0 },
                  { "state": "IN_PROGRESS", "count": 0 }, { "state": "NEUTRAL", "count": 0 },
                  { "state": "PENDING", "count": 0 }, { "state": "QUEUED", "count": 0 },
                  { "state": "SKIPPED", "count": 0 }, { "state": "STALE", "count": 0 },
                  { "state": "STARTUP_FAILURE", "count": 0 }, { "state": "SUCCESS", "count": 0 },
                  { "state": "TIMED_OUT", "count": 0 }, { "state": "WAITING", "count": 0 }
                ],
                "statusContextCountsByState": [
                  { "state": "EXPECTED", "count": 0 }, { "state": "ERROR", "count": 0 }, { "state": "FAILURE", "count": 0 },
                  { "state": "PENDING", "count": 0 }, { "state": "SUCCESS", "count": 0 }
                ]
              } } } } ] },
              "timelineItems": { "nodes": [
                { "__typename": "PullRequestReview", "id": "PRR_kwAAAA01", "state": "CHANGES_REQUESTED",
                  "submittedAt": "2026-03-01T09:10:00Z", "author": { "__typename": "User", "login": "sam" } },
                { "__typename": "IssueComment", "id": "IC_kwAAAA02", "createdAt": "2026-03-01T09:30:00Z",
                  "author": { "__typename": "User", "login": "you" } }
              ] }
            },
            {
              "id": "PR_kwAAAA002", "number": 12, "title": "Cache product images at the edge",
              "url": "https://github.com/acme/storefront/pull/12", "isDraft": false, "updatedAt": "2026-03-01T09:55:00Z",
              "author": { "login": "you" }, "repository": { "nameWithOwner": "acme/storefront" },
              "headRefOid": "bbbbbbb222", "reviewDecision": "REVIEW_REQUIRED", "mergeable": "UNKNOWN",
              "mergeStateStatus": "BLOCKED", "reviewRequests": { "totalCount": 0 },
              "latestOpinionatedReviews": { "nodes": [] },
              "commits": { "nodes": [ { "commit": { "statusCheckRollup": { "state": "SUCCESS", "contexts": {
                "checkRunCountsByState": [ { "state": "SUCCESS", "count": 1 }, { "state": "FAILURE", "count": 0 } ],
                "statusContextCountsByState": [ { "state": "SUCCESS", "count": 0 } ]
              } } } } ] },
              "timelineItems": { "nodes": [] }
            },
            null,
            {}
          ]
        },
        "toReview": {
          "issueCount": 1,
          "nodes": [
            {
              "id": "PR_kwAAAA003", "number": 40, "title": "Retry failed webhooks with backoff",
              "url": "http://github.com/acme/api/pull/40", "isDraft": true, "updatedAt": "2026-03-01T08:00:00.123Z",
              "author": { "login": "alex" }, "repository": { "nameWithOwner": "acme/api" },
              "headRefOid": "ccccccc333", "reviewDecision": null, "mergeable": "CONFLICTING",
              "mergeStateStatus": "BEHIND", "reviewRequests": { "totalCount": 2, "nodes": [
                { "requestedReviewer": { "__typename": "User", "login": "kim" } },
                { "requestedReviewer": { "__typename": "Team" } }
              ] },
              "latestOpinionatedReviews": { "nodes": [ { "state": "COMMENTED", "author": { "login": "kim" } },
                                                       { "state": "APPROVED", "author": { "login": "kim" } } ] },
              "commits": { "nodes": [ { "commit": { "statusCheckRollup": { "state": "ERROR", "contexts": {
                "checkRunCountsByState": [],
                "statusContextCountsByState": [ { "state": "ERROR", "count": 1 }, { "state": "SUCCESS", "count": 2 } ]
              } } } } ] },
              "timelineItems": { "nodes": [
                { "__typename": "IssueComment", "id": "IC_kwAAAA04", "createdAt": "2026-03-01T07:59:00Z",
                  "author": { "__typename": "Bot", "login": "deploy-preview" } },
                { "__typename": "PullRequestReview", "id": "PRR_kwAAAA05", "state": "PENDING", "submittedAt": null,
                  "author": { "__typename": "User", "login": "you" } }
              ] }
            }
          ]
        }
      }
    }
    """#

    /// The lookup's answer as observed: one merged, one closed by someone, one still open, and an id GitHub no
    /// longer resolves (`null`). `mergedAt` was added after, following the schema.
    static let lookup = #"""
    {"data":{"nodes":[
      {"id":"PR_kwAAAA009","state":"MERGED","mergedAt":"2026-03-01T09:30:00Z","mergedBy":{"login":"you"},"timelineItems":{"nodes":[{"actor":{"login":"you"}}]}},
      {"id":"PR_kwAAAA008","state":"CLOSED","mergedBy":null,"timelineItems":{"nodes":[{"actor":{"login":"sam"}}]}},
      {"id":"PR_kwAAAA007","state":"OPEN","mergedBy":null,"timelineItems":{"nodes":[]}},
      null
    ]}}
    """#

    /// Changes requested and then re-requested, in the shape GitHub gave it on 2026-12-07 for three pull requests of
    /// the owner's, with every name, id, title and commit made up: the reviewer who asked for changes is back among
    /// the review requests, and the head has moved on from the commit the review was given on.
    static let reRequested = #"""
    {"data":{"viewer":{"login":"you"},"authored":{"issueCount":1,"nodes":[
      {"id":"PR_kwAAAA010","number":5,"title":"Show the week in the calendar","url":"https://github.com/acme/notch/pull/5",
       "isDraft":false,"updatedAt":"2026-03-01T18:25:40Z","author":{"login":"you"},"repository":{"nameWithOwner":"acme/notch"},
       "headRefOid":"4970aaaa","reviewDecision":"CHANGES_REQUESTED","mergeable":"MERGEABLE","mergeStateStatus":"BLOCKED",
       "reviewRequests":{"totalCount":1,"nodes":[{"requestedReviewer":{"__typename":"User","login":"Sam"}}]},
       "latestOpinionatedReviews":{"nodes":[{"state":"CHANGES_REQUESTED","author":{"login":"sam"},"commit":{"oid":"6a9fbbbb"}}]},
       "commits":{"nodes":[{"commit":{"statusCheckRollup":null}}]},"timelineItems":{"nodes":[]}}
    ]}}}
    """#

    /// A field the schema lacks: `errors` and no `data`, as gh prints it with exit status 1.
    static let errorsOnly = #"""
    {"errors":[{"path":["query","viewer","loginx"],"extensions":{"code":"undefinedField"},"message":"Field 'loginx' doesn't exist on type 'User'"}]}
    """#
}

/// One invented pull request, written the way the list query's answer writes it.
struct PRJSON {
    var number: Int
    var title = "Tidy the build script"
    var head = "c0ffee"
    var reviewDecision: String? = "REVIEW_REQUIRED"
    var mergeable = "MERGEABLE"
    /// GitHub's `mergeStateStatus`: `CLEAN` unless a test says, as for a base with no rules.
    var mergeState = "CLEAN"
    var rollup: String? = "SUCCESS"
    /// Check run counts by state; `SUCCESS: 1` by default.
    var runs: [String: Int] = ["SUCCESS": 1]
    var updated = "2026-03-01T09:00:00Z"
    /// Timeline items: (id, author, minutes past 09:00, bot).
    var comments: [(String, String, Int, Bool)] = []
    /// Latest opinionated reviews: (author, state, the commit it was given on).
    var reviews: [(String, String, String?)] = []
    /// Review requests: a login for a person, `nil` for a team.
    var requested: [String?] = []
    /// Reviews in the timeline, after the comments: (author, state).
    var timelineReviews: [(String, String)] = []
    /// The timeline's `filteredCount`; `nil` leaves it out, as an answer from before it was asked.
    var filteredCount: Int?
    var isDraft = false
    /// Who opened it: you by default; someone else's for To review.
    var author = "you"
    /// The host in its `url`: anything but github.com leaves the pull request without one to open.
    var host = "github.com"
    /// The head commit's `committedDate`; `nil` leaves it out, as an answer from before it was asked.
    var committed: String?

    var id: String { "PR_\(number)" }

    var json: String {
        let rollupJSON: String
        if let rollup {
            let counts = runs.map { #"{"state":"\#($0.key)","count":\#($0.value)}"# }.joined(separator: ",")
            rollupJSON = #"{"state":"\#(rollup)","contexts":{"checkRunCountsByState":[\#(counts)],"statusContextCountsByState":[]}}"#
        } else {
            rollupJSON = "null"
        }
        let items = comments.map { id, login, minute, bot in
            #"{"__typename":"IssueComment","id":"\#(id)","createdAt":"2026-03-01T09:\#(String(format: "%02d", minute)):00Z","author":{"__typename":"\#(bot ? "Bot" : "User")","login":"\#(login)"}}"#
        } + timelineReviews.enumerated().map { index, review in
            #"{"__typename":"PullRequestReview","id":"PRR_\#(index)","state":"\#(review.1)","submittedAt":"2026-03-01T09:50:00Z","author":{"__typename":"User","login":"\#(review.0)"}}"#
        }
        let timeline = filteredCount.map { #"{"filteredCount":\#($0),"nodes":[\#(items.joined(separator: ","))]}"# }
            ?? #"{"nodes":[\#(items.joined(separator: ","))]}"#
        let decision = reviewDecision.map { #""\#($0)""# } ?? "null"
        let opinions = reviews.map { login, state, commit in
            let oid = commit.map { #"{"oid":"\#($0)"}"# } ?? "null"
            return #"{"state":"\#(state)","author":{"login":"\#(login)"},"commit":\#(oid)}"#
        }.joined(separator: ",")
        let requests = requested.map { login in
            login.map { #"{"requestedReviewer":{"__typename":"User","login":"\#($0)"}}"# } ?? #"{"requestedReviewer":{"__typename":"Team"}}"#
        }.joined(separator: ",")
        return #"""
        {"id":"\#(id)","number":\#(number),"title":"\#(title)","url":"https://\#(host)/acme/widget/pull/\#(number)",\#
        "isDraft":\#(isDraft),"updatedAt":"\#(updated)","author":{"login":"\#(author)"},"repository":{"nameWithOwner":"acme/widget"},\#
        "headRefOid":"\#(head)","reviewDecision":\#(decision),"mergeable":"\#(mergeable)","mergeStateStatus":"\#(mergeState)",\#
        "reviewRequests":{"totalCount":\#(requested.count),"nodes":[\#(requests)]},"latestOpinionatedReviews":{"nodes":[\#(opinions)]},\#
        "commits":{"nodes":[{"commit":{\#(committed.map { #""committedDate":"\#($0)","# } ?? "")"statusCheckRollup":\#(rollupJSON)}}]},\#
        "timelineItems":\#(timeline)}
        """#
    }
}

enum GraphQL {
    /// The list query's answer; a `nil` list is one that was not asked for.
    /// - Parameter merged: yours merged in the last day, by number and `mergedAt`, as the merged search answers;
    ///   asked, as in the app, whenever yours is.
    static func list(
        viewer: String, authored: [PRJSON]?, toReview: [PRJSON]?, merged: [(number: Int, at: String)] = [],
        remaining: Int = 4900, resetAt: String = "2026-03-01T11:00:00Z"
    ) -> String {
        func search(_ name: String, _ prs: [PRJSON]?) -> String? {
            prs.map { #""\#(name)":{"issueCount":\#($0.count),"nodes":[\#($0.map(\.json).joined(separator: ","))]}"# }
        }
        let mergedNodes = merged.map { number, at in
            #"{"id":"PR_\#(number)","number":\#(number),"title":"Merged \#(number)","url":"https://github.com/acme/widget/pull/\#(number)","isDraft":false,"updatedAt":"\#(at)","mergedAt":"\#(at)","author":{"login":"you"},"repository":{"nameWithOwner":"acme/widget"}}"#
        }
        let parts = [
            #""viewer":{"login":"\#(viewer)"}"#,
            #""rateLimit":{"cost":2,"remaining":\#(remaining),"resetAt":"\#(resetAt)"}"#,
            search("authored", authored), search("toReview", toReview),
            authored == nil ? nil : #""merged":{"nodes":[\#(mergedNodes.joined(separator: ","))]}"#,
        ].compactMap { $0 }
        return #"{"data":{\#(parts.joined(separator: ","))}}"#
    }

    /// The list's answer with GitHub's `errors` beside it: one `FORBIDDEN` error per organisation that restricts OAuth
    /// apps, in GitHub's documented words, as the search leaves each such pull request out. Constructed from the
    /// documentation, not recorded: no organisation here restricts gh.
    static func restricted(_ organizations: [String], viewer: String = "you", authored: [PRJSON]? = []) -> String {
        let errors = organizations.enumerated().map { index, org in
            #"{"type":"FORBIDDEN","path":["authored","nodes",\#(index)],"extensions":{"saml_failure":false},"locations":[{"line":3,"column":5}],"#
                + #""message":"Although you appear to have the correct authorization credentials, the `\#(org)` organization has enabled OAuth App access restrictions, meaning that data access to third-parties is limited. For more information on these restrictions, including how to approve this app, visit https://docs.github.com/articles/restricting-access-to-your-organization-s-data/"}"#
        }
        let list = Self.list(viewer: viewer, authored: authored, toReview: [])
        return String(list.dropLast()) + #","errors":[\#(errors.joined(separator: ","))]}"#
    }

    /// The lookup's answer: each id with its state, merged or closed by `by`; a merge at `mergedAt` when given.
    static func lookup(_ entries: [(id: String, state: String, by: String?)], mergedAt: String? = nil) -> String {
        let nodes = entries.map { entry in
            let by = entry.by.map { #"{"login":"\#($0)"}"# } ?? "null"
            let merged = entry.state == "MERGED" ? by : "null"
            let closed = entry.state == "CLOSED" ? #"[{"actor":\#(by)}]"# : "[]"
            let at = entry.state == "MERGED" ? mergedAt.map { #""\#($0)""# } ?? "null" : "null"
            return #"{"id":"\#(entry.id)","state":"\#(entry.state)","mergedAt":\#(at),"mergedBy":\#(merged),"timelineItems":{"nodes":\#(closed)}}"#
        }
        return #"{"data":{"nodes":[\#(nodes.joined(separator: ","))]}}"#
    }
}
