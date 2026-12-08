// The system's browser sheet as the creator of new credentials: the address it opens, the state it passes, and what a sheet that
// fails or closes without an answer becomes.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/account/encoding.dart';
import 'package:kemlock/features/settings/auto_lock.dart';
import 'package:kemlock/features/sync/account/browser_passkey_creator.dart';
import 'package:kemlock/features/sync/kemlock/km_sso.dart';
import 'package:kemlock/features/sync/kemlock/km_webauthn_create.dart';

import 'account_kit.dart';

class _FailingBrowser implements KmBrowserAuth {
  @override
  Future<Uri?> authenticate(Uri url, {required String state}) async => throw const KmBrowserFailure('no browser');

  @override
  Future<void> cancel() async {}
}

final _server = Uri.parse('https://kemlock.example/');
const _options = <String, Object?>{'challenge': 'Y2g'};

/// A page that seals its answer to another key than the request's: what an app that read the callback could at best make up.
class _StrangerBrowser implements KmBrowserAuth {
  @override
  Future<Uri?> authenticate(Uri url, {required String state}) =>
      sealedConnectorAnswer(KmConnectorKey().publicText, state, {'state': state, 'credential': newCredentialJson()});

  @override
  Future<void> cancel() async {}
}

/// A page that ignores `rk` and answers in the clear.
class _PlainBrowser implements KmBrowserAuth {
  @override
  Future<Uri?> authenticate(Uri url, {required String state}) async {
    final text = b64urlEncode(utf8.encode(jsonEncode({'state': state, 'credential': newCredentialJson()})));
    return Uri.parse('kemlock://sso?result=$text&state=$state');
  }

  @override
  Future<void> cancel() async {}
}

BrowserPasskeyCreator _creator2(KmBrowserAuth browser) =>
    BrowserPasskeyCreator(browser, random: (length) => Uint8List(length)..fillRange(0, length, 7));

BrowserPasskeyCreator _creator(FakeConnectorBrowser browser) =>
    BrowserPasskeyCreator(browser, random: (length) => Uint8List(length)..fillRange(0, length, 7));

void main() {
  test('opens the connector page for the server, with a fresh state the sheet is told to expect', () async {
    final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
    final made = await _creator(browser).create(_options, _server, prf: true);

    expect(made, isNotNull);
    expect(made!.credential['rawId'], isA<String>());
    final page = browser.opened.single;
    expect(page.origin, 'https://kemlock.example');
    expect(page.path, '/kem/v1/webauthn');
    final params = Uri.splitQueryString(page.fragment);
    expect(params['state'], browser.lastState);
    expect(browser.lastState, hasLength(32), reason: '24 random bytes, unpadded base64url');
  });

  test('the request names a one-time key, and only an answer sealed to it is read (M6)', () async {
    final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson(), 'prf': b64urlEncode(List.filled(32, 3))});
    final made = await _creator(browser).create(_options, _server, prf: true);

    expect(b64urlDecode(browser.lastRk!), hasLength(65), reason: 'an uncompressed P-256 point');
    expect(made!.prfOutput, List.filled(32, 3));
    // Each request has its own key
    final other = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
    await _creator(other).create(_options, _server, prf: true);
    expect(other.lastRk, isNot(browser.lastRk));
  });

  test('an answer sealed to another key, or in the clear, is not read (M6)', () async {
    final stranger = _StrangerBrowser();
    await expectLater(
      _creator2(stranger).create(_options, _server, prf: true),
      throwsA(isA<KmWebauthnError>().having((e) => e.issue, 'issue', KmWebauthnIssue.failed)),
    );

    final plain = _PlainBrowser();
    await expectLater(
      _creator2(plain).create(_options, _server, prf: true),
      throwsA(isA<KmWebauthnError>().having((e) => e.issue, 'issue', KmWebauthnIssue.connectorOld)),
    );
  });

  test('the key is wiped when the request ends, and the vault does not lock while the sheet is open (M5)', () async {
    final holds = AutoLockHolds();
    var duringSheet = false;
    final key = KmConnectorKey();
    final browser = FakeConnectorBrowser((page) {
      duringSheet = holds.isHeld;
      return {'credential': newCredentialJson()};
    });

    await BrowserPasskeyCreator(browser, holds: holds, makeKey: () => key).create(_options, _server, prf: true);

    expect(duringSheet, isTrue, reason: 'the browser sheet hides the app; the auto-lock is held meanwhile');
    expect(holds.isHeld, isFalse, reason: 'and let go after');
    // The wiped key opens nothing: its answer can no longer be read
    final afterwards = await sealedConnectorAnswer(key.publicText, 'state', {'state': 'state', 'credential': newCredentialJson()});
    await expectLater(kmReadCreationAnswer(afterwards, 'state', key), throwsA(isA<KmWebauthnError>()));
  });

  test('a page that says the key is already registered is told apart (exists)', () async {
    final browser = FakeConnectorBrowser((page) => {'error': 'exists'});

    await expectLater(
      _creator(browser).create(_options, _server, prf: true),
      throwsA(isA<KmWebauthnError>().having((e) => e.issue, 'issue', KmWebauthnIssue.exists)),
    );
  });

  test('a security key asks the page for no PRF output', () async {
    final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});
    await _creator(browser).create(_options, _server, prf: false);

    expect(Uri.splitQueryString(browser.opened.single.fragment)['prf'], '0');
  });

  test('a sheet closed without an answer is a dismissed prompt', () async {
    final browser = FakeConnectorBrowser((page) => null);

    expect(await _creator(browser).create(_options, _server, prf: true), isNull);
  });

  test('a page that says cancelled is a dismissed prompt too', () async {
    final browser = FakeConnectorBrowser((page) => {'error': 'cancelled'});

    expect(await _creator(browser).create(_options, _server, prf: true), isNull);
  });

  test('a sheet that cannot open is unavailable', () async {
    await expectLater(
      BrowserPasskeyCreator(_FailingBrowser()).create(_options, _server, prf: true),
      throwsA(isA<KmWebauthnError>().having((e) => e.issue, 'issue', KmWebauthnIssue.unavailable)),
    );
  });

  test('a server that is not https is refused before any sheet opens', () async {
    final browser = FakeConnectorBrowser((page) => {'credential': newCredentialJson()});

    await expectLater(_creator(browser).create(_options, Uri.parse('http://kemlock.example/'), prf: true), throwsA(isA<Object>()));
    expect(browser.opened, isEmpty);
  });

  test('cancel closes the sheet', () async {
    final browser = FakeConnectorBrowser((page) => null);
    await _creator(browser).cancel();

    expect(browser.cancels, 1);
  });
}
