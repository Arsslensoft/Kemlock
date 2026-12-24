// What the iOS AutoFill extension and the Android autofill service read
// (openspec: add-passwords, the code-autofill spec): the accounts of one vault they can fill, written
// by the app while the vault is open and encrypted on the phone's side of the
// method channel, and an index of names and domains for suggestions shown
// before biometrics. Neither side reads the vault itself.
import 'dart:convert';
import 'dart:typed_data';

import 'package:kemlock_core/features/duplicates/duplicate_sites.dart' show fillingDomain;

import '../../core/public_suffixes.dart';
import '../../core/website_rules.dart';
import '../../models/identity.dart';
import '../../models/otp_account.dart';
import '../../models/passkey.dart';
import '../../models/payment_card.dart';
import '../../models/website_rule.dart';
import '../accounts/otp.dart';
import '../backup/two_factor_directory.dart';

/// The version of the copy and the index. The Swift and Kotlin readers
/// refuse any other, and ask for the app to be opened, which writes it again.
const autofillFormatVersion = 1;

/// Domains under which anyone can open a site or a workspace of their own,
/// such as `evil.okta.com` beside `acme.okta.com`. An account matches one of
/// them only on that exact host, so a code isn't offered to another tenant.
/// The readers see them with a leading `=`.
const sharedHosts = {
  'auth0.com',
  'okta.com',
  'onelogin.com',
  'slack.com',
  'wordpress.com',
  'zendesk.com',
  'atlassian.net',
  'github.io',
  'gitlab.io',
  'blogspot.com',
  'herokuapp.com',
  'netlify.app',
  'vercel.app',
  'pages.dev',
  'web.app',
  'firebaseapp.com',
  'appspot.com',
  'azurewebsites.net',
  'myshopify.com',
  'wixsite.com',
};

/// Whether [host] is one of [sharedHosts], or under one.
bool isSharedHost(String host) => sharedHosts.any((shared) => host == shared || host.endsWith('.$shared'));

/// One account the autofill side can fill.
class AutofillEntry {
  const AutofillEntry({
    required this.id,
    required this.issuer,
    required this.label,
    required this.kind,
    required this.algorithm,
    required this.digits,
    required this.period,
    required this.key,
    required this.domains,
  });

  final String id;
  final String issuer;
  final String label;

  /// TOTP or Steam; HOTP accounts are never filled.
  final OtpType kind;

  /// The canonical name, `SHA1`, `SHA224`, `SHA256`, `SHA384` or `SHA512`; `SHA1` for Steam.
  final String algorithm;

  /// 1 to 10; 5 for Steam.
  final int digits;

  /// Seconds per code, above 0.
  final int period;

  /// The secret's bytes, as [base32Decode] reads them.
  final Uint8List key;

  /// The hosts the account is filled on, and their subdomains; one starting
  /// with `=` only on itself (see [sharedHosts]).
  final List<String> domains;

  Map<String, Object?> toJson() => {
    'id': id,
    'issuer': issuer,
    'label': label,
    'kind': kind.name,
    'algorithm': algorithm,
    'digits': digits,
    'period': period,
    'key': base64.encode(key),
    'domains': domains,
  };

  /// What the index keeps of it: no label, which is often an email address, and no secret.
  Map<String, Object?> toIndexJson() => {'id': id, 'issuer': issuer, 'domains': domains};
}

/// [account] as the autofill side fills it, or null when it can't be filled:
/// an HOTP account, whose counter only the vault can move on, or one whose
/// secret, algorithm, digits or period make no code the Swift and Kotlin
/// code would make the same way. [linkedDomains] are those of the logins
/// linked to the account, already worked out, so its code is offered on the
/// page after their password.
AutofillEntry? autofillEntry(
  OtpAccount account, {
  TwoFactorDirectory? directory,
  PublicSuffixList? suffixes,
  List<String> linkedDomains = const [],
}) {
  if (account.kind == OtpType.hotp) return null;
  final Uint8List key;
  try {
    key = base32Decode(account.secret);
  } on FormatException {
    return null;
  }
  if (key.isEmpty || account.period <= 0) return null;
  final steam = account.kind == OtpType.steam;
  final algorithm = steam ? 'SHA1' : canonicalAlgorithm(account.algorithm);
  if (algorithm == null || algorithm.startsWith('SHA3')) return null;
  if (!steam && (account.digits < 1 || account.digits > 10)) return null;
  return AutofillEntry(
    id: account.id,
    issuer: account.issuer,
    label: account.label,
    kind: account.kind,
    algorithm: algorithm,
    digits: steam ? 5 : account.digits,
    period: account.period,
    key: key,
    domains: {
      ...autofillDomains(
        account.issuer,
        directory: directory,
        suffixes: suffixes,
        websites: account.websites ?? const [],
        rules: account.uris,
      ),
      ...linkedDomains,
    }.toList(),
  );
}

