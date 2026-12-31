import 'estimate_alerts.dart';
import 'estimate_recovery.dart';
import 'natural_correction.dart';
import 'barcode_entry.dart';
import 'product_lookup.dart';
import 'barcode_scanner.dart' show photoBarcodeReader;
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import '../scan/widgets/meal_camera_preview.dart';
import 'viewfinder_guide.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import '../../core/constants/app_constants.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/time/clock.dart';
import '../../shared/services/camera_service.dart';
import 'dashboard_today.dart';
import 'dashboard_history.dart';
import 'dashboard_goals.dart';
import '../../shell/app_shell.dart';
import 'local_meal.dart';
import 'packaged_drink.dart';
import 'analysis_failure.dart';
import 'manual_nutrient_catalog.dart';
import 'swiss_foods.dart';
import 'portion_input_dialog.dart';
import 'portion_sheet.dart';
import 'motion.dart';
import 'tab_motion.dart';
import 'food_selection_dialog.dart';
import 'food_picture_grid.dart';
import 'food_amount.dart';
import 'local_meal_store.dart';
import 'targets.dart';
import 'tier1_cloud.dart';
import 'workflow_measurements.dart';
import 'workflow_export.dart';
import 'meal_export.dart';
import 'meal_sharing.dart';
import 'meal_photo.dart';
import 'meal_analysis_pending.dart';
import 'meal_analysis_operation.dart';
import 'gallery_photo.dart';
import 'pilot_flash_control.dart';
import 'pilot_support_screens.dart';
import 'pilot_theme.dart';
import 'hold_capture.dart';

