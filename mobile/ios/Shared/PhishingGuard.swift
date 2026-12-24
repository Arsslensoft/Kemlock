import Foundation

// The checks on a site at fill time (the phishing guard), as Android makes them
// (android/.../autofill/PhishingGuard.kt, SiteCheck.kt, BreachedSites.kt), apart from the screens, so the tests reach them.

/// Why a site is not to be trusted with a fill without a second look.
enum WarningKind: String, Equatable {
  /// One part of the address mixes alphabets (Latin with Cyrillic or Greek): the way a homograph hides in a name.
  case mixedScript
  /// One part of the address is another alphabet's letters that all look like Latin ones.
  case confusableScript
  /// The address looks like a site of the vault's, but isn't it: the detail is that site.
  case lookalike
  /// An address part that starts with `xn--` but isn't punycode a browser would show as letters: a name made to hide.
  case undecodable
  /// The site's domain is on the list of breaches that took passwords.
  case breached
  /// The page came over plain http: what is filled in crosses the network in the clear.
  case insecure
}

struct HostWarning: Equatable {
  let kind: WarningKind
  let detail: String?

  init(_ kind: WarningKind, detail: String? = nil) {
    self.kind = kind
    self.detail = detail
  }
}

/// The page a fill is for, as iOS names it, and what is wrong with how it was loaded.
struct PageSite: Equatable {
  let host: String
  /// [WarningKind.insecure] for a page loaded over http, else nil.
  let notice: WarningKind?
}

/// The domains of the sites a data breach took passwords from, the list the app's security reports
/// use, which the app hands the phone for the warning at fill time (`writeBreachedSites`, in
/// `breached.json` beside the autofill folder, so a reset of the key leaves it). A host is on it
/// when it is one of them or under one. Public data, kept in the clear.
struct BreachedSites: Equatable {
  static let none = BreachedSites(domains: [])
  private static let formatVersion = 1

  let domains: Set<String>

  var count: Int { domains.count }

  /// Whether [host] is a breached site's domain, or a host under one.
  func contains(_ host: String) -> Bool {
    let labels = PhishingGuard.trimmed(host).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    guard labels.count >= 2, !labels.contains(where: \.isEmpty) else { return false }
    // Each suffix of the host, so `login.example.com` finds `example.com`, and `evilexample.com` does not
    return (0..<(labels.count - 1)).contains { domains.contains(labels[$0...].joined(separator: ".")) }
  }

  /// Reads the file's JSON; none for another version or text that isn't it.
  static func parse(_ data: Data) -> BreachedSites {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], root["v"] as? Int == formatVersion,
      let list = root["domains"] as? [Any]
    else { return .none }
    let domains = list.compactMap { ($0 as? String)?.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return BreachedSites(domains: Set(domains))
  }

  static func read(_ url: URL) -> BreachedSites {
    (try? Data(contentsOf: url)).map(parse) ?? .none
  }

  /// The file's JSON for [domains]: lowercased, without blanks or repeats, sorted.
  static func json(_ domains: [String]) throws -> Data {
    let kept = Set(domains.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }).sorted()
    return try JSONSerialization.data(withJSONObject: ["v": formatVersion, "domains": kept], options: [.sortedKeys])
  }
}