final _url = RegExp(r'^[a-z][a-z0-9+.-]*://([^/?#:]*)');
final _domain = RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]$');

/// A name of one label (`nas`) or an IPv6 address in brackets: one host, with no others under or beside it.
final _loneHost = RegExp(r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?|\[[0-9a-f:.]+\])$');

/// Whether [host], as a website is kept, is filled on itself alone, not even on its `www.`.
bool isLoneHost(String host) => _loneHost.hasMatch(host);

/// The hosts an account of [issuer] is filled on: the issuer itself when
/// it is a domain or a URL, the domain the 2FA directory's entry for the
/// service is under (see [registrableDomain], which [suffixes] decides), and
/// the [websites] the person gave it, as they are.
/// Hosts in [sharedHosts], and their subdomains, come with a leading `=`; a
/// suffix anyone can open a site under ([fillingDomain]) comes as `=` itself
/// and `=www.` itself.
List<String> autofillDomains(
  String issuer, {
  TwoFactorDirectory? directory,
  PublicSuffixList? suffixes,
  List<String> websites = const [],
  List<WebsiteRule>? rules,
}) {
  final domains = <String>[];
  void keep(String entry) {
    if (!domains.contains(entry)) domains.add(entry);
  }

  void add(String host) {
    var h = host.toLowerCase().trim();
    if (h.startsWith('www.')) h = h.substring(4);
    if (h.endsWith('.')) h = h.substring(0, h.length - 1);
    if (!_domain.hasMatch(h)) return;
    if (isSharedHost(h)) {
      keep('=$h');
    } else if (fillingDomain(h, suffixes: suffixes) == null) {
      // A suffix anyone can open a site under: itself alone, with its `www.` and without
      keep('=$h');
      keep('=www.$h');
    } else {
      keep(h);
    }
  }

  /// A website the person gave: [add], but for a lone host, which is kept for itself alone. An issuer's name of one word
  /// is no host, so only a website is read so.
  void addWebsite(String website) {
    final host = website.toLowerCase().trim();
    if (isLoneHost(host)) {
      keep('=$host');
    } else {
      add(website);
    }
  }

  final name = issuer.trim().toLowerCase();
  final url = _url.firstMatch(name);
  if (url != null) {
    add(url[1]!);
  } else if (_domain.hasMatch(name)) {
    add(name);
  }
  if (name.isNotEmpty && directory != null) {
    final entry = directory.findService(issuer);
    if (entry != null) add(registrableDomain(entry.domain, suffixes: suffixes));
  }
  if (rules == null) {
    websites.forEach(addWebsite);
  } else {
    // The websites with their rules: each rule says how its host fills on phones
    for (final domain in phoneDomains(
      rules,
      WebsiteKind.account,
      registrable: (host) => fillingDomain(host, suffixes: suffixes),
      isShared: isSharedHost,
    )) {
      if (!domain.startsWith('=')) {
        add(domain);
      } else if (_domain.hasMatch(domain.substring(1)) || isLoneHost(domain.substring(1))) {
        // As the rule says it: a Host rule on a `www.` host is that host, not the one without
        keep(domain);
      }
    }
  }
  return domains;
}

// Labels of government domains, which share their suffix between services and often are public suffixes
// themselves (service.gov.uk, nsw.gov.au, state.ma.us).
const _governmentLabels = {'gov', 'gouv', 'govt', 'gob', 'gv', 'go', 'state', 'admin', 'mil'};

