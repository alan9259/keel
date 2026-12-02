import XCTest
@testable import Keel

/// "Tell your friends" shares a fixed note plus the app link. The content is pure,
/// so it is checked here rather than only through the share sheet.
final class ShareInviteTests: XCTestCase {

    func testMessageIsWarmAndFollowsHouseStyle() {
        XCTAssertFalse(ShareInvite.message.isEmpty)
        XCTAssertTrue(ShareInvite.message.contains("Keel"))
        // House style: no em or en dashes in user-facing copy.
        XCTAssertFalse(ShareInvite.message.contains("\u{2014}"))
        XCTAssertFalse(ShareInvite.message.contains("\u{2013}"))
    }

    func testLinkIsAnAppStoreHTTPSURL() {
        XCTAssertEqual(ShareInvite.appStoreURL.scheme, "https")
        XCTAssertEqual(ShareInvite.appStoreURL.host, "apps.apple.com")
    }

    /// Regression: the 1.0 code shared the placeholder `id000000000`, a dead link.
    func testLinkIsKeelsRealListing() {
        XCTAssertEqual(ShareInvite.appStoreURL.lastPathComponent, "id6813055804")
        XCTAssertFalse(ShareInvite.appStoreURL.absoluteString.contains("000000000"))
    }

    /// Without a storefront the link 404s in a desktop browser, so one must be there.
    func testLinkNamesAStorefront() {
        XCTAssertEqual(ShareInvite.appStoreURL.pathComponents.dropFirst().first, "au")
    }

    func testActivityItemsCarryTheNoteThenTheLink() {
        let items = ShareInvite.activityItems
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first as? String, ShareInvite.message)
        XCTAssertEqual(items.last as? URL, ShareInvite.appStoreURL)
    }
}
