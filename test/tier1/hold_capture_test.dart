import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:calorix/features/tier1/hold_capture.dart';
import 'package:calorix/features/tier1/local_meal.dart';
import 'package:calorix/features/tier1/local_meal_store.dart';
import 'package:calorix/features/tier1/pilot_support_screens.dart';
import 'package:calorix/features/tier1/tier1_app.dart';
import 'package:calorix/shared/services/camera_service.dart';
import '../scan/support/fake_camera_service.dart';

class _PhotoStore extends Tier1MealStore {
  _PhotoStore() : super(Directory('.'));
  final records = <Tier1Meal>[];
  final photoSaved = Completer<void>();

  @override
  Future<String> retainCapture(String id, String source) async =>
      '/tier1-hold-capture-fixture.jpg';

  @override
  Future<List<Tier1Meal>> load() async => List.of(records);

  @override
  Future<void> save(Tier1Meal value) async {
    final index = records.indexWhere((m) => m.id == value.id);
    final saved =
        value.withRevision(index < 0 ? 1 : records[index].revision + 1);
    if (index < 0) {
      records.add(saved);
    } else {
      records[index] = saved;
    }
    if (!photoSaved.isCompleted) photoSaved.complete();
  }
}

class _DelayedCamera extends FakeCameraService {
  final permission = Completer<bool>();

  @override
  Future<bool> hasPermission() {
    hasPermissionCallCount++;
    return permission.future;
  }
}

class _PhotoCamera extends FakeCameraService {
  _PhotoCamera(this.bytes);
  final Uint8List bytes;

  @override
  Future<XFile?> captureStill() async {
    captureCount++;
    return XFile.fromData(bytes,
        path: 'tier1-hold-capture-memory-fixture.jpg',
        mimeType: 'image/jpeg');
  }
}

class _RecoveringCamera extends _PhotoCamera implements GalleryRecovery {
  _RecoveringCamera(super.bytes);
  final recovery = Completer<XFile?>();

  @override
  Future<XFile?> recoverGalleryImage() => recovery.future;
}

class _FakeHoldCapture implements HoldCapture {
  _FakeHoldCapture({this.supported = true, this.permitted = true});
  bool supported;
  bool permitted;
  bool enabled = false;
  HoldGesture? currentGesture;
  int statusCalls = 0;
  int permissionOpens = 0;
  int enableCalls = 0;
  bool? lastEnabledValue;
  final _gestures = StreamController<HoldGesture>.broadcast();

  @override
  Future<HoldCaptureStatus> status() async {
    statusCalls++;
    return HoldCaptureStatus(
        supported: supported,
        permitted: permitted,
        enabled: supported && permitted && enabled);
  }

  @override
  Future<bool> setEnabled(bool value) async {
    enableCalls++;
    lastEnabledValue = value;
    if (!value) {
      enabled = false;
      return false;
    }
    if (!supported || !permitted) return false;
    enabled = true;
    return true;
  }

  @override
  Future<void> openPermission() async {
    permissionOpens++;
  }

  @override
  Future<HoldGesture?> current() async => currentGesture;

  @override
  Stream<HoldGesture> get gestures => _gestures.stream;

  void emit(HoldGesture gesture) {
    currentGesture = gesture;
    _gestures.add(gesture);
  }

  void dispose() {
    unawaited(_gestures.close());
  }
}

Future<void> _start(WidgetTester t, _PhotoStore store, FakeCameraService camera,
    _FakeHoldCapture hold) async {
  await t.pumpWidget(Tier1App(
      store: store, camera: camera, holdCapture: hold));
  await t.pumpAndSettle();
}

Future<void> _until(WidgetTester t, bool Function() completed) async {
  final elapsed = Stopwatch()..start();
  while (!completed()) {
    if (elapsed.elapsed > const Duration(seconds: 60)) {
      throw TimeoutException('Hold capture pipeline did not complete');
    }
    await t.pump(const Duration(milliseconds: 16));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
  }
}

