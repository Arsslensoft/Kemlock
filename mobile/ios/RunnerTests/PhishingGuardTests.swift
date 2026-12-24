import AuthenticationServices
import XCTest

@testable import Runner

/// The warnings before a fill (ios/Shared/PhishingGuard.swift), held to the cases of Android's
/// PhishingGuardTest and SiteCheckTest (mobile/android/app/src/test/.../autofill).
final class PhishingGuardTests: XCTestCase {
  private let none = BreachedSites.none

  // Cyrillic а, in "аpple.com"; the same word's punycode, xn--pple-43d
  private let apple = "xn--pple-43d.com"

  private func kinds(_ host: String, known: [String] = [], breached: BreachedSites = .none) -> [WarningKind] {
    PhishingGuard.assess(host: host, known: known, breached: breached).map(\.kind)
  }

  func testAnOrdinaryHostGetsNoWarning() {
    XCTAssertEqual(kinds("github.com"), [])
    XCTAssertEqual(kinds("gist.github.com", known: ["github.com"]), [])
    // An address in one alphabet is no homograph: яндекс.рф, 日本語.jp
    XCTAssertEqual(kinds("\u{44F}\u{43D}\u{434}\u{435}\u{43A}\u{441}.\u{440}\u{444}"), [])
    XCTAssertEqual(kinds("\u{65E5}\u{672C}\u{8A9E}.jp"), [])
  }

  func testDecodesPunycodeBeforeLooking() {
    // "аррӏе.com", in Cyrillic letters that look like apple's
    let unicode = "\u{430}\u{440}\u{440}\u{4CF}\u{435}.com"
    XCTAssertEqual(PhishingGuard.unicodeHost("xn--80ak6aa92e.com"), unicode)
    XCTAssertEqual(kinds("xn--80ak6aa92e.com"), [.confusableScript])
    // Plain punycode, from the RFC's well-known names
    XCTAssertEqual(PhishingGuard.unicodeHost("xn--bcher-kva.example"), "b\u{FC}cher.example")
    XCTAssertEqual(PhishingGuard.unicodeHost("xn--maana-pta.example"), "ma\u{F1}ana.example")
    XCTAssertEqual(PhishingGuard.unicodeHost("github.com"), "github.com")
  }

  func testWarnsOfAddressesThatMixAlphabets() {
    // "apple" with a Cyrillic a
    XCTAssertEqual(PhishingGuard.unicodeHost(apple), "\u{430}pple.com")
    XCTAssertEqual(kinds(apple), [.mixedScript])
    // Greek and Latin in one name
    XCTAssertTrue(PhishingGuard.mixesScripts("g\u{3BF}ogle"))
    XCTAssertFalse(PhishingGuard.mixesScripts("google"))
    // Japanese writes Han with kana
    XCTAssertFalse(PhishingGuard.mixesScripts("\u{65E5}\u{672C}\u{306E}\u{30B5}\u{30A4}\u{30C8}"))
  }

  func testReadsTheAlphabetsOfRealNamesAsOne() {
    // The iteration mark 々 (U+3005) is written with Han, and the phonetic letters of U+1D00 are Latin
    XCTAssertFalse(PhishingGuard.mixesScripts("\u{4EBA}\u{3005}"))
    XCTAssertFalse(PhishingGuard.mixesScripts("\u{1D00}bc"))
    // One alphabet that has no entry of its own: Thai alone, Devanagari alone
    XCTAssertFalse(PhishingGuard.mixesScripts("\u{E01}\u{E02}\u{E03}"))
    XCTAssertFalse(PhishingGuard.mixesScripts("\u{915}\u{916}"))
  }

  func testTwoAlphabetsOutsideTheListAreMixedLikeAnyTwo() {
    // Thai with Devanagari, and Thai with Latin
    XCTAssertTrue(PhishingGuard.mixesScripts("\u{E01}\u{915}"))
    XCTAssertTrue(PhishingGuard.mixesScripts("a\u{E01}"))
    XCTAssertEqual(kinds("\u{E01}\u{915}.example"), [.mixedScript])
    // Korean writes Han with hangul, Chinese with bopomofo
    XCTAssertFalse(PhishingGuard.mixesScripts("\u{D55C}\u{AD6D}\u{6F22}"))
    XCTAssertFalse(PhishingGuard.mixesScripts("\u{3105}\u{6F22}"))
  }

  func testAHostTheVaultHoldsALoginForIsNotAskedAbout() {
    XCTAssertEqual(kinds(apple, known: [apple]), [])
    XCTAssertEqual(kinds(apple, known: ["=\(apple)"]), [])
    XCTAssertEqual(kinds("www.\(apple)", known: [apple]), [])
    // A login for that host alone says nothing of what is under it
    XCTAssertEqual(kinds("www.\(apple)", known: ["=\(apple)"]), [.mixedScript])
  }

