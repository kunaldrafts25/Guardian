import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:guardian/core/utils/logger.dart';

class FcmService {
  static final _notifications = FlutterLocalNotificationsPlugin();
  static const _channel = AndroidNotificationChannel(
    'guardian_sos',
    'SOS Alerts',
    description: 'Nearby Guardian SOS requests',
    importance: Importance.max,
  );

  static const _vapid = String.fromEnvironment('FIREBASE_WEB_VAPID_KEY');
  static String? fcmToken;
  static bool _ready = false;

  static bool get _supported =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  static bool get _canRegister => _supported && (!kIsWeb || _vapid.isNotEmpty);

  static Stream<String> get tokenChanges => _canRegister
      ? FirebaseMessaging.instance.onTokenRefresh
      : const Stream.empty();

  static Future<void> initialize(
    VoidCallback onNearbyHelp, {
    VoidCallback? onForegroundWebAlert,
  }) async {
    if (_ready || !_supported) return;
    _ready = true;
    final localSetup = kIsWeb
        ? Future<bool>.value(false)
        : _initializeLocalNotifications(onNearbyHelp);
    try {
      if (!kIsWeb) {
        FirebaseMessaging.onMessageOpenedApp.listen((message) {
          if (message.data['type'] == 'nearby_help') onNearbyHelp();
        });
      }
      FirebaseMessaging.onMessage.listen((message) async {
        final expiresAt =
            int.tryParse(message.data['expiresAt']?.toString() ?? '');
        final owner = FirebaseAuth.instance.currentUser?.uid;
        if (message.data['type'] != 'nearby_help' ||
            (expiresAt != null &&
                expiresAt <= DateTime.now().millisecondsSinceEpoch) ||
            owner == null) {
          return;
        }
        if (kIsWeb) {
          onForegroundWebAlert?.call();
          return;
        }
        try {
          if (!await localSetup ||
              FirebaseAuth.instance.currentUser?.uid != owner ||
              (expiresAt != null &&
                  expiresAt <= DateTime.now().millisecondsSinceEpoch)) {
            return;
          }
          await _notifications.show(
            message.messageId.hashCode,
            message.notification?.title ?? 'Nearby help requested',
            message.notification?.body ??
                'Open Guardian if you can safely help.',
            const NotificationDetails(
              android: AndroidNotificationDetails(
                'guardian_sos',
                'SOS Alerts',
                importance: Importance.max,
                priority: Priority.high,
              ),
              iOS: DarwinNotificationDetails(),
              macOS: DarwinNotificationDetails(),
            ),
            payload: 'nearby_help',
          );
        } catch (e) {
          Logger.warning('Could not display foreground SOS notification: $e');
        }
      });
      if (!kIsWeb) {
        final initial = await FirebaseMessaging.instance.getInitialMessage();
        if (initial?.data['type'] == 'nearby_help') onNearbyHelp();
      }
    } catch (e) {
      Logger.warning('Could not initialize Firebase Messaging: $e');
    }
    await localSetup;
  }

  static Future<bool> _initializeLocalNotifications(
      VoidCallback onNearbyHelp) async {
    try {
      await _notifications.initialize(
        const InitializationSettings(
          android: AndroidInitializationSettings('ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
          macOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (response) {
          if (response.payload == 'nearby_help') onNearbyHelp();
        },
      );
      await _notifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(_channel);
      final launch = await _notifications.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true &&
          launch?.notificationResponse?.payload == 'nearby_help') {
        onNearbyHelp();
      }
      return true;
    } catch (e) {
      Logger.warning('Could not initialize local notifications: $e');
      return false;
    }
  }

  static Future<String?> enable() async {
    try {
      return await currentToken(requestPermission: true);
    } catch (e) {
      Logger.warning('Could not enable push notifications: $e');
      return null;
    }
  }

  static Future<String?> currentToken({
    bool requestPermission = false,
    String? refreshedToken,
  }) async {
    if (!_canRegister) return null;
    final messaging = FirebaseMessaging.instance;
    final settings = requestPermission
        ? await messaging.requestPermission()
        : await messaging.getNotificationSettings();
    if (settings.authorizationStatus != AuthorizationStatus.authorized &&
        settings.authorizationStatus != AuthorizationStatus.provisional) {
      return fcmToken = null;
    }
    if (refreshedToken != null) return fcmToken = refreshedToken;
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS) &&
        await messaging.getAPNSToken() == null) {
      return fcmToken;
    }
    return fcmToken = await messaging
        .getToken(vapidKey: kIsWeb ? _vapid : null)
        .timeout(const Duration(seconds: 8));
  }

  static Future<void> clearToken() async {
    fcmToken = null;
    if (!_canRegister) return;
    try {
      await FirebaseMessaging.instance
          .deleteToken()
          .timeout(const Duration(seconds: 3));
    } catch (error) {
      Logger.warning(
          'Could not unregister this device from Firebase Messaging: $error');
    }
  }
}