void _lifecycle(WidgetTester t, bool foreground) {
  final states = foreground
      ? [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed
        ]
      : [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused
        ];
  for (final state in states) {
    t.binding.handleAppLifecycleStateChanged(state);
  }
}

const _holding = HoldGesture(
    id: 'g1', phase: HoldGesturePhase.holding, armed: true);
const _released = HoldGesture(
    id: 'g1', phase: HoldGesturePhase.released, armed: true);

void main() {
  late Uint8List jpeg;
  setUpAll(() {
    jpeg = File('assets/images/coffee-oatmeal.jpg').readAsBytesSync();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  });

  testWidgets('release after the visible preview takes exactly one photo',
      (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);

    hold.emit(_holding);
    await t.pump();
    await t.pumpAndSettle();
    expect(find.text('Release to take the photo'), findsOneWidget);
    expect(find.text('Slide away to cancel'), findsOneWidget);

    hold.emit(_released);
    await _until(t, () => store.photoSaved.isCompleted);
    await t.pumpAndSettle();

    expect(camera.captureCount, 1);
    expect(store.records.length, 1);
    expect(find.text('Release to take the photo'), findsNothing);
  });

  testWidgets('release before the preview is visible takes no photo',
      (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);

    hold.emit(_holding);
    hold.emit(_released);
    await t.pump();
    await t.pumpAndSettle();

    expect(camera.captureCount, 0);
    expect(store.records, isEmpty);
    expect(find.text('Release to take the photo'), findsNothing);
    expect(find.byKey(const ValueKey('tab-content-2')), findsOneWidget);
  });

  testWidgets('release while the camera is still opening takes no photo',
      (t) async {
    final store = _PhotoStore(), camera = _DelayedCamera();
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);

    hold.emit(_holding);
    await t.pumpAndSettle();
    expect(find.text('Release to take the photo'), findsOneWidget);

    hold.emit(_released);
    await t.pumpAndSettle();
    expect(camera.captureCount, 0);
    expect(store.records, isEmpty);

    camera.permission.complete(true);
    await t.pumpAndSettle();
    expect(camera.captureCount, 0);
    expect(store.records, isEmpty);
  });

  testWidgets('sliding away cancels and takes no photo', (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);

    hold.emit(_holding);
    await t.pumpAndSettle();
    expect(find.text('Release to take the photo'), findsOneWidget);

    hold.emit(const HoldGesture(
        id: 'g1', phase: HoldGesturePhase.holding, armed: false));
    await t.pumpAndSettle();
    expect(find.text('Release to cancel'), findsOneWidget);
    expect(find.text('Slide away to cancel'), findsNothing);

    hold.emit(const HoldGesture(
        id: 'g1', phase: HoldGesturePhase.cancelled, armed: false));
    await t.pumpAndSettle();
    expect(find.text('Release to cancel'), findsNothing);
    expect(camera.captureCount, 0);
    expect(store.records, isEmpty);
  });

  testWidgets('the same finished id twice takes one photo', (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);

    hold.emit(_holding);
    await t.pumpAndSettle();
    hold.emit(_released);
    await _until(t, () => store.photoSaved.isCompleted);
    await t.pumpAndSettle();
    expect(camera.captureCount, 1);

    hold.emit(_released);
    await t.pumpAndSettle();
    expect(camera.captureCount, 1);
    expect(store.records.length, 1);
  });

  testWidgets('an open meal page is left alone', (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);
    await t.tap(find.text('Manual entry'));
    await t.pumpAndSettle();
    expect(find.text('Add food'), findsOneWidget);

    hold.emit(_holding);
    await t.pumpAndSettle();
    expect(find.text('Add food'), findsOneWidget);
    expect(find.byKey(const ValueKey('hold-capture-overlay')), findsNothing);

    hold.emit(_released);
    await t.pumpAndSettle();
    expect(find.text('Add food'), findsOneWidget);
    expect(camera.captureCount, 0);
    expect(store.records, isEmpty);
  });

  testWidgets('a hold that starts the app survives the gallery check',
      (t) async {
    final store = _PhotoStore(), camera = _RecoveringCamera(jpeg);
    final hold = _FakeHoldCapture()..currentGesture = _holding;
    addTearDown(hold.dispose);
    await t.pumpWidget(
        Tier1App(store: store, camera: camera, holdCapture: hold));
    // The page stays busy, and moving, until the check is done.
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    hold.emit(_holding);
    await t.pump();
    camera.recovery.complete(null);
    await t.pumpAndSettle();
    expect(find.text('Release to take the photo'), findsOneWidget);
    hold.emit(_released);
    await _until(t, () => store.photoSaved.isCompleted);
    await t.pumpAndSettle();
    expect(camera.captureCount, 1);
  });

  Tier1Meal savedMeal() => Tier1Meal(
      id: 'saved',
      capturedAt: DateTime.now(),
      name: 'Saved soup',
      revision: 1,
      served: Tier1Nutrients(kcal: 200, proteinG: 5, carbsG: 20, fatG: 8));

  testWidgets('a saved meal page makes way for the camera', (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    store.records.add(savedMeal());
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);
    await t.tap(find.text('Today').last);
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Saved soup'));
    await t.tap(find.text('Saved soup'));
    await t.pumpAndSettle();
    expect(find.text('Repeat meal', skipOffstage: false), findsOneWidget);

    hold.emit(_holding);
    await t.pumpAndSettle();
    expect(find.text('Repeat meal', skipOffstage: false), findsNothing);
    expect(find.text('Release to take the photo'), findsOneWidget);

    hold.emit(_released);
    await _until(t, () => store.photoSaved.isCompleted);
    await t.pumpAndSettle();
    expect(camera.captureCount, 1);
    expect(store.records.length, 2);
  });

  testWidgets('an open Profile makes way for the camera', (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);
    await t.tap(find.byTooltip('Profile').first);
    await t.pumpAndSettle();
    expect(find.byType(PilotProfileScreen), findsOneWidget);

    hold.emit(_holding);
    await t.pumpAndSettle();
    expect(find.byType(PilotProfileScreen), findsNothing);
    expect(find.text('Release to take the photo'), findsOneWidget);
    hold.emit(_released);
    await _until(t, () => store.photoSaved.isCompleted);
    await t.pumpAndSettle();
    expect(camera.captureCount, 1);
  });

  testWidgets('a quick release while the page closes only opens the camera',
      (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);
    await t.tap(find.byTooltip('Profile').first);
    await t.pumpAndSettle();
    hold.emit(_holding);
    hold.emit(_released);
    await t.pumpAndSettle();
    expect(find.byType(PilotProfileScreen), findsNothing);
    expect(find.text('Take photo'), findsOneWidget);
    expect(find.text('Release to take the photo'), findsNothing);
    expect(camera.captureCount, 0);
  });

  testWidgets('cold start picks up the running gesture from current()',
      (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture()..currentGesture = _holding;
    addTearDown(hold.dispose);

    await _start(t, store, camera, hold);
    expect(find.text('Release to take the photo'), findsOneWidget);
    expect(find.text('Slide away to cancel'), findsOneWidget);

    hold.emit(_released);
    await _until(t, () => store.photoSaved.isCompleted);
    await t.pumpAndSettle();
    expect(camera.captureCount, 1);
    expect(store.records.length, 1);
  });

  testWidgets('going to the background ends the hold without a photo',
      (t) async {
    final store = _PhotoStore(), camera = _PhotoCamera(jpeg);
    final hold = _FakeHoldCapture();
    addTearDown(hold.dispose);
    await _start(t, store, camera, hold);

    hold.emit(_holding);
    await t.pumpAndSettle();
    expect(find.text('Release to take the photo'), findsOneWidget);

    _lifecycle(t, false);
    await t.pump();
    hold.emit(_released);
    await t.pumpAndSettle();
    expect(camera.captureCount, 0);
    expect(store.records, isEmpty);

    _lifecycle(t, true);
    await t.pumpAndSettle();
    expect(find.text('Release to take the photo'), findsNothing);
  });

  testWidgets('profile switch asks for permission and enables after resume',
      (t) async {
    final hold = _FakeHoldCapture(permitted: false);
    addTearDown(hold.dispose);
    await t.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            holdCapture: hold)));
    await t.pumpAndSettle();

    expect(find.text('Hold to capture from any app'), findsOneWidget);
    expect(
        find.text(
            'A small handle at the screen edge. Hold it to open the camera, release to take the photo.'),
        findsOneWidget);
    expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);

    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(hold.permissionOpens, 1);
    expect(hold.enableCalls, 0);
    expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);

    _lifecycle(t, true);
    await t.pumpAndSettle();
    expect(hold.enableCalls, 0);
    expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);

    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(hold.permissionOpens, 2);
    hold.permitted = true;
    _lifecycle(t, true);
    await t.pumpAndSettle();
    expect(hold.enableCalls, 1);
    expect(hold.lastEnabledValue, isTrue);
    expect(t.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('profile hides hold capture when it is unsupported',
      (t) async {
    final hold = _FakeHoldCapture(supported: false, permitted: false);
    addTearDown(hold.dispose);
    await t.pumpWidget(MaterialApp(
        home: PilotProfileScreen(
            themeMode: ThemeMode.system,
            onThemeChanged: (_) {},
            holdCapture: hold)));
    await t.pumpAndSettle();
    expect(find.text('Hold to capture from any app'), findsNothing);
  });

  testWidgets('missing hold capture plugin reports unsupported', (t) async {
    const channel = MethodChannel('com.calorix.calorix/hold_capture_missing');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(channel.name, (message) async => null);
    final hold = HoldCaptureChannel(channel: channel);
    final status = await hold.status();
    expect(status.supported, isFalse);
    expect(status.permitted, isFalse);
    expect(status.enabled, isFalse);
    expect(await hold.setEnabled(true), isFalse);
    expect(await hold.current(), isNull);
    await hold.openPermission();
    hold.dispose();
  });

  test('parses bad hold capture maps leniently', () {
    final missing = parseHoldCaptureStatus(null);
    expect(missing.supported, isFalse);
    expect(missing.permitted, isFalse);
    expect(missing.enabled, isFalse);

    final bad = parseHoldCaptureStatus('not a map');
    expect(bad.supported, isFalse);
    expect(bad.enabled, isFalse);

    final lenient = parseHoldCaptureStatus(
        {'supported': 'true', 'permitted': 1, 'enabled': 'yes'});
    expect(lenient.supported, isTrue);
    expect(lenient.permitted, isTrue);
    expect(lenient.enabled, isTrue);

    final noPermission = parseHoldCaptureStatus(
        {'supported': true, 'permitted': false, 'enabled': true});
    expect(noPermission.supported, isTrue);
    expect(noPermission.permitted, isFalse);
    expect(noPermission.enabled, isFalse);

    expect(parseHoldGesture(null), isNull);
    expect(parseHoldGesture('not a map'), isNull);
    expect(parseHoldGesture({}), isNull);
    expect(parseHoldGesture({'id': 'g1', 'phase': 'unknown'}), isNull);

    final gesture = parseHoldGesture(
        {'id': 7, 'phase': 'HOLDING', 'armed': 'true'});
    expect(gesture?.id, '7');
    expect(gesture?.phase, HoldGesturePhase.holding);
    expect(gesture?.armed, isTrue);

    final cancelled = parseHoldGesture(
        {'id': 'g1', 'phase': 'canceled', 'armed': null});
    expect(cancelled?.phase, HoldGesturePhase.cancelled);
    expect(cancelled?.armed, isFalse);
  });
}
