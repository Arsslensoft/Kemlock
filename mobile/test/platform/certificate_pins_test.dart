// Every request is sent with the certificate trusted for its own server, and no other.
import 'dart:io';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/crypto/bytes.dart' show b64, randomBytes;
import 'package:kemlock/features/sync/attachment_downloads.dart';
import 'package:kemlock/features/sync/kemlock_setup.dart' show kemlockCertificateProbeProvider;
import 'package:kemlock/features/sync/spaces_sheet.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/features/sync/webdav.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/platform/network.dart';
import 'package:kemlock/platform/pinned_http.dart';
import 'package:kemlock/vault/attachment_store.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock_core/core/storage/key_value_store.dart';

import '../fakes/fake_attachments.dart';
import '../features/sync/account/account_kit.dart' show accountTarget, accountUserId;
import '../features/sync/kemlock/fake_kemlock_server.dart';
import '../features/sync/kemlock/km_signed_in_vault.dart';
import '../features/sync/sync_screen_kit.dart';
import '../helpers/test_app.dart' show t;

void main() {
  test('each server is reached with its own certificate, one trusted later over the saved one', () async {
    final pins = CertificatePins(KeyValueStore.memory());
    final used = <String?>[];
    final client = OriginPinnedClient(
      pins,
      (pin) => MockClient((request) async {
        used.add(pin);
        return http.Response('', 200);
      }),
      fallback: 'OLD',
    );
    final server = Uri.parse('https://Dav.example.com/files/');

    await client.get(server);
    pins.trust(server, 'NEW');
    await client.get(Uri.parse('https://dav.example.com:443/other'));
    await client.get(Uri.parse('https://dav.example.com:8443/'));

    // The saved certificate was confirmed for the first server alone: another port is another server
    expect(used, ['OLD', 'NEW', null]);
  });

  test('the saved certificate of one server is never accepted from another', () async {
    final used = <String?>[];
    final client = OriginPinnedClient(
      CertificatePins(KeyValueStore.memory()),
      (pin) => MockClient((request) async {
        used.add(pin);
        return http.Response('', 200);
      }),
      fallback: 'SAVED',
    );

    await client.get(Uri.parse('https://kem.example.com/kem/v1/config'));
    await client.get(Uri.parse('https://id.example.com/.well-known/assetlinks.json'));
    await client.get(Uri.parse('https://kem.example.com/kem/v1/config'));

    expect(used, ['SAVED', null, 'SAVED']);
  });

  test('deleting a vault leaves the phone’s trusted certificates, and an erase of every vault removes them', () {
    final store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    final server = Uri.parse('https://kem.example.com');
    CertificatePins(store).trust(server, 'AB12');

    vaults.removeVaultData(mainVault);
    expect(CertificatePins(store).pinFor(server), 'AB12');

    vaults.removeAllVaults();
    expect(CertificatePins(store).pinFor(server), isNull);
  });

  test('a certificate taken back is refused, whatever a saved target names, until it is trusted again', () {
    final pins = CertificatePins(KeyValueStore.memory());
    final server = Uri.parse('https://kem.example.com');
    expect(pins.trustedFor(server, 'SAVED'), 'SAVED');

    pins.trust(server, 'NEW');
    expect(pins.trustedFor(server, 'SAVED'), 'NEW');
    pins.takeBack(server);
    expect(pins.trustedFor(server, 'SAVED'), isNull);
    expect(pins.pinFor(server), isNull);

    pins.trust(server, 'AGAIN');
    expect(pins.trustedFor(server, 'SAVED'), 'AGAIN');
  });

  test('a certificate goes when the last vault stops using its server', () {
    final pins = CertificatePins(KeyValueStore.memory());
    final server = Uri.parse('https://dav.example.com/files/');
    const vaults = [mainVault, 'work'];
    pins.trust(server, 'AB12');

    // Trusted, and not saved in any settings yet
    pins.keep(mainVault, const [], vaults: vaults);
    expect(pins.pinFor(server), 'AB12');

    pins.keep(mainVault, [server], vaults: vaults);
    pins.keep('work', [server], vaults: vaults);
    pins.keep(mainVault, const [], vaults: vaults);
    expect(pins.pinFor(server), 'AB12', reason: 'the other vault still uses it');
    // The other vault is deleted
    pins.keep('work', const [], vaults: [mainVault]);
    expect(pins.pinFor(server), isNull);
    expect(pins.trustedFor(server, 'SAVED'), 'SAVED', reason: 'nothing is left of it');
  });

  test('a certificate trusted in a setup that was left goes at the next start, and one in use stays', () {
    final store = KeyValueStore.memory();
    final used = Uri.parse('https://used.example.com');
    final left = Uri.parse('https://left.example.com');
    final taken = Uri.parse('https://taken.example.com');
    CertificatePins(store)
      ..trust(used, 'A')
      ..trust(left, 'B')
      ..takeBack(taken)
      ..keep(mainVault, [used], vaults: [mainVault]);

    final next = CertificatePins(store)..sweep();
    expect(next.pinFor(used), 'A');
    expect(next.pinFor(left), isNull);
    expect(next.trustedFor(taken, 'SAVED'), isNull);
  });

  test('taking a certificate back closes the connections made with it, to its server only', () async {
    final pins = CertificatePins(KeyValueStore.memory());
    final closed = <String>[];
    final made = <String?>[];
    final client = OriginPinnedClient(pins, (pin) {
      made.add(pin);
      return _Closing(() => closed.add('$pin'));
    });
    final first = Uri.parse('https://one.example.com');
    final second = Uri.parse('https://two.example.com');
    pins
      ..trust(first, 'ONE')
      ..trust(second, 'TWO');
    await client.get(first);
    await client.get(second);

    pins.takeBack(first);
    expect(closed, ['ONE']);
    await client.get(first);
    expect(made, ['ONE', 'TWO', null]);
    client.close();
  });

  testWidgets('the WebDAV file, a space and the attached files are reached with their server’s certificate', (tester) async {
    final kit = SyncSheetKit(ownNetwork: true);
    final net = _Network(kit.server.client);
    await kit.pump(
      tester,
      showSyncSheet,
      syncHost: true,
      overrides: [...net.overrides, attachmentStoreProvider.overrideWithValue(FakeAttachmentStore())],
    );
    final pins = kit.container.read(certificatePinsProvider)
      ..trust(Uri.parse(folder), 'DAV')
      ..trust(Uri.parse(_spaceFolder), 'SPACE');
    await kit.save(
      SyncSettings(
        personal: _target(folder, syncFile),
        spaces: [Space(id: 'team', name: 'Team', target: _target(_spaceFolder, 'team.json'), joinedAt: 1)],
      ),
    );
    await _until(tester, () => net.to('dav.example.com').isNotEmpty && net.to('spaces.example.com').isNotEmpty);
    expect(net.to('dav.example.com').toSet(), {'DAV'});
    expect(net.to('spaces.example.com').toSet(), {'SPACE'});

    net.requests.clear();
    kit.container.read(attachmentDownloadsProvider.notifier).want(
      mainVault,
      const DavAccount(url: folder, username: 'me', password: 'app-pw'),
      [NoteAttachment(id: 'a1', name: 'a1.txt', size: 1, key: b64(randomBytes(32)), addedAt: 1)],
    );
    await _until(tester, () => net.to('dav.example.com', path: 'a1').isNotEmpty);
    expect(net.to('dav.example.com').toSet(), {'DAV'});

    // The settings were saved, so the certificates are these servers' until the last vault stops using them
    await kit.save(const SyncSettings());
    expect(pins.pinFor(Uri.parse(folder)), isNull);
    expect(pins.pinFor(Uri.parse(_spaceFolder)), isNull);
  });

  testWidgets('the server’s background sync and live socket use its certificate, and taking it back closes the socket', (tester) async {
    final kit = SyncSheetKit(ownNetwork: true);
    final kemlock = FakeKemlockServer(userId: accountUserId)..checkTokens = false;
    final net = _Network(kemlock.client);
    await kit.pump(tester, showSyncSheet, syncHost: true, overrides: net.overrides);
    final pins = kit.container.read(certificatePinsProvider)..trust(Uri.parse(accountTarget.home.url), 'KEM');

    await tester.runAsync(() => signInVault(kit, kemlock, account: true));
    await kit.save(const SyncSettings(kemlock: accountTarget));
    await _until(tester, () => net.to('kem.example.com').isNotEmpty && kit.live.current != null);
    expect(net.to('kem.example.com').toSet(), {'KEM'});
    expect(kit.live.current!.pin, 'KEM');

    // As the factory the sheets, the account's creation and the old server of a move take their clients from does
    await tester.runAsync(() => kit.container.read(kemlockClientFactoryProvider)(null).get(Uri.parse('${accountTarget.home.url}/factory')));
    expect(net.to('kem.example.com', path: '/factory'), ['KEM']);

    final socket = kit.live.current!;
    pins.takeBack(Uri.parse(accountTarget.home.url));
    await _until(tester, () => socket.closed && kit.live.current != null);
    expect(kit.live.current!.pin, isNull);
  });

  // The offers a saved connection makes, then a new start: what the person trusted there stays
  testWidgets('a certificate trusted on the sync sheet, for the saved folder, is still trusted at the next start', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet, overrides: [kemlockCertificateProbeProvider.overrideWithValue((server) async => 'AB12')]);
    await kit.save(SyncSettings(personal: _target(folder, syncFile)));
    await kit.open(tester);
    kit.sync.setScopeStatus(personalScope, const ScopeStatus(problem: SyncProblem.network));
    await tester.pumpAndSettle();
    expect(CertificatePins(kit.kv).pinFor(Uri.parse(folder)), isNull);

    await tapButton(tester, t('kemlock.cert.trust'));

    expect((CertificatePins(kit.kv)..sweep()).pinFor(Uri.parse(folder)), 'AB12');
  });

  testWidgets('a certificate trusted on a saved space’s card is still trusted at the next start', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSpacesSheet, overrides: [kemlockCertificateProbeProvider.overrideWithValue((server) async => 'AB12')]);
    await kit.save(
      SyncSettings(
        spaces: [Space(id: 'team', name: 'Team', target: _target(_spaceFolder, 'team.json'), joinedAt: 1)],
      ),
    );
    await kit.open(tester);
    kit.sync.setScopeStatus('team', const ScopeStatus(problem: SyncProblem.network));
    await tester.pumpAndSettle();

    await tapButton(tester, t('kemlock.cert.trust'));

    expect((CertificatePins(kit.kv)..sweep()).pinFor(Uri.parse(_spaceFolder)), 'AB12');
  });

  test('what talks to a person’s server takes its client from the providers that hold its certificate', () {
    final unpinned = RegExp(r'\b(gatedClientProvider|plainClientProvider)\b|(^|[^\w.])WebDav\(');
    final found = [
      for (final folder in ['lib/app', 'lib/features/sends', 'lib/features/spaces', 'lib/features/sync'])
        for (final file in Directory(folder).listSync(recursive: true).whereType<File>())
          if (file.path.endsWith('.dart') && !file.path.endsWith('sync_store.dart'))
            for (final line in file.readAsLinesSync())
              if (!line.trimLeft().startsWith('//') && unpinned.hasMatch(line)) '${file.path}: ${line.trim()}',
    ];
    expect(found, isEmpty);
  });
}

