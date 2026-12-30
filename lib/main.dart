import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:workmanager/workmanager.dart';
import 'features/tier1/estimate_alerts.dart';
import 'features/tier1/estimate_recovery.dart';
import 'features/tier1/estimate_schedule.dart';
import 'features/tier1/estimate_signal.dart';
import 'features/tier1/hold_capture.dart';
import 'features/tier1/local_meal_store.dart';
import 'features/tier1/meal_sharing.dart';
import 'features/tier1/tier1_app.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/constants/app_constants.dart';
import 'core/firebase/firebase_options.dart';
import 'core/router/app_router.dart';
import 'core/system/system_ui.dart';
import 'core/theme/app_theme.dart';
import 'core/time/clock_provider.dart';
import 'core/time/timezone_init.dart';
import 'features/profile/profile_sheet.dart';
import 'features/scan/providers/scan_providers.dart';
import 'shared/providers/auth_provider.dart';
import 'shared/providers/notification_provider.dart';
import 'shared/providers/ui_diff_provider.dart';
import 'shared/services/seed_data_service.dart';

const _useEmulator = bool.fromEnvironment('USE_EMULATOR', defaultValue: false);

final _initializePhotoCloud = PhotoCloudInitializer(() async {
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  }
}).call;

final _alerts = EstimateAlerts.android(_initializePhotoCloud);

FirebaseRecoveryCloud _photoCloud() =>
    FirebaseRecoveryCloud(_initializePhotoCloud, (id) async {
      final manager = Workmanager();
      await manager.initialize(_estimateDispatcher);
      return decideEstimateDispatch(id,
          offlineHint: offlineDispatchHint,
          queueOffline: (id) => registerEstimateTask(manager, id, offline: true),
          scheduleOnline: (id) => registerEstimateTask(manager, id, offline: false));
    }, alertToken: _alerts.tokenForSubmit);

@pragma('vm:entry-point')
void _estimateDispatcher() {
  WidgetsFlutterBinding.ensureInitialized();
  Workmanager().executeTask((task, input) async {
    final id = input?['attempt'];
    if (id is! String || (task != estimateTask && task != queuedEstimateTask)) {
      return true;
    }
    final round = input?['round'];
    final currentRound = round is int && round >= 0 ? round : 0;
    final documents = await getApplicationDocumentsDirectory();
    final store = Tier1MealStore(Directory('${documents.path}/tier1'));
    Future<bool> check() =>
        backgroundEstimate(store, id, _photoCloud(), DateTime.now,
            onReady: signalEstimateReady,
            alert: (attemptId, {required failed, name, kcal}) =>
                displayEstimateAlertForAttempt(attemptId,
                    failed: failed, name: name, kcal: kcal),
            clearReminder: _alerts.clearReminder);
    if (task == estimateTask) return check();
    return runQueuedEstimateRound(
      round: currentRound,
      checkOffline: noVisibleTransport,
      checkEstimate: check,
      pause: (duration) => Future<void>.delayed(duration),
      canContinue: () => estimateStillSendable(store, id, DateTime.now()),
      registerNext: (nextRound) =>
          registerEstimateTask(Workmanager(), id, offline: true, round: nextRound),
      now: DateTime.now,
    );
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Tier1 starts locally. Legacy auth/queues/seeding never run by default.
  if (!const bool.fromEnvironment('CALORIX_LEGACY_CLOUD')) {
    runApp(Tier1App(
      initializeCloud: _initializePhotoCloud,
      alerts: Platform.isAndroid ? _alerts : null,
      estimateReady: Platform.isAndroid ? estimateReadySignals() : null,
      holdCapture: Platform.isAndroid ? HoldCaptureChannel() : null,
      cloud: Platform.isAndroid ? _photoCloud() : null,
      sharing: Platform.isAndroid
          ? MealSharing(FirebaseMealShareApi(_initializePhotoCloud))
          : null,
    ));
    return;
  }
  initializeTimezoneDatabase();
  final synchronizer = TimezoneSynchronizer(FlutterTimezoneSource());
  await synchronizer.syncOnce();
  await applyCalorixFullscreenSystemUi();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await FirebaseMessaging.instance.setAutoInitEnabled(true);

  if (_useEmulator) {
    // Android emulator reaches host via 10.0.2.2; everything else uses localhost
    final host = Platform.isAndroid ? '10.0.2.2' : 'localhost';
    FirebaseFirestore.instance.useFirestoreEmulator(host, 8080);
    await FirebaseAuth.instance.useAuthEmulator(host, 9099);
    await FirebaseStorage.instance.useStorageEmulator(host, 9199);
  }

  FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
  runApp(TimezoneLifecycleHandler(
    synchronizer: synchronizer,
    child: const ProviderScope(child: CalorixApp()),
  ));
}

class CalorixApp extends ConsumerWidget {
  const CalorixApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final themeMode =
        ref.watch(uiDiffThemeOverrideProvider) ?? ref.watch(themeModeProvider);

    return MaterialApp.router(
      title: AppConstants.appDisplayName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: themeMode,
      routerConfig: router,
      builder: (context, child) {
        return _SessionServices(child: child ?? const SizedBox.shrink());
      },
    );
  }
}

/// Runs per-session side effects when a user signs in (any provider,
/// including guest): demo seeding and notification setup. Screens and
/// navigation are owned by the router — this widget never blocks the child.
class _SessionServices extends ConsumerStatefulWidget {
  final Widget child;
  const _SessionServices({required this.child});

  @override
  ConsumerState<_SessionServices> createState() => _SessionServicesState();
}

class _SessionServicesState extends ConsumerState<_SessionServices>
    with WidgetsBindingObserver {
  String? _initializedUid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref.read(uploadRetryCoordinatorProvider.future).then(
          (coordinator) => coordinator.onLifecycleStateChanged(state),
        );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(authStateProvider, (_, next) {
      final user = next.valueOrNull;
      if (user == null || user.uid == _initializedUid) return;
      _initializedUid = user.uid;
      Future(() async {
        final retryCoordinator =
            await ref.read(uploadRetryCoordinatorProvider.future);
        await retryCoordinator.onLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        try {
          await SeedDataService(
                  ref.read(firestoreProvider), ref.read(clockProvider))
              .seedIfEmpty(user.uid);
        } catch (seedError) {
          debugPrint('SEED ERROR (non-fatal): $seedError');
        }
        if (mounted) initNotifications(ref);
      });
    });
    return widget.child;
  }
}