// Presentation only: the original model doubles remain the saved values.
String _displayNutrient(double? value) {
  if (value == null) return '';
  if (value == 0) return '0';
  if (value > 0 && value < .01) return value.toStringAsPrecision(2);
  return value
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

String _wholeGrams(double value) =>
    value > 0 && value < 1 ? '<1' : value.round().toString();

/// The counted amount of one food, e.g. "about 20 slices" or "10 slices".
String? _portionCountText(
    {required ComponentPiece? piece,
    required double? grams,
    required double? originalGrams,
    required bool exact}) {
  if (piece == null ||
      grams == null ||
      originalGrams == null ||
      originalGrams <= 0) {
    return null;
  }
  final value = grams * piece.count / originalGrams;
  final count = exact ? value : startingPieceCount(value);
  final label = (count - 1).abs() < 1e-6 ? piece.one : piece.many;
  return '${exact ? '' : 'about '}${_displayNutrient(count)} $label';
}

double? _numberFromField(TextEditingController controller, double? original) {
  final text = controller.text.trim();
  if (text == _displayNutrient(original)) return original;
  return text.isEmpty ? null : double.tryParse(text);
}

/// Focused local-first workflow. Legacy Firebase services are never mounted here.
class Tier1App extends StatelessWidget {
  const Tier1App(
      {super.key,
      this.store,
      this.camera,
      this.cloud,
      this.lookup,
      this.alerts,
      this.estimateReady,
      this.correction,
      this.initializeCloud,
      this.sendPhotos,
      this.sharing,
      this.clock,
      this.workflow,
      this.elapsedMilliseconds,
      this.holdCapture,
      this.swissFoodsBundle});
  final Tier1MealStore? store;
  final HoldCapture? holdCapture;
  final Tier1SendPhotosStore? sendPhotos;
  final MealSharing? sharing;
  final Clock? clock;
  final CameraService? camera;
  final Tier1Cloud? cloud;
  final ProductLookup? lookup;
  final EstimateAlerts? alerts;
  final Stream<String>? estimateReady;
  final Tier1CorrectionService? correction;
  final Future<void> Function()? initializeCloud;
  final WorkflowSink? workflow;
  final int Function()? elapsedMilliseconds;

  /// Overrides the asset bundle for the Swiss food catalog (tests).
  final AssetBundle? swissFoodsBundle;
  @override
  Widget build(BuildContext context) => PilotTheme(
      builder: (context, mode, setMode) => MaterialApp(
          themeMode: mode,
          title: AppConstants.appDisplayName,
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          home: _Tier1Home(
              store: store,
              alerts: alerts,
              sendPhotos: sendPhotos,
              sharing: sharing,
              estimateReady: estimateReady,
              camera: camera,
              lookup: lookup,
              clock: clock ?? RealClock(),
              workflow: workflow,
              elapsedMilliseconds: elapsedMilliseconds,
              holdCapture: holdCapture,
              swissFoodsBundle: swissFoodsBundle,
              correction: correction ?? (initializeCloud == null ? null : FirebaseTier1CorrectionService(initializeCloud!)),
              cloud: cloud ??
                  (initializeCloud == null
                      ? null
                      : FirebaseTier1Cloud(initializeCloud!)))));
}

/// Tab positions; Today sits beside Scan (2), History at the far left.
const _historyTab = 0, _todayTab = 1;

class _Tier1Home extends StatefulWidget {
  const _Tier1Home(
      {this.store,
      this.camera,
      this.cloud,
      this.lookup,
      this.alerts,
      this.sendPhotos,
      this.sharing,
      this.estimateReady,
      this.correction,
      this.workflow,
      this.elapsedMilliseconds,
      this.holdCapture,
      this.swissFoodsBundle,
      required this.clock});
  final Tier1MealStore? store;
  final HoldCapture? holdCapture;
  final Tier1SendPhotosStore? sendPhotos;
  final MealSharing? sharing;
  final Clock clock;
  final CameraService? camera;
  final Tier1Cloud? cloud;
  final ProductLookup? lookup;
  final EstimateAlerts? alerts;
  final Stream<String>? estimateReady;
  final Tier1CorrectionService? correction;
  final WorkflowSink? workflow;
  final int Function()? elapsedMilliseconds;
  final AssetBundle? swissFoodsBundle;
  @override
  State<_Tier1Home> createState() => _Tier1HomeState();
}

class _Tier1HomeState extends State<_Tier1Home> with WidgetsBindingObserver {
  static const _cameraAccessOff =
      'Camera access is off. Manual entry still works.';
  late final CameraService _camera = widget.camera ?? DeviceCameraService();
  Tier1MealStore? _store;
  WorkflowSink? _workflow;
  late final _elapsed = Stopwatch()..start();
  int _ticks() =>
      widget.elapsedMilliseconds?.call() ?? _elapsed.elapsedMilliseconds;
  List<Tier1Meal> _meals = [];
  String? _error, _cameraWarning;
  // 0 History, 1 Today, 2 Scan (the landing screen), 3 Goals, 4 AI.
  int _tab = 2;
  bool _busy = false;
  bool _openingMeal = false;
  GlobalKey<_MealEditorState>? _editorKey;
  StreamSubscription<String>? _readySubscription;
  Tier1Meal? _pendingGalleryMeal;
  bool _pendingGalleryEstimate = false;
  bool _barcodeOpen = false;
  bool _initializing = true;
  bool _startupPermissionChecked = false;
  Future<bool>? _cameraPermission;
  final _pages = PageController(initialPage: 2);
  Tier1TargetStore _targetStore = Tier1TargetStore();
  Tier1Targets _targets = Tier1Targets.defaults;
  late final Tier1SendPhotosStore _sendPhotosStore =
      widget.sendPhotos ?? Tier1SendPhotosStore();
  bool _sendPhotos = false;
  bool _mealsLoaded = false;
  int _lifecycleEpoch = 0;
  _CaptureFlight? _captureFlight;
  StreamSubscription<HoldGesture>? _holdSubscription;
  HoldGesture? _holdGesture;
  HoldGesture? _pendingHoldGesture;
  final Set<String> _holdFinishedIds = <String>{};
  String? _holdIgnoredId;
  bool _holdReady = false, _holdWaiting = false;
  Route<void>? _profileRoute;
  bool _holdPreviewVisible = false;
  bool _cameraReady = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _holdSubscription = widget.holdCapture?.gestures.listen(_onHoldGesture);
    // Parsing the Swiss catalog stays off the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadSwissFoods());
    });
    unawaited(_initialize());
  }

  Future<void> _loadSwissFoods() async {
    await loadSwissFoodCatalog(bundle: widget.swissFoodsBundle);
    if (mounted) setState(() {});
  }

  void _selectTab(int index, {bool immediate = false}) {
    if (!mounted) return;
    setState(() => _tab = index);
    if (!_pages.hasClients) return;
    if (immediate || MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(index);
    } else {
      unawaited(_pages.animateToPage(index,
          duration: Motion.medium, curve: Motion.curve));
    }
  }

  Future<void> _loadCurrentHoldGesture() async {
    final hold = widget.holdCapture;
    if (hold == null) return;
    final current = await hold.current();
    // Anything already received is newer than this snapshot.
    if (!mounted || current == null ||
        _holdGesture != null || _pendingHoldGesture != null) {
      return;
    }
    _onHoldGesture(current);
  }

  void _drainPendingHoldGesture() {
    final pending = _pendingHoldGesture;
    _pendingHoldGesture = null;
    final closedPage = _holdWaiting;
    _holdWaiting = false;
    if (pending == null) return;
    // Released while the page was closing: the camera is still wanted.
    if (closedPage && pending.phase == HoldGesturePhase.released) {
      _selectTab(2, immediate: true);
    }
    _handleHoldGesture(pending);
  }

  /// The routes above Home settle with the next frame.
  void _drainHoldAfterFrame() {
    if (!_holdWaiting || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _drainPendingHoldGesture();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Closes a page that has nothing to lose, so the camera can show.
  bool _leavePageForHold() {
    if (_openingMeal) {
      if (_editorKey?.currentState?._canLeave != true) return false;
      Navigator.of(context).pop();
      return true; // _open drains the gesture once the page is gone.
    }
    if (_profileRoute?.isCurrent != true) return false;
    Navigator.of(context).pop();
    return true;
  }

  void _onHoldGesture(HoldGesture gesture) {
    if (!mounted) return;
    if (!_holdReady || _holdWaiting) {
      _pendingHoldGesture = gesture;
      return;
    }
    _handleHoldGesture(gesture);
  }

  void _rememberHoldFinished(String id) {
    _holdFinishedIds.add(id);
    if (_holdFinishedIds.length > 8) {
      _holdFinishedIds.remove(_holdFinishedIds.first);
    }
  }

  bool _canStartHoldGesture() =>
      mounted &&
      _store != null &&
      _error == null &&
      !_busy &&
      !_openingMeal &&
      !_barcodeOpen &&
      ModalRoute.isCurrentOf(context) == true;

  void _handleHoldGesture(HoldGesture gesture) {
    if (!mounted) return;
    if (_holdIgnoredId != null) {
      if (gesture.id == _holdIgnoredId) {
        if (gesture.phase != HoldGesturePhase.holding) {
          _holdIgnoredId = null;
          _rememberHoldFinished(gesture.id);
        }
        return;
      }
      _holdIgnoredId = null;
    }

    if (gesture.phase == HoldGesturePhase.holding) {
      if (_holdFinishedIds.contains(gesture.id)) return;
      final active = _holdGesture;
      if (active != null &&
          active.id == gesture.id &&
          active.phase == HoldGesturePhase.holding) {
        if (active.armed != gesture.armed) {
          setState(() => _holdGesture = gesture);
        }
        return;
      }
      if (!_canStartHoldGesture()) {
        if (_leavePageForHold()) {
          _pendingHoldGesture = gesture;
          _holdWaiting = true;
          if (!_openingMeal) _drainHoldAfterFrame();
          return;
        }
        _holdIgnoredId = gesture.id;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Finish or close this first, then hold again.')));
        return;
      }
      // The frame this asks for also runs the preview check below.
      setState(() {
        _holdGesture = gesture;
        _holdPreviewVisible = false;
      });
      _selectTab(2, immediate: true);
      if (!_cameraReady) unawaited(_prepareCamera());
      _scheduleHoldPreviewCheck();
      return;
    }

    if (_holdFinishedIds.contains(gesture.id)) return;
    _rememberHoldFinished(gesture.id);
    final active = _holdGesture;
    final wasActive = active?.id == gesture.id;
    final mayCapture = wasActive &&
        gesture.phase == HoldGesturePhase.released &&
        gesture.armed &&
        _holdPreviewVisible &&
        _isForeground;
    if (wasActive) {
      setState(() {
        _holdGesture = null;
        _holdPreviewVisible = false;
      });
    }
    if (mayCapture) unawaited(_capture());
  }

  bool _holdPreviewIsVisible() {
    if (!mounted ||
        _tab != 2 ||
        ModalRoute.isCurrentOf(context) != true ||
        !_isForeground ||
        !_cameraReady ||
        _cameraWarning != null) {
      return false;
    }
    if (_camera is DeviceCameraService) {
      return _camera.previewController?.value.isInitialized == true;
    }
    return true;
  }

  void _scheduleHoldPreviewCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _holdPreviewVisible) return;
      final gesture = _holdGesture;
      if (gesture == null || gesture.phase != HoldGesturePhase.holding) return;
      if (_holdPreviewIsVisible()) {
        setState(() => _holdPreviewVisible = true);
      }
    });
  }

  void _endHoldForBackground() {
    final gesture = _holdGesture;
    if (gesture == null) return;
    _rememberHoldFinished(gesture.id);
    _holdGesture = null;
    _holdPreviewVisible = false;
    if (mounted) setState(() {});
  }

  Future<void> _initialize() async {
    try {
      if (widget.store == null) {
        final root = '${(await getApplicationDocumentsDirectory()).path}/tier1';
        _store = Tier1MealStore(Directory(root));
        _targetStore = Tier1TargetStore(File('$root/targets.json'));
      } else {
        _store = widget.store;
      }
      _targets = await _targetStore.load();
      // Only the Scan sentence needs this; opening the app must not wait.
      unawaited(_readSendPhotos());
      // Injected stores opt into a sink; do not write into a fake test root.
      _workflow = widget.workflow ??
          (widget.store == null
              ? StoreWorkflowSink(_store!)
              : const NoopWorkflowSink());
      await _refresh();
      if (mounted) {
        _recoverSavedEstimates();
        _readySubscription = widget.estimateReady?.listen(_workerReady);
        unawaited(widget.alerts?.listen((id) => unawaited(_openAlert(id))));
        setState(() => _initializing = false);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _initializing = false;
          _error =
              'Could not open local history. Existing files were preserved.';
        });
      }
      return;
    }
    if (_camera is GalleryRecovery) {
      if (await _store!.consumeExtraPhotoGalleryMarker()) {
        // The app died while an extra-photo picker was open. Android returns
        // that image now; discard it instead of importing a new meal.
        try {
          await (_camera as GalleryRecovery).recoverGalleryImage();
        } catch (_) {
          // The marker is already gone and no meal was created.
        }
      } else {
        await _importGallery(recover: true);
      }
    }
    // Only now: the recovery above keeps the page busy, which would turn a
    // hold that started the app away.
    _holdReady = true;
    if (mounted) {
      _drainPendingHoldGesture();
      unawaited(_loadCurrentHoldGesture());
    }
    await _prepareCamera();
  }

  bool get _isForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  Future<bool> _requestCameraAccess() async {
    final granted = await _camera.hasPermission();
    // The app can lose focus while Android is checking permission. In that
    // case the first foreground resume still needs to handle startup.
    if (!mounted || !_isForeground) return false;
    _startupPermissionChecked = true;
    if (granted) return true;
    final result = await _camera.requestPermission();
    return result == CameraPermissionRequestResult.granted;
  }

  Future<bool> _ensureCameraAccess() =>
      _cameraPermission ??= _requestCameraAccess().whenComplete(() {
        _cameraPermission = null;
      });

  Future<void> _prepareCamera() async {
    // The permission dialog can resume the app before the grant callback.
    // Let the pending startup request or shutter finish on its own.
    if (!mounted ||
        !_isForeground ||
        _workflow == null ||
        _error != null ||
        _cameraPermission != null ||
        _barcodeOpen) {
      return;
    }
    try {
      final granted = _startupPermissionChecked
          ? await _camera.hasPermission()
          : await _ensureCameraAccess();
      if (!mounted || !_isForeground) return;
      if (granted && _camera is CameraLifecycleService) {
        await (_camera as CameraLifecycleService).resume();
      }
      if (mounted) {
        setState(() {
          _cameraReady = granted;
          _cameraWarning = granted ? null : _cameraAccessOff;
        });
        if (granted) _scheduleHoldPreviewCheck();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _cameraReady = false;
          _cameraWarning = 'Camera unavailable. Manual entry still works.';
        });
      }
    }
  }

  Future<void> _refresh() async {
    final records = await _store!.load();
    records.sort((a, b) => b.capturedAt.compareTo(a.capturedAt));
    if (mounted) setState(() => _meals = records);
    _mealsLoaded = true;
    if (widget.sharing != null) unawaited(widget.sharing!.sync(records));
  }

  // A background upload can finish without a lifecycle change or alert.
  // Fetch only the saved result, keeping the current route and edits intact.
  Future<void> _workerReady(String id) async {
    final store = _store;
    final cloud = widget.cloud;
    if (!mounted || !_isForeground || store == null || cloud is! RecoveryCloud) {
      return;
    }
    Tier1Meal? meal;
    try {
      meal = alertMeal(await store.load(), id);
    } on FileSystemException {
      return;
    } on FormatException {
      return;
    }
    if (!mounted || !_isForeground || meal == null || meal.attempt == null ||
        MealAnalysisOperations.active(store, meal.id) != null) {
      return;
    }
    final editor = _editorKey?.currentState;
    if (_openingMeal && editor == null) return;
    final editing = editor != null && editor._meal.id == meal.id;
    if (editing && !editor._canReceiveEstimate(id)) return;
    final operation = recoverEstimate(store, meal, cloud, widget.clock.now,
        statusOnly: true, clearReminder: widget.alerts?.clearReminder);
    if (editing) editor._receiveEstimate(operation);
    unawaited(_refreshAfterAnalysis(store, operation));
  }

  Future<void> _openAlert(String id) async {
    bool canOpen() => mounted && !_busy && !_barcodeOpen &&
        ModalRoute.of(context)?.isCurrent == true;
    if (_openingMeal || !canOpen()) return;
    final store = _store;
    if (store == null) return;
    try {
      final meal = alertMeal(await store.load(), id);
      if (meal == null || !canOpen() || _openingMeal) return;
      // A cold launch may have finished its first check before the tap arrives.
      // Ask for the existing result only. The editor joins any active check.
      final cloud = widget.cloud;
      if (meal.attempt != null && cloud is RecoveryCloud &&
          MealAnalysisOperations.active(store, meal.id) == null) {
        final operation = recoverEstimate(store, meal, cloud, widget.clock.now,
            statusOnly: true, clearReminder: widget.alerts?.clearReminder);
        unawaited(_refreshAfterAnalysis(store, operation));
      }
      await _open(meal, allowRoute: canOpen);
    } on FileSystemException {
      // The normal history refresh handles unavailable storage.
    } on FormatException {
      // Never replace damaged history from a notification.
    }
  }

  void _recoverSavedEstimates() {
    final cloud = widget.cloud;
    final store = _store;
    if (cloud is! RecoveryCloud || store == null) return;
    for (final meal in _meals) {
      if (meal.attempt == null || MealAnalysisOperations.active(store, meal.id) != null) continue;
      final operation = recoverEstimate(store, meal, cloud, widget.clock.now,
          clearReminder: widget.alerts?.clearReminder);
      unawaited(_refreshAfterAnalysis(store, operation));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _lifecycleEpoch++;
      _cameraReady = false;
      _holdPreviewVisible = false;
      if (state == AppLifecycleState.paused) _endHoldForBackground();
      final flight = _captureFlight;
      if (flight != null) _finishCaptureFlight(flight);
    }
    if (state == AppLifecycleState.resumed) {
      unawaited(_prepareCamera());
      if (!_openingMeal) _recoverSavedEstimates();
      if (widget.sharing != null && _mealsLoaded) {
        unawaited(widget.sharing!.sync(_meals));
      }
      _openPendingGalleryMeal();
    } else if (_camera is CameraLifecycleService) {
      unawaited((_camera as CameraLifecycleService).pause());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _captureFlight?.clear();
    _captureFlight = null;
    unawaited(_readySubscription?.cancel());
    unawaited(_holdSubscription?.cancel());
    widget.alerts?.dispose();
    _pages.dispose();
    if (_camera is CameraLifecycleService) {
      unawaited((_camera as CameraLifecycleService).dispose());
    }
    super.dispose();
  }

  Future<void> _open(Tier1Meal meal,
      {int? captureTick,
      bool startEstimate = false,
      bool Function()? allowInitialEstimate,
      bool Function()? allowRoute,
      _CaptureFlight? captureFlight}) async {
    if (_openingMeal || _store == null || _error != null) return;
    _openingMeal = true;
    try {
      await _openRoute(meal,
          captureTick: captureTick,
          startEstimate: startEstimate,
          allowInitialEstimate: allowInitialEstimate,
          allowRoute: allowRoute,
          captureFlight: captureFlight);
    } finally {
      _editorKey = null;
      _openingMeal = false;
      _drainHoldAfterFrame();
      // The first yes is given in the editor; Scan must not claim otherwise.
      if (mounted) unawaited(_readSendPhotos());
    }
  }

  Future<void> _readSendPhotos() async {
    var value = false;
    try {
      value = widget.cloud != null && await _sendPhotosStore.read() == true;
    } catch (_) {
      // Without a readable answer Ravlo asks before sending.
    }
    if (mounted && value != _sendPhotos) setState(() => _sendPhotos = value);
  }

  Future<void> _openRoute(Tier1Meal meal,
      {int? captureTick,
      bool startEstimate = false,
      bool Function()? allowInitialEstimate,
      bool Function()? allowRoute,
      _CaptureFlight? captureFlight}) async {
    if (_store == null || _error != null) return;
    // A fast status response can finish after load() returns the pending
    // snapshot but before the editor mounts. Keep its completion observable.
    final openingAnalysis = MealAnalysisOperations.active(_store!, meal.id);
    var openedMeal = meal;
    if (meal.revision > 0) {
      try {
        final latest = (await _store!.load())
            .where((saved) => saved.id == meal.id)
            .firstOrNull;
        if (latest == null) {
          MealAnalysisOperations.clear(_store!, meal.id);
          await _refresh();
          return;
        }
        openedMeal = latest;
        if (!mounted || !context.mounted) return;
      } catch (_) {
        if (mounted) {
          setState(() => _error =
              'Could not refresh local history. Existing files were preserved.');
        }
        return;
      }
    }
    if (allowRoute != null && !allowRoute()) return;
    // Coming from the camera, move to Today while the editor covers the
    // screen, so closing it reveals the result instead of the camera.
    final fromScan = _tab == 2;
    final editorKey = _editorKey = GlobalKey<_MealEditorState>();
    final route = MaterialPageRoute<void>(
        builder: (_) => _MealEditor(
            key: editorKey,
            meal: openedMeal,
            openingAnalysis: openedMeal.attempt != null &&
                    openedMeal.attempt?.id == meal.attempt?.id
                ? openingAnalysis
                : null,
            store: _store!,
            targets: _targets,
            lookup: widget.lookup,
            alerts: widget.alerts,
            cloud: widget.cloud,
            camera: _camera,
            correction: widget.correction,
            sendPhotos: _sendPhotosStore,
            clock: widget.clock,
            workflow: _workflow!,
            elapsedMilliseconds: _ticks,
            captureTick: captureTick,
            startEstimate: startEstimate,
            allowInitialEstimate: allowInitialEstimate,
            captureFlight: captureFlight,
            onCaptureFlightCancelled: captureFlight == null
                ? null
                : () => _finishCaptureFlight(captureFlight)));
    final closed = Navigator.of(context).push(route);
    if (captureFlight != null) {
      final animation = route.animation;
      if (animation != null) {
        void finishFlight(AnimationStatus status) {
          // HeroController temporarily marks the destination offstage and
          // forces its proxy animation to completed for its measurement pass.
          if (route.offstage) return;
          if (status != AnimationStatus.completed &&
              status != AnimationStatus.dismissed) {
            return;
          }
          animation.removeStatusListener(finishFlight);
          _finishCaptureFlight(captureFlight);
        }

        animation.addStatusListener(finishFlight);
        if (animation.status == AnimationStatus.completed) {
          finishFlight(AnimationStatus.completed);
        }
      } else {
        _finishCaptureFlight(captureFlight);
      }
    }
    if (fromScan) {
      void covered(AnimationStatus status) {
        if (route.offstage || status != AnimationStatus.completed) return;
        route.animation?.removeStatusListener(covered);
        if (mounted && _tab == 2) _selectTab(_todayTab, immediate: true);
      }

      route.animation?.addStatusListener(covered);
    }
    final before = {for (final m in _meals) m.id};
    await closed;
    if (!mounted) return;
    try {
      final store = _store!;
      final active = MealAnalysisOperations.active(store, meal.id);
      if (active != null) unawaited(_refreshAfterAnalysis(store, active));
      await _refresh();
      if (mounted) {
        // Back to where the result shows: a meal of today lands on Today,
        // where the ring takes it in; anything else on History. A discarded
        // capture returns to the camera. A meal opened from a list returns
        // to that list.
        // A shop product picked in Add food is saved under its own id.
        bool result(Tier1Meal m) => m.id == meal.id || !before.contains(m.id);
        final kept = _meals.any(result);
        final today = _todayMeals.any(result);
        if (fromScan) {
          _selectTab(!kept ? 2 : (today ? _todayTab : _historyTab),
              immediate: true);
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Could not refresh local history. Reopen the app to check saved values.');
      }
    }
  }

  Future<void> _refreshAfterAnalysis(
      Tier1MealStore store, MealAnalysisOperation operation) async {
    try {
      await operation.result;
      if (!mounted || !identical(_store, store)) return;
      await _refresh();
    } catch (_) {
      if (mounted && identical(_store, store)) {
        setState(() => _error =
            'Could not refresh local history. Reopen the app to check saved values.');
      }
    }
  }

  void _openPendingGalleryMeal() {
    final meal = _pendingGalleryMeal;
    if (meal == null || !mounted || !_isForeground) return;
    _pendingGalleryMeal = null;
    if (_tab != 2 || ModalRoute.isCurrentOf(context) != true || _openingMeal) {
      return;
    }
    final startEstimate = _pendingGalleryEstimate;
    _pendingGalleryEstimate = false;
    unawaited(_open(
        meal,
        startEstimate: startEstimate,
        allowInitialEstimate: () => mounted && _isForeground,
        allowRoute: () {
      if (!mounted || _tab != 2 || ModalRoute.isCurrentOf(context) != true) {
        return false;
      }
      if (!_isForeground) {
        _pendingGalleryMeal = meal;
        _pendingGalleryEstimate = startEstimate;
        return false;
      }
      return true;
    }).whenComplete(() {
      if (mounted && _pendingGalleryMeal != null && _isForeground) {
        _openPendingGalleryMeal();
      }
    }));
  }

  Future<void> _importGallery({bool recover = false}) async {
    if (!mounted || _busy || _store == null || _error != null) return;
    setState(() => _busy = true);
    try {
      final file = recover
          ? await (_camera as GalleryRecovery).recoverGalleryImage()
          : await _camera.pickFromLibrary();
      if (file == null) return;
      final photo = await prepareGalleryPhoto(file);
      final id = const Uuid().v4();
      final path = await _store!.retainGalleryPhoto(id, photo.bytes);
      final now = widget.clock.now();
      final meal = Tier1Meal(
          id: id,
          capturedAt: now,
          name: 'New meal',
          photoPath: path,
          source: 'photo',
          metadata: {
            'photoSource': 'gallery',
            'importedAt': now.toUtc().toIso8601String(),
            'width': photo.width,
            'height': photo.height,
            'jpegBytes': photo.bytes.length,
            'gpsRequested': false,
          });
      try {
        await _store!.save(meal);
      } catch (_) {
        await File(path).delete();
        rethrow;
      }
      await _refresh();
      if (mounted && _tab == 2 && ModalRoute.isCurrentOf(context) == true) {
        _pendingGalleryMeal = _meals.firstWhere((m) => m.id == id);
        _pendingGalleryEstimate = !recover;
        _openPendingGalleryMeal();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Could not import this photo. Choose a JPEG or PNG up to 20 MB and try again.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _capture() async {
    if (_busy || _store == null || _error != null) return;
    setState(() => _busy = true);
    String? ownedCapture;
    _CaptureFlight? captureFlight;
    ui.Image? decodedCapture;
    try {
      if (!await _ensureCameraAccess()) {
        if (mounted) setState(() => _cameraWarning = _cameraAccessOff);
        return;
      }
      if (!mounted || _tab != 2 || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final state = WidgetsBinding.instance.lifecycleState;
      final startedForeground = _isForeground;
      // Android may return the grant before dismissing the permission window.
      // Inactive is safe here, but a backgrounded app should not take a photo.
      if (!startedForeground && state != AppLifecycleState.inactive) return;
      if (_cameraWarning != null) setState(() => _cameraWarning = null);
      final shutter = widget.clock.now();
      final shutterTick = _ticks();
      final offerEpoch = _lifecycleEpoch;
      final file = await _camera.captureStill();
      if (file == null) return;
      ownedCapture = file.path;
      var bytes = await file.readAsBytes();
      if (bytes.length > 30 * 1024 * 1024 ||
          bytes.length < 8 ||
          bytes[0] != 255 ||
          bytes[1] != 216) {
        throw const FormatException('JPEG capture required');
      }
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      decodedCapture = frame.image;
      final width = decodedCapture.width, height = decodedCapture.height;
      codec.dispose();
      final device =
          _camera is DeviceCameraService ? _camera.previewController : null;
      final id = const Uuid().v4();
      final path = await _store!.retainCapture(id, file.path);
      final meal = Tier1Meal(
          id: id,
          capturedAt: shutter,
          name: 'New meal',
          photoPath: path,
          source: 'photo',
          metadata: {
            'capturedAt': shutter.toUtc().toIso8601String(),
            'width': width,
            'height': height,
            'jpegBytes': bytes.length,
            'cameraId': device?.description.name,
            'lensDirection': device?.description.lensDirection.name,
            'sensorOrientation': device?.description.sensorOrientation,
            'deviceOrientation': device?.value.deviceOrientation.name,
            'focusMode': device?.value.focusMode.name,
            'exposureMode': device?.value.exposureMode.name,
            'focalLength': null,
            'intrinsics': null,
            'zoom': null,
            'gpsRequested': false,
            'qualityWarnings': width < 640 || height < 640
                ? ['Low resolution; consider retaking']
                : [],
          });
      try {
        await _store!.save(meal);
      } catch (_) {
        await File(path).delete();
        rethrow;
      }
      final saved = (await _store!.load()).firstWhere((m) => m.id == id);
      if (mounted) {
        var canFly = !MediaQuery.disableAnimationsOf(context) &&
            startedForeground &&
            _lifecycleEpoch == offerEpoch &&
            _tab == 2 &&
            ModalRoute.isCurrentOf(context) == true;
        if (canFly) {
          // Match Image.file's resized cache key so the destination is ready
          // when the in-memory flight image is released.
          var decoded = true;
          final cacheHeight = (220 * MediaQuery.devicePixelRatioOf(context)).ceil();
          await precacheImage(
              ResizeImage.resizeIfNeeded(null, cacheHeight, FileImage(File(path))),
              context,
              onError: (_, __) => decoded = false);
          canFly = decoded && mounted && _lifecycleEpoch == offerEpoch &&
              _tab == 2 && ModalRoute.isCurrentOf(context) == true;
        }
        if (canFly) {
          captureFlight = _CaptureFlight(
              mealId: id,
              image: decodedCapture,
              onClear: () => bytes = Uint8List(0));
          decodedCapture = null;
          setState(() => _captureFlight = captureFlight);
          // Capture and local save already finished. Yield one frame so the
          // scan source Hero exists before the destination route is pushed.
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted || _lifecycleEpoch != offerEpoch) {
            _finishCaptureFlight(captureFlight);
            captureFlight = null;
          }
        } else {
          decodedCapture.dispose();
          decodedCapture = null;
        }
        if (captureFlight == null) bytes = Uint8List(0);
        if (!mounted) return;
        await _open(saved,
            captureTick: shutterTick,
            startEstimate: true,
            allowInitialEstimate: () =>
                mounted && startedForeground && _lifecycleEpoch == offerEpoch,
            captureFlight: captureFlight);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content:
                Text('Photo could not be saved. Retake or use manual entry.')));
      }
    } finally {
      if (captureFlight != null) _finishCaptureFlight(captureFlight);
      decodedCapture?.dispose();
      if (ownedCapture != null) {
        try {
          final temporary = File(ownedCapture);
          if (await temporary.exists()) await temporary.delete();
        } catch (_) {/* No unrelated cache cleanup. */}
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _cameraView() {
    final hasPreview = _camera is DeviceCameraService &&
        _camera.previewController?.value.isInitialized == true;
    final scheme = Theme.of(context).colorScheme;
    final hasTodaySummary = _countedToday.isNotEmpty;
    final textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    final guideExtent = 280 / textScale;
    final chip = IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        foregroundColor: scheme.onSurface,
        backgroundColor: scheme.surface.withValues(alpha: .85),
        side: BorderSide(color: scheme.outlineVariant));
    return Stack(fit: StackFit.expand, children: [
      Positioned.fill(
          top: hasTodaySummary ? 92 + 20 * (textScale - 1) : 12,
          bottom: hasTodaySummary ? 210 : 160,
          child: Center(
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: CustomPaint(
                      key: const ValueKey('meal-framing-guide'),
                      painter: ViewfinderGuide(active: _busy),
                      child: SizedBox(
                          width: guideExtent,
                          height: guideExtent,
                          child: hasPreview
                              ? null
                              : Center(
                                  child: Text('One photo of your meal',
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge))))))),
      if (_holdGesture case final hold?)
        Positioned(
            left: 20,
            right: 20,
            top: hasTodaySummary ? 96 : 16,
            child: IgnorePointer(
                child: Semantics(
                    liveRegion: true,
                    container: true,
                    label: hold.armed
                        ? 'Release to take the photo. Slide away to cancel'
                        : 'Release to cancel',
                    child: DecoratedBox(
                        key: const ValueKey('hold-capture-overlay'),
                        decoration: BoxDecoration(
                            color: scheme.surface.withValues(alpha: .94),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: scheme.outlineVariant)),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                      hold.armed
                                          ? 'Release to take the photo'
                                          : 'Release to cancel',
                                      key: const ValueKey(
                                          'hold-capture-message'),
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleLarge
                                          ?.copyWith(
                                              fontWeight: FontWeight.w800)),
                                  if (hold.armed) ...[
                                    const SizedBox(height: 4),
                                    Text('Slide away to cancel',
                                        key: const ValueKey(
                                            'hold-capture-hint'),
                                        textAlign: TextAlign.center,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodyMedium)
                                  ],
                                ])))))),
      // Unestimated captures do not invent a zero-calorie meal count.
      if (hasTodaySummary)
        Positioned(
            top: 16,
            left: 20,
            right: 20,
            child: TextButton(
                key: const ValueKey('scan-today-summary'),
                onPressed: () => _selectTab(_todayTab),
                style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    backgroundColor:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20))),
                child: Row(children: [
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text('Today’s calories',
                            style: Theme.of(context).textTheme.labelLarge),
                        const SizedBox(height: 2),
                        Text(
                            '${_countedToday.length} ${_countedToday.length == 1 ? 'meal' : 'meals'}',
                            style: Theme.of(context).textTheme.bodySmall)
                      ])),
                  const SizedBox(width: 12),
                  Expanded(
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Text('${_eatenKcal(_countedToday)}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .headlineSmall),
                                const SizedBox(width: 5),
                                Text('kcal',
                                    style:
                                        Theme.of(context).textTheme.labelMedium)
                              ])))
                ]))),
      Positioned(
          left: 20,
          right: 20,
          bottom: 24,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
                _sendPhotos
                    ? 'New photos are sent to Google Cloud for an estimate.'
                    : 'Photos stay on this phone until you choose cloud analysis.',
                textAlign: TextAlign.center),
            const SizedBox(height: 16),
            Stack(alignment: Alignment.topCenter, children: [
              Positioned(
                  left: 0,
                  top: 16,
                  child: IconButton(
                      tooltip: 'Choose from gallery',
                      style: chip,
                      onPressed: _busy || _error != null
                          ? null
                          : () => _importGallery(),
                      icon: const Icon(Icons.photo_library_outlined))),
              if (_meals.isNotEmpty)
                Positioned(
                    right: 0,
                    top: 16,
                    child: IconButton(
                        tooltip: 'Recent meals',
                        style: chip,
                        onPressed: _busy ? null : () => _selectTab(_historyTab),
                        icon: const Icon(Icons.history))),
              Align(
                alignment: Alignment.topCenter,
                child: Semantics(
                    container: true,
                    label: _busy ? 'Saving photo' : 'Take meal photo',
                    button: true,
                    enabled: !_busy,
                    onTap: _busy ? null : _capture,
                    excludeSemantics: true,
                    child: Pressable(
                        child: GestureDetector(
                            excludeFromSemantics: true,
                            onTap: _busy ? null : _capture,
                            behavior: HitTestBehavior.opaque,
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  RepaintBoundary(
                                      key: const ValueKey('tier1-capture-ring'),
                                      child: CustomPaint(
                                          size: const Size(80, 80),
                                          painter: _CaptureRingPainter(
                                              disabledColor: _busy
                                                  ? Theme.of(context)
                                                      .disabledColor
                                                  : null))),
                                  const SizedBox(height: 8),
                                  Text(_busy ? 'Saving photo…' : 'Take photo'),
                                ])))),
              )
            ]),
          ])),
    ]);
  }

  /// Device-local wall time. Through the epoch, not `toLocal()`: a clock may
  /// hand out a `TZDateTime`, whose `toLocal()` needs the timezone database.
  static DateTime _localTime(DateTime t) =>
      DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch);

  static DateTime _dayOf(DateTime t) {
    final local = _localTime(t);
    return DateTime(local.year, local.month, local.day);
  }

  List<Tier1Meal> get _todayMeals {
    final today = _dayOf(widget.clock.now());
    return _meals.where((m) => _dayOf(m.capturedAt) == today).toList();
  }

  List<Tier1Meal> get _countedToday =>
      _todayMeals.where((m) => m.served != null).toList();

  Future<void> _editTargets() async {
    final form = GlobalKey<FormState>();
    final fields = <String, TextEditingController>{
      'Calories (kcal)': TextEditingController(text: '${_targets.kcal}'),
      'Protein (g)': TextEditingController(text: '${_targets.proteinG}'),
      'Carbs (g)': TextEditingController(text: '${_targets.carbsG}'),
      'Fat (g)': TextEditingController(text: '${_targets.fatG}'),
    };
    final result = await showModalBottomSheet<Tier1Targets>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheet) => Padding(
            // the sheet rides above the keyboard
            padding: EdgeInsets.fromLTRB(
                20, 0, 20, 20 + MediaQuery.viewInsetsOf(sheet).bottom),
            child: Form(
                key: form,
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Daily targets',
                          style: Theme.of(sheet).textTheme.titleLarge),
                      const SizedBox(height: 16),
                      for (final entry in fields.entries) ...[
                        TextFormField(
                            controller: entry.value,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(labelText: entry.key),
                            validator: (text) {
                              final n = int.tryParse(text?.trim() ?? '');
                              final kcal = entry.key.startsWith('Calories');
                              final ok = n != null &&
                                  (kcal
                                      ? n >= 500 && n <= 10000
                                      : n >= 1 && n <= 2000);
                              return ok
                                  ? null
                                  : kcal
                                      ? 'Enter 500 to 10000'
                                      : 'Enter 1 to 2000';
                            }),
                        const SizedBox(height: 12),
                      ],
                      Pressable(
                          child: FilledButton(
                              onPressed: () {
                                if (!form.currentState!.validate()) {
                                  return;
                                }
                                final v = [
                                  for (final c in fields.values)
                                    int.parse(c.text.trim())
                                ];
                                Navigator.pop(
                                    sheet,
                                    Tier1Targets(
                                        kcal: v[0],
                                        proteinG: v[1],
                                        carbsG: v[2],
                                        fatG: v[3]));
                              },
                              child: const Text('Save targets'))),
                    ]))));
    if (result == null || !mounted) return;
    try {
      await _targetStore.save(result);
      if (mounted) setState(() => _targets = result);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not save the targets. Nothing changed.')));
      }
    }
  }

  void _openProfile() {
    final route = MaterialPageRoute<void>(builder: (routeContext) {
      final appearance = PilotTheme.of(routeContext);
      return PilotProfileScreen(
        alerts: widget.alerts,
        holdCapture: widget.holdCapture,
        sendPhotos: widget.cloud == null ? null : _sendPhotosStore,
        // Before the first load an empty list would look like deleted meals.
        sharing: _mealsLoaded ? widget.sharing : null,
        clock: widget.clock,
        onSendPhotosChanged: (value) {
          if (mounted) setState(() => _sendPhotos = value);
        },
        themeMode: appearance.mode,
        onThemeChanged: appearance.setMode,
        meals: _meals,
        targets: _targets,
        onGoals: () {
          Navigator.of(routeContext).pop();
          _selectTab(3);
        },
      );
    });
    _profileRoute = route;
    unawaited(Navigator.of(context).push(route));
  }

  void _explainCamera() {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (routeContext) => PilotPermissionExplanation(
            onContinue: () => Navigator.of(routeContext).pop())));
  }

  Future<void> _openBarcode() async {
    if (_barcodeOpen || _store == null || _error != null) return;
    _barcodeOpen = true;
    try {
      if (_camera is CameraLifecycleService) {
        await (_camera as CameraLifecycleService).pause();
      }
      if (!mounted) return;
      final saved = await Navigator.of(context).push<Object>(MaterialPageRoute(
          builder: (_) => BarcodeEntry(
              store: _store!, now: widget.clock.now, lookup: widget.lookup)));
      if (saved == 'manual' && mounted) {
        await _open(Tier1Meal(id: const Uuid().v4(), capturedAt: widget.clock.now(), name: 'New meal'));
      }
      if (!mounted) return;
      if (saved == true) {
        await _refresh();
        if (mounted) _selectTab(_todayTab, immediate: true);
      }
    } finally {
      _barcodeOpen = false;
      if (mounted && _isForeground && _tab == 2 && ModalRoute.isCurrentOf(context) == true) {
        await _prepareCamera();
      }
    }
  }

  Widget _header(int tab) => AppBar(
          backgroundColor: tab == 2
              ? Theme.of(context).colorScheme.surface.withValues(alpha: .77)
              : null,
          title: tab == 2 && _camera is CameraFlashService
              ? PilotFlashControl(camera: _camera)
              : const Text(AppConstants.appDisplayName),
          actions: [
            if (tab == 2) IconButton(
                tooltip: 'Scan or find a product',
                onPressed: _store == null || _error != null || _busy ? null : _openBarcode,
                icon: const Icon(Icons.qr_code_scanner)),
            IconButton(
                tooltip: 'Profile',
                icon: const Icon(Icons.person_outline),
                onPressed: _openProfile),
            if (tab == _historyTab)
              IconButton(
                  tooltip: 'Export measurements',
                  onPressed: _store == null || _error != null
                      ? null
                      : () => showWorkflowExport(context,
                          load: () =>
                              _workflow!.export(at: widget.clock.now())),
                  icon: const Icon(Icons.download_outlined)),
            if (MediaQuery.textScalerOf(context).scale(1) > 1.2)
              IconButton(
                  tooltip: 'Manual entry',
                  onPressed: _store == null || _error != null
                      ? null
                      : () => _open(Tier1Meal(
                          id: const Uuid().v4(),
                          capturedAt: widget.clock.now(),
                          name: 'New meal')),
                  icon: const Icon(Icons.edit_outlined))
            else
              TextButton.icon(
                  onPressed: _store == null || _error != null
                      ? null
                      : () => _open(Tier1Meal(
                          id: const Uuid().v4(),
                          capturedAt: widget.clock.now(),
                          name: 'New meal')),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Manual entry'))
          ]);

  Widget _tabContent(int tab) {
    if (_store == null) return const Center(child: CircularProgressIndicator());
    if (tab == _todayTab) {
      return DashboardToday(
          meals: _meals,
          now: widget.clock.now(),
          targets: _targets,
          onOpenMeal: _error == null ? _open : null,
          onEditTargets: _editTargets,
          onScan: () => _selectTab(2));
    }
    if (tab == _historyTab) {
      return DashboardHistory(
          meals: _meals,
          now: widget.clock.now(),
          targets: _targets,
          onOpenMeal: _error == null ? _open : null);
    }
    if (tab == 2) return _cameraView();
    if (tab == 3) {
      return DashboardGoals(
          targets: _targets,
          onEdit: _editTargets,
          meals: _meals,
          now: widget.clock.now());
    }
    return PilotAiScreen(
        meals: _meals, onScan: () => _selectTab(2), onOpenMeal: _open);
  }

  Widget _cameraWarningBanner() {
    final warning = _cameraWarning;
    final content = warning == null
        ? const SizedBox(key: ValueKey('warning-empty'), width: double.infinity)
        : Padding(
            key: ValueKey(warning),
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Expanded(child: Text(warning)),
              if (warning == _cameraAccessOff)
                TextButton(
                    onPressed: _explainCamera, child: const Text('Why camera?')),
            ]));
    return _animatedBanner(const ValueKey('camera-warning-motion'), content);
  }

  Widget _animatedBanner(Key key, Widget content) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return SizedBox(key: key, child: content);
    }
    return AnimatedSize(
        key: key,
        duration: Motion.medium,
        curve: Motion.curve,
        alignment: Alignment.topCenter,
        clipBehavior: Clip.hardEdge,
        child: AnimatedSwitcher(
            duration: Motion.medium,
            layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topCenter,
                children: [
                  if (current != null) current,
                  for (final child in previous)
                    Positioned(left: 0, right: 0, top: 0, child: child),
                ]),
            transitionBuilder: (child, animation) => AnimatedBuilder(
                animation: animation,
                child: child,
                builder: (context, child) {
                  final outgoing = animation.status == AnimationStatus.reverse;
                  return IgnorePointer(
                      ignoring: outgoing,
                      child: ExcludeSemantics(
                          excluding: outgoing,
                          child: FadeTransition(opacity: animation, child: child)));
                }),
            child: content));
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
      duration: Motion.of(context, Motion.medium),
      layoutBuilder: (current, previous) => Stack(
          fit: StackFit.expand,
          children: [if (current != null) current, ...previous]),
      transitionBuilder: (child, animation) {
        if (child.key != const ValueKey('startup-loading')) return child;
        return AnimatedBuilder(
            animation: animation,
            child: child,
            builder: (context, child) {
              final outgoing = animation.status == AnimationStatus.reverse;
              return IgnorePointer(
                  ignoring: outgoing,
                  child: ExcludeSemantics(
                      excluding: outgoing,
                      child: FadeTransition(opacity: animation, child: child)));
            });
      },
      child: _initializing
      ? const PilotLoadingScreen(key: ValueKey('startup-loading'))
      : Scaffold(
          key: const ValueKey('startup-shell'),
          bottomNavigationBar: CalorixBottomNav(
              currentIndex: _tab,
              raisedScan: false,
              todayBesideScan: true,
              onTap: _selectTab,
              isDark: Theme.of(context).brightness == Brightness.dark,
              floating: _tab == 2),
          body: PageView(
              controller: _pages,
              pageSnapping: false,
              physics: MediaQuery.disableAnimationsOf(context)
                  ? const ReducedMotionTabPhysics()
                  : const TabPagePhysics(),
              onPageChanged: (tab) => setState(() => _tab = tab),
              children: [
                for (var tab = 0; tab < 5; tab++)
                  Stack(fit: StackFit.expand, children: [
                    if (tab == 2 &&
                        _camera is DeviceCameraService &&
                        _camera.previewController?.value.isInitialized == true)
                      MealCameraPreview(controller: _camera.previewController!),
                    Column(children: [
                      // A header belongs to its page: both travel on the same native
                      // scroll track instead of changing only when a swipe commits.
                      SizedBox(
                          key: ValueKey('tab-header-$tab'),
                          height: kToolbarHeight +
                              MediaQuery.paddingOf(context).top,
                          child: _header(tab)),
                      _animatedBanner(
                          ValueKey('history-error-motion-$tab'),
                          _error == null
                              ? const SizedBox(
                                  key: ValueKey('error-empty'),
                                  width: double.infinity)
                              : Padding(
                                  key: ValueKey(_error),
                                  padding: const EdgeInsets.all(16),
                                  child: Text(_error!))),
                      if (tab == 2) _cameraWarningBanner(),
                      Expanded(
                          key: ValueKey('tab-content-$tab'),
                          child: _tabContent(tab)),
                    ]),
                    if (tab == 2 && _captureFlight != null)
                      Positioned.fill(child: _captureFlight!.sourceHero()),
                  ]),
              ])));

  void _finishCaptureFlight(_CaptureFlight flight) {
    flight.clear();
    if (mounted && identical(_captureFlight, flight)) {
      setState(() => _captureFlight = null);
    }
  }
}

