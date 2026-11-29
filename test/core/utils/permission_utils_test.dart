import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/utils/permission_utils.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Permission status is read from the platform', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'checkPermissionStatus');
      return call.arguments == Permission.location.value
          ? PermissionStatus.granted.index
          : PermissionStatus.permanentlyDenied.index;
    });
    expect(
        await PermissionUtils.isPermissionGranted(Permission.location), isTrue);
    expect(await PermissionUtils.isPermanentlyDenied(Permission.sms), isTrue);
  });

  test('The requested permissions return individual platform outcomes',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'requestPermissions');
      expect(call.arguments, [Permission.location.value, Permission.sms.value]);
      return {
        Permission.location.value: PermissionStatus.granted.index,
        Permission.sms.value: PermissionStatus.denied.index,
      };
    });
    expect(
        await PermissionUtils.requestMultiplePermissions(
            [Permission.location, Permission.sms]),
        {
          Permission.location: PermissionStatus.granted,
          Permission.sms: PermissionStatus.denied,
        });
  });

  test('Opening app settings delegates once to the device', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'openAppSettings');
      calls++;
      return true;
    });
    expect(await PermissionUtils.openAppSettings(), isTrue);
    expect(calls, 1);
  });
}
