// The client the servers are talked to through, over a real socket.

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/platform/pinned_http.dart';

/// A server that closes a connection a moment after each answer, as Apache does with one that is idle for 5 seconds. In
/// its own isolate, so that it goes on while the test's is busy.
Future<void> _serve(SendPort started) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  started.send(server.port);
  server.listen(
    (socket) => socket.listen((_) {
      socket.write('HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok');
      Timer(const Duration(milliseconds: 50), socket.destroy);
    }, onError: (Object _) {}),
  );
}

void main() {
  test('a connection the server closed while the app was busy is not used again', () async {
    final started = ReceivePort();
    final server = await Isolate.spawn(_serve, started.sendPort);
    addTearDown(() => server.kill(priority: Isolate.immediate));
    final url = Uri.parse('http://127.0.0.1:${await started.first}');
    final client = pinnedHttpClient();
    addTearDown(client.close);
    for (var i = 0; i < 5; i++) {
      expect((await client.get(url)).body, 'ok');
      // Busy with no turn of the event loop, as when it checks the signatures of many spaces
      final busy = Stopwatch()..start();
      while (busy.elapsedMilliseconds < 200) {}
    }
  });
}
