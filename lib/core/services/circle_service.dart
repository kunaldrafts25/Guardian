import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:guardian/core/services/fcm_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/services/sos_recovery_journal.dart';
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

  static final _retryingOwners = <String>{};

  /// Persist the user's explicit closure intent before waiting for an earlier
  /// create response. Storage failure must not prevent the actual closure.
  static Future<void> recordSosClosure(String owner, String id,
      {int? startedAt, String action = 'safe'}) async {
    try {
      await SosRecoveryJournal.requestClose(owner, id,
              startedAt: startedAt, action: action)
          .timeout(const Duration(seconds: 1));
    } catch (_) {
      // The existing closure queue remains a legacy fallback.
      try {
        final prefs = await SharedPreferences.getInstance();
        final key = _closuresKey(owner);
        final pending = prefs.getStringList(key) ?? const <String>[];
        final issuedAt = DateTime.now().millisecondsSinceEpoch;
        if (SosRecoveryJournal.validId(id) && pending.length < 32 &&
            !pending.any((entry) => entry.endsWith('/$id'))) {
          final fallback = SosRecoveryFallback(id: id, issuedAt: issuedAt,
              action: action, startedAt: startedAt);
          await prefs.setStringList(key, [...pending, fallback.encode()]);
        }
      } catch (_) {
        // Still allow the user's direct server closure attempt.
      }
    }
  }

  static Future<void> closeSos(String owner, String id,
      {int? startedAt, String action = 'safe'}) async {
    await recordSosClosure(owner, id, startedAt: startedAt, action: action);
    await _closeSos(owner, id, intendedAction: action, startedAt: startedAt);
  }

  static Future<void> _closeSos(String owner, String id,
      {String? intendedAction, int? startedAt}) async {
    try {
      var action = intendedAction ?? 'safe'; // Legacy explicit mark-as-safe queue.
      var originalStart = startedAt;
      try {
        final saved = await SosRecoveryJournal.restore(owner)
            .timeout(const Duration(seconds: 1));
        for (final entry in saved) {
          if (entry.id == id && entry.closeAction != null) {
            action = entry.closeAction!;
            originalStart = entry.recordedAt;
            break;
          }
        }
      } catch (_) {
        // Only the legacy safe fallback is used if the journal is unavailable.
        // Secure cancellation retries supply the explicit action below.
      }
      final receipt = await call(owner, action, {
        'id': id,
        if (originalStart != null) 'kind': 'sos',
        if (originalStart != null) 'startedAt': originalStart,
      });
      if (!SosRecoveryJournal.isClosureReceipt(id, receipt)) return;
      try {
        await SosRecoveryJournal.confirmClosure(owner, id, receipt);
      } catch (_) {
        // The server still confirmed closure. A corrupt secure journal must
        // not force a legacy fallback retry after authoritative confirmation.
      }
      final prefs = await SharedPreferences.getInstance();
      final key = _closuresKey(owner);
      await prefs.setStringList(key, [
        for (final entry in prefs.getStringList(key) ?? const <String>[])
          if (!entry.endsWith('/$id')) entry,
      ]);
    } catch (_) {
      // Missing, offline, expired, denied or lost responses are not proof that
      // safety/closure was confirmed. Keep the explicit retry while retained.
    }
  }

  static Future<void> retrySosClosures(String owner) async {
    if (!_retryingOwners.add(owner)) return;
    try {
      if (FirebaseAuth.instance.currentUser?.uid != owner) return;
      final ids = <String, (String, int?)>{};
      try {
        final entries = await SosRecoveryJournal.restore(owner);
        for (final entry in entries.where((entry) => entry.closeRequested)) {
          ids[entry.id] = (entry.closeAction!, entry.recordedAt);
        }
      } catch (_) {
        // Try old queue even if secure storage is unavailable.
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        final key = _closuresKey(owner);
        final pending = prefs.getStringList(key) ?? const <String>[];
        final cutoff = DateTime.now()
            .subtract(const Duration(hours: 2))
            .millisecondsSinceEpoch;
        final active = <String>[];
        for (final encoded in pending.take(32)) {
          final entry = SosRecoveryFallback.decode(encoded, cutoff);
          if (entry == null) continue;
          active.add(encoded);
          ids.putIfAbsent(entry.id, () => (entry.action, entry.startedAt));
        }
        if (active.length != pending.length) {
          await prefs.setStringList(key, active);
        }
      } catch (_) {
        // Secure entries remain independently usable.
      }
      for (final entry in ids.entries) {
        if (FirebaseAuth.instance.currentUser?.uid != owner) break;
        await _closeSos(owner, entry.key,
            intendedAction: entry.value.$1, startedAt: entry.value.$2);
      }
    } catch (_) {
      // Retry again on the next same-owner refresh.
    } finally {
      _retryingOwners.remove(owner);
    }
  }

  static Future<Map<String, dynamic>> call(
    String owner,
    String action, [
    Map<String, dynamic> data = const {},
    bool Function()? stillCurrent,
  ]) async {
    if (FirebaseAuth.instance.currentUser?.uid != owner) {
      throw StateError('The signed-in account changed.');
    }
    if (stillCurrent != null && !stillCurrent()) {
      throw StateError('This SOS is no longer current.');
    }
    final id = data['id'];
    final wire = <String, dynamic>{...data};
    var wireAction = action;
    if (action == 'create' && data['kind'] == 'sos' && id is String &&
        SosRecoveryJournal.validId(id)) {
      // A failed or slow local write must not block the emergency. A known
      // local closure intent must prevent this reservation from reopening it.
      SosRecoveryEntry? entry;
      final proposedStart = data['startedAt'];
      final startedAt = proposedStart is int ? proposedStart : DateTime.now().millisecondsSinceEpoch;
      try {
        entry = await SosRecoveryJournal.reserve(owner, id, startedAt: startedAt)
            .timeout(const Duration(seconds: 1));
      } catch (_) {
        // Server attempt can continue; durable recovery is not assured.
      }
      if (entry?.closeRequested == true) {
        throw StateError('A closure was already requested for this SOS.');
      }
      wire['startedAt'] = entry?.recordedAt ?? startedAt;
      if (FirebaseAuth.instance.currentUser?.uid != owner) {
        throw StateError('The signed-in account changed.');
      }
    } else if ((action == 'safe' || action == 'cancel') && id is String &&
        SosRecoveryJournal.validId(id)) {
      // Only a journaled SOS can carry an owner-bound pre-create closure
      // timestamp. Legacy stay/trip actions keep their existing semantics.
      try {
        final saved = await SosRecoveryJournal.restore(owner)
            .timeout(const Duration(seconds: 1));
        if (saved.any((entry) => entry.id == id)) {
          final entry = await SosRecoveryJournal.requestClose(owner, id, action: action)
              .timeout(const Duration(seconds: 1));
          wireAction = entry.closeAction!;
          wire['kind'] = 'sos';
          wire['startedAt'] = entry.recordedAt;
        }
      } catch (_) {
        // Direct close of an existing server record may still work.
      }
      if (FirebaseAuth.instance.currentUser?.uid != owner) {
        throw StateError('The signed-in account changed.');
      }
    }
    if (stillCurrent != null && !stillCurrent()) {
      throw StateError('This SOS is no longer current.');
    }
    final result = await GuardianBackend.callable(
      'circle',
      HttpsCallableOptions(timeout: const Duration(seconds: 10)),
    ).call<Map<String, dynamic>>({
      ...wire,
      'action': wireAction,
      'expectedOwner': owner,
    });
    if (FirebaseAuth.instance.currentUser?.uid != owner) {
      throw StateError('The signed-in account changed.');
    }
    if (id is String && (action == 'safe' || action == 'cancel' ||
        (action == 'create' && data['kind'] == 'sos'))) {
      try {
        await SosRecoveryJournal.confirmClosure(owner, id, result.data);
      } catch (_) {
        // A recoverable reminder may remain; don't change the server result.
      }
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
