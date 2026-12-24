import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:kemlock/platform/shared_items.dart';

/// A phone with nothing shared to it, for a test of an erase or a deletion: a channel nothing answers never ends in a
/// widget test's fake time, so neither would the removal.
List<Override> nothingShared() => [
  FakeSharedItems().asOverride,
  shareTempRootProvider.overrideWithValue(() async => Directory('${Directory.systemTemp.path}/kemlock-nothing-shared')),
];

/// Stands in for what other apps share to Klavidor: the item it was opened
/// with, those [send] delivers while it runs, and how often the app asked
/// the native side to [clear] what it keeps.
class FakeSharedItems implements SharedItems {
  FakeSharedItems({this.opening});

  /// What the app was opened with, handed over once.
  SharedArrival? opening;

  /// How many times [clear] was called.
  var clears = 0;

  /// Makes [clear] fail, as a native side that still holds something.
  var refusesClear = false;

  final _incoming = StreamController<SharedArrival>.broadcast();

  Override get asOverride => sharedItemsProvider.overrideWithValue(this);

  /// Another app shares [arrival] while the app runs.
  void send(SharedArrival arrival) => _incoming.add(arrival);

  @override
  Future<SharedArrival?> initial() async {
    final arrival = opening;
    opening = null;
    return arrival;
  }

  @override
  Stream<SharedArrival> get incoming => _incoming.stream;

  @override
  Future<void> clear() async {
    clears++;
    if (refusesClear) throw PlatformException(code: 'removeFailed');
  }
}
