// Two hosts renewing one token send it once.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/features/sync/kemlock/km_api.dart' show KmApi;
import 'package:kemlock/features/sync/one_renewal_client.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/platform/network.dart' show AnswerTooLarge;

import 'kemlock/km_signed_in_vault.dart';
import 'sync_screen_kit.dart';

void main() {
  test('a second renewal of the same token gets the first’s answer', () async {
    final answer = Completer<http.Response>();
    var sent = 0;
    final server = MockClient((request) {
      sent++;
      return answer.future;
    });
    final url = Uri.parse('https://kem.example.com/kem/v1/auth/token');
    const body = '{"grantType":"refresh_token","refreshToken":"r1"}';

    final first = OneRenewalClient(server).post(url, body: body);
    final second = OneRenewalClient(server).post(url, body: body);
    answer.complete(http.Response('{"accessToken":"a2"}', 200));

    expect((await first).body, '{"accessToken":"a2"}');
    expect((await second).body, '{"accessToken":"a2"}');
    expect(sent, 1);
    // Nothing is kept: the next one is sent
    await OneRenewalClient(server).post(url, body: body);
    expect(sent, 2);
  });

  test('an answer longer than any of the server’s is dropped, and not kept', () async {
    var sent = 0;
    final server = MockClient((request) async {
      sent++;
      return http.Response('x' * (KmApi.maxJsonBytes + 1), 200);
    });
    final url = Uri.parse('https://kem.example.com/kem/v1/auth/token');
    const body = '{"grantType":"refresh_token","refreshToken":"r2"}';

    await expectLater(OneRenewalClient(server).post(url, body: body), throwsA(isA<AnswerTooLarge>()));
    await expectLater(OneRenewalClient(server).post(url, body: body), throwsA(isA<AnswerTooLarge>()));
    expect(sent, 2);
  });

  test('a renewal that hangs is joined for a while only, so the retry goes out', () async {
    var sent = 0;
    final server = MockClient((request) {
      sent++;
      return sent == 1 ? Completer<http.Response>().future : Future.value(http.Response('{}', 200));
    });
    final url = Uri.parse('https://kem.example.com/kem/v1/auth/token');
    const body = '{"grantType":"refresh_token","refreshToken":"r3"}';
    OneRenewalClient client() => OneRenewalClient(server, joinedFor: const Duration(milliseconds: 20));

    unawaited(client().post(url, body: body));
    unawaited(client().post(url, body: body));
    await Future<void>.delayed(Duration.zero);
    expect(sent, 1);

    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect((await client().post(url, body: body)).statusCode, 200);
    expect(sent, 2);
  });

  testWidgets('the hosts the app makes for one vault send one renewal for one token', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await tester.runAsync(() async {
      final signedIn = await SignedInVault.on(kit);
      // The later one renews first: the earlier one waits for no later host, reads the same token and asks with it
      final earlier = signedIn.host();
      final later = signedIn.host();
      final out = [signedIn.signOut(later)];
      await signedIn.asked();
      out.add(signedIn.signOut(earlier));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(signedIn.renewals, 1);

      signedIn.answer();
      await Future.wait(out);
      expect(signedIn.renewals, 1);
    });
  });
}