  func testWarnsOfALookalikeOfASavedSite() {
    let known = ["paypal.com", "github.com", "=okta.com"]
    let like = PhishingGuard.assess(host: "paypa1.com", known: known, breached: none)
    XCTAssertEqual(like.map(\.kind), [.lookalike])
    XCTAssertEqual(like.first?.detail, "paypal.com")
    XCTAssertEqual(kinds("rnicrosoft.com", known: ["microsoft.com"]), [.lookalike])
    XCTAssertEqual(kinds("paypa1.co", known: ["paypal.co"]), [.lookalike])
    // One letter off, in a long name
    XCTAssertEqual(kinds("githhub.com", known: known), [.lookalike])
    XCTAssertEqual(kinds("gihtub.com", known: known), [.lookalike])
    // The site itself, its subdomains and unrelated sites are fine
    XCTAssertEqual(kinds("paypal.com", known: known), [])
    XCTAssertEqual(kinds("www.paypal.com", known: known), [])
    XCTAssertEqual(kinds("example.org", known: known), [])
    // Short names differing by a letter are different sites
    XCTAssertEqual(kinds("ebay.com", known: ["ebaz.com"]), [])
  }

  func testWarnsOfTheSameNameUnderAnotherSuffix() {
    let like = PhishingGuard.assess(host: "paypal.net", known: ["paypal.com"], breached: none)
    XCTAssertEqual(like.map(\.kind), [.lookalike])
    XCTAssertEqual(like.first?.detail, "paypal.com")
    XCTAssertEqual(kinds("login.paypal.net", known: ["paypal.com"]), [.lookalike])
    XCTAssertEqual(kinds("ebay.com", known: ["ebay.fr"]), [.lookalike])
    // A name of three letters is too short to say
    XCTAssertEqual(kinds("ing.com", known: ["ing.nl"]), [])
  }

  func testWarnsOfANameJoinedToOtherWords() {
    let known = ["paypal.com", "github.com"]
    for host in ["paypal-login.com", "secure-paypal.net", "my-paypal-account.co", "login.paypal-secure.example"] {
      let like = PhishingGuard.assess(host: host, known: known, breached: none)
      XCTAssertEqual(like.map(\.kind), [.lookalike], host)
      XCTAssertEqual(like.first?.detail, "paypal.com", host)
    }
    // The whole domain in front of another one
    XCTAssertEqual(kinds("github.com.verify-account.io", known: known), [.lookalike])
    // The site's own subdomains and unrelated words are fine
    XCTAssertEqual(kinds("paypal-login.paypal.com", known: known), [])
    XCTAssertEqual(kinds("pineapple-shop.com", known: ["apple.com"]), [])
    XCTAssertEqual(kinds("my-pay-pal.com", known: known), [])
  }

  func testWarnsOfAnXnLabelThatIsNoPunycode() {
    // Digits only: a delta too large to be one, which no encoder wrote
    XCTAssertTrue(PhishingGuard.undecodable("xn--999999999999.example.com"))
    XCTAssertTrue(PhishingGuard.undecodable("login.xn--999999999999.com"))
    XCTAssertEqual(kinds("xn--999999999999.example.com"), [.undecodable])
    // Real punycode decodes: 日本語.jp
    XCTAssertFalse(PhishingGuard.undecodable("xn--wgv71a119e.jp"))
    XCTAssertEqual(kinds("xn--wgv71a119e.jp"), [])
    XCTAssertFalse(PhishingGuard.undecodable("github.com"))
  }

  func testRefusesPunycodeThatOverflowsOrStartsWithItsDelimiter() {
    // Digits that never end a number, until the weight overflows
    XCTAssertNil(PhishingGuard.punycodeDecode("99999999999999999999a"))
    XCTAssertNil(PhishingGuard.decodeLabel("xn--99999999999999999999a"))
    XCTAssertTrue(PhishingGuard.undecodable("xn--99999999999999999999a.example"))
    // A delimiter first leaves no basic letters: the digits start at 0, and the delimiter is no digit
    XCTAssertNil(PhishingGuard.punycodeDecode("-abc"))
    XCTAssertTrue(PhishingGuard.undecodable("xn---abc.example"))
    // Letters, then digits: the real thing
    XCTAssertEqual(PhishingGuard.punycodeDecode("bcher-kva"), "b\u{FC}cher")
    // A label of ASCII only is no internationalized one
    XCTAssertNil(PhishingGuard.decodeLabel("xn--abc-"))
  }

  func testAHomographOfASavedSiteIsALookalikeToo() {
    // "pаypal.com" with a Cyrillic а
    let host = "xn--pypal-4ve.com"
    XCTAssertTrue(kinds(host, known: ["paypal.com"]).contains(.lookalike))
    XCTAssertTrue(kinds(host, known: ["paypal.com"]).contains(.mixedScript))
  }

