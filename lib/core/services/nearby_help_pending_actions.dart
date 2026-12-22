import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/services/connectivity_orchestrator.dart';
import 'package:guardian/core/services/nearby_help_service.dart';
import 'package:guardian/core/services/nearby_help_request_cache.dart';
import 'package:guardian/core/utils/logger.dart';

final nearbyHelpClosuresProvider =
    ChangeNotifierProvider<NearbyHelpPendingActions>((ref) {
  return _watchQueue(
      ref, NearbyHelpPendingActions(apply: (String id, {String? expectedOwner}) async {
    await NearbyHelpService.close(id, expectedOwner: expectedOwner);
    if (expectedOwner != null) {
      await NearbyHelpRequestCache.forget(expectedOwner, id);
    }
  }));
});

final nearbyHelpOptOutsProvider =
    ChangeNotifierProvider<NearbyHelpPendingActions>((ref) {
  return _watchQueue(
      ref,
      NearbyHelpPendingActions(
        apply: NearbyHelpService.optOut,
        storagePrefix: 'nearby_opt_out_',
      ));
});

NearbyHelpPendingActions _watchQueue(Ref ref, NearbyHelpPendingActions queue) {
  ref.listen(currentUserProvider.select((user) => user?.uid), (_, uid) {
    queue.setAccount(uid);
  }, fireImmediately: true);
  final timer = Timer.periodic(const Duration(seconds: 15), (_) {
    unawaited(queue.flush());
  });
  final connection =
      ref.read(connectivityProvider).connectivityStream.listen((layer) {
    if (layer.canReachFirebase) unawaited(queue.flush());
  });
  ref.onDispose(timer.cancel);
  ref.onDispose(connection.cancel);
  return queue;
}

class NearbyHelpPendingActions extends ChangeNotifier {
  NearbyHelpPendingActions({
    required Future<void> Function(String id, {String? expectedOwner}) apply,
    String storagePrefix = 'nearby_close_',
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  })  : _apply = apply,
        _storagePrefix = storagePrefix,
        _storage = storage;

  final Future<void> Function(String id, {String? expectedOwner}) _apply;
  final String _storagePrefix;
  final FlutterSecureStorage _storage;
  final Set<(String, String)> _pending = {};
  final Set<(String, String)> _recording = {};
  final Set<(String, String)> _unsaved = {};
  String? _account;
  String? _loadedAccount;
  String? _readAccount;
  bool _syncing = false;
  bool _needsFlush = false;
  bool _disposed = false;

  String _prefix(String uid) => '$_storagePrefix${Uri.encodeComponent(uid)}:';
  String _key((String, String) item) => _prefix(item.$1) + item.$2;

  bool get isReady => _account != null && _readAccount == _account;
  int get pendingCount => _pending.where((item) => item.$1 == _account).length;
  bool get hasUnsaved => _unsaved.any((item) => item.$1 == _account);
  bool contains(String id) => _pending.contains((_account, id));

  void setAccount(String? uid) {
    if (_account == uid) return;
    _account = uid;
    _loadedAccount = null;
    _readAccount = null;
    // The authentication provider may be notifying listeners during a build.
    scheduleMicrotask(() {
      if (_disposed) return;
      notifyListeners();
      unawaited(flush());
    });
  }

  Future<void> enqueue(String owner, String id) async {
    final item = (owner, id);
    if (_pending.contains(item) || !_recording.add(item)) return;
    // Persist before making the request so a lost response or process restart can retry.
    try {
      await _storage.write(key: _key(item), value: 'pending');
    } catch (error) {
      _unsaved.add(item);
      Logger.warning(
          'Could not save a pending Nearby Help action: ${error.runtimeType}');
    }
    _pending.add(item);
    _recording.remove(item);
    if (_disposed) return;
    notifyListeners();
    if (_syncing) _needsFlush = true;
    unawaited(flush());
  }

  Future<void> flush() async {
    final owner = _account;
    if (_disposed || _syncing || owner == null) return;
    _syncing = true;
    try {
      if (_loadedAccount != owner) {
        try {
          final prefix = _prefix(owner);
          final saved = await _storage.readAll();
          if (_disposed || _account != owner) return;
          _pending.addAll(saved.keys
              .where((key) => key.startsWith(prefix))
              .map((key) => (owner, key.substring(prefix.length))));
          _loadedAccount = owner;
        } catch (error) {
          Logger.warning(
              'Could not read pending Nearby Help actions: ${error.runtimeType}');
        }
        if (_disposed || _account != owner) return;
        _readAccount = owner;
        notifyListeners();
      }
      for (final item in _pending.where((item) => item.$1 == owner).toList()) {
        if (_disposed || _account != owner) return;
        try {
          if (_unsaved.contains(item)) {
            try {
              await _storage.write(key: _key(item), value: 'pending');
              _unsaved.remove(item);
              if (!_disposed) notifyListeners();
            } catch (_) {
              // Keep trying to close even when this device cannot store the update.
            }
          }
          if (_disposed || _account != owner) return;
          await _apply(item.$2, expectedOwner: owner);
          await _storage.delete(key: _key(item));
          _pending.remove(item);
          _unsaved.remove(item);
          if (!_disposed) notifyListeners();
        } catch (error) {
          Logger.warning(
              'Nearby Help action is awaiting confirmation: ${error.runtimeType}');
          // Keep the entry and retry when the connection returns.
        }
      }
    } finally {
      _syncing = false;
      final retryNow = _needsFlush || _account != owner;
      _needsFlush = false;
      if (!_disposed && retryNow) unawaited(flush());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
