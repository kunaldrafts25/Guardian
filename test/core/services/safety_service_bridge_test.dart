import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/safety_service_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.guardian/service');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('an accepted start waits for Android monitoring to become active',
      () async {
    final calls = <String>[];
    var checks = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'startSafetyService') return true;
      if (call.method == 'isServiceRunning') return ++checks == 2;
      throw MissingPluginException(call.method);
    });

    expect(await SafetyServiceBridge.instance.startService(), isTrue);
    expect(
        calls, ['startSafetyService', 'isServiceRunning', 'isServiceRunning']);
  });

  test('failed startup cleans up the Android service request', () async {
    final calls = <String>[];
    var stopped = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'startSafetyService':
          return true;
        case 'isServiceRunning':
          if (!stopped) throw PlatformException(code: 'START_FAILED');
          return false;
        case 'stopSafetyService':
          stopped = true;
          return true;
        default:
          throw MissingPluginException(call.method);
      }
    });

    expect(await SafetyServiceBridge.instance.startService(), isFalse);
    expect(calls, [
      'startSafetyService',
      'isServiceRunning',
      'stopSafetyService',
      'isServiceRunning'
    ]);
  });

  test('a missing Android stop status cannot confirm that monitoring stopped',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      return call.method == 'stopSafetyService' ? true : null;
    });

    expect(await SafetyServiceBridge.instance.stopService(), isFalse);
  });
}
