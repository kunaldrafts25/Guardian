/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * Check-In Timer Provider - "I'll be home by X" feature
 */

import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/services/notification_service.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/utils/logger.dart';

/// Check-in timer state
class CheckInState {
  final bool isActive;
  final bool canExtend;
  final DateTime? targetTime;
  final Duration? remainingTime;
  final String? destination;
  final bool isOverdue;
  final int overdueMinutes;
  final String? notificationStatus;

  const CheckInState({
    this.isActive = false,
    this.canExtend = false,
    this.targetTime,
    this.remainingTime,
    this.destination,
    this.isOverdue = false,
    this.overdueMinutes = 0,
    this.notificationStatus,
  });

  CheckInState copyWith({
    bool? isActive,
    bool? canExtend,
    DateTime? targetTime,
    Duration? remainingTime,
    String? destination,
    bool? isOverdue,
    int? overdueMinutes,
    String? notificationStatus,
  }) {
    return CheckInState(
      isActive: isActive ?? this.isActive,
      canExtend: canExtend ?? this.canExtend,
      targetTime: targetTime ?? this.targetTime,
      remainingTime: remainingTime ?? this.remainingTime,
      destination: destination ?? this.destination,
      isOverdue: isOverdue ?? this.isOverdue,
      overdueMinutes: overdueMinutes ?? this.overdueMinutes,
      notificationStatus: notificationStatus ?? this.notificationStatus,
    );
  }

  /// Format remaining time for display
  String get remainingTimeFormatted {
    if (remainingTime == null) return '--:--';

    final hours = remainingTime!.inHours;
    final minutes = remainingTime!.inMinutes % 60;

    if (hours > 0) {
      return '${hours}h ${minutes}m';
    }
    return '${minutes}m';
  }
}

typedef CheckInReminder = Future<List<EmergencyContact>> Function({
  required String userName,
  required List<EmergencyContact> contacts,
  required int minutesOverdue,
});

typedef CheckInArrival = Future<NotificationResult> Function({
  required String userName,
  required List<EmergencyContact> contacts,
});

/// Check-in timer notifier
class CheckInNotifier extends StateNotifier<CheckInState> {
  static const _storage = FlutterSecureStorage();
  static final _pendingWrites = <String, Future<void>>{};
  static const _uncertainReminder =
      'Guardian could not confirm the overdue texts. Contact your trusted contacts directly.';

  final String _storageKey;
  final Future<List<EmergencyContact>> Function() _loadContacts;
  final String _userName;
  final bool _automaticSms;
  final DateTime Function() _clock;
  final CheckInReminder _sendReminder;
  final CheckInArrival _sendArrival;
  late final Future<void> ready;
  bool _restored = false;
  Timer? _timer;
  Future<List<EmergencyContact>>? _dispatch;
  List<EmergencyContact> _confirmed = const [];
  bool _claimed = false;
  int _revision = 0;

  CheckInNotifier(
    this._storageKey, {
    required Future<List<EmergencyContact>> Function() loadContacts,
    required String userName,
    required bool automaticSms,
    DateTime Function() clock = DateTime.now,
    CheckInReminder sendReminder = NotificationService.sendCheckInReminder,
    CheckInArrival sendArrival = NotificationService.sendSafeArrival,
  })  : _loadContacts = loadContacts,
        _userName = userName,
        _automaticSms = automaticSms,
        _clock = clock,
        _sendReminder = sendReminder,
        _sendArrival = sendArrival,
        super(const CheckInState()) {
    ready = _restore().whenComplete(() => _restored = true);
  }

  bool _current(int revision) => mounted && _revision == revision;

