import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// A local reminder of a prior Circle SOS request, not delivery or safety proof.
class SosRecoveryEntry {
  const SosRecoveryEntry({
    required this.id,
    required this.recordedAt,
    required this.closeAction,
  });

  final String id;
  final int recordedAt;
  final String? closeAction;
  bool get closeRequested => closeAction != null;
}

/// Stores just opaque IDs and intent; never location, names, contacts, tokens,
/// message bodies, account email or SMS content. On restart, the only allowed
/// automatic actuation is a retry of an explicit prior closure, not a new SOS.
class SosRecoveryJournal {
  SosRecoveryJournal._();

  static const _storage = FlutterSecureStorage();
  static final _queues = <String, Future<void>>{};
  static const _maxEntries = 32;
  static const _retention = Duration(hours: 2);
  static final _uuid = RegExp(
    r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
  );

  static String key(String owner) =>
      'guardian.circle.sosJournal.v1:${Uri.encodeComponent(owner)}';

  static bool validId(String id) => _uuid.hasMatch(id);
  static bool _validOwner(String owner) =>
      owner.isNotEmpty && owner.length <= 128;

  static Future<T> _exclusive<T>(
    String owner,
    Future<T> Function() work,
  ) async {
    if (!_validOwner(owner)) throw ArgumentError('Invalid account.');
    final prior = _queues[owner] ?? Future<void>.value();
    final result = prior.then((_) => work());
    final tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _queues[owner] = tail;
    try {
      return await result;
    } finally {
      if (identical(_queues[owner], tail)) _queues.remove(owner);
    }
  }

  static Future<Map<String, SosRecoveryEntry>> _read(String owner) async {
    final encoded = await _storage.read(key: key(owner));
    if (encoded == null) return {};
    if (encoded.length > 16384) throw const FormatException('SOS journal size.');
    final decoded = jsonDecode(encoded);
    if (decoded is! List || decoded.length > _maxEntries) {
      throw const FormatException('SOS journal format.');
    }
    final entries = <String, SosRecoveryEntry>{};
    for (final row in decoded) {
      if (row is! Map ||
          row.length != 3 ||
          row['id'] is! String ||
          !validId(row['id'] as String) ||
          row['recordedAt'] is! int ||
          (row['recordedAt'] as int) <= 0 ||
          !row.containsKey('closeAction') ||
          (row['closeAction'] != null &&
              !const ['safe', 'cancel'].contains(row['closeAction']))) {
        throw const FormatException('SOS journal entry.');
      }
      final id = row['id'] as String;
      if (entries.containsKey(id)) {
        throw const FormatException('Duplicate SOS journal entry.');
      }
      entries[id] = SosRecoveryEntry(
        id: id,
        recordedAt: row['recordedAt'] as int,
        closeAction: row['closeAction'] as String?,
      );
    }
    return entries;
  }

  static Future<void> _save(
    String owner,
    Map<String, SosRecoveryEntry> entries,
  ) async {
    if (entries.isEmpty) {
      await _storage.delete(key: key(owner));
      return;
    }
    await _storage.write(
      key: key(owner),
      value: jsonEncode([
        for (final entry in entries.values)
          {
            'id': entry.id,
            'recordedAt': entry.recordedAt,
            'closeAction': entry.closeAction,
          },
      ]),
    );
  }

  static bool _prune(
    Map<String, SosRecoveryEntry> entries,
    int now,
  ) {
    final before = entries.length;
    // The current server Circle SOS lifetime is 30 minutes; this deliberately
    // retains unknown status longer. Pruning a local reminder is not closure
    // confirmation. A backward clock never makes an entry prematurely expire.
    entries.removeWhere(
      (_, entry) => now - entry.recordedAt > _retention.inMilliseconds,
    );
    return before != entries.length;
  }

  /// Record before dispatch. An existing explicit close can never be reopened
  /// by a racing create reservation. A closeRequested result means the caller MUST NOT dispatch.
  static Future<SosRecoveryEntry> reserve(String owner, String id, {int? startedAt}) =>
      _exclusive(owner, () async {
        if (!validId(id)) throw ArgumentError('Invalid SOS request.');
        final entries = await _read(owner);
        final now = DateTime.now().millisecondsSinceEpoch;
        final pruned = _prune(entries, now);
        final previous = entries[id];
        if (previous != null) {
          if (pruned) await _save(owner, entries);
          return previous;
        }
        if (entries.length >= _maxEntries) {
          throw StateError('SOS recovery journal is full.');
        }
        final entry = SosRecoveryEntry(
          id: id,
          recordedAt: startedAt ?? now,
          closeAction: null,
        );
        if (entry.recordedAt <= 0 || entry.recordedAt > now + 10000) {
          throw ArgumentError('Invalid SOS start time.');
        }
        entries[id] = entry;
        await _save(owner, entries);
        return entry;
      });