const _spaceFolder = 'https://spaces.example.com/files/me/Team/';

SyncTarget _target(String url, String file) => SyncTarget(
  dav: DavAccount(url: url, username: 'me', password: 'app-pw'),
  file: file,
  key: b64(randomBytes(32)),
);

/// Lets the app's own work go on until [done], for a few seconds at most.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

/// The app's two makers of plain clients, each noting which certificate every request was sent with.
class _Network {
  _Network(this.server);

  final http.Client server;

  final requests = <({String host, String path, String? pin})>[];

  /// The certificates the requests to [host] were sent with, in order.
  List<String?> to(String host, {String path = ''}) => [
    for (final request in requests)
      if (request.host == host && request.path.contains(path)) request.pin,
  ];

  List<Override> get overrides => [
    plainClientProvider.overrideWithValue(() => _Noting(this, null)),
    plainPinnedClientFactoryProvider.overrideWithValue((pin) => _Noting(this, pin)),
  ];
}

class _Noting extends http.BaseClient {
  _Noting(this.net, this.pin);

  final _Network net;
  final String? pin;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    net.requests.add((host: request.url.host, path: request.url.path, pin: pin));
    return net.server.send(request);
  }
}

class _Closing extends http.BaseClient {
  _Closing(this.onClose);

  final void Function() onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async => http.StreamedResponse(const Stream.empty(), 200);

  @override
  void close() => onClose();
}
