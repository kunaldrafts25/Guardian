import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:guardian/core/services/fcm_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CircleService {
  static String _sosKey(String owner) => 'guardian.circle.sosContact.$owner';

  static Future<String?> sosContact(String owner) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_sosKey(owner));
  }

  static Future<void> setSosContact(String owner, String? pair) async {
    final prefs = await SharedPreferences.getInstance();
    if (FirebaseAuth.instance.currentUser?.uid != owner) {
      throw StateError('The signed-in account changed.');
    }
    final saved = pair == null
        ? await prefs.remove(_sosKey(owner))
        : await prefs.setString(_sosKey(owner), pair);
    if (!saved) throw StateError('Could not save the SOS contact.');
  }

  static String _closuresKey(String owner) =>
      'guardian.circle.sosClosures.$owner';

  static Future<void> closeSos(String owner, String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _closuresKey(owner);
      final issuedAt = DateTime.now().millisecondsSinceEpoch;
      await prefs.setStringList(key, [
        ...?prefs.getStringList(key),
        '$issuedAt/$id',
      ]);
    } catch (_) {
      // Still try the server when the device cannot save the retry.
    }
    await _closeSos(owner, id);
  }

  static Future<void> _closeSos(String owner, String id) async {
    try {
      await call(owner, 'safe', {'id': id});
      final prefs = await SharedPreferences.getInstance();
      final key = _closuresKey(owner);
      await prefs.setStringList(key, [
        for (final entry in prefs.getStringList(key) ?? const <String>[])
          if (!entry.endsWith('/$id')) entry,
      ]);
    } catch (_) {
      // Leave the retry available while the request could still be open.
    }
  }

  static Future<void> retrySosClosures(String owner) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _closuresKey(owner);
      final pending = prefs.getStringList(key) ?? const <String>[];
      if (pending.isEmpty) return;
      final cutoff = DateTime.now()
          .subtract(const Duration(minutes: 31))
          .millisecondsSinceEpoch;
      final active = pending.where((entry) {
        final separator = entry.indexOf('/');
        return separator > 0 &&
            (int.tryParse(entry.substring(0, separator)) ?? 0) > cutoff;
      }).toList();
      if (active.length != pending.length)
        await prefs.setStringList(key, active);
      await Future.wait([
        for (final entry in active)
          _closeSos(owner, entry.substring(entry.indexOf('/') + 1)),
      ]);
    } catch (_) {
      // Keep the Circle inbox usable if local retry storage fails.
    }
  }

  static Future<Map<String, dynamic>> call(
    String owner,
    String action, [
    Map<String, dynamic> data = const {},
  ]) async {
    if (FirebaseAuth.instance.currentUser?.uid != owner) {
      throw StateError('The signed-in account changed.');
    }
    final result = await GuardianBackend.callable(
      'circle',
      HttpsCallableOptions(timeout: const Duration(seconds: 10)),
    ).call<Map<String, dynamic>>({
      ...data,
      'action': action,
      'expectedOwner': owner,
    });
    if (FirebaseAuth.instance.currentUser?.uid != owner) {
      throw StateError('The signed-in account changed.');
    }
    return result.data;
  }

  static Future<bool> enableNotifications(String owner) async {
    final token = await FcmService.enable();
    if (token == null) return false;
    await call(owner, 'register', {
      'token': token,
      'androidSosDataV1': FcmService.supportsAndroidSosData,
    });
    return true;
  }

  static Future<void> refreshNotifications(String owner, String token) async {
    try {
      await call(owner, 'refreshRegistration', {
        'token': token,
        'androidSosDataV1': FcmService.supportsAndroidSosData,
      });
    } catch (_) {
      // A prior opt-in and a reachable backend are required.
    }
  }
}
