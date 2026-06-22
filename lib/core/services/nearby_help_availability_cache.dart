import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:guardian/core/utils/logger.dart';

class NearbyHelpAvailability {
  const NearbyHelpAvailability(this.id, this.expiresAt);

  final String id;
  final int expiresAt;

  bool get isActive => expiresAt > DateTime.now().millisecondsSinceEpoch;

  static NearbyHelpAvailability? fromValues(Object? id, Object? expiresAt) =>
      id is String && id.isNotEmpty && expiresAt is int
          ? NearbyHelpAvailability(id, expiresAt)
          : null;
}

class NearbyHelpAvailabilityCache {
  static const _storage = FlutterSecureStorage();
  static final _writes = <String, Future<void>>{};

  static String _key(String uid) =>
      'nearby_availability_${Uri.encodeComponent(uid)}';

  static Future<NearbyHelpAvailability?> _read(String key) async {
    final source = await _storage.read(key: key);
    if (source == null) return null;
    final data = jsonDecode(source) as Map<String, dynamic>;
    return NearbyHelpAvailability.fromValues(data['id'], data['expiresAt']);
  }

  static Future<NearbyHelpAvailability?> restore(String uid) async {
    final key = _key(uid);
    try {
      await _writes[key];
      final entry = await _read(key);
      return entry?.isActive == true ? entry : null;
    } catch (error) {
      Logger.warning(
          'Could not read saved Nearby Help availability: ${error.runtimeType}');
      return null;
    }
  }

  static Future<void> save(String uid, NearbyHelpAvailability? entry) => _write(
      uid,
      (key) => entry == null
          ? _storage.delete(key: key)
          : _storage.write(
              key: key,
              value: jsonEncode({'id': entry.id, 'expiresAt': entry.expiresAt}),
            ));

  static Future<void> clearIfMatches(String uid, String id) =>
      _write(uid, (key) async {
        if ((await _read(key))?.id == id) await _storage.delete(key: key);
      });

  static Future<void> _write(
      String uid, Future<void> Function(String) action) async {
    final key = _key(uid);
    final write = (_writes[key] ?? Future<void>.value()).then((_) async {
      try {
        await action(key);
      } catch (error) {
        Logger.warning(
            'Could not save Nearby Help availability: ${error.runtimeType}');
      }
    });
    _writes[key] = write;
    await write;
    if (identical(_writes[key], write)) _writes.remove(key);
  }
}
