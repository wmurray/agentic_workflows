import XCTest
@testable import TodoKit

final class ItemTextTests: XCTestCase {
    func testLinksAndCodeBecomeRunsAndTheEstimateAChip() {
        let parsed = ItemText("Review [PR #12](https://example.com/pr/12) on `ci/main` first (~15m)")
        XCTAssertEqual(parsed.runs, [
            .text("Review "), .link("PR #12", URL(string: "https://example.com/pr/12")!),
            .text(" on "), .code("ci/main"), .text(" first"),
        ])
        XCTAssertEqual(parsed.estimate, "15m")
    }

    func testOnlyHttpLinksAreLinksAndTheRestIsPlainWords() {
        let parsed = ItemText("Open [the notes](file:///etc/hosts) about <img src=x onerror=alert(1)> tags")
        XCTAssertEqual(parsed.runs, [.text("Open the notes about <img src=x onerror=alert(1)> tags")])
        XCTAssertNil(parsed.estimate)
    }

    func testLinkHostsNameEachSiteALinkGoesToOnce() {
        let parsed = ItemText("See [github.com/org/repo](https://evil.example/x), [docs](https://docs.example.com/a) and [more](https://evil.example/y)")
        XCTAssertEqual(parsed.linkHosts, ["evil.example", "docs.example.com"])
        XCTAssertEqual(ItemText("No links here (~5m)").linkHosts, [])
    }
}
