import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

const _portName = 'ravlo.tier1.estimate.ready';

/// A hint for the UI in the same process. Cold launches use the saved attempt.
void signalEstimateReady(String id) =>
    IsolateNameServer.lookupPortByName(_portName)?.send(id);

Stream<String> estimateReadySignals() => Stream.multi((events) {
      final port = ReceivePort();
      if (!IsolateNameServer.registerPortWithName(port.sendPort, _portName)) {
        port.close();
        events.close();
        return;
      }
      events.onCancel = () {
        if (IsolateNameServer.lookupPortByName(_portName) == port.sendPort) {
          IsolateNameServer.removePortNameMapping(_portName);
        }
        port.close();
      };
      port.listen((value) {
        if (value is String) events.add(value);
      });
    });