class _CaptureFlight {
  _CaptureFlight(
      {required this.mealId, required this.image, required this.onClear});

  final String mealId;
  ui.Image? image;
  final VoidCallback onClear;
  bool _cleared = false;

  String get heroTag => 'tier1-capture-$mealId';

  void clear() {
    if (_cleared) return;
    _cleared = true;
    image?.dispose();
    image = null;
    onClear();
  }

  Widget shuttleBuilder(
      BuildContext context,
      Animation<double> animation,
      HeroFlightDirection flightDirection,
      BuildContext fromHeroContext,
      BuildContext toHeroContext) {
    return AnimatedBuilder(
        animation: animation,
        builder: (context, child) => ClipRRect(
            borderRadius: BorderRadius.circular(24 * animation.value),
            child: CustomPaint(
                key: ValueKey('capture-flight-image-$mealId'),
                painter: _CaptureFlightPainter(this, animation.value),
                child: const SizedBox.expand())));
  }

  Widget sourceHero() => Hero(
      tag: heroTag,
      flightShuttleBuilder: shuttleBuilder,
      child: Material(
          color: Colors.transparent,
          child: ClipRect(
              child: CustomPaint(
                  key: ValueKey('capture-source-image-$mealId'),
                  painter: _CaptureFlightPainter(this, 0),
                  child: const SizedBox.expand()))));
}

class _CaptureFlightPainter extends CustomPainter {
  const _CaptureFlightPainter(this.flight, this.progress);

  final _CaptureFlight flight;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final image = flight.image;
    if (image == null || size.isEmpty) return;
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final cover = applyBoxFit(BoxFit.cover, imageSize, size);
    final contain = applyBoxFit(BoxFit.contain, imageSize, size);
    final t = progress.clamp(0.0, 1.0);
    final coverScale = cover.destination.width / cover.source.width;
    final containScale = contain.destination.width / contain.source.width;
    final scale = coverScale + (containScale - coverScale) * t;
    final source = Offset.zero & imageSize;
    final destination = Alignment.center.inscribe(
        Size(imageSize.width * scale, imageSize.height * scale),
        Offset.zero & size);
    canvas.drawImageRect(image, source, destination,
        Paint()..filterQuality = FilterQuality.high);
  }

  @override
  bool shouldRepaint(_CaptureFlightPainter oldDelegate) =>
      !identical(oldDelegate.flight, flight) || oldDelegate.progress != progress;
}

