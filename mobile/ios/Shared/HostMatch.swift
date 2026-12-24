import AuthenticationServices
import Foundation

/// Which accounts belong to the website asking for a code. Hosts are
/// compared label by label, never by substring: `github.com` fills on
/// `gist.github.com`, not on `github.com.evil.io` or `evilgithub.com`.
enum HostMatch {
  /// [host] lowercased, without a trailing dot.
  static func normalize(_ host: String) -> String {
    var h = host.lowercased().trimmingCharacters(in: .whitespaces)
    if h.hasSuffix(".") { h.removeLast() }
    return h
  }

  /// Whether an account with [domain] is filled on [host]. A domain starting
  /// with `=` only matches that very host, for hosts anyone can open a tenant under.
  static func matches(host: String, domain: String) -> Bool {
    let h = normalize(host)
    guard !h.isEmpty else { return false }
    if domain.hasPrefix("=") {
      let wanted = normalize(String(domain.dropFirst()))
      // An IPv6 address is written many ways, and iOS names it without brackets; the app writes it one way.
      // One with a zone id is an interface's own, and never matches.
      return !h.contains("%") && (h == wanted || canonicalIPv6(h) == wanted)
    }
    let d = normalize(domain)
    guard !d.isEmpty else { return false }
    return h == d || h.hasSuffix("." + d)
  }

  /// [host], an IPv6 address with or without its brackets, as the app writes a website (core's `canonicalIPv6`):
  /// in brackets, lowercase hexadecimal groups, the first longest run of two or more zero groups as `::`. Nil when
  /// it isn't one. Read from the text alone: nothing is looked up.
  static func canonicalIPv6(_ host: String) -> String? {
    var literal = Substring(host)
    if literal.hasPrefix("[") {
      guard literal.hasSuffix("]") else { return nil }
      literal = literal.dropFirst().dropLast()
    }
    guard literal.contains(":"), literal.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") })
    else { return nil }
    let halves = String(literal).components(separatedBy: "::")
    guard halves.count <= 2, let head = groups(halves[0], last: halves.count == 1) else { return nil }
    var tail: [Int] = []
    if halves.count == 2 {
      guard let read = groups(halves[1], last: true) else { return nil }
      tail = read
    }
    let missing = 8 - head.count - tail.count
    guard halves.count == 2 ? missing >= 1 : missing == 0 else { return nil }
    let all = head + Array(repeating: 0, count: missing) + tail
    var start = -1
    var length = 1
    for i in 0..<8 {
      var end = i
      while end < 8 && all[end] == 0 { end += 1 }
      if end - i > length {
        start = i
        length = end - i
      }
    }
    func hex(_ part: ArraySlice<Int>) -> String { part.map { String($0, radix: 16) }.joined(separator: ":") }
    let written = start < 0 ? hex(all[...]) : hex(all[..<start]) + "::" + hex(all[(start + length)...])
    return "[\(written)]"
  }

  /// The 16-bit groups of [text], one side of a `::`; only the [last] side may end in a dotted IPv4 address,
  /// which is two.
  private static func groups(_ text: String, last: Bool) -> [Int]? {
    if text.isEmpty { return [] }
    let parts = text.split(separator: ":", omittingEmptySubsequences: false)
    var groups: [Int] = []
    for (i, part) in parts.enumerated() {
      if part.contains(".") {
        let octets = part.split(separator: ".", omittingEmptySubsequences: false)
        // Written back to compare: no sign and no leading zero
        let values = octets.compactMap { octet -> Int? in
          guard let value = Int(octet), (0...255).contains(value), String(value) == String(octet) else { return nil }
          return value
        }
        guard last, i == parts.count - 1, octets.count == 4, values.count == 4 else { return nil }
        groups.append(values[0] * 256 + values[1])
        groups.append(values[2] * 256 + values[3])
      } else {
        guard (1...4).contains(part.count), let value = Int(part, radix: 16) else { return nil }
        groups.append(value)
      }
    }
    return groups
  }

  /// Whether [domain] is an exact-host rule (`=host`): filled on that host alone, not its subdomains.
  static func isExactOnly(_ domain: String) -> Bool { domain.hasPrefix("=") }

  /// Whether a record may be filled on [host], which a suggestion above the keyboard names: by one of its
  /// [domains] that registers a suggestion, which an exact-host (`=`) rule doesn't (see `IdentitySync`), so
  /// one iOS still holds from before is not filled. A remembered pick doesn't either: it fills through the list.
  static func suggestedOn(host: String, domains: [String]) -> Bool {
    let h = normalize(host)
    guard !h.isEmpty else { return false }
    return matches(host: h, domains: domains.filter { !isExactOnly($0) })
  }

  static func matches(host: String, domains: [String]) -> Bool {
    domains.contains { matches(host: host, domain: $0) }
  }

  /// The hosts iOS asks for, most specific first: a domain as it is, a URL as its host, an app none. A page
  /// not reached over https gives none: anyone on the network can serve it under the site's name.
  static func hosts(of identifiers: [ASCredentialServiceIdentifier]) -> [String] {
    var hosts: [String] = []
    for identifier in identifiers {
      let host: String?
      switch identifier.type {
      case .URL:
        let url = URL(string: identifier.identifier)
        host = url?.scheme?.lowercased() == "https" ? url?.host : nil
      case .domain: host = identifier.identifier
      // An app is named by its bundle id, which is no host, whatever it looks like
      default: host = nil
      }
      if let host, !host.isEmpty, !hosts.contains(normalize(host)) { hosts.append(normalize(host)) }
    }
    return hosts
  }

  /// The websites iOS asks for, as [hosts] gives them, from its domains and
  /// URLs alone: an app that names no website gives none, so its bundle id is
  /// never matched as a host.
  static func websites(of identifiers: [ASCredentialServiceIdentifier]) -> [String] {
    hosts(of: identifiers.filter { $0.type == .domain || $0.type == .URL })
  }

  /// The page a fill is for, for the checks made before it (the phishing guard): the first website iOS
  /// names, with [WarningKind.insecure] when it is a page loaded over http, which [hosts] leaves out.
  /// An app, or an address that isn't http or https, is no site.
  static func site(of identifiers: [ASCredentialServiceIdentifier]) -> PageSite? {
    for identifier in identifiers {
      switch identifier.type {
      case .domain:
        let host = normalize(identifier.identifier)
        if !host.isEmpty { return PageSite(host: host, notice: nil) }
      case .URL:
        guard let url = URL(string: identifier.identifier), let host = url.host.map(normalize), !host.isEmpty else { continue }
        switch url.scheme?.lowercased() {
        case "https": return PageSite(host: host, notice: nil)
        case "http": return PageSite(host: host, notice: .insecure)
        default: continue
        }
      default: continue
      }
    }
    return nil
  }
}
