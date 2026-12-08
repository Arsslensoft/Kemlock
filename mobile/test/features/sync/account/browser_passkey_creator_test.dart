// The system's browser sheet as the creator of new credentials: the address it opens, the state it passes, and what a sheet that
// fails or closes without an answer becomes.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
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

BrowserPasskeyCreator _creator(FakeConnectorBrowser browser) => BrowserPasskeyCreator(browser, random: (length) => Uint8List(length)..fillRange(0, length, 7));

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
