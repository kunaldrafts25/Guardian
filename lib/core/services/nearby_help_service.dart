import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:guardian/core/utils/logger.dart';
import 'package:uuid/uuid.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/services/fcm_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/services/nearby_help_availability_cache.dart';
import 'package:guardian/core/services/nearby_help_request_cache.dart';

class NearbyHelpService {
  static const retryWindow = Duration(minutes: 5);
  static const _installationKey = 'nearby_help_installation_id';
  static const _storage = FlutterSecureStorage();
  static Future<String?>? _storedInstallation;
  static String? _installationId;
  static Future<void> _pushSync = Future.value();

  static Future<String?> _installation({bool create = false}) async {
    final saved = _installationId ??
        await (_storedInstallation ??=
            _storage.read(key: _installationKey).catchError((Object error) {
          Logger.warning('Could not read Nearby Help installation: $error');
          return null;
        }));
    if (saved != null || !create) return saved;
    final id = _installationId ??= const Uuid().v4();
    try {
      await _storage.write(key: _installationKey, value: id);
    } catch (error) {
      Logger.warning('Could not persist Nearby Help installation: $error');
    }
    return id;
  }

  static bool isRetryable(Object error) =>
      error is TimeoutException ||
      isRequestRateLimit(error) ||
      (error is FirebaseFunctionsException &&
          const {
            'unavailable',
            'deadline-exceeded',
            'internal',
            'unknown',
            'aborted'
          }.contains(error.code));

  static bool isRequestRateLimit(Object error) =>
      error is FirebaseFunctionsException &&
      error.code == 'resource-exhausted' &&
      error.details is Map &&
      (error.details as Map)['reason'] == 'nearby-request-limit';

  static HttpsCallable _call(String name,
          {Duration timeout = const Duration(seconds: 12)}) =>
      GuardianBackend.callable(name, HttpsCallableOptions(timeout: timeout));

  static Map<String, dynamic> _coordinates(Position position) => {
        'latitude': position.latitude,
        'longitude': position.longitude,
        'accuracy': position.accuracy,
      };

