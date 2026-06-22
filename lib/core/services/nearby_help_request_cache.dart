import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:guardian/core/utils/logger.dart';

/// Keeps only the IDs and expirations needed to close requests after restart.
class NearbyHelpRequestCache {
  static const _storage = FlutterSecureStorage();
  static final _writes = <String, Future<void>>{};

  static String prefix(String owner) =>
      'nearby_open_${Uri.encodeComponent(owner)}:';

  static Future<Map<String, int>> restore(String owner) async {
    final start = prefix(owner);
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final saved = await _storage.readAll();
      final active = <String, int>{};
      final expired = <String>[];
      for (final entry in saved.entries) {
        if (!entry.key.startsWith(start)) continue;
        final id = entry.key.substring(start.length);
        final expiry = int.tryParse(entry.value) ?? 0;
        if (expiry > now) {
          active[id] = expiry;
        } else {
          expired.add(id);
        }
      }
      await Future.wait(expired.map((id) => forget(owner, id)));
      return active;
    } catch (error) {
      Logger.warning('Could not read saved SOS requests: ${error.runtimeType}');
      return {};
    }
  }

  static Future<void> remember(String owner, String id, int expiresAt) =>
      _write(owner, id, expiresAt.toString());

  static Future<void> forget(String owner, String id) =>
      _write(owner, id, null);

  static Future<void> _write(String owner, String id, String? value) async {
    final key = prefix(owner) + id;
    final write = (_writes[key] ?? Future<void>.value()).then((_) async {
      try {
        if (value == null) {
          await _storage.delete(key: key);
        } else {
          await _storage.write(key: key, value: value);
        }
      } catch (error) {
        Logger.warning('Could not store SOS request: ${error.runtimeType}');
      }
    });
    _writes[key] = write;
    await write;
    if (identical(_writes[key], write)) _writes.remove(key);
  }
}
