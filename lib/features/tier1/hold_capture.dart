import 'dart:async';
import 'package:flutter/services.dart';

/// Method channel shared with the Android overlay and foreground service.
const String holdCaptureChannelName = 'com.calorix.calorix/hold_capture';

class HoldCaptureStatus {
  const HoldCaptureStatus({
    required this.supported,
    required this.permitted,
    required this.enabled,
  });

  static const unsupported = HoldCaptureStatus(
    supported: false,
    permitted: false,
    enabled: false,
  );

  final bool supported;
  final bool permitted;
  final bool enabled;

  static HoldCaptureStatus fromMap(Object? value) {
    if (value is! Map) return unsupported;
    final supported = _lenientBool(value['supported']);
    final permitted = _lenientBool(value['permitted']);
    final enabled = _lenientBool(value['enabled']);
    return HoldCaptureStatus(
      supported: supported,
      permitted: permitted,
      enabled: supported && permitted && enabled,
    );
  }
}

enum HoldGesturePhase { holding, released, cancelled }

class HoldGesture {
  const HoldGesture({
    required this.id,
    required this.phase,
    required this.armed,
  });

  final String id;
  final HoldGesturePhase phase;
  final bool armed;

  static HoldGesture? fromMap(Object? value) {
    if (value is! Map) return null;
    final id = _lenientId(value['id']);
    if (id == null) return null;
    final phase = _lenientPhase(value['phase']);
    if (phase == null) return null;
    return HoldGesture(
      id: id,
      phase: phase,
      armed: _lenientBool(value['armed']),
    );
  }
}

HoldCaptureStatus parseHoldCaptureStatus(Object? value) =>
    HoldCaptureStatus.fromMap(value);

HoldGesture? parseHoldGesture(Object? value) => HoldGesture.fromMap(value);

/// Optional cross-app hold-to-capture gesture. A null instance means off.
abstract class HoldCapture {
  Future<HoldCaptureStatus> status();
  Future<bool> setEnabled(bool enabled);
  Future<void> openPermission();
  Future<HoldGesture?> current();
  Stream<HoldGesture> get gestures;
}

class HoldCaptureChannel implements HoldCapture {
  HoldCaptureChannel({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(holdCaptureChannelName) {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  final MethodChannel _channel;
  final StreamController<HoldGesture> _gestures =
      StreamController<HoldGesture>.broadcast();
  final Set<String> _finishedIds = <String>{};
  bool _closed = false;

  @override
  Stream<HoldGesture> get gestures => _gestures.stream;

  Future<Object?> _onNativeCall(MethodCall call) async {
    if (call.method == 'gesture') {
      final gesture = parseHoldGesture(call.arguments);
      if (gesture != null) _emit(gesture);
    }
    return null;
  }

  void _emit(HoldGesture gesture) {
    if (_closed) return;
    if (gesture.phase == HoldGesturePhase.holding) {
      if (_finishedIds.contains(gesture.id)) return;
    } else if (!_finishedIds.add(gesture.id)) {
      return;
    }
    if (!_gestures.isClosed) _gestures.add(gesture);
  }

  @override
  Future<HoldCaptureStatus> status() async {
    try {
      return HoldCaptureStatus.fromMap(
          await _channel.invokeMethod<Object?>('status'));
    } on MissingPluginException {
      return HoldCaptureStatus.unsupported;
    } catch (_) {
      return HoldCaptureStatus.unsupported;
    }
  }

  @override
  Future<bool> setEnabled(bool enabled) async {
    try {
      return _lenientBool(
          await _channel.invokeMethod<Object?>('setEnabled', enabled));
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> openPermission() async {
    try {
      await _channel.invokeMethod<Object?>('openPermission');
    } catch (_) {
      // A missing overlay settings activity leaves the preference off.
    }
  }

  @override
  Future<HoldGesture?> current() async {
    try {
      return parseHoldGesture(
          await _channel.invokeMethod<Object?>('current'));
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _channel.setMethodCallHandler(null);
    unawaited(_gestures.close());
  }
}

bool _lenientBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    switch (value.trim().toLowerCase()) {
      case 'true':
      case '1':
      case 'yes':
      case 'on':
        return true;
      default:
        return false;
    }
  }
  return false;
}

String? _lenientId(Object? value) {
  final text = value is String
      ? value.trim()
      : value is num
          ? '$value'
          : null;
  return text == null || text.isEmpty ? null : text;
}

HoldGesturePhase? _lenientPhase(Object? value) {
  final text = value is String ? value.trim().toLowerCase() : null;
  switch (text) {
    case 'holding':
    case 'hold':
      return HoldGesturePhase.holding;
    case 'released':
    case 'release':
      return HoldGesturePhase.released;
    case 'cancelled':
    case 'canceled':
    case 'cancel':
      return HoldGesturePhase.cancelled;
    default:
      return null;
  }
}