  Future<void> _restore() async {
    final revision = _revision;
    try {
      await _pendingWrites[_storageKey];
      final prefs = await SharedPreferences.getInstance();
      final secure = await _storage.read(key: _storageKey);
      final saved = secure ?? prefs.getString(_storageKey);
      if (saved == null || !_current(revision)) return;
      final data = jsonDecode(saved) as Map<String, dynamic>;
      _claimed = data['notified'] == true;
      _confirmed = (data['confirmed'] as List? ?? [])
          .map(
              (item) => EmergencyContact.fromJson(item as Map<String, dynamic>))
          .toList();
      state = CheckInState(
        isActive: true,
        canExtend: !_claimed,
        targetTime: DateTime.fromMillisecondsSinceEpoch(data['time'] as int),
        destination: data['destination'] as String?,
        notificationStatus:
            data['result'] as String? ?? (_claimed ? _uncertainReminder : null),
      );
      if (secure == null) await _save();
      if (_current(revision)) _watchDeadline();
    } catch (error) {
      Logger.warning(
          'Could not restore the check-in timer: ${error.runtimeType}');
      if (_current(revision)) {
        state = state.copyWith(
            notificationStatus: 'Could not restore the check-in timer.');
        if (state.isActive) _watchDeadline();
      }
    }
  }

