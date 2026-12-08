/// Cards and identities AutoFill saved from a form while the vault was
/// locked, as they wait in the vault's inbox (the Android autofill service's
/// `FormInbox`).
///
/// The autofill side can't open the vault, so it seals each record to the
/// vault's inbox key, as it does a login (`login_inbox.dart`), in a file of
/// its own named `card-<uuid>.json` or `identity-<uuid>.json`:
///
/// ```text
/// {"v": 1, "kind": "card" | "identity", "epk": base64(ephemeral public point, 65 bytes),
///  "nonce": base64(12 bytes), "ct": base64(AES-256-GCM ciphertext || tag)}
/// key = HKDF-SHA-256(ikm = ECDH(ephemeral, inbox key),
///                    salt = epk || inbox public point,
///                    info = "kemlock-card-inbox-v1" | "kemlock-identity-inbox-v1", 32 bytes)
/// plaintext = the record's JSON, see [FormInboxRecord]
/// ```
///
/// The outer `kind` tells the app which info opens the file before it is
/// opened. A version from before cards and identities tries such a file as a
/// passkey, fails, and leaves it where it is.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../crypto/aes_gcm.dart';
import '../../crypto/bytes.dart';
import '../../crypto/p256.dart';
import '../../models/identity.dart';
import '../../models/payment_card.dart';
import '../passkeys/passkey_inbox.dart' show InboxFileError, hkdfSha256, inboxVersion;

/// The HKDF info of a card file's key.
const cardInboxInfo = 'kemlock-card-inbox-v1';

/// The HKDF info of an identity file's key.
const identityInboxInfo = 'kemlock-identity-inbox-v1';

/// The outer `kind` of a card file.
const cardInboxKind = 'card';

/// The outer `kind` of an identity file.
const identityInboxKind = 'identity';

/// The `source` a card or identity saved from a form carries, as a login does.
const formInboxSource = 'autofill';

/// The kind an inbox [file] says it holds, `card` or `identity`; null for any other file.
String? formFileKind(String file) {
  try {
    final json = jsonDecode(file);
    if (json is Map<String, Object?> && (json['kind'] == cardInboxKind || json['kind'] == identityInboxKind)) {
      return json['kind']! as String;
    }
  } catch (_) {
    // Not JSON: not a form file
  }
  return null;
}

/// Whether an inbox [file] holds a card or an identity, which only [openFormRecord] opens.
bool isFormFile(String file) => formFileKind(file) != null;

/// What waits in the inbox: a card or an identity saved after a form was sent.
sealed class FormInboxRecord {
  const FormInboxRecord({required this.id, required this.name, required this.at});

  /// Reads a record; throws [FormatException] for one that is neither kind, or has no id or name.
  factory FormInboxRecord.fromJson(Map<String, Object?> json) {
    String text(String key) =>
        json[key] is String && (json[key]! as String).isNotEmpty ? json[key]! as String : throw FormatException('no $key');
    String? optional(String key) => json[key] is String && (json[key]! as String).trim().isNotEmpty ? (json[key]! as String).trim() : null;
    int? number(String key) => json[key] is num ? (json[key]! as num).toInt() : null;
    final at = number('at') ?? 0;
    switch (json['kind']) {
      case cardInboxKind:
        return CardInboxRecord(
          id: text('id'),
          name: text('name'),
          cardholder: optional('cardholder'),
          number: text('number'),
          expMonth: number('expMonth'),
          expYear: number('expYear'),
          code: optional('code'),
          at: at,
        );
      case identityInboxKind:
        final address = json['address'] is Map<String, Object?> ? IdentityAddress.fromJson(json['address']! as Map<String, Object?>) : null;
        return IdentityInboxRecord(
          id: text('id'),
          name: text('name'),
          title: optional('title'),
          givenName: optional('givenName'),
          middleName: optional('middleName'),
          familyName: optional('familyName'),
          company: optional('company'),
          email: optional('email'),
          phone: optional('phone'),
          birthDate: optional('birthDate'),
          address: address == null || address.isEmpty ? null : address,
          at: at,
        );
      default:
        throw const FormatException('not a card or identity record');
    }
  }

  /// The id the item takes in the vault.
  final String id;
  final String name;

  /// Epoch ms it was saved.
  final int at;

  /// The outer `kind` of the file, which says which info opens it.
  String get kind;

  /// The record's JSON, in the order Kotlin writes it.
  Map<String, Object?> toJson();
}

/// A card saved from a form: its number as digits, and what the form had of the rest.
class CardInboxRecord extends FormInboxRecord {
  const CardInboxRecord({
    required super.id,
    required super.name,
    this.cardholder,
    required this.number,
    this.expMonth,
    this.expYear,
    this.code,
    required super.at,
  });