  func testWarnsOfABreachedSite() {
    let breached = BreachedSites(domains: ["adobe.com", "linkedin.com"])
    XCTAssertEqual(kinds("adobe.com", breached: breached), [.breached])
    XCTAssertEqual(kinds("account.adobe.com", breached: breached), [.breached])
    XCTAssertEqual(kinds("notadobe.com", breached: breached), [])
    // A breached site the person holds a login for is still breached
    XCTAssertEqual(kinds("adobe.com", known: ["adobe.com"], breached: breached), [.breached])
  }

  func testTheSkeletonFoldsLookalikes() {
    XCTAssertEqual(PhishingGuard.skeleton("paypal.com"), PhishingGuard.skeleton("paypa1.com"))
    XCTAssertEqual(PhishingGuard.skeleton("paypal.com"), PhishingGuard.skeleton("PayPaI.com"))
    XCTAssertEqual(PhishingGuard.skeleton("modern.com"), PhishingGuard.skeleton("modem.com"))
    XCTAssertEqual(PhishingGuard.skeleton("my-bank.com"), PhishingGuard.skeleton("mybank.com"))
    XCTAssertEqual(PhishingGuard.skeleton("cafe.com"), PhishingGuard.skeleton("caf\u{E9}.com"))
  }

  func testReadsTheBreachFile() throws {
    let sites = BreachedSites.parse(try BreachedSites.json(["Adobe.com", "linkedin.com", "adobe.com", " "]))
    XCTAssertEqual(sites.count, 2)
    XCTAssertTrue(sites.contains("adobe.com"))
    XCTAssertTrue(sites.contains("ADOBE.com."))
    XCTAssertFalse(sites.contains("com"))
    XCTAssertFalse(sites.contains("evil.io"))
    XCTAssertEqual(BreachedSites.parse(Data(#"{"v":2,"domains":["adobe.com"]}"#.utf8)).count, 0)
    XCTAssertEqual(BreachedSites.parse(Data("nonsense".utf8)).count, 0)
    XCTAssertNil(PhishingGuard.lookalikeOf("example.org", domains: []))
  }

  func testKeepsTheBreachListBesideTheAutofillFolder() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = AutofillStore(folder: root.appendingPathComponent("Autofill", isDirectory: true))
    XCTAssertEqual(store.breachedSites().count, 0)

    try store.writeBreachedSites(["adobe.com", "canva.com"])

    XCTAssertTrue(store.breachedSites().contains("login.adobe.com"))
    // Resetting the key removes the autofill folder, not the public list
    store.removeAll()
    XCTAssertTrue(store.breachedSites().contains("canva.com"))
  }

  // ─── The page, as iOS names it ─────────────────────────────────────────────

  private func site(_ identifier: String, _ type: ASCredentialServiceIdentifier.IdentifierType) -> PageSite? {
    HostMatch.site(of: [ASCredentialServiceIdentifier(identifier: identifier, type: type)])
  }

  func testReadsTheSiteOfAnHttpsAddressAndADomainWithNoNotice() {
    XCTAssertEqual(site("https://GitHub.com./login", .URL), PageSite(host: "github.com", notice: nil))
    XCTAssertEqual(site("github.com", .domain), PageSite(host: "github.com", notice: nil))
  }

  func testNoticesAnHttpPage() {
    XCTAssertEqual(site("http://shop.example/login", .URL), PageSite(host: "shop.example", notice: .insecure))
    // Never a website to fill on, as hosts(of:) says, but a page to warn about
    XCTAssertEqual(HostMatch.websites(of: [ASCredentialServiceIdentifier(identifier: "http://shop.example/login", type: .URL)]), [])
  }

  func testTakesNoSiteFromAnAppOrAnOddAddress() throws {
    XCTAssertNil(site("ftp://shop.example", .URL))
    XCTAssertNil(site("not a url", .URL))
    XCTAssertNil(HostMatch.site(of: []))
    guard #available(iOS 26.2, *) else { throw XCTSkip("App service identifiers come with iOS 26.2") }
    XCTAssertNil(site("github.com", .app))
  }

  func testListsTheWarningsOfASiteInOrder() {
    let breached = BreachedSites(domains: ["shop.example"])
    let http = PageSite(host: "shop.example", notice: .insecure)
    XCTAssertEqual(PhishingGuard.warnings(site: http, known: [], breached: breached).map(\.kind), [.insecure, .breached])
    XCTAssertEqual(PhishingGuard.warnings(site: nil, known: [], breached: breached), [])
    XCTAssertEqual(PhishingGuard.warnings(site: PageSite(host: "github.com", notice: nil), known: ["github.com"], breached: none), [])
  }

  func testWarnsOfALookalikeOfAKnownSiteBeforeAFill() {
    let warnings = PhishingGuard.warnings(site: PageSite(host: "githhub.com", notice: nil), known: ["github.com"], breached: none)
    XCTAssertEqual(warnings.map(\.kind), [.lookalike])
    XCTAssertEqual(warnings.first?.detail, "github.com")
  }
}
