import 'dart:async';
import 'dart:io';
import 'package:calorix/features/tier1/analysis_failure.dart';
import 'package:calorix/features/tier1/estimate_recovery.dart';
import 'package:calorix/features/tier1/estimate_schedule.dart';
import 'package:calorix/features/tier1/estimate_signal.dart';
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
  int signIns = 0;
  bool offline = false;
  bool signedOut = false;
  Future<void> Function()? duringLogin;
  void Function()? beforeUpload;
  final requests = <PhotoAttempt>[];
  String state = 'missing';
  bool stateForPhoto = false;
  final calls = <String>[];
  EstimateDispatch dispatch = EstimateDispatch.sendNow;
  Object? scheduleError;
  Object? requestError;
  final scheduleCalls = <String>[];
  @override
  Future<String?> owner({required bool signIn}) async {
    if (signIn) {
      signIns++;
      if (offline) throw const SocketException('offline');
      await duringLogin?.call();
      signedOut = false;
    }
    return signedOut ? null : account;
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
    if (photoPath != null) beforeUpload?.call();
    expect(await stillCurrent(), isTrue);
    requests.add(attempt);
    calls.add(photoPath == null ? 'status' : 'photo');
    if (state == 'offline') throw const SocketException('offline');
    if (requestError != null) throw requestError!;
    return {
      'state': photoPath == null || stateForPhoto ? state : 'ready',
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
  final signals = <String>[];
  setUp(signals.clear);
  Future<bool> run([int minutes = 1]) => backgroundEstimate(
      Tier1MealStore(root),
      attempt.id,
      cloud,
      () => now.add(Duration(minutes: minutes)), onReady: signals.add);

  Future<Tier1Meal> firstPhoto() async {
    cloud.account = 'a' * 64;
    cloud.signedOut = true;
    attempt = PhotoAttempt.create(await photoConsentOwner(store, cloud), now, 2);
    await store.save((await store.load()).single.withAttempt(attempt));
    return (await store.load()).single;
  }

  test('first offline photo queues before login and recovers after a retry',
      () async {
    final meal = await firstPhoto();
    cloud.dispatch = EstimateDispatch.queuedOffline;
    cloud.offline = true;
    await expectLater(
        resolveEstimate(store, meal, cloud, () => now, initial: true),
        throwsA(isA<EstimateWaiting>()));
    expect(cloud.scheduleCalls, [attempt.id]);
    expect(cloud.signIns, 0);
    expect(cloud.calls, isEmpty);
    expect(await run(), isFalse);
    cloud.offline = false;
    expect(await run(), isTrue);
    expect(cloud.calls, ['status', 'photo']);
    expect(cloud.signIns, 2);
    for (final request in cloud.requests) {
      expect(request.toJson(), {...attempt.toJson(), 'owner': cloud.account});
    }
    expect((await store.load()).single.attempt!.toJson(), attempt.toJson());
    cloud.calls.clear();
    cloud.account = 'b' * 64;
    expect(await run(), isTrue);
    expect(cloud.calls, isEmpty);
    expect(cloud.signIns, 2);
    cloud.account = 'a' * 64;
    cloud.state = 'ready';
    await resolveEstimate(Tier1MealStore(root), meal, cloud,
        () => now.add(const Duration(hours: 2)), statusOnly: true);
    expect(cloud.calls, ['status']);
  });

  test('unbound alerts, stale meals and expired requests never start login',
      () async {
    final meal = await firstPhoto();
    await expectLater(
        resolveEstimate(store, meal, cloud, () => now, statusOnly: true),
        throwsA(isA<EstimateWaiting>()));
    expect(await run(10), isTrue);
    await store.delete(meal.id);
    expect(await run(), isTrue);
    expect(cloud.signIns, 0);
    expect(cloud.calls, isEmpty);
  });

  File firstOwner() => File('${root.path}/.first_anonymous_owner');

  test('new consent after sign-out cannot reassign a previous attempt', () async {
    await firstPhoto();
    expect(await run(), isTrue);
    cloud.calls.clear();
    cloud.signedOut = true;
    cloud.account = 'b' * 64;
    expect(await run(), isTrue);
    expect(cloud.signIns, 1);
    expect(await photoConsentOwner(store, cloud), cloud.account);
    expect(cloud.signIns, 2);
    expect(await run(), isTrue);
    expect(cloud.calls, isEmpty);
    expect(await firstOwner().readAsString(), 'a' * 64);
  });

  test('a conflicting concurrent binding wins without being overwritten',
      () async {
    await firstPhoto();
    cloud.duringLogin = () async {
      await firstOwner().writeAsString('b' * 64, flush: true);
    };
    expect(await run(), isTrue);
    expect(await firstOwner().readAsString(), 'b' * 64);
    expect(cloud.calls, isEmpty);
  });

  test('incomplete or corrupted binding cannot send or start a new login',
      () async {
    await firstPhoto();
    for (final bytes in [<int>[], [0xff], 'invalid'.codeUnits]) {
      await firstOwner().writeAsBytes(bytes);
      expect(await run(), isTrue);
      expect(await firstOwner().readAsBytes(), bytes);
    }
    expect(cloud.signIns, 0);
    expect(cloud.calls, isEmpty);
  });

  test('deleting a photo during sign-in stops the request', () async {
    await firstPhoto();
    cloud.duringLogin = () => store.delete('one');
    expect(await run(), isTrue);
    expect(cloud.signIns, 1);
    expect(cloud.calls, isEmpty);
    expect(await firstOwner().exists(), isFalse);
  });

  test('the upload deadline is enforced after preparing photo bytes', () async {
    var time = now;
    cloud.beforeUpload = () => time = now.add(const Duration(minutes: 10));
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time), isTrue);
    expect(cloud.calls, ['status']);
  });

  test('a photo never sent in time alerts without an upload or sign-in',
      () async {
    final alerts = <(String, bool)>[];
    final done = await backgroundEstimate(
        store, attempt.id, cloud, () => now.add(const Duration(minutes: 10)),
        alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed)));
    expect(done, isTrue);
    expect(cloud.calls, ['status']);
    expect(cloud.signIns, 0);
    expect(alerts, [(attempt.id, true)]);
  });

  test(
      'after the window failure alerts, processing is silent and transport errors retry',
      () async {
    final alerts = <(String, bool)>[];
    final time = now.add(const Duration(minutes: 10));
    cloud.state = 'failed';
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isTrue);
    expect(alerts, [(attempt.id, true)]);
    expect(cloud.calls, ['status']);

    cloud.calls.clear();
    cloud.state = 'processing';
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isFalse);
    expect(alerts, [(attempt.id, true)]);

    cloud.calls.clear();
    cloud.requestError = const SocketException('offline');
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isFalse);
    expect(cloud.calls, ['status']);
    expect(alerts, [(attempt.id, true)]);
  });

  test('inside the window only a definite failure alerts', () async {
    final alerts = <(String, bool)>[];
    for (final state in ['ready', 'processing', 'failed']) {
      cloud.state = state;
      expect(
          await backgroundEstimate(store, attempt.id, cloud, () => now,
              alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
          isTrue);
      expect(alerts, state == 'failed' ? [(attempt.id, true)] : isEmpty);
    }
    cloud.state = 'failed';
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => now,
            alert: (_, {required failed, name, kcal}) => throw StateError('no display')),
        isTrue);
  });

  test('ready status alerts and stale or future attempts end quietly',
      () async {
    final alerts = <(String, bool)>[];
    final time = now.add(const Duration(minutes: 10));
    cloud.state = 'ready';
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isTrue);
    expect(alerts, [(attempt.id, false)]);
    expect(cloud.calls, ['status']);

    cloud.calls.clear();
    expect(
        await backgroundEstimate(
            store, attempt.id, cloud, () => now.add(const Duration(hours: 24)),
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isTrue);
    expect(
        await backgroundEstimate(store, attempt.id, cloud,
            () => now.subtract(const Duration(seconds: 1)),
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isTrue);
    expect(cloud.calls, isEmpty);
    expect(alerts, [(attempt.id, false)]);
  });

  test('ready background alerts pass the estimate name and kcal',
      () async {
    final alerts = <(String, bool, String?, double?)>[];
    final time = now.add(const Duration(minutes: 10));
    cloud.state = 'ready';
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id,
                    {required bool failed,
                    String? name,
                    double? kcal}) async =>
                alerts.add((id, failed, name, kcal))),
        isTrue);
    expect(alerts, [
      (attempt.id, false, 'Portion meal', 427.50000000000006)
    ]);
    expect(cloud.calls, ['status']);
  });

  test('failed background alerts pass no estimate details', () async {
    final alerts = <(String, bool, String?, double?)>[];
    final time = now.add(const Duration(minutes: 10));
    cloud.state = 'failed';
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id,
                    {required bool failed,
                    String? name,
                    double? kcal}) async =>
                alerts.add((id, failed, name, kcal))),
        isTrue);
    expect(alerts, [(attempt.id, true, null, null)]);
  });

  test('edited and deleted meals stay silent', () async {
    final alerts = <(String, bool)>[];
    final time = now.add(const Duration(minutes: 10));
    final edited = (await store.load()).single.withRevision(2);
    await store.save(edited);
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isTrue);
    await store.delete(edited.id);
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => time,
            alert: (id, {required failed, name, kcal}) async => alerts.add((id, failed))),
        isTrue);
    expect(alerts, isEmpty);
    expect(cloud.calls, isEmpty);
  });

  test(
      'worker sends only after a missing status and leaves the UI as sole writer',
      () async {
    expect(await run(), isTrue);
    expect(cloud.calls, ['status', 'photo']);
    expect(signals, [attempt.id]);
    final meal = (await store.load()).single;
    expect(meal.attempt?.id, attempt.id);
    expect(meal.revision, 1);
    expect(meal.analysis, isNull);
  });
  for (final state in ['ready', 'failed', 'expired', 'processing', 'offline']) {
    test('worker does not resend when status is $state', () async {
      cloud.state = state;
      expect(await run(), state != 'offline');
      expect(signals, state == 'ready' ? [attempt.id] : isEmpty);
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
    expect(cloud.calls, ['status']);
    expect(cloud.signIns, 0);
  });

  test('worker completion survives an unavailable receiver', () async {
    final done = await backgroundEstimate(store, attempt.id, cloud, () => now,
        onReady: (_) => throw StateError('UI has closed'));
    expect(done, isTrue);
    expect(cloud.calls, ['status', 'photo']);
  });

  test('worker completion delivers just the ID and releases the port', () async {
    for (var i = 0; i < 2; i++) {
      final next = estimateReadySignals().first.timeout(const Duration(seconds: 3));
      signalEstimateReady(attempt.id);
      expect(await next, attempt.id);
      signalEstimateReady(attempt.id); // UI closed
    }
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
    // Too late to send: ask for the result only.
    expect(cloud.calls, ['status']);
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
        'tier1-photo-estimate-${attempt.id}-0',
        offline ? 'tier1-photo-queued' : 'tier1-photo-estimate'
      ]);
      final args = call.namedArguments;
      expect(args[#expedited], offline);
      expect(args[#outOfQuotaPolicy],
          offline ? OutOfQuotaPolicy.runAsNonExpeditedWorkRequest : null);
      expect(args[#initialDelay],
          offline ? Duration.zero : const Duration(seconds: 15));
      expect(args[#existingWorkPolicy], ExistingWorkPolicy.keep);
      expect(args[#inputData], {'attempt': attempt.id, 'round': 0});
      expect(args[#tag], 'tier1-photo-estimate-${attempt.id}');
      expect((args[#constraints] as Constraints).networkType,
          NetworkType.connected);
    });
  }

  test('a later round gets a unique name, the shared tag and its round input',
      () async {
    final tasks = _Tasks();
    await registerEstimateTask(tasks, attempt.id, offline: true, round: 4);
    final call = tasks.registration;
    expect(call.positionalArguments, [
      'tier1-photo-estimate-${attempt.id}-4',
      queuedEstimateTask,
    ]);
    final args = call.namedArguments;
    expect(args[#inputData], {'attempt': attempt.id, 'round': 4});
    expect(args[#tag], 'tier1-photo-estimate-${attempt.id}');
    expect(args[#expedited], true);
    expect(args[#existingWorkPolicy], ExistingWorkPolicy.keep);
    expect(args[#outOfQuotaPolicy],
        OutOfQuotaPolicy.runAsNonExpeditedWorkRequest);
    expect((args[#constraints] as Constraints).networkType,
        NetworkType.connected);
  });

  for (final (round, polls) in [(0, 30), (1, 60), (10, 60)]) {
    test('queued round $round polls for up to $polls seconds', () async {
      final waits = <Duration>[];
      final done = await runQueuedEstimate(
        round: round,
        checkOffline: () async => true,
        checkEstimate: () async => true,
        pause: (duration) async => waits.add(duration),
      );
      expect(done, isTrue);
      expect(waits, List.filled(polls, const Duration(seconds: 1)));
    });
  }

  test('a failed round waits until 60 s before registering the next round',
      () async {
    var time = now;
    final waits = <Duration>[];
    final registered = <int>[];
    final done = await runQueuedEstimateRound(
      round: 0,
      now: () => time,
      checkOffline: () async => false,
      checkEstimate: () async => false,
      pause: (duration) async {
        waits.add(duration);
        time = time.add(duration);
      },
      canContinue: () async => true,
      registerNext: (round) async {
        expect(time.difference(now), const Duration(seconds: 60));
        registered.add(round);
      },
    );
    expect(done, isTrue);
    expect(waits, [
      const Duration(seconds: 2),
      const Duration(seconds: 58),
    ]);
    expect(registered, [1]);
  });

  test('no next round is registered after round 10', () async {
    final registered = <int>[];
    final done = await runQueuedEstimateRound(
      round: 10,
      now: () => now,
      checkOffline: () async => false,
      checkEstimate: () async => false,
      pause: (_) async {},
      canContinue: () async => true,
      registerNext: (round) async => registered.add(round),
    );
    expect(done, isTrue);
    expect(registered, isEmpty);
  });

  test('no next round is registered after a result', () async {
    final registered = <int>[];
    final done = await runQueuedEstimateRound(
      round: 0,
      now: () => now,
      checkOffline: () async => false,
      checkEstimate: () async => true,
      pause: (_) async {},
      canContinue: () async => true,
      registerNext: (round) async => registered.add(round),
    );
    expect(done, isTrue);
    expect(registered, isEmpty);
  });

  for (final change in ['window', 'deleted', 'edited']) {
    test('no next round after the $change', () async {
      var time = now;
      if (change == 'window') {
        time = now.add(const Duration(minutes: 10));
      } else if (change == 'deleted') {
        await store.delete('one');
      } else {
        await store.save((await store.load()).single.withRevision(2));
      }
      final registered = <int>[];
      final done = await runQueuedEstimateRound(
        round: 0,
        now: () => time,
        checkOffline: () async => false,
        checkEstimate: () async => false,
        pause: (duration) async => time = time.add(duration),
        canContinue: () => estimateStillSendable(store, attempt.id, time),
        registerNext: (round) async => registered.add(round),
      );
      expect(done, isTrue);
      expect(registered, isEmpty);
    });
  }

  test('a failed next-round registration returns false', () async {
    final done = await runQueuedEstimateRound(
      round: 0,
      now: () => now,
      checkOffline: () async => false,
      checkEstimate: () async => false,
      pause: (_) async {},
      canContinue: () async => true,
      registerNext: (round) async => throw StateError('quota exhausted'),
    );
    expect(done, isFalse);
  });

  test('an attempt is still sendable only with its revision and time left',
      () async {
    expect(await estimateStillSendable(store, attempt.id, now), isTrue);
    expect(
        await estimateStillSendable(
            store, attempt.id, now.add(const Duration(minutes: 10))),
        isFalse);
    expect(await estimateStillSendable(store, 'invalid', now), isFalse);
    await store.save((await store.load()).single.withRevision(2));
    expect(await estimateStillSendable(store, attempt.id, now), isFalse);
  });

  test('an offline-queued send asks for a reminder', () async {
    cloud.dispatch = EstimateDispatch.queuedOffline;
    final meal = (await store.load()).single;
    final reminders = <PhotoAttempt>[];
    await expectLater(
        resolveEstimate(store, meal, cloud, () => now,
            initial: true,
            scheduleReminder: (attempt) async => reminders.add(attempt)),
        throwsA(isA<EstimateWaiting>()));
    expect(reminders, hasLength(1));
    expect(reminders.single.id, attempt.id);
    expect(reminders.single.started, attempt.started);
  });

  test('a failing reminder never changes queued or sent results', () async {
    cloud.dispatch = EstimateDispatch.queuedOffline;
    final meal = (await store.load()).single;
    await expectLater(
        resolveEstimate(store, meal, cloud, () => now,
            initial: true,
            scheduleReminder: (_) =>
                throw StateError('notifications unavailable')),
        throwsA(isA<EstimateWaiting>()));
    expect((await store.load()).single.attempt?.id, attempt.id);
    cloud.dispatch = EstimateDispatch.sendNow;
    final result = await resolveEstimate(store, meal, cloud, () => now,
        initial: true,
        scheduleReminder: (_) =>
            throw StateError('notifications unavailable'));
    expect(result['mealName'], isNotNull);
    expect(cloud.calls, ['photo']);
  });

  test('a submitted photo that is processing clears the reminder once',
      () async {
    cloud
      ..state = 'processing'
      ..stateForPhoto = true;
    final cleared = <String>[];
    await expectLater(
        resolveEstimate(store, (await store.load()).single, cloud, () => now,
            initial: true,
            pause: (_) async {},
            clearReminder: (id) async => cleared.add(id)),
        throwsA(isA<EstimateWaiting>()));
    expect(cloud.calls.where((call) => call == 'photo'), hasLength(1));
    expect(cleared, [attempt.id]);
  });

  test('processing seen by a status check clears the reminder once', () async {
    cloud.state = 'processing';
    final cleared = <String>[];
    await expectLater(
        resolveEstimate(store, (await store.load()).single, cloud, () => now,
            statusOnly: true,
            pause: (_) async {},
            clearReminder: (id) async => cleared.add(id)),
        throwsA(isA<EstimateWaiting>()));
    expect(cloud.calls.first, 'status');
    expect(cleared, [attempt.id]);
  });

  test('foreground result, failure and changed attempt clear the reminder',
      () async {
    final cleared = <String>[];
    Future<void> clear(String id) async => cleared.add(id);
    cloud.state = 'ready';
    final meal = (await store.load()).single;
    final result =
        await resolveEstimate(store, meal, cloud, () => now, clearReminder: clear);
    expect(result['mealName'], isNotNull);
    expect(cleared, [attempt.id]);

    cleared.clear();
    cloud.state = 'failed';
    await expectLater(
        resolveEstimate(store, meal, cloud, () => now, clearReminder: clear),
        throwsA(isA<AnalysisFailure>()));
    expect(cleared, [attempt.id]);

    cleared.clear();
    cloud.state = 'ready';
    await store.save(meal.withRevision(2));
    await expectLater(
        resolveEstimate(store, (await store.load()).single, cloud, () => now,
            clearReminder: clear),
        throwsA(isA<Exception>()));
    expect(cleared, [attempt.id]);
  });

  test('background settlement clears the reminder and transport failure keeps it',
      () async {
    final cleared = <String>[];
    Future<void> clear(String id) async => cleared.add(id);
    Future<bool> check(String state, {int minutes = 1}) {
      cloud.state = state;
      return backgroundEstimate(
          store, attempt.id, cloud, () => now.add(Duration(minutes: minutes)),
          clearReminder: clear);
    }

    expect(await check('processing'), isTrue);
    expect(cleared, [attempt.id]);
    cleared.clear();
    expect(await check('ready'), isTrue);
    expect(cleared, [attempt.id]);
    cleared.clear();
    expect(await check('failed'), isTrue);
    expect(cleared, [attempt.id]);
    cleared.clear();
    expect(await check('offline'), isFalse);
    expect(cleared, isEmpty);
    cleared.clear();
    expect(await check('missing', minutes: 10), isTrue);
    expect(cleared, [attempt.id]);
  });

  test('edited or deleted meals clear the reminder when the job settles',
      () async {
    final cleared = <String>[];
    Future<void> clear(String id) async => cleared.add(id);
    await store.save((await store.load()).single.withRevision(2));
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => now,
            clearReminder: clear),
        isTrue);
    expect(cleared, [attempt.id]);
    cleared.clear();
    await store.delete('one');
    expect(
        await backgroundEstimate(store, attempt.id, cloud, () => now,
            clearReminder: clear),
        isTrue);
    expect(cleared, [attempt.id]);
  });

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