/// The checks on a site at fill time: its address decoded from punycode and read for mixed or
/// confusable alphabets, compared with the sites the vault holds logins for, and looked up in the
/// breach list. A warning never stops a fill: the person reads it, and may fill all the same.
enum PhishingGuard {
  /// The warnings for [host], given the [known] domains of the vault's logins and accounts and the [breached]
  /// sites. A domain starting with `=` is that host alone: a subdomain of it, which anyone may open, is checked.
  static func assess(host: String, known: [String], breached: BreachedSites) -> [HostWarning] {
    let h = trimmed(host).lowercased()
    guard !h.isEmpty else { return [] }
    var warnings: [HostWarning] = []
    let unicode = unicodeHost(h)
    // A host a login of the vault is for is the site itself, whatever its letters
    var seen = Set<String>()
    let domains = known.map { trimmed($0.hasPrefix("=") ? String($0.dropFirst()) : $0).lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
    let isKnown = known.contains { HostMatch.matches(host: h, domain: trimmed($0)) }
    if !isKnown {
      let labels = unicode.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      if labels.contains(where: mixesScripts) {
        warnings.append(HostWarning(.mixedScript))
      } else if labels.contains(where: onlyConfusables) {
        warnings.append(HostWarning(.confusableScript))
      }
      if undecodable(h) { warnings.append(HostWarning(.undecodable)) }
      if let like = lookalikeOf(unicode, domains: domains) { warnings.append(HostWarning(.lookalike, detail: like)) }
    }
    if breached.contains(h) { warnings.append(HostWarning(.breached)) }
    return warnings
  }

  /// What the person is told about [site] before a fill, most serious first; nothing for no site, or a sound one.
  static func warnings(site: PageSite?, known: [String], breached: BreachedSites) -> [HostWarning] {
    guard let site else { return [] }
    let found = assess(host: site.host, known: known, breached: breached)
    return found.filter { $0.kind != .breached } + (site.notice.map { [HostWarning($0)] } ?? []) + found.filter { $0.kind == .breached }
  }

  /// [host] lowercased, without trailing dots or blanks.
  static func trimmed(_ host: String) -> String {
    var h = Substring(host.trimmingCharacters(in: .whitespaces).lowercased())
    while h.hasSuffix(".") { h = h.dropLast() }
    return String(h)
  }

  // ─── Punycode ──────────────────────────────────────────────────────────────

  /// [host] with its punycode labels (`xn--`) decoded; the host itself when they can't be.
  static func unicodeHost(_ host: String) -> String {
    guard host.lowercased().contains("xn--") else { return host }
    return host.split(separator: ".", omittingEmptySubsequences: false).map { decodeLabel(String($0)) ?? String($0) }.joined(separator: ".").lowercased()
  }

  /// Whether a label of [host] starts with `xn--` and can't be read as punycode, which a real internationalized name always can.
  static func undecodable(_ host: String) -> Bool {
    host.split(separator: ".", omittingEmptySubsequences: false).contains { label in
      label.lowercased().hasPrefix("xn--") && decodeLabel(String(label)) == nil
    }
  }

  /// The letters a punycode label `xn--…` stands for, or nil when it isn't one. A real internationalized
  /// label has at least one letter that isn't ASCII.
  static func decodeLabel(_ label: String) -> String? {
    let lower = label.lowercased()
    guard lower.hasPrefix("xn--") else { return nil }
    guard let decoded = punycodeDecode(String(lower.dropFirst(4))), decoded.unicodeScalars.contains(where: { !$0.isASCII }) else { return nil }
    return decoded
  }

  /// RFC 3492's decoder; nil for input that isn't punycode or overflows.
  static func punycodeDecode(_ input: String) -> String? {
    let base = 36, tMin = 1, tMax = 26
    var n = 128, i = 0, bias = 72
    var output: [Unicode.Scalar] = []
    let scalars = Array(input.unicodeScalars)
    var position = 0
    if let delimiter = scalars.lastIndex(of: "-") {
      for scalar in scalars[..<delimiter] {
        guard scalar.isASCII else { return nil }
        output.append(scalar)
      }
      // A delimiter first means no basic letters: the digits start at the beginning
      position = delimiter > 0 ? delimiter + 1 : 0
    }
    func digit(_ scalar: Unicode.Scalar) -> Int? {
      switch scalar.value {
      case 0x30...0x39: return Int(scalar.value) - 0x30 + 26
      case 0x61...0x7A: return Int(scalar.value) - 0x61
      default: return nil
      }
    }
    func adapt(_ delta: Int, _ points: Int, first: Bool) -> Int {
      var d = first ? delta / 700 : delta / 2
      d += d / points
      var k = 0
      while d > ((base - tMin) * tMax) / 2 {
        d /= base - tMin
        k += base
      }
      return k + (base * d) / (d + 38)
    }
    while position < scalars.count {
      let previous = i
      var weight = 1
      var k = base
      while true {
        guard position < scalars.count, let d = digit(scalars[position]) else { return nil }
        position += 1
        let (step, stepOverflow) = d.multipliedReportingOverflow(by: weight)
        guard !stepOverflow else { return nil }
        let (sum, sumOverflow) = i.addingReportingOverflow(step)
        guard !sumOverflow else { return nil }
        i = sum
        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
        if d < t { break }
        let (next, weightOverflow) = weight.multipliedReportingOverflow(by: base - t)
        guard !weightOverflow else { return nil }
        weight = next
        k += base
      }
      let points = output.count + 1
      bias = adapt(i - previous, points, first: previous == 0)
      let (grown, nOverflow) = n.addingReportingOverflow(i / points)
      guard !nOverflow, grown <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(grown)) else { return nil }
      n = grown
      i %= points
      output.insert(scalar, at: i)
      i += 1
    }
    var text = String.UnicodeScalarView()
    text.append(contentsOf: output)
    return String(text)
  }