  final String? cardholder;
  final String number;
  final int? expMonth;
  final int? expYear;
  final String? code;

  @override
  String get kind => cardInboxKind;

  @override
  Map<String, Object?> toJson() => {
    'kind': kind,
    'id': id,
    'name': name,
    'cardholder': ?cardholder,
    'number': number,
    'expMonth': ?expMonth,
    'expYear': ?expYear,
    'code': ?code,
    'at': at,
  };

  /// The card a saved record becomes: its number as digits, the expiry as the vault keeps it, and no brand.
  PaymentCard toCard() => PaymentCard(
    id: id,
    name: name,
    cardholder: cardholder,
    number: cardDigits(number),
    expMonth: expMonth,
    expYear: cardYear(expYear),
    code: code,
    source: formInboxSource,
    addedAt: at,
  );

  // Never the number or the code, should a record end up in a log.
  @override
  String toString() => 'CardInboxRecord($id, $name)';
}

/// An identity saved from a form.
class IdentityInboxRecord extends FormInboxRecord {
  const IdentityInboxRecord({
    required super.id,
    required super.name,
    this.title,
    this.givenName,
    this.middleName,
    this.familyName,
    this.company,
    this.email,
    this.phone,
    this.birthDate,
    this.address,
    required super.at,
  });

  final String? title;
  final String? givenName;
  final String? middleName;
  final String? familyName;
  final String? company;
  final String? email;
  final String? phone;
  final String? birthDate;
  final IdentityAddress? address;

  @override
  String get kind => identityInboxKind;

  @override
  Map<String, Object?> toJson() => {
    'kind': kind,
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
    if (address != null) 'address': address!.toJson(),
    'at': at,
  };

  Identity toIdentity() => Identity(
    id: id,
    name: name,
    title: title,
    givenName: givenName,
    middleName: middleName,
    familyName: familyName,
    company: company,
    email: email,
    phone: phone,
    birthDate: birthDate,
    address: address,
    source: formInboxSource,
    addedAt: at,
  );

  // Never the details, should a record end up in a log.
  @override
  String toString() => 'IdentityInboxRecord($id, $name)';
}

Uint8List _fileKey(String info, Uint8List shared, Uint8List epk, Uint8List recipient) =>
    hkdfSha256(shared, salt: Uint8List.fromList([...epk, ...recipient]), info: Uint8List.fromList(utf8.encode(info)));

String _infoOf(String kind) => kind == cardInboxKind ? cardInboxInfo : identityInboxInfo;

/// [record] sealed to the inbox key whose public point is [recipient]. The
/// [ephemeral] key and [nonce] are fresh unless given, as the fixtures do.
Future<String> sealFormRecord(FormInboxRecord record, Uint8List recipient, {P256KeyPair? ephemeral, Uint8List? nonce}) async {
  final eph = ephemeral ?? newP256KeyPair();
  final key = _fileKey(_infoOf(record.kind), p256SharedSecret(eph.d, recipient), eph.point, recipient);
  final sealed = await aesGcmEncrypt(key, utf8.encode(jsonEncode(record.toJson())), nonce: nonce);
  return jsonEncode({'v': inboxVersion, 'kind': record.kind, 'epk': b64(eph.point), 'nonce': b64(sealed.nonce), 'ct': b64(sealed.ct)});
}

/// Opens a card or identity [file] with the [inbox] key. Throws [InboxFileError] for one
/// that isn't such a file of this version, doesn't open, or holds no record.
Future<FormInboxRecord> openFormRecord(String file, P256KeyPair inbox) async {
  final Map<String, Object?> json;
  try {
    json = jsonDecode(file) as Map<String, Object?>;
  } catch (_) {
    throw const InboxFileError('not JSON');
  }
  final kind = json['kind'];
  if (json['v'] != inboxVersion || (kind != cardInboxKind && kind != identityInboxKind)) {
    throw const InboxFileError('not a card or identity file of this version');
  }
  try {
    final epk = unb64(json['epk']! as String);
    final key = _fileKey(_infoOf(kind! as String), p256SharedSecret(inbox.d, epk), epk, inbox.point);
    final plain = await aesGcmDecrypt(key, unb64(json['nonce']! as String), unb64(json['ct']! as String));
    final record = FormInboxRecord.fromJson(jsonDecode(utf8.decode(plain)) as Map<String, Object?>);
    // A file sealed as one kind can't hold the other
    if (record.kind != kind) throw const FormatException('kind mismatch');
    return record;
  } catch (_) {
    throw const InboxFileError('does not open');
  }
}
