import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  static const _circleChannel =
      AndroidNotificationChannel('guardian_circle', 'Private Circle updates');
  static const _androidSosDelivery = 'android_sos_v1';
  static const _androidSosNotificationId = 0x43534f53;
  static const _androidInitialization =
      AndroidInitializationSettings('ic_guardian_notification');

  static const _vapid = String.fromEnvironment('FIREBASE_WEB_VAPID_KEY');
  static String? fcmToken;
  static bool _ready = false;

  static bool get _supported =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  static bool get _canRegister => _supported && (!kIsWeb || _vapid.isNotEmpty);

  static bool get supportsAndroidSosData =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @visibleForTesting
  static bool canDisplayCircleMessage(
      Map<String, dynamic> data, String? owner, int now) {
    if (owner == null || data['type'] != 'circle' || data['owner'] != owner) {
      return false;
    }
    final delivery = data['delivery'];
    if (delivery == null) return true;
    final expiresAt = int.tryParse(data['expiresAt']?.toString() ?? '');
    return delivery == _androidSosDelivery &&
        expiresAt != null &&
        expiresAt > now;
  }

  static Future<void> displayBackgroundCircleSos(RemoteMessage message) async {
    if (!supportsAndroidSosData ||
        message.data['delivery'] != _androidSosDelivery) {
      return;
    }
    try {
      final auth = FirebaseAuth.instance;
      final user = auth.currentUser ??
          await auth
              .authStateChanges()
              .first
              .timeout(const Duration(seconds: 2), onTimeout: () => null);
      if (user == null ||
          !canDisplayCircleMessage(
              message.data, user.uid, DateTime.now().millisecondsSinceEpoch)) {
        return;
      }
      final initialized = await _notifications.initialize(
        const InitializationSettings(
          android: _androidInitialization,
        ),
      );
      if (initialized == true) await _displayCircle(message, user.uid);
    } catch (error) {
      final code = error is PlatformException ? error.code : error.runtimeType;
      debugPrint('Guardian could not display a background Circle SOS ($code).');
    }
  }

  static Future<void> _displayCircle(
      RemoteMessage message, String owner) async {
    if (FirebaseAuth.instance.currentUser?.uid != owner ||
        !canDisplayCircleMessage(
            message.data, owner, DateTime.now().millisecondsSinceEpoch)) {
      return;
    }
    final urgent = message.data['delivery'] == _androidSosDelivery;
    await _notifications.show(
      urgent ? _androidSosNotificationId : message.messageId.hashCode,
      'Guardian',
      'Open Guardian for a private update.',
      NotificationDetails(
        android: AndroidNotificationDetails(
          _circleChannel.id,
          _circleChannel.name,
          priority: urgent ? Priority.high : Priority.defaultPriority,
          tag: urgent ? 'guardian_circle_sos' : null,
          visibility: NotificationVisibility.private,
        ),
        iOS: const DarwinNotificationDetails(),
        macOS: const DarwinNotificationDetails(),
      ),
      payload: 'circle:$owner',
    );
  }

  static Stream<String> get tokenChanges => _canRegister
      ? FirebaseMessaging.instance.onTokenRefresh
      : const Stream.empty();

  static Future<void> initialize(
    VoidCallback onNearbyHelp, {
    VoidCallback? onForegroundWebAlert,
    VoidCallback? onCircle,
  }) async {
    if (_ready || !_supported) return;
    _ready = true;
    final localSetup = kIsWeb
        ? Future<bool>.value(false)
        : _initializeLocalNotifications(onNearbyHelp, onCircle);
    bool forCircle(RemoteMessage message) => canDisplayCircleMessage(
        message.data,
        FirebaseAuth.instance.currentUser?.uid,
        DateTime.now().millisecondsSinceEpoch);

    try {
      if (!kIsWeb) {
        FirebaseMessaging.onMessageOpenedApp.listen((message) {
          if (message.data['type'] == 'nearby_help') onNearbyHelp();
          if (forCircle(message)) onCircle?.call();
        });
      }
      FirebaseMessaging.onMessage.listen((message) async {
        final expiresAt =
            int.tryParse(message.data['expiresAt']?.toString() ?? '');
        final owner = FirebaseAuth.instance.currentUser?.uid;
        if (forCircle(message) && !kIsWeb) {
          try {
            if (await localSetup && owner != null) {
              await _displayCircle(message, owner);
            }
          } catch (_) {
            Logger.warning('Could not display a Circle update.');
          }
          return;
        }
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
        if (initial != null && forCircle(initial)) onCircle?.call();
      }
    } catch (e) {
      Logger.warning('Could not initialize Firebase Messaging: $e');
    }
    await localSetup;
  }

  static Future<bool> _initializeLocalNotifications(
      VoidCallback onNearbyHelp, VoidCallback? onCircle) async {
    void open(String? payload) {
      if (payload == 'nearby_help') onNearbyHelp();
      final owner = FirebaseAuth.instance.currentUser?.uid;
      if (owner != null && payload == 'circle:$owner') onCircle?.call();
    }

    try {
      await _notifications.initialize(
        const InitializationSettings(
          android: _androidInitialization,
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
          open(response.payload);
        },
      );
      await _notifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(_channel);
      await _notifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(_circleChannel);
      final launch = await _notifications.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true) {
        open(launch?.notificationResponse?.payload);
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