class _CaptureRingPainter extends CustomPainter {
  const _CaptureRingPainter({this.disabledColor});
  final Color? disabledColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6;
    if (disabledColor != null) {
      paint.color = disabledColor!;
    } else {
      paint.shader = const SweepGradient(colors: AppColors.sweepGradient)
          .createShader(Offset.zero & size);
    }
    canvas.drawCircle(
        size.center(Offset.zero), size.shortestSide / 2 - 3, paint);
  }

  @override
  bool shouldRepaint(_CaptureRingPainter oldDelegate) =>
      oldDelegate.disabledColor != disabledColor;
}

/// The RecoveryCloud consent dialog's short summary.
const recoveryConsentSummary =
    'Ravlo sends the photo, without location or other hidden data, to Google Cloud in the United States to estimate the calories.';

/// The full facts previously shown in the RecoveryCloud consent dialog.
const recoveryConsentDetails =
    'Ravlo sends this photo without metadata to Google Cloud in the United States. You can close the app. If the upload fails, Ravlo may retry for 10 minutes. Your private estimate is available for 24 hours, then queued for deletion. Google may retain requests under its terms. Your meal and original photo stay on this phone.';

class _RecoveryConsentDialog extends StatefulWidget {
  const _RecoveryConsentDialog({required this.once});
  final String once;

  @override
  State<_RecoveryConsentDialog> createState() => _RecoveryConsentDialogState();
}

class _RecoveryConsentDialogState extends State<_RecoveryConsentDialog> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Send this photo for analysis?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$recoveryConsentSummary${widget.once}'),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('recovery-consent-details'),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? 'Hide details' : 'Details'),
              ),
            ),
            if (_expanded) const Text(recoveryConsentDetails),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep local')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Send photo')),
        ],
      );
}

class _MealEditor extends StatefulWidget {
  const _MealEditor(
      {super.key,
      required this.meal,
      this.openingAnalysis,
      required this.store,
      required this.targets,
      this.lookup,
      this.alerts,
      this.cloud,
      this.camera,
      this.correction,
      required this.sendPhotos,
      required this.clock,
      required this.workflow,
      required this.elapsedMilliseconds,
      this.captureTick,
      this.startEstimate = false,
      this.allowInitialEstimate,
      this.captureFlight,
      this.onCaptureFlightCancelled});
  final Tier1Meal meal;
  final MealAnalysisOperation? openingAnalysis;
  final Clock clock;
  final Tier1MealStore store;
  final Tier1Targets targets;
  final ProductLookup? lookup;
  final EstimateAlerts? alerts;
  final Tier1Cloud? cloud;
  final CameraService? camera;
  final Tier1CorrectionService? correction;
  final Tier1SendPhotosStore sendPhotos;
  final WorkflowSink workflow;
  final int Function() elapsedMilliseconds;
  final int? captureTick;
  final bool startEstimate;
  final bool Function()? allowInitialEstimate;
  final _CaptureFlight? captureFlight;
  final VoidCallback? onCaptureFlightCancelled;
  @override
  State<_MealEditor> createState() => _MealEditorState();
}

