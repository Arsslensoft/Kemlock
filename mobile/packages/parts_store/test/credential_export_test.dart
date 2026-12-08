import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:credential_transfer/credential_transfer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock_parts/src/credential_export.dart';
import 'package:kemlock_ports/kemlock_ports.dart';

/// Answers the plugin's channel as its Kotlin class does, and notes what was asked.
class _Phone {
  _Phone(this.answer) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(credentialTransferChannel, (call) async {
      calls.add(call);
      return answer(call);
    });
  }

  final Object? Function(MethodCall call) answer;
  final calls = <MethodCall>[];

  void close() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(credentialTransferChannel, null);
}

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Phone phone;
  tearDown(() => phone.close());

  final export = PlayCredentialExport();

  test('registers each vault with the credential types and nothing of what it holds', () async {
    phone = _Phone((call) => null);

    await export.registerExports(
      const [ExportVault(vaultId: 'main'), ExportVault(vaultId: 'work', name: 'Work')],
      const {'basic-auth', 'totp'},
    );

    final call = phone.calls.single;
    expect(call.method, 'registerExports');
    final arguments = call.arguments as Map<Object?, Object?>;
    expect(arguments['entries'], [
      {'vaultId': 'main', 'account': null},
      {'vaultId': 'work', 'account': 'Work'},
    ]);
    expect(arguments['types'], unorderedEquals(['basic-auth', 'totp']));
    // The entry's secret id is made in Kotlin: Dart neither sends nor gets one
    expect(arguments.keys, unorderedEquals(['entries', 'types']));
  });

  test('asks the plugin to clear only what is registered, with nothing sent', () async {
    phone = _Phone((call) => null);

    await export.clearExports();

    expect(phone.calls.single.method, 'clearRegisteredExports');
    expect(phone.calls.single.arguments, isNull);
  });

  test('says a failed clear as a problem, and no plugin as unavailable', () async {
    phone = _Phone((call) => throw PlatformException(code: TransferErrorCodes.registerFailed));
    await expectLater(
      export.clearExports(),
      throwsA(isA<CredentialExportException>().having((e) => e.problem, 'problem', CredentialExportProblem.registerFailed)),
    );
    phone.close();

    phone = _Phone((call) => throw MissingPluginException());
    await expectLater(
      export.clearExports(),
      throwsA(isA<CredentialExportException>().having((e) => e.problem, 'problem', CredentialExportProblem.unavailable)),
    );
  });

  test('says each of the plugin error codes as its own problem', () async {
    const codes = {
      TransferErrorCodes.registerFailed: CredentialExportProblem.registerFailed,
      TransferErrorCodes.gone: CredentialExportProblem.gone,
      TransferErrorCodes.unavailable: CredentialExportProblem.unavailable,
      TransferErrorCodes.writeFailed: CredentialExportProblem.writeFailed,
      'somethingNew': CredentialExportProblem.unknown,
    };
    for (final MapEntry(key: code, value: problem) in codes.entries) {
      phone = _Phone((call) => throw PlatformException(code: code));

      await expectLater(
        export.answerExport('req', _bytes('{}')),
        throwsA(isA<CredentialExportException>().having((e) => e.problem, 'problem', problem)),
        reason: code,
      );
      phone.close();
    }
  });

  test('keeps nothing of the data or the error text in the exception it throws', () async {
    phone = _Phone((call) => throw PlatformException(code: TransferErrorCodes.gone, message: 'secret-in-a-message'));

    await expectLater(
      export.answerExport('req', _bytes('{"password":"hunter2-secret"}')),
      throwsA(isA<CredentialExportException>().having((e) => '$e', 'text', allOf(isNot(contains('secret')), isNot(contains('hunter2'))))),
    );
  });

  test('answers a request by its id with the JSON', () async {
    phone = _Phone((call) => null);

    await export.answerExport('req-1', _bytes('{"version":1}'));

    expect(phone.calls.single.method, 'answerExport');
    // The JSON goes as UTF-8 bytes, so that the Kotlin side can zero its copy
    expect(phone.calls.single.arguments, {'id': 'req-1', 'payload': _bytes('{"version":1}')});
  });

  test('reads the request that waited as a request, and nothing from a malformed one', () async {
    phone = _Phone(
      (call) => {
        'id': 'req-1',
        'vaultId': 'main',
        'app': '1Password',
        'package': 'com.onepassword',
        'types': ['basic-auth', 'passkey'],
      },
    );
    final request = await export.pendingExport();
    expect(request?.id, 'req-1');
    expect(request?.vaultId, 'main');
    expect(request?.app, '1Password');
    expect(request?.package, 'com.onepassword');
    expect(request?.types, {'basic-auth', 'passkey'});
    expect('$request', isNot(contains('basic-auth')));
    phone.close();

    phone = _Phone((call) => {'id': 'req-1'});
    expect(await export.pendingExport(), isNull);
    phone.close();

    phone = _Phone((call) => null);
    expect(await export.pendingExport(), isNull);
  });

  test('reads where the importer came from and whether it is a provider; a plugin that says nothing gives no warning', () async {
    phone = _Phone(
      (call) => {
        'id': 'req-1',
        'vaultId': 'main',
        'app': 'Importer',
        'package': 'com.example.importer',
        'types': ['basic-auth'],
        'fromStore': false,
        'provider': false,
      },
    );
    var request = (await export.pendingExport())!;
    expect(request.fromStore, isFalse);
    expect(request.provider, isFalse);
    phone.close();

    phone = _Phone(
      (call) => {
        'id': 'req-2',
        'vaultId': 'main',
        'app': 'Importer',
        'package': 'com.example.importer',
        'types': ['basic-auth'],
        'fromStore': true,
        'provider': null,
      },
    );
    request = (await export.pendingExport())!;
    expect(request.fromStore, isTrue);
    expect(request.provider, isNull, reason: 'the phone did not say, which is no warning');
    phone.close();

    phone = _Phone((call) => {'id': 'req-3', 'vaultId': 'main', 'app': 'Importer', 'package': 'com.example.importer', 'types': <String>[]});
    request = (await export.pendingExport())!;
    expect(request.fromStore, isTrue);
    expect(request.provider, isNull);
  });

  test('refusing a request that is gone is not an error, and no plugin is no request', () async {
    phone = _Phone((call) => throw PlatformException(code: TransferErrorCodes.gone));
    await export.refuseExport('req');
    phone.close();

    phone = _Phone((call) => throw MissingPluginException());
    await export.refuseExport('req');
    expect(await export.pendingExport(), isNull);
    await expectLater(
      export.registerExports(const [ExportVault(vaultId: 'main')], const {'basic-auth'}),
      throwsA(isA<CredentialExportException>().having((e) => e.problem, 'problem', CredentialExportProblem.unavailable)),
    );
  });

  test('hands on the requests that arrive while the app runs', () async {
    phone = _Phone((call) => null);
    final arrived = export.exportRequests.first;

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      credentialTransferChannel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('exportRequested', {
          'id': 'req-9',
          'vaultId': 'work',
          'app': 'Bitwarden',
          'package': 'com.x8bit.bitwarden',
          'types': ['totp'],
        }),
      ),
      (_) {},
    );

    final request = await arrived;
    expect(request.id, 'req-9');
    expect(request.vaultId, 'work');
    expect(request.types, {'totp'});
  });

  test('hands on the id of a request that ended on its own, and nothing for an id that is not text', () async {
    phone = _Phone((call) => null);
    final ended = export.exportClosed.take(1).toList();
    Future<void> push(Object? id) => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      credentialTransferChannel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('exportClosed', id)),
      (_) {},
    );

    await push(null);
    await push(42);
    await push('');
    await push('req-9');

    expect(await ended, ['req-9']);
  });

  test('skips a request that arrives malformed and goes on with the next, rather than ending the stream with an error', () async {
    phone = _Phone((call) => null);
    final seen = <String>[];
    final errors = <Object>[];
    final done = Completer<void>();
    export.exportRequests.listen(
      (request) {
        seen.add(request.id);
        if (seen.length == 2) {
          done.complete();
        }
      },
      onError: errors.add,
    );
    Future<void> push(Object? arguments) => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      credentialTransferChannel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('exportRequested', arguments)),
      (_) {},
    );
    Map<String, Object?> good(String id) => {'id': id, 'vaultId': 'main', 'app': 'A', 'package': 'com.a', 'types': ['totp']};

    await push(good('req-1'));
    await push({'id': 'req-bad'});
    await push('not a map');
    await push(null);
    await push(good('req-2'));
    await done.future;

    expect(seen, ['req-1', 'req-2']);
    expect(errors, isEmpty);
  });
}
