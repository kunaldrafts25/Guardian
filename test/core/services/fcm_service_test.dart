import 'package:firebase_core/firebase_core.dart';
// Firebase Core ships the test host mocks in its platform interface.
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/fcm_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a cold-start Nearby Help tap survives local notification setup failure',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const local = MethodChannel('dexterous.com/flutter/local_notifications');
    const cloud = MethodChannel('plugins.flutter.io/firebase_messaging');
    addTearDown(() {
      messenger.setMockMethodCallHandler(local, null);
      messenger.setMockMethodCallHandler(cloud, null);
      debugDefaultTargetPlatformOverride = null;
    });
    var attemptedLocalSetup = false;
    messenger.setMockMethodCallHandler(local, (call) async {
      expect(call.method, 'initialize');
      attemptedLocalSetup = true;
      throw PlatformException(code: 'LOCAL_NOTIFICATIONS_UNAVAILABLE');
    });
    messenger.setMockMethodCallHandler(cloud, (call) async {
      expect(call.method, 'Messaging#getInitialMessage');
      return {
        'messageId': 'test-notification',
        'data': {'type': 'nearby_help'},
      };
    });

    var opened = 0;
    await FcmService.initialize(() => opened++);
    expect(attemptedLocalSetup, isTrue);
    expect(opened, 1);
  });
}