class _MealEditorState extends State<_MealEditor> with WidgetsBindingObserver {
  static const _productSearchDelay = Duration(milliseconds: 700);
  static const _minProductSearchLength = 3;
  final _foodSearch = TextEditingController();
  late final ProductLookup _lookup = widget.lookup ?? StandardProductLookup();
  Timer? _productSearchTimer;
  final Map<String, ProductLookupResult> _productSearchCache = {};
  final Map<String, Future<ProductLookupResult>> _productSearchRequests = {};
  ProductLookupResult? _productResult;
  bool _productSearching = false;
  bool _openingProduct = false;
  int _productSearchEpoch = 0;
  bool _alertsEnabled = false;
  late Tier1Meal _meal = widget.meal;
  final _form = GlobalKey<FormState>();
  late final _name =
      TextEditingController(text: _meal.name == 'New meal' ? '' : _meal.name);
  late final _kcal =
      TextEditingController(text: _displayNutrient(_meal.served?.kcal));
  late final _protein =
      TextEditingController(text: _displayNutrient(_meal.served?.proteinG));
  late final _carbs =
      TextEditingController(text: _displayNutrient(_meal.served?.carbsG));
  late final _fat =
      TextEditingController(text: _displayNutrient(_meal.served?.fatG));
  bool _busy = false, _dirty = false, _editTotals = false;
  bool _estimating = false;
  bool _drinkMode = false;
  bool _showManualPicker = true;
  AddFood? _amountFood;
  final _drinkVolume = TextEditingController();
  final _drinkKcal = TextEditingController();
  final _drinkProtein = TextEditingController();
  final _drinkCarbs = TextEditingController();
  final _drinkFat = TextEditingController();
  String _foodQuery = '';
  String? _message;
  late final _meter = WorkflowMeter(
      sessionId: const Uuid().v4(),
      elapsedMilliseconds: widget.elapsedMilliseconds);
  late bool _hasSaved = _meal.revision > 0;
  final _pendingEvents = <Map<String, dynamic>>[];
  bool _closed = false,
      _deleted = false,
      _exporting = false,
      _foreground = true,
      _frameWanted = false,
      _frameRecorded = false;
  bool _initialOfferConsumed = false;
  bool _askingToSend = false;
  MealAnalysisOperation? _joinedAnalysis;
  bool _captureHeroActive = false;
  bool _photoScrolledAway = false;
  Animation<double>? _initialOfferAnimation;
  AnimationStatusListener? _initialOfferStatusListener;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _meter.setForeground(_foreground);
    _captureHeroActive = widget.captureFlight != null;
    _trace('editor_opened');
    if (swissFoodCatalog == null) {
      // Opened before the start-up load finished.
      unawaited(loadSwissFoodCatalog().then((catalog) {
        if (mounted && catalog != null) setState(() {});
      }));
    }
    _readPhotoBarcode();
    final alertId = _meal.attempt?.id ?? _meal.completedAttemptId;
    if (alertId != null) unawaited(widget.alerts?.clearAlert(alertId));
    unawaited(_readAlertsEnabled());
    if (_meal.hasPendingPreparationQuestion) _trace('preparation_available');
    final activeAnalysis =
        MealAnalysisOperations.active(widget.store, _meal.id) ??
            widget.openingAnalysis;
    if (activeAnalysis != null) {
      _initialOfferConsumed = true;
      _joinAnalysis(activeAnalysis);
    } else {
      final previous = MealAnalysisOperations.recentOutcome(
          widget.store, _meal.id, _meal.revision);
      _message = previous?.message ??
          (_meal.attempt != null
              ? EstimateWaiting.message
              : _meal.analysisPending
              ? 'This older estimate has no saved request ID. You can send the photo again if needed.'
              : null);
    }
    if (widget.startEstimate || widget.captureFlight != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (widget.captureFlight == null) {
          _offerInitialEstimate();
        } else {
          _watchCaptureTransition();
        }
      });
    }
  }

  void _watchCaptureTransition() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    if (animation == null) {
      _completeCaptureTransition();
      return;
    }
    var transitionStarted = !route!.offstage &&
        (animation.status == AnimationStatus.forward || animation.value > 0);
    void onStatus(AnimationStatus status) {
      if (route.offstage) return;
      if (status == AnimationStatus.forward) transitionStarted = true;
      if (status == AnimationStatus.completed) {
        animation.removeStatusListener(onStatus);
        _initialOfferAnimation = null;
        _initialOfferStatusListener = null;
        _completeCaptureTransition();
      } else if (status == AnimationStatus.reverse ||
          (status == AnimationStatus.dismissed && transitionStarted)) {
        animation.removeStatusListener(onStatus);
        _initialOfferAnimation = null;
        _initialOfferStatusListener = null;
        _initialOfferConsumed = true;
        if (status == AnimationStatus.dismissed &&
            mounted &&
            _captureHeroActive) {
          setState(() => _captureHeroActive = false);
        }
      }
    }

    _initialOfferAnimation = animation;
    _initialOfferStatusListener = onStatus;
    animation.addStatusListener(onStatus);
    if (animation.status == AnimationStatus.completed) {
      onStatus(AnimationStatus.completed);
    }
  }

  void _completeCaptureTransition() {
    if (_captureHeroActive && mounted) {
      setState(() => _captureHeroActive = false);
    }
    if (widget.startEstimate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _offerInitialEstimate();
      });
    }
  }

  void _offerInitialEstimate() {
    if (_initialOfferConsumed) return;
    _initialOfferConsumed = true;
    final state = WidgetsBinding.instance.lifecycleState;
    if (!mounted ||
        !_foreground ||
        (state != null && state != AppLifecycleState.resumed) ||
        ModalRoute.of(context)?.isCurrent != true ||
        _busy ||
        _dirty ||
        widget.allowInitialEstimate?.call() != true) {
      return;
    }
    unawaited(_estimate());
  }

  Widget _messageBanner() {
    final message = _message;
    final content = message == null
        ? const SizedBox(key: ValueKey('editor-message-empty'), width: double.infinity)
        : Padding(
            key: ValueKey(message),
            padding: const EdgeInsets.only(bottom: 16),
            child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(message, semanticsLabel: message)));
    if (MediaQuery.disableAnimationsOf(context)) {
      return SizedBox(key: const ValueKey('editor-message-motion'), child: content);
    }
    return AnimatedSize(
        key: const ValueKey('editor-message-motion'),
        duration: Motion.medium,
        curve: Motion.curve,
        alignment: Alignment.topCenter,
        clipBehavior: Clip.hardEdge,
        child: AnimatedSwitcher(
            duration: Motion.medium,
            layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topCenter,
                clipBehavior: Clip.none,
                children: [
                  if (current != null) current,
                  for (final child in previous)
                    Positioned(left: 0, right: 0, top: 0, child: child),
                ]),
            transitionBuilder: (child, animation) => AnimatedBuilder(
                animation: animation,
                child: child,
                builder: (context, child) {
                  final outgoing = animation.status == AnimationStatus.reverse;
                  return IgnorePointer(
                      ignoring: outgoing,
                      child: ExcludeSemantics(
                          excluding: outgoing,
                          child: FadeTransition(opacity: animation, child: child)));
                }),
            child: content));
  }

  void _send(List<Map<String, dynamic>> events) {
    unawaited(widget.workflow
        .append(_meal.id, events)
        .catchError((_) => widget.workflow.recordFailure()));
  }

  void _trace(String kind, [Map<String, dynamic> fields = const {}]) {
    if (_deleted) return;
    try {
      final event = _meter.event(kind,
          at: widget.clock.now(),
          fields: {if (_closed) 'afterNavigation': true, ...fields});
      if (_hasSaved) {
        _send([event]);
      } else {
        _pendingEvents.add(event);
      }
    } catch (_) {
      widget.workflow.recordFailure();
    }
  }

  int? _duration(int? start) {
    if (start == null || !_meter.timingValid) return null;
    final value = widget.elapsedMilliseconds() - start;
    return value < 0 || value > 365 * 24 * 60 * 60 * 1000 ? null : value;
  }

  int? _dialogDuration(int? start) {
    final end = _meter.foregroundExcludingWaitMs;
    return start == null || end == null || end < start ? null : end - start;
  }

  Map<String, dynamic> _modelFields(Map<String, dynamic>? analysis) {
    final p = analysis?['provenance'];
    if (p is! Map) return {};
    return {
      if (p['model'] is String &&
          RegExp(r'^gemini-[a-z0-9][a-z0-9.-]{0,79}$')
              .hasMatch(p['model'] as String))
        'model': p['model'],
      if (p['promptSha256'] is String &&
          RegExp(r'^[0-9a-f]{64}$').hasMatch(p['promptSha256'] as String))
        'promptSha256': p['promptSha256'],
    };
  }

  void _scheduleResultFrame() {
    if (!_frameWanted || _frameRecorded || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_foreground || _exporting || _frameRecorded) return;
      _frameRecorded = true;
      _frameWanted = false;
      _trace(
          'result_frame', {'shutterToFrameMs': _duration(widget.captureTick)});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _meter.setForeground(_foreground && !_exporting);
    if (_foreground) {
      if (_meal.attempt != null && !_busy && !_dirty) _checkEstimate();
      unawaited(_readAlertsEnabled());
      _scheduleResultFrame();
    } else if (_captureHeroActive) {
      widget.onCaptureFlightCancelled?.call();
      setState(() => _captureHeroActive = false);
    }
  }

  /// The waiting screen may only promise an alert that can really appear.
  Future<void> _readAlertsEnabled() async {
    final enabled = await widget.alerts?.enabled() ?? false;
    if (mounted && enabled != _alertsEnabled) {
      setState(() => _alertsEnabled = enabled);
    }
  }

  Future<void> _export() async {
    if (_exporting) return;
    _trace('export_opened');
    _exporting = true;
    _meter.setForeground(false);
    try {
      Future<void> measurements() => showWorkflowExport(context,
          load: () =>
              widget.workflow.export(at: widget.clock.now(), mealId: _meal.id));
      if (_meal.photoPath != null) {
        final snapshot = _meal;
        await showMealCopyExport(context,
            canSave: !_dirty,
            save: () => saveMealCopy(snapshot, exportedAt: widget.clock.now()),
            measurements: measurements);
      } else {
        await measurements();
      }
    } finally {
      _exporting = false;
      _meter.setForeground(_foreground);
      _trace('export_closed');
    }
  }

  @override
  void dispose() {
    _cancelProductSearchTimer();
    _productSearchEpoch++;
    _foodSearch.dispose();
    WidgetsBinding.instance.removeObserver(this);
    final animation = _initialOfferAnimation;
    final listener = _initialOfferStatusListener;
    if (animation != null && listener != null) {
      animation.removeStatusListener(listener);
    }
    _meter.setForeground(false);
    _closed = true;
    _trace('editor_closed');
    _pendingEvents.clear();
    for (final c in [
      _name,
      _kcal,
      _protein,
      _carbs,
      _fat,
      _drinkVolume,
      _drinkKcal,
      _drinkProtein,
      _drinkCarbs,
      _drinkFat
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _fill() {
    _name.text = _meal.name;
    _kcal.text = _displayNutrient(_meal.served?.kcal);
    _protein.text = _displayNutrient(_meal.served?.proteinG);
    _carbs.text = _displayNutrient(_meal.served?.carbsG);
    _fat.text = _displayNutrient(_meal.served?.fatG);
  }

  Future<void> _persist(Tier1Meal meal) async {
    final previousAttempt = _meal.attempt?.id;
    await widget.store.save(meal);
    _meal = (await widget.store.load()).firstWhere((m) => m.id == meal.id);
    if (previousAttempt != null && _meal.attempt?.id != previousAttempt) {
      await widget.alerts?.clearReminder(previousAttempt);
    }
    _hasSaved = true;
    if (_pendingEvents.isNotEmpty) {
      final events = List<Map<String, dynamic>>.of(_pendingEvents);
      _pendingEvents.clear();
      _send(events);
    }
  }

  void _joinAnalysis(MealAnalysisOperation operation) {
    if (_joinedAnalysis == operation) return;
    _joinedAnalysis = operation;
    _busy = true;
    _estimating = true;
    unawaited(_observeAnalysis(operation));
  }

  Future<void> _observeAnalysis(MealAnalysisOperation operation) async {
    final outcome = await operation.result;
    if (!mounted) return;
    Tier1Meal? latest;
    try {
      latest = (await widget.store.load())
          .where((meal) => meal.id == _meal.id)
          .firstOrNull;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _estimating = false;
        _message =
            'Could not refresh local history. Reopen the app to check saved values.';
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      if (latest != null) {
        _meal = latest;
        _hasSaved = true;
        _fill();
      }
      _busy = false;
      _estimating = false;
      _joinedAnalysis = null;
      _message = outcome.message;
    });
  }

  /// A barcode found in the photo, read on the phone (owner, 2026-12-02:
  /// the photo should decide, or better enrich, when a label is there).
  String? _photoCode;

  Future<void> _readPhotoBarcode() async {
    final path = _meal.photoPath;
    if (path == null ||
        _meal.served != null ||
        _meal.analysis != null ||
        _meal.metadata['barcodeLabel'] != null) {
      return;
    }
    final code = await photoBarcodeReader(path);
    if (mounted && code != null && _meal.served == null) {
      setState(() => _photoCode = code);
    }
  }

  // The button under the text, full width: beside it, the title wrapped and
  // the 13 digits broke over two lines (S20, 2026-12-02).
  Widget _photoBarcodeOffer() => Card(
      key: const ValueKey('photo-barcode'),
      margin: EdgeInsets.zero,
      child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  const Icon(Icons.qr_code_2),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text('Barcode in this photo',
                            style: Theme.of(context).textTheme.titleMedium),
                        Text(_photoCode!,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant)),
                      ])),
                ]),
                const SizedBox(height: 12),
                FilledButton.tonal(
                    onPressed: _busy || _dirty ? null : _usePhotoBarcode,
                    child: const Text('Use its label')),
              ])));

  Future<void> _usePhotoBarcode() async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => BarcodeEntry(
            store: widget.store,
            now: widget.clock.now,
            lookup: _lookup,
            meal: _meal,
            initialCode: _photoCode)));
    if (!mounted || saved != true) return;
    _photoCode = null;
    await _reloadAfterLabel();
  }

  Future<void> _editBarcodeServing() async {
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => BarcodeEntry(
            store: widget.store,
            now: widget.clock.now,
            lookup: _lookup,
            meal: _meal)));
    if (!mounted || saved != true) return;
    await _reloadAfterLabel();
  }

  Future<void> _reloadAfterLabel() async {
    try {
      final latest = (await widget.store.load()).where((m) => m.id == _meal.id).firstOrNull;
      if (!mounted) return;
      if (latest == null) { Navigator.pop(context); return; }
      setState(() { _meal = latest; _fill(); _dirty = false; });
    } catch (_) {
      if (mounted) setState(() => _message = 'Could not refresh. Reopen the meal to check saved values.');
    }
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate() || _busy) return;
    try {
      final before = _meal.served?.kcal;
      if (_drinkMode) {
        final drink = _drinkValue();
        if (drink == null ||
            _name.text.trim().isEmpty ||
            _name.text.trim().length > 160) {
          setState(() => _message =
              'Check the drink name, label values and serving total.');
          return;
        }
        await _persist(_meal.withPackagedDrink(_name.text, drink));
      } else {
        await _persist(_meal.edit(
            _name.text,
            Tier1Nutrients(
                kcal: _numberFromField(_kcal, _meal.served?.kcal)!,
                proteinG: _numberFromField(_protein, _meal.served?.proteinG),
                carbsG: _numberFromField(_carbs, _meal.served?.carbsG),
                fatG: _numberFromField(_fat, _meal.served?.fatG)),
            at: widget.clock.now()));
      }
      _trace('manual_saved',
          {'beforeKcal': before, 'afterKcal': _meal.served?.kcal});
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(
            () => _message = 'Could not save. Existing history was preserved.');
      }
    }
  }

  void _receiveEstimate(MealAnalysisOperation operation) =>
      setState(() => _joinAnalysis(operation));

  /// Nothing here would be lost; a running estimate continues without the page.
  bool get _canLeave =>
      mounted && _hasSaved && !_dirty && (!_busy || _estimating) &&
      !_exporting && !_askingToSend && _amountFood == null &&
      ModalRoute.isCurrentOf(context) == true;

  bool _canReceiveEstimate(String id) =>
      mounted && _foreground && !_busy && !_dirty && !_exporting &&
      _meal.attempt?.id == id && ModalRoute.isCurrentOf(context) == true;

  void _checkEstimate() {
    final cloud = widget.cloud;
    if (cloud is! RecoveryCloud) return;
    final operation = recoverEstimate(widget.store, _meal, cloud, widget.clock.now,
        clearReminder: widget.alerts?.clearReminder);
    setState(() => _joinAnalysis(operation));
  }

  /// Asks when Ravlo has no standing yes; true when the photo may be sent.
  Future<bool> _maySendPhoto({bool fromCorrection = false}) async {
    bool? sendPhotos;
    try {
      sendPhotos = await widget.sendPhotos.read();
    } catch (_) {
      sendPhotos = false;
    }
    if (sendPhotos == true) return true;
    if (!mounted || _deleted || (!fromCorrection && (_busy || _dirty))) {
      return false;
    }
    final askOnce = sendPhotos == null;
    final once =
        askOnce ? ' Ravlo asks this once. You can change it in Profile.' : '';
    final approved = await showDialog<bool>(
        context: context,
        useRootNavigator: true,
        builder: (context) => widget.cloud is RecoveryCloud
            ? _RecoveryConsentDialog(once: once)
            : AlertDialog(
                title: const Text('Send this photo for analysis?'),
                scrollable: true,
                content: Text(
                    'This photo will be sent to Google Cloud in the United States for an approximate food estimate. Photo metadata is removed before sending. Google may cache or retain requests under its service terms. The app keeps your meal and photo on this phone. You can continue with manual entry instead.$once'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Keep local')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Send photo'))
                ]));
    if (approved != true) return false;
    if (askOnce) {
      try {
        await widget.sendPhotos.write(true);
      } catch (_) {
        // A failed save still sends this photo and asks again next time.
      }
    }
    return true;
  }

  Future<void> _estimate() async {
    if (!mounted || _busy || _dirty || _meal.photoPath == null) return;
    if (_meal.attempt != null && widget.cloud is RecoveryCloud) {
      _checkEstimate();
      return;
    }
    final alreadyRunning =
        MealAnalysisOperations.active(widget.store, _meal.id);
    if (alreadyRunning != null) {
      _initialOfferConsumed = true;
      _joinAnalysis(alreadyRunning);
      return;
    }
    if (_askingToSend) return;
    _askingToSend = true;
    final bool maySend;
    try {
      maySend = await _maySendPhoto();
    } finally {
      _askingToSend = false;
    }
    // The editor stays usable while the answer is read and saved.
    if (!maySend || !mounted || _busy || _dirty || _deleted) return;
    FocusScope.of(context).unfocus();
    final claim = MealAnalysisOperations.claim(widget.store, _meal.id);
    if (!claim.isOwner) {
      _initialOfferConsumed = true;
      _joinAnalysis(claim.operation);
      return;
    }
    final operation = claim.operation;
    final store = widget.store;
    final cloud = widget.cloud;
    final clock = widget.clock;
    final elapsedMilliseconds = widget.elapsedMilliseconds;
    final captureTick = widget.captureTick;
    final mealId = _meal.id;
    final openingMeal = _meal;
    final photoPath = openingMeal.photoPath!;
    int? duration(int? start) {
      if (start == null || !_meter.timingValid) return null;
      final value = elapsedMilliseconds() - start;
      return value < 0 || value > 365 * 24 * 60 * 60 * 1000
          ? null
          : value;
    }
    final started = elapsedMilliseconds();
    _meter.setWaiting(true);
    _trace('analysis_started');
    setState(() {
      _busy = true;
      _estimating = true;
      _message = null;
    });
    var committed = false;
    var localWrite = true;
    var canAnalyze = true;
    var attemptMarked = false;
    var expectedRevision = openingMeal.revision;
    int? retainedRevision =
        openingMeal.revision == 0 ? null : openingMeal.revision;
    var outcome = const MealAnalysisOutcome(MealAnalysisOutcomeKind.failed);
    Future<void> clearPendingAttempt() async {
      if (!attemptMarked) return;
      try {
        final pending = openingMeal
            .withConsent()
            .withAnalysisPending()
            .withRevision(expectedRevision);
        final cleared = pending.withAnalysisPending(false);
        if (await store.replaceIfRevision(cleared, expectedRevision)) {
          retainedRevision = expectedRevision + 1;
          if (mounted) {
            _meal = cleared.withRevision(retainedRevision!);
            _fill();
          }
          return;
        }
        var latest =
            (await store.load()).where((meal) => meal.id == mealId).firstOrNull;
        if (latest?.analysisPending == true) {
          final latestRevision = latest!.revision;
          final latestCleared = latest.withAnalysisPending(false);
          if (await store.replaceIfRevision(latestCleared, latestRevision)) {
            latest = latestCleared.withRevision(latestRevision + 1);
          } else {
            latest = (await store.load())
                .where((meal) => meal.id == mealId)
                .firstOrNull;
          }
        }
        retainedRevision = latest?.revision;
        if (latest != null && mounted) {
          _meal = latest;
          _hasSaved = true;
          _fill();
        }
      } catch (_) {
        // Retaining the marker is safer than claiming a request is known to have ended.
      }
    }
    try {
      var preflightMeal = openingMeal.withConsent().withAnalysisPending();
      if (cloud is RecoveryCloud) {
        localWrite = false;
        final owner = await photoConsentOwner(store, cloud);
        localWrite = true;
        preflightMeal = preflightMeal.withAttempt(PhotoAttempt.create(
            owner, clock.now(), openingMeal.revision + 1));
      }
      if (openingMeal.revision == 0) {
        await store.save(preflightMeal);
        attemptMarked = true;
        expectedRevision = 1;
        retainedRevision = expectedRevision;
        if (mounted) {
          _meal = preflightMeal.withRevision(expectedRevision);
          _hasSaved = true;
        }
        if (_pendingEvents.isNotEmpty) {
          final events = List<Map<String, dynamic>>.of(_pendingEvents);
          _pendingEvents.clear();
          _send(events);
        }
      } else {
        final consentSaved =
            await store.replaceIfRevision(preflightMeal, openingMeal.revision);
        if (!consentSaved) {
          final latest = (await store.load())
              .where((meal) => meal.id == mealId)
              .firstOrNull;
          retainedRevision = latest?.revision;
          if (latest != null && mounted) {
            _meal = latest;
            _fill();
          }
          final message = latest == null
              ? 'This meal was deleted before the estimate started.'
              : 'This meal changed before the estimate started. Reopen it to continue.';
          _trace('analysis_discarded', {'clientAnalysisMs': duration(started)});
          outcome = MealAnalysisOutcome(MealAnalysisOutcomeKind.discarded,
              message: message);
          canAnalyze = false;
        } else {
          attemptMarked = true;
          expectedRevision = openingMeal.revision + 1;
          retainedRevision = expectedRevision;
          if (mounted) {
            _meal = preflightMeal.withRevision(expectedRevision);
            _hasSaved = true;
          }
        }
      }
      if (canAnalyze) {
        localWrite = false;
        if (cloud == null) throw StateError('Cloud unavailable');
        final result = cloud is RecoveryCloud
            ? await resolveEstimate(store, preflightMeal.withRevision(expectedRevision),
                cloud, clock.now, initial: true,
                scheduleReminder: widget.alerts == null
                    ? null
                    : (attempt) async {
                        await widget.alerts?.scheduleReminder(attempt);
                      },
                clearReminder: widget.alerts?.clearReminder)
            : await cloud.analyze(photoPath, consent: true);
        _trace('analysis_returned', {
          'clientAnalysisMs': duration(started),
          'shutterToResponseMs': duration(captureTick)
        });
        localWrite = true;
        final analysisMeal = preflightMeal.withRevision(expectedRevision);
        final applied = await store.replaceIfRevision(
            analysisMeal.withAnalysis(result, at: clock.now()), expectedRevision);
        committed = applied;
        if (!applied) retainedRevision = null;
        _trace(applied ? 'analysis_saved' : 'analysis_discarded', {
          'clientAnalysisMs': duration(started),
          'shutterToSavedMs': applied ? duration(captureTick) : null,
          if (applied) 'afterKcal': (result['totals'] as Map)['kcal'],
          if (applied)
            'questionProposed': result['question'] is Map &&
                (result['question'] as Map)['answered'] != true,
          ..._modelFields(result)
        });
        Tier1Meal? latest;
        if (applied) {
          latest = (await store.load())
              .where((meal) => meal.id == mealId)
              .firstOrNull;
          if (latest != null && mounted) {
            _meal = latest;
            _hasSaved = true;
            _fill();
          }
        }
        if (applied && mounted) {
          _frameWanted = true;
          if (latest?.hasPendingPreparationQuestion == true) {
            _trace('preparation_available');
          }
        }
        if (!applied) {
          await clearPendingAttempt();
          latest = (await store.load())
              .where((meal) => meal.id == mealId)
              .firstOrNull;
          retainedRevision = latest?.revision;
          if (latest != null && mounted) {
            _meal = latest;
            _hasSaved = true;
            _fill();
          }
        }
        outcome = MealAnalysisOutcome(
            applied
                ? MealAnalysisOutcomeKind.saved
                : MealAnalysisOutcomeKind.discarded,
            message: applied
                ? 'Approximate estimate saved. Check the foods and portions.'
                : latest == null
                    ? 'This meal was deleted while the estimate was running; no result was saved.'
                    : 'Your newer changes were kept; this result was discarded.');
      }
    } catch (error) {
      final failure = committed
          ? const AnalysisFailure(EstimateFailure.refresh)
          : localWrite
              ? const AnalysisFailure(EstimateFailure.save)
              : AnalysisFailure.from(error);
      final recoverLater = cloud is RecoveryCloud && attemptMarked &&
          !committed && error is! AnalysisFailure;
      if (!committed && !recoverLater) await clearPendingAttempt();
      _trace(committed ? 'analysis_refresh_failed' : 'analysis_failed',
          {'clientAnalysisMs': duration(started), ...failure.fields});
      outcome = MealAnalysisOutcome(MealAnalysisOutcomeKind.failed,
          message: recoverLater ? EstimateWaiting.message : failure.message);
    } finally {
      _meter.setWaiting(false);
      MealAnalysisOperations.finish(store, mealId, operation, outcome,
          retainAtRevision: outcome.kind == MealAnalysisOutcomeKind.saved
              ? null
              : retainedRevision);
      if (mounted) {
        setState(() {
          _busy = false;
          _estimating = false;
          _message = outcome.message;
        });
        _scheduleResultFrame();
      }
    }
  }

  Future<void> _consume(double? fraction) async {
    HapticFeedback.selectionClick();
    try {
      await _persist(fraction == null
          ? _meal.clearConsumption()
          : _meal.confirmConsumption(fraction));
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) setState(() => _message = 'Consumption could not be saved.');
    }
  }

  Future<void> _answer(String answer) async {
    if (_busy || _dirty) return;
    try {
      final before = _meal.served?.kcal;
      await _persist(_meal.answerPreparation(answer, at: widget.clock.now()));
      _trace('preparation_answered', {
        'answerCode': answer,
        'beforeKcal': before,
        'afterKcal': _meal.served?.kcal
      });
      _fill();
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) {
        setState(() => _message = 'Could not save the preparation answer.');
      }
    }
  }

  Future<void> _portion(int index) async {
    if (_busy || _dirty || !_meal.canCorrectPortions) return;
    final opening = _meal, current = opening.componentMassG(index);
    final component = (opening.analysis!['components'] as List)[index] as Map;
    final original = (component['massG'] as num).toDouble();
    final dialogStarted = _meter.foregroundExcludingWaitMs;
    _trace('portion_opened', {'portionIndex': index, 'fromG': current});
    var committed = false;
    int? dialogElapsed;
    int? measuredDialog() => _meter.timingValid ? dialogElapsed : null;
    setState(() => _busy = true);
    try {
      final route = DialogRoute<PortionResult>(
          context: context,
          builder: (dialogContext) => PortionSheet(
              foodName: opening.componentName(index),
              originalGrams: original,
              currentGrams: current,
              piece: opening.componentPiece(index),
              foodReplaced: opening.foodOverrides.containsKey(index),
              originalPrediction: component['name'] as String?,
              hasManualNutritionOverride: opening.hasManualNutritionOverride,
              weighed: opening.isWeighedComponent(index),
              recordId: opening.componentRecordId(index),
              previousInput: opening.portionInputs[index],
              kcalAt: (grams) => opening.componentKcalAt(index, grams),
              onRejected: () =>
                  _trace('portion_rejected', {'portionIndex': index})));
      final result = await Navigator.of(context).push(route);
      // Wait for the form/keyboard overlay to leave before saving or popping.
      await route.completed;
      dialogElapsed = _dialogDuration(dialogStarted);
      if (result == null) {
        _trace('portion_cancelled',
            {'portionIndex': index, 'dialogForegroundMs': measuredDialog()});
        return;
      }
      if (!mounted) return;
      final grams = result.grams;
      final input = result.input;
      final restore = result.restore;
      final weighed = result.weighed;
      final updated = opening.correctPortion(index, grams,
          at: widget.clock.now(),
          input: input ??
              (!restore && grams == current
                  ? opening.portionInputs[index]
                  : null),
          weighed: restore ? false : weighed);
      if (identical(updated, opening)) {
        _trace('portion_unchanged', {
          'portionIndex': index,
          'fromG': current,
          'toG': grams,
          'dialogForegroundMs': measuredDialog()
        });
        return;
      }
      final applied =
          await widget.store.replaceIfRevision(updated, opening.revision);
      if (applied) {
        committed = true;
        _trace('portion_saved', {
          'portionIndex': index,
          'fromG': current,
          'toG': grams,
          'beforeKcal': opening.served?.kcal,
          'afterKcal': updated.served?.kcal,
          'dialogForegroundMs': measuredDialog(),
          'beforeFromOriginalAnalysis': opening.foodOverrides.isEmpty &&
              opening.portionOverrides.isEmpty &&
              !opening.hasManualNutritionOverride &&
              opening.served?.kcal ==
                  (opening.analysis!['totals'] as Map)['kcal'],
          'priorPortionAdjustmentCount': opening.adjustmentHistory
              .where((e) => e['kind'] == 'portion')
              .length,
          ..._modelFields(opening.analysis)
        });
      } else {
        _trace('portion_conflict',
            {'portionIndex': index, 'dialogForegroundMs': measuredDialog()});
      }
      if (!mounted) return;
      if (!applied) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
            const SnackBar(content: Text('Meal changed; reopen it to edit.')));
        return;
      }
      _meal = (await widget.store.load()).firstWhere((m) => m.id == opening.id);
      if (!mounted) return;
      _fill();
      setState(() {
        _dirty = false;
        _message =
            'Portion saved. Check the totals; the eaten mark was cleared.';
      });
    } catch (_) {
      if (!committed) {
        _trace('portion_failed',
            {'portionIndex': index, 'dialogForegroundMs': measuredDialog()});
      }
      if (!mounted) return;
      if (committed) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(const SnackBar(
            content: Text(
                'Portion saved, but could not refresh. Reopen the meal to check saved values.')));
      } else {
        setState(() => _message =
            'Could not save this portion. Reopen the meal to check saved values.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _describeCorrection() async {
    if (_busy ||
        _dirty ||
        widget.correction == null ||
        _meal.revision == 0 ||
        _meal.served == null) {
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) =>
        Tier1CorrectionScreen(
            meal: _meal,
            store: widget.store,
            service: widget.correction!,
            now: widget.clock.now,
            camera: widget.camera,
            maySendPhotos: () => _maySendPhoto(fromCorrection: true))));
    if (!mounted) return;
    await _reloadAfterLabel();
  }

  Future<void> _food(int index) async {
    if (_busy || _dirty || !_meal.canCorrectPortions) return;
    final opening = _meal;
    final dialogStarted = _meter.foregroundExcludingWaitMs;
    _trace('food_opened', {'portionIndex': index});
    int? dialogElapsed;
    int? measuredDialog() => _meter.timingValid ? dialogElapsed : null;
    var committed = false;
    setState(() => _busy = true);
    try {
      final question = opening.analysis?['question'];
      final extraOil = question is Map &&
          question['answered'] == true &&
          {'oil_5g', 'oil_10g', 'oil_15g'}.contains(question['answer']);
      final route = DialogRoute<ManualFoodSelection>(
          context: context,
          builder: (_) => FoodSelectionDialog(
              name: opening.componentName(index),
              grams: _displayNutrient(opening.componentMassG(index)),
              recordId: opening.foodOverrides[index],
              manualTotals: opening.hasManualNutritionOverride,
              extraOil: extraOil));
      final selected = await Navigator.of(context).push(route);
      await route.completed;
      dialogElapsed = _dialogDuration(dialogStarted);
      if (selected == null) {
        _trace('food_cancelled',
            {'portionIndex': index, 'dialogForegroundMs': measuredDialog()});
        return;
      }
      if (!mounted) return;
      final updated =
          opening.correctFood(index, selected.recordId, at: widget.clock.now());
      if (identical(updated, opening)) {
        _trace('food_unchanged',
            {'portionIndex': index, 'dialogForegroundMs': measuredDialog()});
        return;
      }
      final applied =
          await widget.store.replaceIfRevision(updated, opening.revision);
      if (applied) {
        committed = true;
        _trace('food_saved', {
          'portionIndex': index,
          'beforeKcal': opening.served?.kcal,
          'afterKcal': updated.served?.kcal,
          'dialogForegroundMs': measuredDialog()
        });
      } else {
        _trace('food_conflict',
            {'portionIndex': index, 'dialogForegroundMs': measuredDialog()});
      }
      if (!mounted) return;
      if (!applied) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
            const SnackBar(content: Text('Meal changed; reopen it to edit.')));
        return;
      }
      _meal = (await widget.store.load()).firstWhere((m) => m.id == opening.id);
      if (!mounted) return;
      _fill();
      setState(() {
        _dirty = false;
        _message =
            'Food saved. Check the totals and portion; the eaten mark was cleared.';
      });
    } catch (_) {
      if (!committed) {
        _trace('food_failed',
            {'portionIndex': index, 'dialogForegroundMs': measuredDialog()});
      }
      if (!mounted) return;
      if (committed) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(const SnackBar(
            content: Text(
                'Food saved, but could not refresh. Reopen the meal to check saved values.')));
      } else {
        const message =
            'Could not save this food. Reopen the meal to check saved values.';
        setState(() => _message = message);
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _repeat() async {
    if (_busy || _dirty) return;
    setState(() => _busy = true);
    try {
      var multiplierText = '1';
      var closed = false;
      final route = DialogRoute<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
                  title: const Text('Log this meal again?'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text(
                        'Confirm the foods and recipe are the same. This repeats an estimate, not a weighed reference.'),
                    TextFormField(
                        initialValue: '1',
                        onChanged: (value) => multiplierText = value,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                            labelText: 'Portion multiplier'))
                  ]),
                  actions: [
                    TextButton(
                        onPressed: () {
                          if (closed) return;
                          closed = true;
                          Navigator.pop(dialogContext, false);
                        },
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () {
                          if (closed) return;
                          closed = true;
                          Navigator.pop(dialogContext, true);
                        },
                        child: const Text('Confirm repeat'))
                  ]));
      final confirmed = await Navigator.of(context).push(route);
      // A pop result precedes overlay removal. Do not pop the editor during it.
      await route.completed;
      if (confirmed != true || !mounted) return;
      final amount = double.tryParse(multiplierText);
      if (amount == null || !amount.isFinite || amount <= 0 || amount > 10) {
        setState(() =>
            _message = 'Choose a portion multiplier above 0 and at most 10.');
        return;
      }
      await widget.store
          .save(_meal.repeat(const Uuid().v4(), widget.clock.now(), amount));
      _trace('repeat_saved');
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(
            () => _message = 'Could not save the repeated meal. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('Delete this meal and photo?'),
                content: const Text(
                    'This removes the saved local record and its photo. It cannot remove provider logs from a past analysis request.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Delete'))
                ]));
    if (confirmed != true) return;
    try {
      final attemptId = _meal.attempt?.id ?? _meal.completedAttemptId;
      _deleted = true;
      _pendingEvents.clear();
      await widget.store.delete(_meal.id);
      MealAnalysisOperations.clear(widget.store, _meal.id);
      if (attemptId != null) {
        await widget.alerts?.clearAlert(attemptId);
        await widget.alerts?.clearReminder(attemptId);
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      _deleted = false;
      if (mounted) {
        setState(() => _message =
            'Deletion could not finish. Check local storage and try again.');
      }
    }
  }

  // The keyboard's action key walks the form: Next from field to field, and
  // Done on the last one saves, so Save never has to be dug out from under
  // the keyboard. scrollPadding keeps the Save button in view while typing.
  Widget _number(String label, TextEditingController controller,
          {bool isRequired = false, bool last = false}) =>
      TextFormField(
          key: ValueKey(label),
          controller: controller,
          enabled: !_busy,
          onChanged: (_) => setState(() => _dirty = true),
          textInputAction: last ? TextInputAction.done : TextInputAction.next,
          onFieldSubmitted: last ? (_) => _save() : null,
          scrollPadding: const EdgeInsets.only(bottom: 140),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label),
          validator: (text) {
            if (text == null || text.trim().isEmpty) {
              return isRequired ? 'Enter the calories' : null;
            }
            final n = double.tryParse(text);
            return n == null || !n.isFinite || n < 0 || n > 1000000
                ? 'Enter a finite value from 0 to 1000000'
                : null;
          });
  PackagedDrink? _drinkValue() {
    double? parse(TextEditingController c) => double.tryParse(c.text.trim());
    final volume = parse(_drinkVolume), kcal = parse(_drinkKcal);
    if (volume == null || kcal == null) return null;
    for (final field in [_drinkProtein, _drinkCarbs, _drinkFat]) {
      if (field.text.trim().isNotEmpty && parse(field) == null) return null;
    }
    try {
      return PackagedDrink(volumeMl: volume, per100Ml: Tier1Nutrients(
          kcal: kcal, proteinG: parse(_drinkProtein),
          carbsG: parse(_drinkCarbs), fatG: parse(_drinkFat)));
    } catch (_) {
      return null;
    }
  }

  Widget _drinkNumber(String label, TextEditingController controller,
      {bool requiredValue = false, bool positive = false, bool last = false}) => TextFormField(
      controller: controller,
      enabled: !_busy,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onFieldSubmitted: last ? (_) => FocusScope.of(context).unfocus() : null,
      scrollPadding: const EdgeInsets.only(bottom: 140),
      decoration: InputDecoration(labelText: label),
      onChanged: (_) => setState(() { _dirty = true; _message = null; }),
      validator: (text) {
        if (text == null || text.trim().isEmpty) return requiredValue ? 'Enter a value' : null;
        final value = double.tryParse(text);
        if (value == null || !value.isFinite || value < 0 || value > 1000000 || (positive && value == 0)) {
          return 'Enter a valid ${positive ? 'positive ' : ''}number';
        }
        return null;
      });

  String get _productQuery => _foodQuery.trim();

  bool get _productsSearchable =>
      _lookup.searchesNames &&
      _productQuery.length >= _minProductSearchLength;

  void _cancelProductSearchTimer() {
    _productSearchTimer?.cancel();
    _productSearchTimer = null;
  }

  void _onFoodQueryChanged(String value) {
    _cancelProductSearchTimer();
    _productSearchEpoch++;
    final text = value.trim();
    final searchable =
        _lookup.searchesNames && text.length >= _minProductSearchLength;
    final cached = searchable ? _productSearchCache[text] : null;
    setState(() {
      _foodQuery = value;
      _productResult = cached;
      _productSearching = searchable && cached == null;
    });
    if (!searchable || cached != null) return;
    _productSearchTimer = Timer(_productSearchDelay, () {
      _productSearchTimer = null;
      _searchProducts(text);
    });
  }

  void _searchProductsNow() {
    _cancelProductSearchTimer();
    final text = _productQuery;
    if (!_lookup.searchesNames ||
        text.length < _minProductSearchLength) {
      return;
    }
    _productSearchEpoch++;
    final cached = _productSearchCache[text];
    if (cached != null) {
      setState(() {
        _productResult = cached;
        _productSearching = false;
      });
      return;
    }
    setState(() {
      _productResult = null;
      _productSearching = true;
    });
    _searchProducts(text);
  }

  Future<void> _searchProducts(String text) async {
    final epoch = _productSearchEpoch;
    final result = await _requestProductSearch(text);
    if (!mounted ||
        epoch != _productSearchEpoch ||
        _productQuery != text) {
      return;
    }
    setState(() {
      _productResult = result;
      _productSearching = false;
    });
  }

  Future<ProductLookupResult> _requestProductSearch(String text) async {
    final cached = _productSearchCache[text];
    if (cached != null) return cached;
    final pending = _productSearchRequests[text];
    if (pending != null) return pending;
    final request = _performProductSearch(text);
    _productSearchRequests[text] = request;
    try {
      final result = await request;
      // An outage is asked again when the same text comes back.
      if (identical(_productSearchRequests[text], request) &&
          result.status != ProductLookupStatus.unavailable) {
        _productSearchCache[text] = result;
      }
      return result;
    } finally {
      if (identical(_productSearchRequests[text], request)) {
        _productSearchRequests.remove(text);
      }
    }
  }

  Future<ProductLookupResult> _performProductSearch(String text) async {
    try {
      return await _lookup.search(text);
    } catch (_) {
      return const ProductLookupResult(ProductLookupStatus.unavailable);
    }
  }

  Future<void> _openProduct(ProductChoice choice) async {
    if (_openingProduct || _busy) return;
    _openingProduct = true;
    FocusScope.of(context).unfocus();
    try {
      final saved = await Navigator.of(context).push<Object>(
          MaterialPageRoute(
              builder: (_) => BarcodeEntry(
                  store: widget.store,
                  now: widget.clock.now,
                  lookup: _lookup,
                  initialChoice: choice)));
      if (!mounted) return;
      if (saved == true && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } finally {
      _openingProduct = false;
    }
  }

  List<Widget> _productSlivers(FoodPictureGridSpec spec) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final result = _productResult;
    final choices = _productSearching || result == null
        ? const <ProductChoice>[]
        : result.choices;
    final unavailable = !_productSearching &&
        result?.status == ProductLookupStatus.unavailable;
    final none = !_productSearching &&
        result != null &&
        !unavailable &&
        choices.isEmpty;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Migros and Coop', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                'Your search goes to Swiss Shopping; pictures come from the shops.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              if (_productSearching)
                Row(children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Searching Migros and Coop…',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ])
              else if (unavailable)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      "Migros and Coop can't be reached right now.",
                      style: theme.textTheme.bodySmall,
                    ),
                    TextButton(
                      onPressed: _searchProductsNow,
                      child: const Text('Try again'),
                    ),
                  ],
                )
              else if (none)
                Text(
                  'No Migros or Coop product found.',
                  style: theme.textTheme.bodySmall,
                ),
            ],
          ),
        ),
      ),
      if (choices.isNotEmpty)
        SliverGrid.builder(
          gridDelegate: spec.gridDelegate,
          itemCount: choices.length,
          itemBuilder: (context, index) {
            final choice = choices[index];
            final size = choice.size;
            final details =
                size == null ? choice.shop : '${choice.shop} · $size';
            return FoodPictureTile(
              tileKey:
                  ValueKey('product-picture-tile-${choice.chain}:${choice.id}'),
              image: ProductPicture(
                url: choice.imageUrl,
                size: spec.columnWidth,
                radius: 0,
              ),
              title: choice.name,
              subtitle: details,
              semanticsLabel: '${choice.name}, $details',
              enabled: !_busy && !_openingProduct,
              onTap: () => _openProduct(choice),
            );
          },
        ),
    ];
  }

  void _selectManualFood(AddFood selected) {
    FocusScope.of(context).unfocus();
    _cancelProductSearchTimer();
    _productSearchEpoch++;
    setState(() {
      _amountFood = selected;
      _message = null;
      _productSearching = false;
      _dirty = false;
      _drinkMode = false;
      _showManualPicker = false;
    });
  }

  Future<void> _saveManualFood(FoodAmountResult result) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final before = _meal.served?.kcal;
      final first = result.parts.first;
      final mix = result.mix;
      final metadata = mix == null
          ? addFoodMetadata(first.food, first.grams)
          : addFoodMetadata(mix,
              result.parts.fold<double>(0, (sum, part) => sum + part.grams));
      final saved = result.parts.length == 1
          ? _meal.edit(result.mealName, result.nutrients,
              at: widget.clock.now(),
              extraMetadata: {
                manualFoodMetadataKey: metadata,
              })
          : _meal.withManualAnalysis(
              name: result.mealName,
              nutrients: result.nutrients,
              analysis: buildAddFoodAnalysis(
                  mealName: result.mealName, parts: result.parts),
              metadata: {
                manualFoodMetadataKey: metadata,
              },
              at: widget.clock.now());
      await _persist(saved);
      _trace('manual_saved',
          {'beforeKcal': before, 'afterKcal': _meal.served?.kcal});
      if (mounted) Navigator.pop(context);
    } catch (_) {
      // Only here: after a save the closing page must not rebuild unlocked.
      if (mounted) {
        setState(() {
          _busy = false;
          _message = 'Could not save. Existing history was preserved.';
        });
      }
    }
  }

  void _startManualForm({required bool drink}) {
    FocusScope.of(context).unfocus();
    _cancelProductSearchTimer();
    _productSearchEpoch++;
    setState(() {
      _name.clear();
      _kcal.clear();
      _protein.clear();
      _carbs.clear();
      _fat.clear();
      _drinkVolume.clear();
      _drinkKcal.clear();
      _drinkProtein.clear();
      _drinkCarbs.clear();
      _drinkFat.clear();
      _foodQuery = '';
      _foodSearch.clear();
      _productResult = null;
      _productSearching = false;
      _message = null;
      _dirty = false;
      _amountFood = null;
      _drinkMode = drink;
      _showManualPicker = false;
    });
  }

  void _returnToManualPicker() {
    FocusScope.of(context).unfocus();
    setState(() {
      _name.clear();
      _kcal.clear();
      _protein.clear();
      _carbs.clear();
      _fat.clear();
      _drinkVolume.clear();
      _drinkKcal.clear();
      _drinkProtein.clear();
      _drinkCarbs.clear();
      _drinkFat.clear();
      _message = null;
      _dirty = false;
      _amountFood = null;
      _drinkMode = false;
      _showManualPicker = true;
    });
    // The search text is still there; pick its product search up again.
    _onFoodQueryChanged(_foodQuery);
  }

  Widget _manualFoodPicker() {
    final query = _foodQuery.trim();
    final catalog = currentAddFoodCatalog();
    final results = query.isEmpty
        ? const <AddFood>[]
        : currentAddFoodSearchIndex().search(query);
    final groups = query.isEmpty ? catalog.emptySearchGroups : const <AddFoodGroup>[];
    final count = query.isEmpty
        ? groups.fold<int>(0, (total, group) => total + group.foods.length)
        : results.length;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 12, 0),
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('CAMERA-FREE LOGGING',
                        style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            letterSpacing: 1.2)),
                    const SizedBox(height: 4),
                    Text('Add food', style: theme.textTheme.headlineSmall),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: _busy ? null : () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: TextField(
              key: const ValueKey('manual-food-search'),
              controller: _foodSearch,
              onChanged: _onFoodQueryChanged,
              onSubmitted: (_) => _searchProductsNow(),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search foods…',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: scheme.surfaceContainerHighest,
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(18),
                    borderSide: BorderSide(color: scheme.outlineVariant)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(18),
                    borderSide: BorderSide(color: scheme.outlineVariant)),
              ),
            ),
          ),
          if (count > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Row(children: [
                Expanded(
                  child: Text(
                      query.isEmpty ? 'All foods' : 'Matching foods',
                      style: theme.textTheme.labelLarge),
                ),
                const SizedBox(width: 8),
                Text('$count', style: theme.textTheme.bodySmall),
              ]),
            ),
          Expanded(
            child: !_productsSearchable && count == 0
                ? const Center(child: Text('No matching foods'))
                : FoodPictureGrid(
                    // Another text starts at its first match again.
                    key: ValueKey(_productQuery),
                    addFoods: results,
                    addFoodGroups: query.isEmpty ? groups : null,
                    onAddFoodSelected: _selectManualFood,
                    enabled: !_busy,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    trailingSlivers:
                        _productsSearchable ? _productSlivers : null,
                  ),
          ),
          // While searching, the pictures need the room beside the keyboard.
          if (_productQuery.isEmpty ||
              MediaQuery.viewInsetsOf(context).bottom == 0 ||
              (count == 0 && !_productsSearchable))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      onPressed:
                          _busy ? null : () => _startManualForm(drink: false),
                      icon: const Icon(Icons.add),
                      label: const Text('Create custom food'),
                    ),
                    TextButton.icon(
                      onPressed:
                          _busy ? null : () => _startManualForm(drink: true),
                      icon: const Icon(Icons.local_drink_outlined),
                      label: const Text('Packaged drink'),
                    ),
                  ]),
            ),
        ],
      ),
    );
  }

  Widget _amount(String label, double fraction, {required bool selected}) {
    final onPressed = _busy || _dirty ? null : () => _consume(fraction);
    return Pressable(
        child: selected
            ? FilledButton.tonal(onPressed: onPressed, child: Text(label))
            : OutlinedButton(onPressed: onPressed, child: Text(label)));
  }

  String get _estimateLabel => _busy ? 'Estimating…'
      : _meal.attempt != null ? 'Check estimate' : 'Estimate photo';

  Widget _estimateButton({required bool hasEstimate}) => Pressable(
      child: hasEstimate
          ? FilledButton.tonalIcon(
              onPressed: _busy || _dirty ? null : _estimate,
              icon: const Icon(Icons.auto_awesome_outlined),
              label: Text(_estimateLabel))
          : FilledButton.icon(
              onPressed: _busy || _dirty ? null : _estimate,
              icon: const Icon(Icons.auto_awesome_outlined),
              label: Text(_estimateLabel)));

  Widget _heroAction(
          String label, IconData icon, VoidCallback? action) =>
      DecoratedBox(
          decoration: BoxDecoration(
              color: const Color(0xB0080A0D),
              borderRadius: BorderRadius.circular(24)),
          child: IconButton(
              tooltip: label,
              onPressed: action,
              color: AppColors.cameraOverlayText,
              disabledColor: AppColors.cameraOverlayText.withValues(alpha: .58),
              icon: Icon(icon)));

  static const _scrolledBarHeight = 56.0;

  bool _updateScrolledBar(int depth, ScrollMetrics metrics) {
    if (depth != 0 || _meal.photoPath == null) return false;
    // Switch before the details slide under the round photo buttons.
    final scrolledAway =
        metrics.pixels >= mealPhotoHeight - _scrolledBarHeight;
    if (scrolledAway != _photoScrolledAway) {
      setState(() => _photoScrolledAway = scrolledAway);
    }
    return false;
  }

  Widget _scrolledPhotoBar(BuildContext context) {
    final theme = Theme.of(context);
    Widget action(String label, IconData icon, VoidCallback? onPressed) =>
        IconButton(
            tooltip: label, onPressed: onPressed, icon: Icon(icon));
    return Material(
      key: const ValueKey('meal-scroll-bar'),
      color: theme.scaffoldBackgroundColor,
      elevation: 0,
      child: SizedBox(
        height: _scrolledBarHeight,
        child: Row(children: [
          if (Navigator.canPop(context))
            action(
                'Back', Icons.arrow_back, () => Navigator.maybePop(context))
          else
            const SizedBox(width: 12),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              _meal.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (_hasSaved)
            action('Export meal', Icons.download_outlined,
                _busy || _exporting ? null : _export),
          action('Delete meal', Icons.delete_outline, _busy ? null : _delete),
        ]),
      ),
    );
  }

  Widget _editTotalsButton() => Tooltip(
        message: 'Edit totals',
        excludeFromSemantics: true,
        child: OutlinedButton.icon(
          onPressed: _busy ? null : () => setState(() => _editTotals = true),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            minimumSize: const Size(0, 40),
          ),
          icon: const Icon(Icons.edit_outlined, size: 18),
          label: const Text('Edit', semanticsLabel: 'Edit totals'),
        ),
      );

  bool get _canAddPhotoOrFix =>
      _hasSaved &&
      _meal.served != null &&
      widget.correction != null &&
      !_estimating &&
      _meal.attempt == null &&
      !_meal.analysisPending &&
      MealAnalysisOperations.active(widget.store, _meal.id) == null;

  Widget _extraPhotosRow(BuildContext context) {
    final files = <File>[];
    for (final name in _meal.extraPhotos) {
      final file = widget.store.extraPhotoFile(name);
      if (file != null) files.add(file);
    }
    if (files.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final file in files)
          Semantics(
            button: true,
            label: 'View added photo',
            child: Tooltip(
              message: 'View added photo',
              child: InkWell(
                key: ValueKey('extra-photo-${file.uri.pathSegments.last}'),
                borderRadius: BorderRadius.circular(10),
                onTap: () => showMealPhoto(context, file.path),
                child: MealThumb(photoPath: file.path),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _summary(BuildContext context, Tier1Nutrients served, String status) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final fraction = _meal.consumedFraction ?? 1;
    final macros = <(String, double?, Color, int)>[
      ('Protein', served.proteinG, AppColors.protein, widget.targets.proteinG),
      ('Carbs', served.carbsG, AppColors.carbs, widget.targets.carbsG),
      ('Fat', served.fatG, AppColors.fat, widget.targets.fatG),
    ];
    final card = BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outline));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Semantics(
          header: true,
          child: Text(
              MaterialLocalizations.of(context)
                  .formatMediumDate(_meal.capturedAt.toLocal()),
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: scheme.onSurfaceVariant))),
      const SizedBox(height: 4),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
            child: Semantics(
                header: true,
                child: Text(_meal.name,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w600)))),
        const SizedBox(width: 8),
        _editTotalsButton(),
      ]),
      const SizedBox(height: 12),
      Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: card,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Calories in serving', style: theme.textTheme.labelMedium),
            Semantics(
                label: '${served.kcal.round()} kilocalories',
                excludeSemantics: true,
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          CountText(
                              value: served.kcal.round(),
                              style: theme.textTheme.headlineMedium
                                  ?.copyWith(fontWeight: FontWeight.w600)),
                          Text(' kcal', style: theme.textTheme.bodyMedium),
                        ]))),
            AnimatedSize(
                duration: Motion.of(context, Motion.medium),
                alignment: Alignment.topLeft,
                curve: Motion.curve,
                child: status.isEmpty
                    ? const SizedBox.shrink()
                    : MotionLabel(
                        key: const ValueKey('meal-summary-status'),
                        valueKey: status,
                        text: status,
                        semanticLabel: status,
                        style: theme.textTheme.bodyMedium)),
          ])),
      if (macros.any((macro) => macro.$2 != null)) ...[
        const SizedBox(height: 12),
        Container(
            key: const ValueKey('meal-summary-macros'),
            decoration: card,
            child: Column(children: [
              for (final (name, value, color, target) in macros)
                if (value != null)
                  Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(children: [
                              Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                      color: color, shape: BoxShape.circle)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    Text(name),
                                    MotionLabel(
                                        key: ValueKey(
                                            'meal-summary-served-$name'),
                                        valueKey: value.toStringAsFixed(1),
                                        text: '${_wholeGrams(value)} g served',
                                        semanticLabel:
                                            '$name ${_wholeGrams(value)} grams served',
                                        style: theme.textTheme.titleSmall),
                                  ],
                                ),
                              ),
                            ]),
                            const SizedBox(height: 8),
                            if (target > 0) ...[
                              Builder(builder: (context) {
                                final percent =
                                    (value * fraction / target * 100).round();
                                final eaten = _wholeGrams(value * fraction);
                                final macro = name.toLowerCase();
                                return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(99),
                                          child: ExcludeSemantics(
                                            child:
                                                TweenAnimationBuilder<double>(
                                              key: ValueKey(
                                                  'meal-summary-progress-$name'),
                                              tween: Tween(
                                                end: (percent / 100)
                                                  .clamp(0.0, 1.0),
                                              ),
                                              duration: Motion.of(
                                                  context, Motion.medium),
                                              curve: Motion.curve,
                                              builder: (_, progress, __) =>
                                                  LinearProgressIndicator(
                                                minHeight: 4,
                                                value: progress,
                                              color: color,
                                              backgroundColor:
                                                    scheme.outlineVariant,
                                              ),
                                            ),
                                          )),
                                      const SizedBox(height: 4),
                                      Align(
                                        alignment: Alignment.centerLeft,
                                        child: MotionLabel(
                                            key: ValueKey(
                                                'meal-summary-eaten-$name'),
                                            valueKey:
                                                '${value * fraction}:$percent',
                                            text: fraction == 1
                                                ? '$percent% of $macro target'
                                                : '$eaten g eaten · $percent% of $macro target',
                                            semanticLabel: fraction == 1
                                                ? '$percent percent of $macro target'
                                                : '$eaten grams eaten, $percent percent of $macro target',
                                            textAlign: TextAlign.left,
                                            style: theme.textTheme.bodySmall),
                                      ),
                                    ]);
                              }),
                            ] else
                              Text('$name target unavailable',
                                  style: theme.textTheme.bodySmall),
                          ])),
            ])),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final analysis = _meal.analysis;
    final question = analysis?['question'] is Map
        ? Map<String, dynamic>.from(analysis!['question'] as Map)
        : null;
    final canCorrect = _meal.canCorrectPortions;
    final served = _meal.served;
    // An estimate reads as a result first; the form appears on request, and
    // straight away when there is nothing to show yet (manual entry).
    final summary = served != null && !_editTotals;
    // A manual entry that holds nothing yet is not an estimate of anything.
    // The amount step closes with its save and stays as it is meanwhile.
    final blank = _amountFood != null ||
        (served == null && _meal.photoPath == null && !_hasSaved);
    final showingPicker = blank && _showManualPicker;
    final fraction = _meal.consumedFraction ?? 1;
    final partly = served != null && fraction != 1;
    final status = partly
        ? '${_meal.consumedKcal!.round()} kcal counted · you ate part of it'
        : '';
    return PopScope<Object?>(
      canPop: !blank || showingPicker,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _cancelProductSearchTimer();
          _productSearchEpoch++;
        } else if (blank && !showingPicker && !_busy) {
          _returnToManualPicker();
        }
      },
      child: Scaffold(
      appBar: _meal.photoPath != null || showingPicker
          ? null
          : AppBar(
              automaticallyImplyLeading: !blank,
              leading: blank
                  ? IconButton(
                      tooltip: 'Back',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: _busy ? null : _returnToManualPicker,
                    )
                  : null,
              title: Text(blank ? 'New meal' : 'Meal estimate'),
              actions: [
                if (blank && !showingPicker)
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                // Nothing to export until the meal has been saved once. Delete stays:
                // a stored record must always be removable, whatever its revision.
                if (_hasSaved && !blank)
                  IconButton(
                    tooltip: _meal.photoPath == null
                        ? 'Export measurements'
                        : 'Export meal',
                    onPressed: _busy || _exporting ? null : _export,
                    icon: const Icon(Icons.download_outlined),
                  ),
                if (!blank && _meal.photoPath == null)
                  IconButton(
                    tooltip: 'Delete meal',
                    onPressed: _busy ? null : _delete,
                    icon: const Icon(Icons.delete_outline),
                  ),
              ],
            ),
        body: Stack(
          fit: StackFit.expand,
          children: [
            // Keeping the grid mounted preserves its search text and scroll
            // when the amount step goes back to it.
            if (blank)
              ExcludeFocus(
                excluding: !showingPicker,
                child: Visibility(
                  visible: showingPicker,
                  maintainState: true,
                  child: _manualFoodPicker(),
                ),
              ),
            StateFade(
              state: (
                showingPicker,
                _amountFood != null,
                _estimating,
                summary && !blank
              ),
              child: showingPicker
                  ? const SizedBox.shrink()
                  : _amountFood != null
                      ? SafeArea(
                          top: false,
                          bottom: false,
                          child: FoodAmountStep(
                            food: _amountFood!,
                            enabled: !_busy,
                            message: _message,
                            toppings: currentAddFoodCatalog().toppings,
                            onSubmit: _saveManualFood,
                          ),
                        )
                      : SafeArea(
        top: _meal.photoPath != null,
        bottom: false,
        child: Stack(
          fit: StackFit.expand,
          children: [
                      ExcludeFocus(
                        excluding: _estimating && _meal.photoPath != null,
                        child: Visibility(
                        visible: !(_estimating && _meal.photoPath != null),
                        maintainState: true,
                child: Semantics(
              sortKey: const OrdinalSortKey(1.0),
              container: true,
              child: Form(
                key: _form,
                child: NotificationListener<ScrollMetricsNotification>(
                  // Also covers a page that gets shorter without a scroll.
                  onNotification: (notification) => _updateScrolledBar(
                      notification.depth, notification.metrics),
                  child: NotificationListener<ScrollNotification>(
                  onNotification: (notification) => _updateScrolledBar(
                      notification.depth, notification.metrics),
                  child: ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    if (_meal.photoPath != null)
                      MealPhotoPreview(
                          photoPath: _meal.photoPath!,
                          heroTag: _captureHeroActive
                              ? widget.captureFlight?.heroTag
                              : null,
                          flightShuttleBuilder: _captureHeroActive
                              ? widget.captureFlight?.shuttleBuilder
                              : null),
                    Container(
                      decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .scaffoldBackgroundColor,
                        borderRadius: _meal.photoPath == null
                            ? null
                            : const BorderRadius.vertical(
                                top: Radius.circular(28),
                              ),
                      ),
                      padding: const EdgeInsets.all(20),
                      child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                        children: [
                          _messageBanner(),
                                      if (_meal.photoPath != null &&
                                          served == null) ...[
                            if (_photoCode != null) ...[
                              _photoBarcodeOffer(),
                              const SizedBox(height: 12),
                            ],
                            _estimateButton(hasEstimate: false),
                            const SizedBox(height: 12),
                          ],
                          if (summary) ...[
                            AnimatedSize(
                                          duration:
                                              Motion.of(context, Motion.medium),
                              curve: Motion.curve,
                              alignment: Alignment.topCenter,
                                          child:
                                              _summary(context, served, status),
                            ),
                            if (_canAddPhotoOrFix)
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: OutlinedButton.icon(
                                  onPressed:
                                      _busy || _dirty ? null : _describeCorrection,
                                  icon: const Icon(Icons.add_a_photo_outlined),
                                  label: const Text('Add photo or fix'),
                                ),
                              ),
                            _extraPhotosRow(context),
                            if (_meal.metadata['barcodeLabel'] != null)
                              TextButton(
                                  onPressed: _busy || _dirty ? null : _editBarcodeServing,
                                  child: const Text('Edit serving')),
                            if (_meal.packagedDrink != null) ...[
                              Text(
                                'Serving: ${_displayNutrient(_meal.packagedDrink!.volumeMl)} mL · '
                                '${_displayNutrient(_meal.packagedDrink!.per100Ml.kcal)} kcal per 100 mL',
                              ),
                                          if (_meal.packagedDrink!.per100Ml
                                                      .proteinG !=
                                      null ||
                                              _meal.packagedDrink!.per100Ml
                                                      .carbsG !=
                                      null ||
                                              _meal.packagedDrink!.per100Ml
                                                      .fatG !=
                                                  null)
                                Text(
                                  'Per 100 mL:'
                                  '${_meal.packagedDrink!.per100Ml.proteinG == null ? '' : ' ${_displayNutrient(_meal.packagedDrink!.per100Ml.proteinG)} g protein'}'
                                  '${_meal.packagedDrink!.per100Ml.carbsG == null ? '' : ' ${_displayNutrient(_meal.packagedDrink!.per100Ml.carbsG)} g carbs'}'
                                  '${_meal.packagedDrink!.per100Ml.fatG == null ? '' : ' ${_displayNutrient(_meal.packagedDrink!.per100Ml.fatG)} g fat'}',
                                ),
                            ],
                          ] else ...[
                            if (blank) ...[
                              Text(
                                'Camera-free logging',
                                            style: Theme.of(context)
                                                .textTheme
                                                .labelMedium,
                                          ),
                                          MotionLabel(
                                            key: const ValueKey(
                                                'manual-entry-kind'),
                                            valueKey:
                                                _drinkMode ? 'drink' : 'custom',
                                            text: _drinkMode
                                                ? 'Packaged drink'
                                                : 'Create custom food',
                                            semanticLabel: _drinkMode
                                                ? 'Packaged drink'
                                                : 'Create custom food',
                                            style: Theme.of(context)
                                                .textTheme
                                                .headlineSmall,
                              ),
                            ] else ...[
                              // a photo kept on the phone has no estimate to speak of yet
                              Text(
                                served == null
                                    ? 'Your photo'
                                    : _meal.metadata['barcodeLabel'] != null
                                        ? 'From the label'
                                        : 'Estimated calories',
                                style: Theme.of(
                                  context,
                                ).textTheme.headlineSmall,
                              ),
                              if (served == null)
                                const Text(
                                  'Estimate it, or fill in the meal yourself.',
                                ),
                              if (status.isNotEmpty) Text(status),
                            ],
                          ],
                          // A label read off the photo's barcode is no estimate.
                          if (_meal.photoPath != null &&
                              _meal.metadata['barcodeLabel'] == null) ...[
                            if (summary) const SizedBox(height: 24),
                            Semantics(
                              header: true,
                              child: Text(
                                'Meal estimate',
                                            style: Theme.of(context)
                                                .textTheme
                                                .labelMedium,
                              ),
                            ),
                            if (served != null) ...[
                              const SizedBox(height: 12),
                              _estimateButton(hasEstimate: true),
                            ],
                          ],
                          if (!summary) ...[
                            const SizedBox(height: 16),
                            if (blank) ...[
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _startManualForm(
                                          drink: !_drinkMode,
                                        ),
                                  child: Text(
                                    _drinkMode
                                        ? 'Enter food'
                                        : 'Packaged drink',
                                  ),
                                ),
                              ),
                            ],
                            TextFormField(
                              key: const ValueKey('meal-name-input'),
                              controller: _name,
                              enabled: !_busy,
                              // a blank manual entry starts with the keyboard up
                              autofocus: blank && !_showManualPicker,
                              textInputAction: TextInputAction.next,
                              textCapitalization: TextCapitalization.sentences,
                              scrollPadding: const EdgeInsets.only(bottom: 140),
                              onChanged: (_) => setState(() => _dirty = true),
                              decoration: const InputDecoration(
                                labelText: 'Meal name',
                              ),
                              validator: (v) =>
                                  v == null ||
                                      v.trim().isEmpty ||
                                      v.trim().length > 160
                                  ? 'Enter a meal name (up to 160 characters)'
                                  : null,
                            ),
                            const SizedBox(height: 12),
                            if (_drinkMode) ...[
                              _drinkNumber(
                                'Volume (mL)',
                                _drinkVolume,
                                requiredValue: true,
                                positive: true,
                              ),
                              const SizedBox(height: 12),
                              _drinkNumber(
                                'Calories per 100 mL',
                                _drinkKcal,
                                requiredValue: true,
                              ),
                              const SizedBox(height: 12),
                              _drinkNumber(
                                'Protein per 100 mL (g, optional)',
                                _drinkProtein,
                              ),
                              const SizedBox(height: 12),
                              _drinkNumber(
                                'Carbs per 100 mL (g, optional)',
                                _drinkCarbs,
                              ),
                              const SizedBox(height: 12),
                              _drinkNumber(
                                'Fat per 100 mL (g, optional)',
                                _drinkFat,
                                last: true,
                              ),
                              const SizedBox(height: 16),
                              Builder(
                                builder: (context) {
                                  final total = _drinkValue()?.total;
                                  if (total == null) {
                                    return const Text(
                                      'Enter volume and label values to see the total.',
                                    );
                                  }
                                  return Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      'Serving: ${_displayNutrient(total.kcal)} kcal'
                                      '${total.proteinG == null ? '' : ' · ${_displayNutrient(total.proteinG)} g protein'}'
                                      '${total.carbsG == null ? '' : ' · ${_displayNutrient(total.carbsG)} g carbs'}'
                                      '${total.fatG == null ? '' : ' · ${_displayNutrient(total.fatG)} g fat'}',
                                    ),
                                  );
                                },
                              ),
                            ] else ...[
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    width: .5,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.outline,
                                  ),
                                ),
                                child: _number(
                                  'Calories (kcal)',
                                  _kcal,
                                  isRequired: true,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    width: .5,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.outline,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    _number('Protein g (optional)', _protein),
                                    const SizedBox(height: 12),
                                    _number('Carbs g (optional)', _carbs),
                                    const SizedBox(height: 12),
                                    _number(
                                      'Fat g (optional)',
                                      _fat,
                                      last: true,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                          const SizedBox(height: 16),
                          // Nothing to save while the summary is showing: the way out is a
                          // quiet Done, and Save appears with the form.
                          if (summary && !_dirty)
                            Pressable(
                              child: OutlinedButton(
                                onPressed: _busy
                                    ? null
                                    : () => Navigator.pop(context),
                                child: const Text('Done'),
                              ),
                            )
                          else ...[
                            Pressable(
                              child: served == null && _meal.photoPath != null
                                  ? FilledButton.tonal(
                                      onPressed: _busy ? null : _save,
                                      child: const Text('Save meal'),
                                    )
                                  : FilledButton(
                                      onPressed: _busy ? null : _save,
                                      child: const Text('Save meal'),
                                    ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              blank
                                  ? 'Protein, carbs and fat are optional.'
                                  : 'Saving counts the meal as fully eaten again. Empty macros stay empty.',
                            ),
                          ],
                          if (analysis != null) ...[
                            const Divider(height: 32),
                            Text(
                              'Recognized foods and nutrient sources',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 4),
                            if (canCorrect && widget.correction != null && _meal.revision > 0)
                              TextButton(onPressed: _busy || _dirty ? null : _describeCorrection, child: const Text('Describe a correction')),
                            for (
                              var index = 0;
                              index <
                                  (analysis['components'] as List? ?? [])
                                      .length;
                              index++
                            )
                              Builder(
                                builder: (_) {
                                  final c = Map<String, dynamic>.from(
                                    (analysis['components'] as List)[index]
                                        as Map,
                                  );
                                  final source = Map<String, dynamic>.from(
                                    c['source'] as Map,
                                  );
                                  final current = canCorrect
                                      ? _meal.componentMassG(index)
                                      : null;
                                  final original = c['massG'] is num
                                      ? (c['massG'] as num).toDouble()
                                      : null;
                                  // The saved mass is only a stand-in then.
                                  final amountUnknown = current == original &&
                                      c['assumptions'] is List &&
                                      (c['assumptions'] as List)
                                          .contains(amountUnknownAssumption);
                                  final foodId = _meal.foodOverrides[index],
                                      record = foodId == null
                                          ? null
                                          : manualFood(foodId);
                                  final foodName = canCorrect
                                      ? _meal.componentName(index)
                                      : c['name'] as String;
                                  final preparation =
                                      record?.preparation ?? c['preparation'];
                                  final kcal = canCorrect
                                      ? _meal.componentKcal(index)
                                      : null;
                                  final piece = canCorrect
                                      ? _meal.componentPiece(index)
                                      : null;
                                  final pieceText = _portionCountText(
                                    piece: piece,
                                    grams: current,
                                    originalGrams: original,
                                    exact: _meal.portionInputs[index]?.unit ==
                                        'pieces',
                                  );
                                  final scheme = Theme.of(context).colorScheme;
                                  // One card per food: what it is in the ink colour, where
                                  // its numbers come from in the secondary colour, and both
                                  // corrections side by side under it. The plain text is
                                  // unchanged, so it reads the same to tests and readers.
                                  return Container(
                                    margin: const EdgeInsets.symmetric(
                                      vertical: 6,
                                    ),
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      12,
                                      8,
                                      4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: scheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(color: scheme.outline),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: Text.rich(
                                                TextSpan(
                                                  children: [
                                                    TextSpan(
                                                      text:
                                                          '$foodName${pieceText == null ? '' : ' · $pieceText'}${amountUnknown ? '' : ' · ${current == null ? c['massG'] : _displayNutrient(current)} g'}',
                                                      style: Theme.of(
                                                        context,
                                                      ).textTheme.titleSmall,
                                                    ),
                                                    if (_meal.isWeighedComponent(
                                                        index))
                                                      WidgetSpan(
                                                        alignment:
                                                            PlaceholderAlignment
                                                                .middle,
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .only(
                                                                  left: 4),
                                                          child: Tooltip(
                                                            message:
                                                                'Weighed on a scale',
                                                            child: Icon(
                                                              Icons
                                                                  .scale_outlined,
                                                              size: 16,
                                                              color: Theme.of(
                                                                      context)
                                                                  .textTheme
                                                                  .titleSmall
                                                                  ?.color,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    if (preparation is String &&
                                                        preparation.isNotEmpty)
                                                      TextSpan(
                                                        text: ' · $preparation',
                                                        style: Theme.of(
                                                          context,
                                                        ).textTheme.titleSmall,
                                                      ),
                                                    TextSpan(
                                                      text:
                                                          '\n${record != null
                                                              ? 'Your choice from the food database'
                                                              : switch (source['kind']) {
                                                                  'database_match' => 'From the food database',
                                                                  'swiss_fcdb' => 'From the Swiss food database',
                                                                  'correction' => 'From your correction',
                                                                  'saved_entry' => 'From your entry',
                                                                  _ => 'Estimated from the photo',
                                                                }}',
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .bodySmall
                                                          ?.copyWith(
                                                            color: scheme
                                                                .onSurfaceVariant,
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                            if (kcal != null)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  left: 12,
                                                  right: 8,
                                                ),
                                                child: Text(
                                                  '${kcal.round()} kcal',
                                                  style: Theme.of(
                                                    context,
                                                  ).textTheme.titleSmall,
                                                ),
                                              ),
                                          ],
                                        ),
                                        if (record != null) ...[
                                          Text(
                                            'Original prediction: ${c['name']} · ${c['preparation']}',
                                          ),
                                          if ((c['assumptions'] as List? ?? [])
                                              .isNotEmpty)
                                            Text(
                                              'Original assumptions: ${(c['assumptions'] as List).join('; ')}',
                                            ),
                                          SelectableText(record.sourceUrl),
                                          if (source['kind'] == 'swiss_fcdb' && source['sourceUrl'] is String)
                                            SelectableText(source['sourceUrl'] as String),
                                        ] else if ((c['assumptions'] as List? ??
                                                [])
                                            .isNotEmpty)
                                          Text(
                                            (c['assumptions'] as List).join(
                                              '; ',
                                            ),
                                          ),
                                        if (_meal.portionInputs[index]
                                            case final portion?)
                                          if (portion.unit != 'pieces' ||
                                              portion.referenceSource != 'photo')
                                            Text(
                                              portion.unit == 'batch'
                                                  ? '${portion.numerator}/${portion.denominator} of the photographed food'
                                                  : '${portion.numerator}/${portion.denominator} of ${_displayNutrient(portion.amount)} ${portion.unit}',
                                            ),
                                        if (_meal.portionOverrides.containsKey(
                                          index,
                                        ))
                                          Text(
                                            'Original estimate: ${_displayNutrient(original)} g${current == 0 ? ' · Not counted in the totals' : ''}',
                                          ),
                                        if (canCorrect)
                                          Wrap(
                                            spacing: 16,
                                            runSpacing: 4,
                                            children: [
                                              Tooltip(
                                                message:
                                                    'Edit portion for $foodName',
                                                child: TextButton(
                                                  style:
                                                      TextButton.styleFrom(
                                                    padding: EdgeInsets.zero,
                                                    minimumSize:
                                                        const Size(44, 44),
                                                    alignment: AlignmentDirectional
                                                        .centerStart,
                                                  ),
                                                  onPressed: _busy || _dirty
                                                      ? null
                                                      : () => _portion(index),
                                                  child: const Text(
                                                    'Edit portion',
                                                  ),
                                                ),
                                              ),
                                              Tooltip(
                                                message:
                                                    'Change food for $foodName',
                                                child: TextButton(
                                                  style:
                                                      TextButton.styleFrom(
                                                    padding: EdgeInsets.zero,
                                                    minimumSize:
                                                        const Size(44, 44),
                                                    alignment: AlignmentDirectional
                                                        .centerStart,
                                                  ),
                                                  onPressed: _busy || _dirty
                                                      ? null
                                                      : () => _food(index),
                                                  child: const Text(
                                                    'Change food',
                                                  ),
                                                ),
                                              ),
                                            ],
                                          )
                                        else
                                          const SizedBox(height: 8),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            // What still needs the user: amber, the product's colour for
                            // "needs review", and the answers as buttons in a row.
                            if ((analysis['ambiguities'] as List? ?? [])
                                    .isNotEmpty ||
                                (question != null &&
                                    _meal.hasPendingPreparationQuestion))
                              Container(
                                margin: const EdgeInsets.symmetric(vertical: 6),
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  12,
                                  16,
                                  8,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.needsReview.withValues(
                                    alpha: 0.12,
                                  ),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: AppColors.needsReview.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Needs a look',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.labelLarge,
                                    ),
                                    const SizedBox(height: 8),
                                    for (final ambiguity
                                        in (analysis['ambiguities'] as List? ??
                                            []))
                                      Text('Unresolved: $ambiguity'),
                                    if (question != null &&
                                        _meal
                                            .hasPendingPreparationQuestion) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        question['text'] as String,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleSmall,
                                      ),
                                      Wrap(
                                        spacing: 4,
                                        children: [
                                          for (final raw
                                              in question['options'] as List)
                                            TextButton(
                                              onPressed: _busy || _dirty
                                                  ? null
                                                  : () => _answer(
                                                      (raw as Map)['id']
                                                          as String,
                                                    ),
                                              child: Text(
                                                (raw as Map)['label'] as String,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            if (question?['answered'] == true)
                              Text(
                                'Preparation: ${analysis['userPreparationAnswer'] ?? question!['answer']}',
                              ),
                            if (_meal.hasManualNutritionOverride)
                              const Text(
                                'Totals were manually corrected. Original recognition is retained for comparison.',
                              ),
                          ],
                          if (_meal.served != null) ...[
                            if (_dirty)
                              const Text(
                                'Save changes before changing how much you ate or repeating this meal.',
                              ),
                            const Divider(height: 32),
                            Text(
                              'How much did you eat?',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              children: [
                                _amount('Ate all', 1, selected: !partly),
                                _amount(
                                  'Ate half',
                                  .5,
                                  selected: fraction == .5,
                                ),
                                OutlinedButton(
                                  onPressed: _busy || _dirty
                                      ? null
                                      : () async {
                                          var text = '', invalid = false;
                                          final share = await showDialog<double>(
                                            context: context,
                                            builder: (context) => StatefulBuilder(
                                              builder:
                                                  (
                                                    context,
                                                    setDialogState,
                                                  ) => AlertDialog(
                                                    title: const Text(
                                                      'Share of the whole meal',
                                                    ),
                                                    content: TextField(
                                                      autofocus: true,
                                                      onChanged: (v) =>
                                                          text = v,
                                                      decoration: InputDecoration(
                                                        labelText:
                                                            'Fraction eaten (e.g. 1/3)',
                                                        errorText: invalid
                                                            ? 'Enter a share between 0 and 1.'
                                                            : null,
                                                      ),
                                                    ),
                                                    actions: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                              context,
                                                            ),
                                                        child: const Text(
                                                          'Cancel',
                                                        ),
                                                      ),
                                                      FilledButton(
                                                        onPressed: () {
                                                          final part =
                                                              parsePortionShare(
                                                                text,
                                                              );
                                                          if (part == null) {
                                                            setDialogState(
                                                              () => invalid =
                                                                  true,
                                                            );
                                                            return;
                                                          }
                                                          Navigator.pop(
                                                            context,
                                                            part.$1 / part.$2,
                                                          );
                                                        },
                                                        child: const Text(
                                                          'Apply',
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                            ),
                                          );
                                          if (mounted && share != null) {
                                            await _consume(share);
                                          }
                                        },
                                  child: const Text('Other share'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Meals count in full unless you say otherwise.',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton(
                              onPressed: _busy || _dirty ? null : _repeat,
                              child: const Text('Repeat meal'),
                            ),
                          ],
                        ],
                      ),
                    ),
                                  ],
                ),
                ),
              ),
                          ),
            ),
                      ),
                      ),
                      if (_estimating && _meal.photoPath != null)
                        Positioned.fill(
                          child: Semantics(
                            sortKey: const OrdinalSortKey(1.0),
                            container: true,
                            child: MealAnalysisPending(
                                photoPath: _meal.photoPath!,
                                alertsEnabled: _alertsEnabled),
                          ),
                        ),
            if (_meal.photoPath != null)
              Positioned(
                top: _photoScrolledAway ? 0 : 8,
                left: _photoScrolledAway ? 0 : 12,
                right: _photoScrolledAway ? 0 : 12,
                child: Semantics(
                  sortKey: const OrdinalSortKey(0.0),
                  container: true,
                  child: _photoScrolledAway
                      ? _scrolledPhotoBar(context)
                      : Row(
                          children: [
                            if (Navigator.canPop(context))
                              _heroAction(
                                'Back',
                                Icons.arrow_back,
                                () => Navigator.maybePop(context),
                              ),
                            const Spacer(),
                            if (_hasSaved)
                              _heroAction(
                                'Export meal',
                                Icons.download_outlined,
                                _busy || _exporting ? null : _export,
                              ),
                            const SizedBox(width: 8),
                            _heroAction(
                              'Delete meal',
                              Icons.delete_outline,
                              _busy ? null : _delete,
                            ),
                          ],
                        ),
                ),
              ),
          ],
        ),
      ),
      ),
          ],
        ),
      ),
    );
  }
}

/// What a meal counts for: all of it, unless the user said they ate less.
/// A logged meal is an eaten meal; "half" is the exception, not a second step.
double _countedKcal(Tier1Meal meal) =>
    meal.consumedKcal ?? meal.served?.kcal ?? 0;

int _eatenKcal(List<Tier1Meal> meals) =>
    meals.fold<double>(0, (sum, m) => sum + _countedKcal(m)).round();
