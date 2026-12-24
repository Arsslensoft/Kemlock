import AuthenticationServices
import Foundation

/// Keeps what iOS suggests above the keyboard in step with the indexes:
/// one one-time code identity per account and domain, named by the issuer, one passkey identity per
/// passkey, by its site and user name, and one password identity per login
/// and domain, by its username, except for the domains that are exact-host only (`=`), which iOS couldn't
/// keep to that host. A website a person picked a login or code for gets none either: those fill through the
/// key icon's list. Nothing
/// without an index, so a vault whose suggestions mustn't name the service,
/// and whose passkeys and passwords are off, puts nothing here.
@available(iOS 18.0, *)
enum IdentitySync {
  /// The password identities the indexes' logins give. A pick the person remembered gives none: iOS decides where a
  /// .domain identity shows, and the request carries only the identity, so a pick would follow the person to its siblings.
  static func passwordIdentities(in store: AutofillStore) -> [ASPasswordCredentialIdentity] {
    var identities: [ASPasswordCredentialIdentity] = []
    var seen = Set<String>()
    for index in store.indexes() {
      func add(_ host: String, _ login: AutofillLogin) {
        // An exact-host rule has no exact registration: iOS may offer a .domain identity on the
        // site's siblings, so none is made, and the login is reached through the key icon's list
        guard !HostMatch.isExactOnly(host) else { return }
        let domain = HostMatch.normalize(host)
        let record = VaultLogin(vault: index.vault, login: login).record
        guard !domain.isEmpty, seen.insert("\(record) \(domain)").inserted else { return }
        identities.append(
          ASPasswordCredentialIdentity(
            serviceIdentifier: ASCredentialServiceIdentifier(identifier: domain, type: .domain),
            user: login.shownName,
            recordIdentifier: record
          )
        )
      }
      for login in index.logins {
        for domain in login.domains { add(domain, login) }
      }
    }
    return identities
  }

  /// The passkey identities: the indexes' passkeys and those the extension made.
  static func passkeyIdentities(in store: AutofillStore) -> [ASPasskeyCredentialIdentity] {
    store.passkeyNames().map { entry in
      ASPasskeyCredentialIdentity(
        relyingPartyIdentifier: entry.passkey.rpId,
        // iOS shows only the user name in the QuickType bar, so a space's passkey carries the space's name there
        userName: entry.passkey.spaceLabel.map { "\(entry.passkey.name) · \($0)" } ?? entry.passkey.name,
        credentialID: entry.passkey.credentialId,
        userHandle: entry.passkey.userHandle,
        recordIdentifier: entry.record
      )
    }
  }

  /// The one-time code identities the store's indexes give; as for passwords, a remembered pick gives none.
  static func identities(in store: AutofillStore) -> [ASOneTimeCodeCredentialIdentity] {
    var identities: [ASOneTimeCodeCredentialIdentity] = []
    var seen = Set<String>()
    func add(_ host: String, issuer: String, record: String) {
      // As for logins: an exact-host rule is not registered, since iOS decides where a .domain identity shows
      guard !HostMatch.isExactOnly(host) else { return }
      let domain = HostMatch.normalize(host)
      guard !domain.isEmpty, seen.insert("\(record) \(domain)").inserted else { return }
      identities.append(
        ASOneTimeCodeCredentialIdentity(
          serviceIdentifier: ASCredentialServiceIdentifier(identifier: domain, type: .domain),
          label: issuer,
          recordIdentifier: record
        )
      )
    }
    for index in store.indexes() {
      for entry in index.accounts {
        for domain in entry.domains { add(domain, issuer: entry.issuer, record: "\(index.vault)/\(entry.id)") }
      }
    }
    return identities
  }

  /// The version of what [refreshOnce] last did, in the app's defaults.
  private static let migrationKey = "kemlock.identities.noExactNoPicks"

  /// Replaces the identities once after an update that registers fewer of them (exact-host rules, remembered
  /// picks), since those saved by the version before stay in iOS until something replaces them.
  static func refreshOnce(defaults: UserDefaults = .standard, store: AutofillStore = .shared()) {
    // Woken in the background with the phone locked, no index can be read: it would remove every
    // suggestion and count itself done
    guard !defaults.bool(forKey: migrationKey), !store.isSealed else { return }
    refresh(store) { defaults.set(true, forKey: migrationKey) }
  }

  /// Replaces what iOS suggests with what [store] holds, when Klavidor is on in AutoFill's settings.
  static func refresh(_ store: AutofillStore = .shared(), completion: (() -> Void)? = nil) {
    let identityStore = ASCredentialIdentityStore.shared
    identityStore.getState { state in
      guard state.isEnabled else {
        completion?()
        return
      }
      let identities: [any ASCredentialIdentity] = self.identities(in: store) + passkeyIdentities(in: store) + passwordIdentities(in: store)
      if identities.isEmpty {
        identityStore.removeAllCredentialIdentities { _, _ in completion?() }
      } else {
        identityStore.replaceCredentialIdentities(identities) { _, _ in completion?() }
      }
    }
  }

  /// Removes everything iOS suggests from Klavidor.
  static func clear(completion: (() -> Void)? = nil) {
    ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in completion?() }
  }
}

/// A suggestion's record: the vault, and the account or the login it fills,
/// or the passkey's credential id in base64url.
struct AutofillRecord: Equatable {
  let vault: String
  let account: String

  init(vault: String, account: String) {
    self.vault = vault
    self.account = account
  }

  /// `<vault>/<account>`, as the identities carry it.
  init?(_ identifier: String?) {
    guard let identifier, let slash = identifier.firstIndex(of: "/") else { return nil }
    vault = String(identifier[..<slash])
    account = String(identifier[identifier.index(after: slash)...])
    guard AutofillStore.isVaultId(vault), !account.isEmpty else { return nil }
  }
}