/// The domain an organisation owns [host] under, for a 2FA directory entry
/// that names a subdomain: `mail.google.com` is filled on `accounts.google.com`
/// too, so the account gets `google.com`. A government host stays as it is,
/// since its parent belongs to many services. The Public Suffix List
/// ([suffixes]) decides the rest: a host under a suffix anyone can open a
/// site under (`alice.herokuapp.com`) is its own. Without the list, [host]
/// stays as it is, filled on itself and the hosts under it: guessed from
/// its last labels, a tenant's host the list knows and [sharedHosts]
/// doesn't (`alice.duckdns.org`) would be taken for its provider's, and
/// filled on every other tenant's. It never says null: what fills, or offers
/// to, asks [fillingDomain].
String registrableDomain(String host, {PublicSuffixList? suffixes}) {
  final labels = host.split('.');
  if (suffixes == null || labels.length <= 2 || labels.skip(1).any(_governmentLabels.contains)) return host;
  return suffixes.registrableDomain(host) ?? host;
}

/// The vault's autofill copy: the [entries] its accounts gave, and its
/// [passkeys] while passkeys are on, with their keys; [spaceNames] names the spaces the shared ones are in, by id. A copy without
/// `passkeys`, as every one before them, holds none; the version stays.
/// [cards] and [identities], while those are on, come with every detail;
/// a copy without them, as every one before, holds none.
Map<String, Object?> autofillCopy(
  String vaultId,
  List<AutofillEntry> entries, {
  List<Passkey> passkeys = const [],
  List<AutofillLogin> logins = const [],
  List<AutofillCard> cards = const [],
  List<AutofillIdentity> identities = const [],
  Map<String, String> spaceNames = const {},
}) => {
  'v': autofillFormatVersion,
  'vault': vaultId,
  'accounts': [for (final entry in entries) entry.toJson()],
  if (passkeys.isNotEmpty)
    'passkeys': [for (final passkey in passkeys) autofillPasskey(passkey, withKey: true, spaceName: spaceNames[passkey.spaceId])],
  if (logins.isNotEmpty) 'logins': [for (final login in logins) login.toJson()],
  if (cards.isNotEmpty) 'cards': [for (final card in cards) card.toJson()],
  if (identities.isNotEmpty) 'identities': [for (final identity in identities) identity.toJson()],
};

/// The vault's index, for suggestions shown before biometrics: ids, issuers
/// and domains, each passkey's site and account, never its key, each
/// login's name, username and domains, never its password or linked code,
/// each card's name, brand and last four digits, never its number, and each
/// identity's name alone.
Map<String, Object?> autofillIndex(
  String vaultId,
  List<AutofillEntry> entries, {
  List<Passkey> passkeys = const [],
  List<AutofillLogin> logins = const [],
  List<AutofillCard> cards = const [],
  List<AutofillIdentity> identities = const [],
  Map<String, String> spaceNames = const {},
}) => {
  'v': autofillFormatVersion,
  'vault': vaultId,
  'accounts': [for (final entry in entries) entry.toIndexJson()],
  if (passkeys.isNotEmpty)
    'passkeys': [for (final passkey in passkeys) autofillPasskey(passkey, withKey: false, spaceName: spaceNames[passkey.spaceId])],
  if (logins.isNotEmpty) 'logins': [for (final login in logins) login.toIndexJson()],
  if (cards.isNotEmpty) 'cards': [for (final card in cards) card.toIndexJson()],
  if (identities.isNotEmpty) 'identities': [for (final identity in identities) identity.toIndexJson()],
};

/// A login as the autofill side fills it (openspec: password-autofill): its
/// id, name, username and password, and the [domains] it is filled on, as
/// `loginDomains` works them out. A copy without `logins`, as every one
/// before them, holds none; the version stays. [totp] is the account linked
/// to the login, which the phone copies after the login is filled: only in
/// the copy, as an account of its own is, and only while that is on.
class AutofillLogin {
  const AutofillLogin({required this.id, required this.name, this.username, this.password, required this.domains, this.totp});

  final String id;
  final String name;
  final String? username;
  final String? password;
  final List<String> domains;
  final AutofillEntry? totp;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'username': ?username,
    'password': ?password,
    'domains': domains,
    'totp': ?totp?.toJson(),
  };

  /// What the index keeps of it: never the password.
  Map<String, Object?> toIndexJson() => {'id': id, 'name': name, 'username': ?username, 'domains': domains};
}

