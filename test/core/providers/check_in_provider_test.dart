import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/providers/check_in_provider.dart';
import 'package:guardian/core/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'check_in_owner';
const _first = EmergencyContact(
    id: 'first', name: 'First', phone: '+12025550100', relation: 'Friend');
const _second = EmergencyContact(
    id: 'second', name: 'Second', phone: '+12025550101', relation: 'Friend');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime now;
  late List<List<EmergencyContact>> arrivals;

  setUp(() {
    now = DateTime(2026, 11, 21, 10);
    arrivals = [];
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  CheckInNotifier timer({
    bool automaticSms = true,
    CheckInReminder? reminder,
    Future<List<EmergencyContact>> Function()? loadContacts,
  }) {
    final notifier = CheckInNotifier(
      _key,
      clock: () => now,
      userName: 'Test user',
      automaticSms: automaticSms,
      loadContacts: loadContacts ?? () async => [_first, _second],
      sendReminder: reminder ??
          (
              {required userName,
              required contacts,
              required minutesOverdue}) async {
            fail('An overdue SMS was unexpectedly attempted.');
          },
      sendArrival: ({required userName, required contacts}) async {
        arrivals.add(contacts);
        return NotificationResult.ok(contacts.length);
      },
    );
    addTearDown(notifier.dispose);
    return notifier;
  }

  test('Starting a check-in while restoring cannot replace the saved timer',
      () async {
    final savedDeadline = now.add(const Duration(minutes: 30));
    FlutterSecureStorage.setMockInitialValues({
      _key: jsonEncode({
        'time': savedDeadline.millisecondsSinceEpoch,
        'destination': 'Existing destination',
      }),
    });
    final notifier = timer();
    notifier.startTimer(
        duration: const Duration(minutes: 15), destination: 'New walk');
    await notifier.ready;
    await Future<void>.delayed(Duration.zero);
    expect(notifier.state.targetTime, savedDeadline);
    expect(notifier.state.destination, 'Existing destination');
  });

  test('A check-in during the send waits and texts only confirmed recipients',
      () async {
    final sending = Completer<void>();
    final receipt = Completer<List<EmergencyContact>>();
    var attempts = 0;
    final notifier = timer(
      reminder: (
          {required userName, required contacts, required minutesOverdue}) {
        attempts++;
        expect(minutesOverdue, 5);
        expect(contacts, [_first, _second]);
        sending.complete();
        return receipt.future;
      },
    );
    await notifier.ready;
    notifier.startTimer(duration: const Duration(minutes: 15));
    now = now.add(const Duration(minutes: 19, seconds: 59));
    notifier.refresh();
    expect(notifier.state.canExtend, isTrue);
    expect(attempts, 0);
    now = now.add(const Duration(seconds: 1));
    notifier.refresh();
    await sending.future;
    notifier.refresh();
    expect(notifier.state.canExtend, isFalse);
    final checkIn = notifier.checkIn();
    expect(notifier.state.isActive, isFalse);
    expect(arrivals, isEmpty);
    receipt.complete([_first]);
    await checkIn;
    expect(attempts, 1);
    expect(arrivals, [
      [_first]
    ]);
    expect(notifier.state.notificationStatus, contains('1 of 1'));
    expect(await const FlutterSecureStorage().read(key: _key), isNull);
  });

  test('Checking in before dispatch stops overdue and arrival texts', () async {
    final loading = Completer<void>();
    final contacts = Completer<List<EmergencyContact>>();
    final notifier = timer(loadContacts: () {
      loading.complete();
      return contacts.future;
    });
    await notifier.ready;
    notifier.startTimer(duration: const Duration(minutes: 5));
    now = now.add(const Duration(minutes: 10));
    notifier.refresh();
    await loading.future;
    final checkIn = notifier.checkIn();
    contacts.complete([_first]);
    await checkIn;
    expect(arrivals, isEmpty);
    expect(await const FlutterSecureStorage().read(key: _key), isNull);
  });

  test('A reopened timer sends safe arrival to the original confirmed number',
      () async {
    final sent = Completer<void>();
    final notifier = timer(
      reminder: (
          {required userName,
          required contacts,
          required minutesOverdue}) async {
        sent.complete();
        return [_first];
      },
    );
    await notifier.ready;
    notifier.startTimer(duration: const Duration(minutes: 5));
    now = now.add(const Duration(minutes: 10));
    notifier.refresh();
    await sent.future;
    await Future<void>.delayed(Duration.zero);
    expect(notifier.state.notificationStatus, contains('1 of 2'));

    final reopened = timer(loadContacts: () async => [_second]);
    await reopened.ready;
    expect(reopened.state.isOverdue, isTrue);
    await reopened.checkIn();
    expect(arrivals.single.single.phone, _first.phone);
    expect((await SharedPreferences.getInstance()).getString(_key), isNull);
  });

  test(
      'A legacy timer with an interrupted SMS attempt migrates without resending',
      () async {
    SharedPreferences.setMockInitialValues({
      _key: jsonEncode({
        'time': now.subtract(const Duration(minutes: 7)).millisecondsSinceEpoch,
        'notified': true,
      }),
    });
    final notifier = timer();
    await notifier.ready;
    expect(notifier.state.isOverdue, isTrue);
    expect(notifier.state.notificationStatus, contains('could not confirm'));
    expect(await const FlutterSecureStorage().read(key: _key), isNotNull);
    expect((await SharedPreferences.getInstance()).getString(_key), isNull);
    await notifier.checkIn();
    expect(arrivals, isEmpty);
  });

  test(
      'A timer can be extended and canceled when automatic texts are unavailable',
      () async {
    final notifier = timer(automaticSms: false);
    await notifier.ready;
    notifier.startTimer(duration: const Duration(minutes: 5));
    now = now.add(const Duration(minutes: 15));
    notifier.refresh();
    expect(notifier.state.isOverdue, isTrue);
    notifier.extendTimer(const Duration(minutes: 15));
    expect(notifier.state.targetTime, now.add(const Duration(minutes: 15)));
    await notifier.cancelTimer();
    expect((await const FlutterSecureStorage().read(key: _key)), isNull);
    expect(arrivals, isEmpty);
  });

  test('A failed storage claim holds the SMS until a later successful retry',
      () async {
    FlutterSecureStorage.setMockInitialValues(const {});
    final sent = Completer<void>();
    var attempts = 0;
    final notifier = timer(
      reminder: (
          {required userName,
          required contacts,
          required minutesOverdue}) async {
        attempts++;
        sent.complete();
        return [_first];
      },
    );
    await notifier.ready;
    notifier.startTimer(duration: const Duration(minutes: 5));
    now = now.add(const Duration(minutes: 10));
    notifier.refresh();
    await Future<void>.delayed(Duration.zero);
    expect(attempts, 0);
    expect(notifier.state.notificationStatus, contains('Guardian will retry'));

    FlutterSecureStorage.setMockInitialValues({});
    notifier.refresh();
    await sent.future;
    await Future<void>.delayed(Duration.zero);
    expect(attempts, 1);
    expect(notifier.state.notificationStatus, contains('1 of 2'));
    await notifier.cancelTimer();
  });
}