  // ─── Alphabets ─────────────────────────────────────────────────────────────

  private enum Script: Hashable {
    case latin, greek, cyrillic, armenian, hebrew, arabic, han, hiragana, katakana, hangul, bopomofo, georgian, ethiopic
    /// Any other alphabet, by the 128-letter block of its first letters: two of them are two alphabets, as for Android.
    case other(UInt32)
  }

  /// The alphabet of a letter, for the alphabets that matter here; any other letter is an `other` of its block. Nil for the
  /// letters that belong to every alphabet (modifier letters).
  private static func script(of scalar: Unicode.Scalar) -> Script? {
    switch scalar.value {
    case 0x41...0x5A, 0x61...0x7A, 0xAA, 0xBA, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x2AF, 0x1D00...0x1D7F, 0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF,
      0xFF21...0xFF3A, 0xFF41...0xFF5A:
      return .latin
    case 0x2B0...0x2FF: return nil
    case 0x370...0x3FF, 0x1F00...0x1FFF: return .greek
    case 0x400...0x52F, 0x1C80...0x1C8F, 0x2DE0...0x2DFF, 0xA640...0xA69F: return .cyrillic
    case 0x530...0x58F: return .armenian
    case 0x590...0x5FF, 0xFB1D...0xFB4F: return .hebrew
    case 0x600...0x6FF, 0x750...0x77F, 0x8A0...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return .arabic
    case 0x3005...0x3007, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return .han
    case 0x3040...0x309F: return .hiragana
    case 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return .katakana
    case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: return .hangul
    case 0x3100...0x312F, 0x31A0...0x31BF: return .bopomofo
    case 0x10A0...0x10FF, 0x1C90...0x1CBF, 0x2D00...0x2D2F: return .georgian
    case 0x1200...0x139F, 0x2D80...0x2DDF, 0xAB00...0xAB2F: return .ethiopic
    default: return .other(scalar.value >> 7)
    }
  }