  Future<void> _save({bool includeStatus = true}) {
    final snapshot = state;
    final value = snapshot.isActive
        ? jsonEncode({
            'time': snapshot.targetTime!.millisecondsSinceEpoch,
            'destination': snapshot.destination,
            'notified': _claimed,
            'result': includeStatus ? snapshot.notificationStatus : null,
            'confirmed': _confirmed.map((contact) => contact.toJson()).toList(),
          })
        : null;
    final previous = _pendingWrites[_storageKey] ?? Future<void>.value();
    final write = previous.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      if (value != null) await _storage.write(key: _storageKey, value: value);
      if (prefs.containsKey(_storageKey) && !await prefs.remove(_storageKey)) {
        throw StateError('Could not clear the previous check-in record.');
      }
      if (value == null) await _storage.delete(key: _storageKey);
    });
    final settled =
        write.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _pendingWrites[_storageKey] = settled;
    unawaited(settled.then((_) {
      if (identical(_pendingWrites[_storageKey], settled)) {
        _pendingWrites.remove(_storageKey);
      }
    }));
    return write;
  }

  Future<void> _saveWithStatus(int revision) async {
    try {
      await _save();
    } catch (error) {
      Logger.warning(
          'Could not persist the check-in timer: ${error.runtimeType}');
      if (_current(revision)) {
        state = state.copyWith(
          notificationStatus:
              'Could not save the check-in change. Keep Guardian open.',
        );
      }
    }
  }

  void startTimer({required Duration duration, String? destination}) {
    if (duration <= Duration.zero || state.isActive) return;
    if (!_restored) {
      unawaited(ready.then((_) {
        if (mounted) startTimer(duration: duration, destination: destination);
      }));
      return;
    }
    final revision = ++_revision;
    _claimed = false;
    _confirmed = const [];
    _dispatch = null;
    state = CheckInState(
      isActive: true,
      canExtend: true,
      targetTime: _clock().add(duration),
      remainingTime: duration,
      destination: destination,
    );
    unawaited(_saveWithStatus(revision));
    _watchDeadline();
  }

  void _watchDeadline() {
    _timer?.cancel();
    refresh();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => refresh());
  }

  void refresh() {
    if (!state.isActive) return;
    final remaining = state.targetTime!.difference(_clock());
    final overdue = remaining <= Duration.zero;
    final minutes = overdue ? remaining.abs().inMinutes : 0;
    state = state.copyWith(
      isOverdue: overdue,
      overdueMinutes: minutes,
      remainingTime: overdue ? Duration.zero : remaining,
    );
    if (minutes >= 5 && _automaticSms && !_claimed) {
      _claimed = true;
      state = state.copyWith(
        canExtend: false,
        notificationStatus: 'Sending overdue check-in texts…',
      );
      _dispatch = _notifyContacts(minutes, _revision);
    }
  }

  Future<List<EmergencyContact>> _notifyContacts(
      int minutes, int revision) async {
    try {
      // Persist the claim before reaching the phone so a restart cannot resend.
      await _save(includeStatus: false);
    } catch (error) {
      Logger.warning(
          'Could not save the check-in SMS attempt: ${error.runtimeType}');
      if (_current(revision)) {
        _claimed = false;
        state = state.copyWith(
          canExtend: true,
          notificationStatus:
              'Could not save the overdue alert. Guardian will retry.',
        );
      }
      return const [];
    }
    if (!_current(revision)) return const [];

    List<EmergencyContact> confirmed = const [];
    String status;
    try {
      final contacts =
          EmergencyContact.distinctSmsRecipients(await _loadContacts());
      if (!_current(revision)) return const [];
      confirmed = await _sendReminder(
        userName: _userName,
        contacts: contacts,
        minutesOverdue: minutes,
      );
      status = contacts.isEmpty
          ? 'No contacts are configured.'
          : '${confirmed.length} of ${contacts.length} overdue text sends confirmed by the phone.';
    } catch (error) {
      Logger.warning('Check-in SMS attempt failed: ${error.runtimeType}');
      status = _uncertainReminder;
    }
    if (_current(revision)) {
      _confirmed = confirmed;
      state = state.copyWith(notificationStatus: status);
      await _saveWithStatus(revision);
    }
    return confirmed;
  }

  Future<void> checkIn() async {
    if (!state.isActive) return;
    final dispatch = _dispatch;
    final previousRecipients = _confirmed;
    final hadAttempt = _claimed;
    final cancellation = cancelTimer();
    final revision = _revision;
    final contacts = EmergencyContact.distinctSmsRecipients(
        await (dispatch ?? Future.value(previousRecipients)));
    await cancellation;
    if (!mounted || !_automaticSms) return;
    if (contacts.isEmpty) {
      if (hadAttempt &&
          _current(revision) &&
          state.notificationStatus == null) {
        state = state.copyWith(
          notificationStatus: 'No overdue text sends were confirmed.',
        );
      }
      return;
    }
    try {
      final result =
          await _sendArrival(userName: _userName, contacts: contacts);
      if (_current(revision) && state.notificationStatus == null) {
        state = state.copyWith(
          notificationStatus:
              '${result.sentCount} of ${contacts.length} safe arrival text sends confirmed by the phone.',
        );
      }
    } catch (error) {
      Logger.warning('Safe arrival SMS failed: ${error.runtimeType}');
      if (_current(revision) && state.notificationStatus == null) {
        state = state.copyWith(
            notificationStatus: 'Could not confirm safe arrival texts.');
      }
    }
  }

  Future<void> cancelTimer() {
    final revision = ++_revision;
    _timer?.cancel();
    state = const CheckInState();
    return _saveWithStatus(revision);
  }

  void extendTimer(Duration extension) {
    if (!state.canExtend || extension <= Duration.zero) return;
    final time = state.targetTime!;
    final now = _clock();
    final newTarget = (time.isBefore(now) ? now : time).add(extension);
    state = state.copyWith(
        targetTime: newTarget, isOverdue: false, overdueMinutes: 0);
    unawaited(_saveWithStatus(_revision));
    refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

bool get supportsAutomaticCheckInSms => SosService.supportsAutomaticSms;

/// Check-in provider
final checkInProvider =
    StateNotifierProvider<CheckInNotifier, CheckInState>((ref) {
  final user = ref.watch(currentUserProvider);
  return CheckInNotifier(
    'check_in_${user?.uid ?? "guest"}',
    loadContacts: () async {
      final notifier = ref.read(contactsProvider.notifier);
      await notifier.ready;
      return notifier.mounted ? ref.read(contactsProvider).contacts : const [];
    },
    userName: user?.displayName ?? user?.phoneNumber ?? 'Guardian User',
    automaticSms: supportsAutomaticCheckInSms,
  );
});

/// Is check-in active provider
final isCheckInActiveProvider = Provider<bool>((ref) {
  return ref.watch(checkInProvider).isActive;
});

/// Is overdue provider
final isOverdueProvider = Provider<bool>((ref) {
  return ref.watch(checkInProvider).isOverdue;
});

/// Preset durations for check-in
class CheckInPresets {
  static const List<Duration> durations = [
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(minutes: 45),
    Duration(hours: 1),
    Duration(hours: 2),
  ];

  static String formatDuration(Duration duration) {
    if (duration.inHours >= 1) {
      return '${duration.inHours} hour${duration.inHours > 1 ? 's' : ''}';
    }
    return '${duration.inMinutes} min';
  }
}