  /// Only call in response to an explicit user's safe/cancel intent.
  /// Keep closure intent even if the create hasn't reached the server yet.
  static Future<SosRecoveryEntry> requestClose(String owner, String id, {int? startedAt, String action = 'safe'}) =>
      _exclusive(owner, () async {
        if (!validId(id) || !const ['safe', 'cancel'].contains(action)) {
          throw ArgumentError('Invalid SOS closure request.');
        }
        final entries = await _read(owner);
        final now = DateTime.now().millisecondsSinceEpoch;
        _prune(entries, now);
        if (!entries.containsKey(id) && entries.length >= _maxEntries) {
          throw StateError('SOS recovery journal is full.');
        }
        final entry = SosRecoveryEntry(
          id: id,
          recordedAt: entries[id]?.recordedAt ?? startedAt ?? now,
          closeAction: entries[id]?.closeAction ?? action,
        );
        if (entry.recordedAt <= 0 || entry.recordedAt > now + 10000) {
          throw ArgumentError('Invalid SOS start time.');
        }
        entries[id] = entry;
        await _save(owner, entries);
        return entry;
      });

  static bool isClosureReceipt(String id, Map<String, dynamic> receipt) =>
      validId(id) && receipt['id'] == id && receipt['kind'] == 'sos' &&
      const ['safe', 'cancelled'].contains(receipt['state']) &&
      (!receipt.containsKey('terminal') || receipt['terminal'] == true) &&
      (!receipt.containsKey('closureRecorded') || receipt['closureRecorded'] == true);

  /// Explicit authoritative closed response required, never a timeout,
  /// missing-record error, local expiration, or unconfirmed transport.
  static Future<void> confirmClosure(
    String owner,
    String id,
    Map<String, dynamic> receipt,
  ) =>
      _exclusive(owner, () async {
        if (!isClosureReceipt(id, receipt)) {
          return;
        }
        final entries = await _read(owner);
        if (entries.remove(id) != null) await _save(owner, entries);
      });

  /// Recovered entries are uncertain, not a reconstructed active emergency.
  static Future<List<SosRecoveryEntry>> restore(String owner) =>
      _exclusive(owner, () async {
        final entries = await _read(owner);
        if (_prune(entries, DateTime.now().millisecondsSinceEpoch)) {
          await _save(owner, entries);
        }
        return List<SosRecoveryEntry>.unmodifiable(entries.values);
      });
}

/// Compatibility record for a failed secure-store write. Old APKs persisted
/// only issuedAt/id, which can only prove their explicit legacy safe intent,
/// not the original create timestamp. Never infer a timestamp for a tombstone.
class SosRecoveryFallback {
  const SosRecoveryFallback({
    required this.id, required this.issuedAt, required this.action,
    this.startedAt,
  });

  final String id;
  final int issuedAt;
  final String action;
  final int? startedAt;

  String encode() => '$issuedAt/$action/${startedAt ?? 0}/$id';

  static SosRecoveryFallback? decode(String value, int cutoff) {
    final fields = value.split('/');
    if (fields.length != 2 && fields.length != 4) return null;
    final issuedAt = int.tryParse(fields[0]);
    final id = fields.last;
    if (issuedAt == null || issuedAt <= cutoff ||
        !SosRecoveryJournal.validId(id)) {
      return null;
    }
    if (fields.length == 2) {
      return SosRecoveryFallback(id: id, issuedAt: issuedAt, action: 'safe');
    }
    final action = fields[1];
    final startedAt = int.tryParse(fields[2]);
    if (!const ['safe', 'cancel'].contains(action) || startedAt == null ||
        startedAt < 0 || startedAt > issuedAt + 10000) {
      return null;
    }
    return SosRecoveryFallback(id: id, issuedAt: issuedAt, action: action,
        startedAt: startedAt == 0 ? null : startedAt);
  }
}
