import 'dart:async';
import 'dart:io';
import 'package:calorix/features/tier1/estimate_recovery.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/portion_fixtures.dart';

class _Cloud implements RecoveryCloud {
  String account = 'owner';
  String state = 'missing';
  final calls = <String>[];
  @override
  Future<String> owner({required bool signIn}) async {
    expect(signIn, isFalse);
    return account;
  }

  @override
  Future<void> schedule(String attemptId) =>
      throw StateError('recursive schedule');
  @override
  Future<Map<String, dynamic>> analyze(String path, {required bool consent}) =>
      throw StateError('legacy call');
  @override
  Future<Map<String, dynamic>> request(PhotoAttempt attempt,
      {String? photoPath,
      required Future<bool> Function() stillCurrent}) async {
    expect(await stillCurrent(), isTrue);
    calls.add(photoPath == null ? 'status' : 'photo');
    if (state == 'offline') throw const SocketException('offline');
    return {
      'state': photoPath == null ? state : 'ready',
      'estimate': portionAnalysis()
    };
  }
}

void main() {
  test('alert registration and recovery share startup and can retry failure',() async {
    final gate = Completer<void>();
    var starts = 0;
    final initialize = PhotoCloudInitializer(() async {
      if (++starts == 1) await gate.future;
    });
    final first = expectLater(initialize(), throwsStateError);
    final second = expectLater(initialize(), throwsStateError);
    gate.completeError(StateError('initialization failed'));
    await Future.wait([first, second]);
    expect(starts,1);
    await initialize();
    expect(starts,2);
  });

  late Directory root;
  late Tier1MealStore store;
  late PhotoAttempt attempt;
  late _Cloud cloud;
  final now = DateTime.utc(2026, 12, 11);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('estimate-');
    store = Tier1MealStore(root);
    final path = await store.retainGalleryPhoto('one',
        File('assets/images/chicken_rice_bowl_square.jpg').readAsBytesSync());
    cloud = _Cloud();
    attempt = PhotoAttempt.create('owner', now, 1);
    await store.save(
        Tier1Meal(id: 'one', capturedAt: now, name: 'Photo', photoPath: path)
            .withConsent()
            .withAttempt(attempt));
  });
  tearDown(() => root.delete(recursive: true));
  Future<bool> run([int minutes = 1]) => backgroundEstimate(
      Tier1MealStore(root),
      attempt.id,
      cloud,
      () => now.add(Duration(minutes: minutes)));

  test(
      'worker sends only after a missing status and leaves the UI as sole writer',
      () async {
    expect(await run(), isTrue);
    expect(cloud.calls, ['status', 'photo']);
    final meal = (await store.load()).single;
    expect(meal.attempt?.id, attempt.id);
    expect(meal.revision, 1);
    expect(meal.analysis, isNull);
  });
  for (final state in ['ready', 'failed', 'expired', 'processing', 'offline']) {
    test('worker does not resend when status is $state', () async {
      cloud.state = state;
      expect(await run(), state != 'offline');
      expect(cloud.calls, ['status']);
    });
  }
  test('a changed account, expired grant or deleted meal stops the worker',
      () async {
    cloud.account = 'someone else';
    expect(await run(), isTrue);
    cloud.account = 'owner';
    expect(await run(10), isTrue);
    await store.delete('one');
    expect(await run(), isTrue);
    expect(cloud.calls, isEmpty);
  });
}
