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
    if domain.hasPrefix("=") { return h == normalize(String(domain.dropFirst())) }
    let d = normalize(domain)
    guard !d.isEmpty else { return false }
    return h == d || h.hasSuffix("." + d)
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
