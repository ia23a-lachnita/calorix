import 'dart:async';
import 'dart:io';
import 'package:calorix/features/tier1/estimate_recovery.dart';
import 'package:calorix/features/tier1/estimate_schedule.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workmanager/workmanager.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'support/portion_fixtures.dart';

class _Tasks implements Workmanager {
  late Invocation registration;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName != #registerOneOffTask) {
      return super.noSuchMethod(invocation);
    }
    registration = invocation;
    return Future<void>.value();
  }
}

class _Cloud implements RecoveryCloud {
  String account = 'owner';
  String state = 'missing';
  final calls = <String>[];
  EstimateDispatch dispatch = EstimateDispatch.sendNow;
  Object? scheduleError;
  final scheduleCalls = <String>[];
  @override
  Future<String> owner({required bool signIn}) async {
    expect(signIn, isFalse);
    return account;
  }

  @override
  Future<EstimateDispatch> schedule(String attemptId) async {
    scheduleCalls.add(attemptId);
    if (scheduleError != null) throw scheduleError!;
    return dispatch;
  }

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
  test('alert registration and recovery share startup and can retry failure',
      () async {
    final gate = Completer<void>();
    var starts = 0;
    final initialize = PhotoCloudInitializer(() async {
      if (++starts == 1) await gate.future;
    });
    final first = expectLater(initialize(), throwsStateError);
    final second = expectLater(initialize(), throwsStateError);
    gate.completeError(StateError('initialization failed'));
    await Future.wait([first, second]);
    expect(starts, 1);
    await initialize();
    expect(starts, 2);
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

  test('initial resolve schedules then sends now by default', () async {
    final meal = (await store.load()).single;
    final result =
        await resolveEstimate(store, meal, cloud, () => now, initial: true);
    expect(result['mealName'], isNotNull);
    expect(cloud.scheduleCalls, [attempt.id]);
    expect(cloud.calls, ['photo']);
  });

  test(
      'an offline-queued dispatch waits without an immediate request and '
      'keeps the attempt id', () async {
    cloud.dispatch = EstimateDispatch.queuedOffline;
    final meal = (await store.load()).single;
    await expectLater(
        resolveEstimate(store, meal, cloud, () => now, initial: true),
        throwsA(isA<EstimateWaiting>()));
    expect(cloud.calls, isEmpty);
    final stored = (await store.load()).single;
    expect(stored.attempt?.id, attempt.id);
    expect(await run(), isTrue);
    expect(cloud.scheduleCalls, [attempt.id]);
    expect(cloud.calls, ['status', 'photo']);
  });

  test('a scheduling failure still sends now', () async {
    cloud.scheduleError = StateError('workmanager unavailable');
    final meal = (await store.load()).single;
    final result =
        await resolveEstimate(store, meal, cloud, () => now, initial: true);
    expect(result['mealName'], isNotNull);
    expect(cloud.calls, ['photo']);
  });

  test('a VPN alone can mask a disconnected phone', () {
    expect(likelyOffline([ConnectivityResult.none]), isTrue);
    expect(likelyOffline([ConnectivityResult.vpn]), isTrue);
    for (final path in [
      ConnectivityResult.wifi,
      ConnectivityResult.mobile,
      ConnectivityResult.ethernet
    ]) {
      expect(likelyOffline([ConnectivityResult.vpn, path]), isFalse);
      expect(likelyOffline([path]), isFalse);
    }
  });

  test(
      'queued worker waits for a path and checks the same request again on transient failure',
      () async {
    var probes = 0;
    final waits = <Duration>[];
    final done = await runQueuedEstimate(
        checkOffline: () async => ++probes <= 2,
        pause: (duration) async => waits.add(duration),
        checkEstimate: () async {
          cloud.state = cloud.calls.isEmpty ? 'offline' : 'missing';
          return run();
        });
    expect(done, isTrue);
    expect(probes, 3);
    expect(waits, [
      const Duration(seconds: 1),
      const Duration(seconds: 1),
      const Duration(seconds: 2)
    ]);
    expect(cloud.calls, ['status', 'status', 'photo']);
    expect(cloud.scheduleCalls, isEmpty);
  });

  test('a VPN hiding transport cannot hang a worker or bypass expiry',
      () async {
    var waits = 0;
    final done = await runQueuedEstimate(
        checkOffline: () async => true,
        pause: (_) async {
          waits++;
        },
        checkEstimate: () => run(10));
    expect(done, isTrue);
    expect(waits, 30);
    expect(cloud.calls, isEmpty);
  });

  test(
      'worker falls back to status on plugin errors and bounds transient retries',
      () async {
    cloud.state = 'offline';
    final done = await runQueuedEstimate(
        checkOffline: () async => throw StateError('plugin'),
        pause: (_) async {},
        checkEstimate: () => run());
    expect(done, isFalse);
    expect(cloud.calls, ['status', 'status']);
  });

  for (final offline in [true, false]) {
    test(
        'WorkManager request uses the right priority, delay and ID (offline: $offline)',
        () async {
      final tasks = _Tasks();
      await registerEstimateTask(tasks, attempt.id, offline: offline);
      final call = tasks.registration;
      expect(call.positionalArguments, [
        'tier1-photo-estimate-${attempt.id}',
        offline ? 'tier1-photo-queued' : 'tier1-photo-estimate'
      ]);
      final args = call.namedArguments;
      expect(args[#expedited], offline);
      expect(args[#outOfQuotaPolicy],
          offline ? OutOfQuotaPolicy.runAsNonExpeditedWorkRequest : null);
      expect(args[#initialDelay],
          offline ? Duration.zero : const Duration(seconds: 15));
      expect(args[#existingWorkPolicy], ExistingWorkPolicy.keep);
      expect(args[#inputData], {'attempt': attempt.id});
      expect((args[#constraints] as Constraints).networkType,
          NetworkType.connected);
    });
  }

  group('decideEstimateDispatch scheduling policy', () {
    test('a fast offline hint queues without touching the online schedule',
        () async {
      final calls = <String>[];
      final result = await decideEstimateDispatch('a1',
          offlineHint: () async => true,
          queueOffline: (id) async => calls.add('queue:$id'),
          scheduleOnline: (id) async => calls.add('online:$id'));
      expect(result, EstimateDispatch.queuedOffline);
      expect(calls, ['queue:a1']);
    });

    test('an online hint uses the normal schedule', () async {
      final calls = <String>[];
      final result = await decideEstimateDispatch('a1',
          offlineHint: () async => false,
          queueOffline: (id) async => calls.add('queue:$id'),
          scheduleOnline: (id) async => calls.add('online:$id'));
      expect(result, EstimateDispatch.sendNow);
      expect(calls, ['online:a1']);
    });

    test('a failed hint falls back to the online schedule', () async {
      final calls = <String>[];
      final result = await decideEstimateDispatch('a1',
          offlineHint: () async => throw StateError('plugin failure'),
          queueOffline: (id) async => calls.add('queue:$id'),
          scheduleOnline: (id) async => calls.add('online:$id'));
      expect(result, EstimateDispatch.sendNow);
      expect(calls, ['online:a1']);
    });

    test('a failed offline registration falls back to the online schedule',
        () async {
      final calls = <String>[];
      final result = await decideEstimateDispatch('a2',
          offlineHint: () async => true,
          queueOffline: (id) async => throw StateError('registration failed'),
          scheduleOnline: (id) async => calls.add('online:$id'));
      expect(result, EstimateDispatch.sendNow);
      expect(calls, ['online:a2']);
    });
  });
}