/// [passkey] as the provider reads it; its key only in the copy. A passkey of a shared space carries its `spaceId` and the space's
/// name as [spaceName] (`spaceName`, which the provider shows beside the site so it is told apart from the person's own); the
/// ones the member may not use are left out by the caller (`HiddenPasswords.canUsePasskey`), so the provider never sees them. An
/// older provider ignores both keys. A copy of a passkey is never written to carry a sign count: it stays 0.
Map<String, Object?> autofillPasskey(Passkey passkey, {required bool withKey, String? spaceName}) => {
  'credentialId': passkey.credentialId,
  'rpId': passkey.rpId,
  'rpName': ?passkey.rpName,
  'userHandle': passkey.userHandle,
  'userName': passkey.userName,
  'userDisplayName': ?passkey.userDisplayName,
  if (passkey.spaceId case final space? when space.isNotEmpty) ...{'spaceId': space, 'spaceName': ?spaceName},
  if (withKey) 'privateKey': passkey.privateKey,
};

/// The entries of [accounts] the autofill side can fill, in the vault's order.
List<AutofillEntry> autofillEntries(
  List<OtpAccount> accounts, {
  TwoFactorDirectory? directory,
  PublicSuffixList? suffixes,
  Map<String, List<String>> linkedDomains = const {},
}) => [
  for (final account in accounts)
    ?autofillEntry(account, directory: directory, suffixes: suffixes, linkedDomains: linkedDomains[account.id] ?? const []),
];

/// A payment card as the autofill side fills it into a payment form: every
/// detail in the copy, and in the index only what names it before
/// biometrics ([name], [brand] and the last four digits).
class AutofillCard {
  const AutofillCard({
    required this.id,
    required this.name,
    this.cardholder,
    this.number,
    this.brand,
    this.expMonth,
    this.expYear,
    this.code,
  });

  /// The card [card] gives; its number as digits. The PIN and the "valid from" month are never handed over.
  factory AutofillCard.of(PaymentCard card) => AutofillCard(
    id: card.id,
    name: card.name,
    cardholder: _text(card.cardholder),
    number: _text(card.number == null ? null : cardDigits(card.number!)),
    brand: _text(card.brand),
    expMonth: card.expMonth,
    expYear: cardYear(card.expYear),
    code: _text(card.code),
  );

  final String id;
  final String name;
  final String? cardholder;
  final String? number;
  final String? brand;
  final int? expMonth;
  final int? expYear;
  final String? code;

  /// The last four digits of the number, or all of a shorter one.
  String? get lastFour => number == null ? null : (number!.length <= 4 ? number : number!.substring(number!.length - 4));

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'cardholder': ?cardholder,
    'number': ?number,
    'brand': ?brand,
    'expMonth': ?expMonth,
    'expYear': ?expYear,
    'code': ?code,
  };

  Map<String, Object?> toIndexJson() => {'id': id, 'name': name, 'brand': ?brand, 'lastFour': ?lastFour};
}

/// An identity as the autofill side fills it into a contact or address form:
/// its names, company, email, phone, birth date and address. Its documents
/// and note are never handed over; the index holds the name alone.
class AutofillIdentity {
  const AutofillIdentity({
    required this.id,
    required this.name,
    this.title,
    this.givenName,
    this.middleName,
    this.familyName,
    this.company,
    this.email,
    this.phone,
    this.birthDate,
    this.address,
  });

  factory AutofillIdentity.of(Identity identity) => AutofillIdentity(
    id: identity.id,
    name: identity.name,
    title: _text(identity.title),
    givenName: _text(identity.givenName),
    middleName: _text(identity.middleName),
    familyName: _text(identity.familyName),
    company: _text(identity.company),
    email: _text(identity.email),
    phone: _text(identity.phone),
    birthDate: _text(identity.birthDate),
    address: identity.address == null || identity.address!.isEmpty ? null : identity.address,
  );

  final String id;
  final String name;
  final String? title;
  final String? givenName;
  final String? middleName;
  final String? familyName;
  final String? company;
  final String? email;
  final String? phone;

  /// `YYYY-MM-DD`, as the vault keeps it.
  final String? birthDate;
  final IdentityAddress? address;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'title': ?title,
    'givenName': ?givenName,
    'middleName': ?middleName,
    'familyName': ?familyName,
    'company': ?company,
    'email': ?email,
    'phone': ?phone,
    'birthDate': ?birthDate,
    if (address != null)
      'address': {
        if (address!.lines?.isNotEmpty ?? false) 'lines': address!.lines,
        'city': ?address!.city,
        'region': ?address!.region,
        'postalCode': ?address!.postalCode,
        'country': ?address!.country,
      },
  };

  Map<String, Object?> toIndexJson() => {'id': id, 'name': name};
}

String? _text(String? value) => value == null || value.trim().isEmpty ? null : value.trim();
