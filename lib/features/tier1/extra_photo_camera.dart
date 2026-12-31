import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../shared/services/camera_service.dart';
import '../scan/widgets/capture_button.dart';
import '../scan/widgets/meal_camera_preview.dart';
import 'gallery_photo.dart';
import 'local_meal_store.dart';

const _cameraUnavailable = 'Camera unavailable';
const _captureFailed = 'That did not work. Try again.';

/// Picks one gallery photo for the extra-photo correction flow.
///
/// The marker lets the next app start discard the image Android recovers when
/// the app is killed while the system picker is open.
Future<GalleryPhoto?> pickExtraPhotoFromGallery(
    {required CameraService camera, required Tier1MealStore store}) async {
  await store.beginExtraPhotoGalleryPick();
  try {
    final file = await camera.pickFromLibrary();
    if (file == null) return null;
    return await prepareGalleryPhoto(file);
  } finally {
    await store.endExtraPhotoGalleryPick();
  }
}

/// Full-screen capture page for one additional meal photo.
class ExtraPhotoCameraPage extends StatefulWidget {
  const ExtraPhotoCameraPage({super.key, required this.camera});
  final CameraService camera;

  @override
  State<ExtraPhotoCameraPage> createState() => _ExtraPhotoCameraPageState();
}

class _ExtraPhotoCameraPageState extends State<ExtraPhotoCameraPage>
    with WidgetsBindingObserver {
  bool _capturing = false;
  bool _foreground = true;
  String? _message;
  String? _captureError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    unawaited(_prepare());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      var granted = await widget.camera.hasPermission();
      if (!granted) {
        final result = await widget.camera.requestPermission();
        granted = result == CameraPermissionRequestResult.granted;
      }
      if (!mounted) return;
      if (!granted) {
        setState(() => _message = _cameraUnavailable);
        return;
      }
      await _resumePreview();
    } catch (_) {
      if (mounted) setState(() => _message = _cameraUnavailable);
    }
  }

  Future<void> _resumePreview() async {
    try {
      if (!await widget.camera.hasPermission()) {
        if (mounted) setState(() => _message = _cameraUnavailable);
        return;
      }
      if (_foreground && widget.camera is CameraLifecycleService) {
        await (widget.camera as CameraLifecycleService).resume();
      }
    } catch (_) {
      if (mounted) setState(() => _message = _cameraUnavailable);
      return;
    }
    if (!mounted) return;
    setState(() => _message = null);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      unawaited(_resumePreview());
    } else {
      _foreground = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _capture() async {
    if (_capturing || !_foreground || _message != null) return;
    setState(() {
      _capturing = true;
      _captureError = null;
    });
    try {
      final file = await widget.camera.captureStill();
      if (!mounted || ModalRoute.of(context)?.isCurrent == false) {
        // Closed while the photo was being taken: nobody will use the file.
        if (file != null) await File(file.path).delete();
        return;
      }
      if (file == null) {
        setState(() => _captureError = _captureFailed);
        return;
      }
      Navigator.of(context).pop<XFile>(file);
    } catch (_) {
      if (mounted) setState(() => _captureError = _captureFailed);
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.camera is DeviceCameraService
        ? widget.camera as DeviceCameraService
        : null;
    final controller = device?.previewController;
    final showPreview = _foreground &&
        controller != null &&
        controller.value.isInitialized;
    final message = _message;
    return Scaffold(
      backgroundColor: const Color(0xFF0B0D10),
      body: Stack(fit: StackFit.expand, children: [
        if (showPreview)
          MealCameraPreview(controller: controller)
        else if (message != null)
          Center(
              child: Text(message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70)))
        else
          const Center(
              child: Icon(Icons.photo_camera_outlined,
                  color: Colors.white54, size: 64)),
        SafeArea(
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (_captureError case final error?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Semantics(
                      liveRegion: true,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(12)),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(error,
                              style: const TextStyle(color: Colors.white)),
                        ),
                      ),
                    ),
                  ),
                Semantics(
                  label: _capturing ? 'Saving photo' : 'Take photo',
                  button: true,
                  child: CaptureButton(
                    isCapturing: _capturing,
                    onTap: _capture,
                  ),
                ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}