  private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
    default: return false
    }
  }

  private static let japanese: Set<Script> = [.han, .hiragana, .katakana]
  private static let korean: Set<Script> = [.han, .hangul]
  private static let chinese: Set<Script> = [.han, .bopomofo]

  private static func scripts(of label: String) -> Set<Script> {
    Set(label.unicodeScalars.filter(isLetter).compactMap(script(of:)))
  }

  /// Whether a label mixes alphabets, other than the ones a language writes together (Han with kana, hangul or bopomofo).
  static func mixesScripts(_ label: String) -> Bool {
    let found = scripts(of: label)
    guard found.count >= 2 else { return false }
    return !(found.isSubset(of: japanese) || found.isSubset(of: korean) || found.isSubset(of: chinese))
  }

  /// Whether a label is one non-Latin alphabet's letters, every one of which looks like a Latin letter (`аррӏе`).
  static func onlyConfusables(_ label: String) -> Bool {
    let found = scripts(of: label)
    guard found.count == 1, !found.contains(.latin) else { return false }
    let letters = label.unicodeScalars.filter(isLetter)
    return !letters.isEmpty && letters.allSatisfy { confusables[Character($0)] != nil }
  }

  // Letters of other alphabets that look like a Latin letter, after the one they look like
  private static let confusables: [Character: Character] = {
    let looks: [(Character, [Character])] = [
      ("a", ["а", "α", "ɑ"]),
      ("b", ["в", "Ƅ"]),
      ("c", ["с", "ϲ", "ƈ"]),
      ("d", ["ԁ", "ɗ"]),
      ("e", ["е", "ҽ", "ε", "є"]),
      ("g", ["ɡ", "ց"]),
      ("h", ["һ", "н", "հ"]),
      ("i", ["і", "ι", "ı"]),
      ("j", ["ј", "ϳ"]),
      ("k", ["к", "κ"]),
      ("l", ["ӏ", "ⅼ", "ǀ", "ℓ"]),
      ("m", ["м"]),
      ("n", ["ո", "η", "ռ"]),
      ("o", ["о", "ο", "օ", "೦"]),
      ("p", ["р", "ρ"]),
      ("q", ["զ", "ԛ"]),
      ("s", ["ѕ", "ς"]),
      ("t", ["т", "τ"]),
      ("u", ["υ", "ս"]),
      ("v", ["ν", "ѵ"]),
      ("w", ["ԝ", "ѡ"]),
      ("x", ["х", "χ"]),
      ("y", ["у", "ү", "γ"]),
    ]
    var map: [Character: Character] = [:]
    for (latin, others) in looks {
      for other in others { map[other] = latin }
    }
    return map
  }()

  // ─── Look-alikes ───────────────────────────────────────────────────────────

  /// What a name looks like once the look-alikes are one: other alphabets' letters become the
  /// Latin letter they resemble, accents go, `0` is `o`, `1`, `i` and `|` are `l`, `rn` is `m`,
  /// `vv` is `w`, and hyphens go.
  static func skeleton(_ name: String) -> String {
    var mapped = ""
    for scalar in name.lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars where scalar.properties.generalCategory != .nonspacingMark {
      let character = Character(scalar)
      let base = confusables[character] ?? character
      switch base {
      case "0": mapped.append("o")
      case "1", "i", "|": mapped.append("l")
      case "-": break
      default: mapped.append(base)
      }
    }
    return mapped.replacingOccurrences(of: "rn", with: "m").replacingOccurrences(of: "vv", with: "w")
  }

  /// The domain of [domains] that [host] imitates without being it or under it, or nil.
  static func lookalikeOf(_ host: String, domains: [String]) -> String? {
    let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    for domain in domains {
      let own = domain.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      guard labels.count >= own.count else { continue }
      let tail = labels.suffix(own.count).joined(separator: ".")
      if tail == domain { continue }
      if skeleton(tail) == skeleton(domain) { return domain }
      // One letter off in a name of six letters or more: gooogle, githhub
      let (nameA, restA) = split(tail)
      let (nameB, restB) = split(domain)
      if restA == restB, nameB.count >= 6, nameA.count >= 6, withinOne(nameA, nameB) { return domain }
      // The same name under another suffix: paypal.net for paypal.com
      if restA != restB, nameA == nameB, nameB.count >= 4 { return domain }
    }
    for domain in domains {
      let name = split(domain).name
      if name.count < 4 { continue }
      // The whole domain in front of another one: paypal.com.verify.example
      let own = domain.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      if labels.count > own.count, (0..<(labels.count - own.count)).contains(where: { Array(labels[$0..<($0 + own.count)]) == own }) { return domain }
      // The name joined to other words: paypal-login.com, my-paypal.net (never the site's own subdomains, which assess() passes)
      if labels.dropLast().contains(where: { $0 != name && $0.split(separator: "-").map(String.init).contains(name) }) { return domain }
    }
    return nil
  }

  private static func split(_ domain: String) -> (name: String, rest: String) {
    guard let dot = domain.firstIndex(of: ".") else { return (domain, "") }
    return (String(domain[..<dot]), String(domain[dot...]))
  }

  /// Whether [a] and [b] differ by one inserted, removed or changed letter, or two letters swapped.
  private static func withinOne(_ a: String, _ b: String) -> Bool {
    if a == b { return false }
    let x = Array(a), y = Array(b)
    if abs(x.count - y.count) > 1 { return false }
    if x.count == y.count {
      let diff = x.indices.filter { x[$0] != y[$0] }
      return diff.count == 1 || (diff.count == 2 && diff[1] == diff[0] + 1 && x[diff[0]] == y[diff[1]] && x[diff[1]] == y[diff[0]])
    }
    let (longer, shorter) = x.count > y.count ? (x, y) : (y, x)
    let at = shorter.indices.first { shorter[$0] != longer[$0] } ?? shorter.count
    var removed = longer
    removed.remove(at: at)
    return removed == shorter
  }
}