  static Future<Position> currentPosition(
      {bool requestPermission = true}) async {
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied && requestPermission) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever ||
        (!requestPermission &&
            permission == LocationPermission.unableToDetermine)) {
      throw const FormatException('Allow location access to use Nearby Help.');
    }
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
    } on LocationServiceDisabledException {
      throw const FormatException(
          'Turn on location services to use Nearby Help.');
    }
  }

  static Future<({int? expiresAt, String? availabilityId, bool pushEnabled})>
      setAvailable(bool available,
          {bool thisDeviceOnly = false,
          String? expectedOwner,
          String? expectedAvailabilityId}) async {
    final owner = _requireAccount(expectedOwner);
    final installation = await _installation(create: available);
    final position = available && !GuardianBackend.directDownload
        ? await currentPosition()
        : null;
    final token = available ? await FcmService.enable() : null;
    _requireAccount(owner);
    final result =
        await _call('setHelperAvailability').call<Map<String, dynamic>>({
      'available': available,
      'expectedOwner': owner,
      if (expectedAvailabilityId != null)
        'expectedAvailabilityId': expectedAvailabilityId,
      if (installation != null) 'installationId': installation,
      if (thisDeviceOnly) 'thisDeviceOnly': true,
      if (position != null) ..._coordinates(position),
      if (token != null) 'token': token,
    });
    return (
      expiresAt: result.data['expiresAt'] as int?,
      availabilityId: result.data['availabilityId'] as String?,
      pushEnabled: token != null
    );
  }

  static Future<void> optOut(String id, {String? expectedOwner}) async {
    final owner = _requireAccount(expectedOwner);
    await setAvailable(false, expectedOwner: owner, expectedAvailabilityId: id);
    await NearbyHelpAvailabilityCache.clearIfMatches(owner, id);
  }

  static String _requireAccount(String? expectedOwner) {
    final owner = FirebaseAuth.instance.currentUser?.uid;
    if (owner == null) {
      throw const FormatException('Sign in to use Nearby Help.');
    }
    if (expectedOwner != null && expectedOwner != owner) {
      throw const FormatException('The signed-in account changed. Try again.');
    }
    return owner;
  }

  static Future<void> syncPushRegistration({String? refreshedToken}) {
    final owner = FirebaseAuth.instance.currentUser?.uid;
    if (owner == null) return Future.value();
    _pushSync = _pushSync.then((_) async {
      try {
        final id = await _installation();
        if (id == null || FirebaseAuth.instance.currentUser?.uid != owner) {
          return;
        }
        // Invalidate any previous account's binding even if token lookup fails.
        if (refreshedToken == null) {
          final registration = await _call('syncHelperPushRegistration')
              .call<Map<String, dynamic>>({
            'installationId': id,
            'expectedOwner': owner,
            'checkOnly': true,
          });
          if (registration.data['eligible'] != true ||
              FirebaseAuth.instance.currentUser?.uid != owner) {
            return;
          }
        }
        final token =
            await FcmService.currentToken(refreshedToken: refreshedToken);
        if (FirebaseAuth.instance.currentUser?.uid != owner) return;
        await _call('syncHelperPushRegistration').call({
          'installationId': id,
          'expectedOwner': owner,
          'token': token,
        });
      } catch (error) {
        Logger.warning('Could not sync Nearby Help push registration: $error');
      }
    });
    return _pushSync;
  }

  static Future<Map<String, dynamic>> request(String id, Position position,
      {required String expectedOwner,
      required DateTime startedAt,
      bool pilotConsent = false}) async {
    return (await _call('requestNearbyHelp').call<Map<String, dynamic>>({
      'id': id,
      'expectedOwner': expectedOwner,
      'startedAt': startedAt.millisecondsSinceEpoch,
      if (pilotConsent) 'pilotConsent': true,
      if (pilotConsent) ...{
        'latitude': _coarse(position.latitude, 90),
        'longitude': _coarse(position.longitude, 180),
        'accuracy': position.accuracy,
      } else
        ..._coordinates(position),
    }))
        .data;
  }

  static double _coarse(double value, double bound) =>
      ((value / 0.005).floor() * 0.005 + 0.0025)
          .clamp(-bound + 0.0025, bound - 0.0025);

  static Future<Map<String, dynamic>> list(String owner) async {
    _requireAccount(owner);
    return (await _call('listNearbyHelp')
            .call<Map<String, dynamic>>({'expectedOwner': owner}))
        .data;
  }

  static Future<void> accept(String id, String owner) async {
    await _respond(id, owner, const {});
  }

  static Future<void> withdraw(String id, String owner) async {
    _requireAccount(owner);
    await _call('acceptNearbyHelp').call({
      'id': id,
      'expectedOwner': owner,
      'withdraw': true,
    });
  }

  static Future<void> submitConcern(
    String id,
    String owner, {
    required String action,
    String? participant,
    String? reason,
  }) async {
    _requireAccount(owner);
    await _call('submitNearbyConcern').call({
      'id': id,
      'expectedOwner': owner,
      'action': action,
      if (participant != null) 'participant': participant,
      if (reason != null) 'reason': reason,
    });
  }

  static Future<Map<String, dynamic>> _respond(
      String id, String owner, Map<String, dynamic> action) async {
    _requireAccount(owner);
    return (await _call('acceptNearbyHelp',
                timeout: const Duration(seconds: 25))
            .call<Map<String, dynamic>>({
      'id': id,
      'expectedOwner': owner,
      ...action,
    }))
        .data;
  }

  static Future<void> close(String id,
      {String? expectedOwner, bool requesterSafe = false}) async {
    await _call('closeNearbyHelp').call({
      'id': id,
      if (expectedOwner != null) 'expectedOwner': expectedOwner,
      if (requesterSafe) 'outcome': 'safe',
    });
    if (expectedOwner != null) {
      await NearbyHelpRequestCache.forget(expectedOwner, id);
    }
  }

  static Future<void> extend(String id, String owner) async {
    _requireAccount(owner);
    await _call('extendNearbyHelp').call({'id': id, 'expectedOwner': owner});
  }
}
