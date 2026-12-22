import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/services/notification_service.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/utils/validation_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('iOS can compose a contact text while the first location fix is pending',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const location = MethodChannel('flutter.baseflow.com/geolocator');
    const sms = MethodChannel('com.guardian/sms');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requested = Completer<void>();
    final fix = Completer<Map<String, Object>>();
    final service = SosService.instance;
    const contact = EmergencyContact(
        id: 'one', name: 'First', phone: '+12025550100', relation: 'Friend');
    addTearDown(() {
      service.dispose();
      messenger.setMockMethodCallHandler(location, null);
      messenger.setMockMethodCallHandler(sms, null);
      debugDefaultTargetPlatformOverride = null;
    });
    messenger.setMockMethodCallHandler(location, (call) async {
      if (call.method == 'checkPermission') return 2;
      expect(call.method, 'getCurrentPosition');
      requested.complete();
      return fix.future;
    });
    messenger.setMockMethodCallHandler(sms, (call) async {
      expect(call.method, 'composeEmergencySms');
      final args = call.arguments as Map;
      expect(args['phone'], contact.phone);
      expect(args['message'], contains('Location unavailable'));
      return true;
    });

    final sending = service
        .triggerSos(source: SosTriggerSource.button, contacts: const [contact]);
    await requested.future;
    expect(service.activeAlert?.status, SosAlertStatus.sending);
    expect(service.activeAlert?.contactStatuses.single.pending, isFalse);
    expect(await service.openEmergencyMessage(contact), isTrue);
    expect(service.activeAlert?.notifiedCount, 0);

    service.clearSession();
    fix.complete({
      'latitude': 28.6,
      'longitude': 77.2,
      'accuracy': 10.0,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    expect(await sending, isNull);
  });

  for (final (cancelAfterSms, markedSafe) in [(false, false), (true, false), (true, true)]) {
    test(
        'stopping ${cancelAfterSms ? 'during SMS' : 'before location'} preserves explicit safe=$markedSafe',
        () async {
      if (cancelAfterSms) {
        expect(const bool.fromEnvironment('GUARDIAN_ANDROID_AUTOMATIC_SMS'),
            isTrue,
            reason: 'This synthetic Android submission scenario requires the '
                'same --dart-define=GUARDIAN_ANDROID_AUTOMATIC_SMS=true as CI.');
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const location = MethodChannel('flutter.baseflow.com/geolocator');
      const sms = MethodChannel('com.guardian/sms');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final locationRequested = Completer<void>();
      final fix = Completer<Map<String, Object>>();
      final textsStarted = Completer<void>();
      final firstResult = Completer<bool>();
      final secondResult = Completer<bool>();
      final confirmation = Completer<String>();
      final calls = <Map>[];
      messenger.setMockMethodCallHandler(location, (call) async {
        if (call.method == 'checkPermission') return 2;
        locationRequested.complete();
        return fix.future;
      });
      messenger.setMockMethodCallHandler(sms, (call) async {
        expect(call.method, 'sendEmergencySms');
        final args = call.arguments as Map;
        calls.add(args);
        if ((args['message'] as String).contains('marked the Guardian SOS')) {
          confirmation.complete(args['phone'] as String);
          return true;
        }
        if (calls.length == 2) textsStarted.complete();
        return args['phone'] == '+12025550100'
            ? firstResult.future
            : secondResult.future;
      });
      final service = SosService.instance;
      final observed = <SosAlertStatus>[];
      service.addAlertListener((alert) => observed.add(alert.status));
      addTearDown(() {
        service.dispose();
        messenger.setMockMethodCallHandler(location, null);
        messenger.setMockMethodCallHandler(sms, null);
        debugDefaultTargetPlatformOverride = null;
      });
      const first = EmergencyContact(
          id: 'a', name: 'First', phone: '+12025550100', relation: 'Friend');
      final second = first.copyWith(id: 'b', phone: '+12025550101');
      final trigger = service.triggerSos(
          contacts: [first, second], source: SosTriggerSource.button);
      await locationRequested.future;
      void finishLocation() => fix.complete({
            'latitude': 28.6,
            'longitude': 77.2,
            'accuracy': 10.0,
            'timestamp': DateTime.now().millisecondsSinceEpoch,
          });
      if (cancelAfterSms) {
        expect(SosService.supportsAutomaticSms, isTrue);
        finishLocation();
        // Fail on a real dispatch regression instead of waiting forever for a
        // mock submission if the SOS has already finished without dispatch.
        final reachedSms = await Future.any<bool>([
          textsStarted.future.then((_) => true),
          trigger.then((_) => false),
        ]);
        expect(reachedSms, isTrue, reason: 'Both synthetic SMS submissions must begin before cancelling.');
      }
      final cancel = service.markAsSafe(markedSafe: markedSafe, closeNearby: (_, __) async {
        fail('A guest has no Nearby Help request to close.');
      });
      expect(service.hasActiveAlert, isFalse);
      final expectedTerminal = markedSafe
          ? SosAlertStatus.resolved
          : SosAlertStatus.cancelled;
      // A guest with no dispatch may clear activeAlert synchronously after
      // publishing the terminal transition. Assert the observed event rather
      // than expecting a stale emergency object to remain on the device.
      expect(observed.last, expectedTerminal);
      if (cancelAfterSms) {
        expect(calls, hasLength(2));
        firstResult.complete(true);
        secondResult.complete(false);
        await cancel;
        if (markedSafe) {
          expect(await confirmation.future, first.phone);
          expect(calls, hasLength(3));
        } else {
          expect(confirmation.isCompleted, isFalse);
          expect(calls, hasLength(2));
        }
      } else {
        await cancel;
        finishLocation();
        expect(calls, isEmpty);
      }
      expect(await trigger, isNull);
      expect(service.activeAlert, isNull);
      expect(service.hasActiveAlert, isFalse);
      expect(observed.first, SosAlertStatus.sending);
      expect(observed.last, expectedTerminal);
      expect(observed.where((status) =>
          status == SosAlertStatus.cancelled || status == SosAlertStatus.resolved),
          [expectedTerminal]);
      // Completing the initial fix or delayed contact sends after cancellation
      // must not resurrect the device emergency or submit a new contact text.
      expect(observed, isNot(contains(SosAlertStatus.active)));
      if (!markedSafe) expect(confirmation.isCompleted, isFalse);
      if (!cancelAfterSms) expect(calls, isEmpty);
    });
  }

  test('SMS normalization keeps national numbers and an optional leading plus',
      () {
    expect(ValidationUtils.normalizeSmsRecipient('+1 (202) 555-0100'),
        '+12025550100');
    expect(ValidationUtils.normalizeSmsRecipient('020\u00a07946\u202f0958'),
        '02079460958');
    expect(ValidationUtils.normalizeSmsRecipient('555'), '555');
    expect(
        ValidationUtils.normalizeSmsRecipient('555', minimumDigits: 7), isNull);
  });

  test('SMS rejects extensions, multiple numbers, vanity text, and line breaks',
      () {
    for (final invalid in [
      '+1 (202) 555-0100 x99',
      '02079460958;ext=12',
      '5550100,5550101',
      '5550100/5550101',
      '5550100\n5550101',
      '5550100\n',
      '1-800-FLOWERS',
      '+12+3456',
      '1234567890123456',
    ]) {
      expect(ValidationUtils.normalizeSmsRecipient(invalid), isNull,
          reason: invalid);
    }
  });

  test('the manual text URI preserves recipient and message contents', () {
    const message = 'Help & location?\nhttps://maps.google.com/?q=1,2 + 3';
    final uri = SosService.contactSmsUri('+1 (202) 555-0100', message)!;
    expect(uri.scheme, 'sms');
    expect(uri.path, '+12025550100');
    expect(uri.queryParameters, {'body': message});
    expect(SosService.contactSmsUri('5550100 or 5550101', message), isNull);
  });

  test('the Android channel receives only the normalized single recipient',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('com.guardian/sms');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    final service = SosService.instance;
    expect(await service.sendContactMessage('+1 (202) 555-0100 ext 5', 'Help'),
        isFalse);
    expect(
        await service.sendContactMessage('5550100,5550101', 'Help'), isFalse);
    expect(await service.sendContactMessage('5550100', ' '), isFalse);
    expect(calls, isEmpty);
    expect(
        await service.sendContactMessage('+1 (202) 555-0100', 'Help'), isTrue);
    expect(calls.single.method, 'sendEmergencySms');
    expect(
        calls.single.arguments, {'phone': '+12025550100', 'message': 'Help'});
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await service.sendContactMessage('+12025550100', 'Help'), isNull);
  });

  test(
      'check-in reminders and safe arrival count and text each saved number once',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('com.guardian/sms');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final numbers = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      numbers.add((call.arguments as Map)['phone'] as String);
      return true;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    const first = EmergencyContact(
      id: 'first',
      name: 'First',
      phone: '+12025550100',
      relation: 'Friend',
    );
    final alias = first.copyWith(id: 'alias', phone: '+1 (202) 555-0100');
    final other = first.copyWith(id: 'other', phone: '+12025550101');
    final contacts = [first, alias, other];
    final confirmed = await NotificationService.sendCheckInReminder(
      userName: 'Test',
      contacts: contacts,
      minutesOverdue: 5,
    );
    expect(confirmed, [first, other]);
    expect(numbers, [first.phone, other.phone]);
    numbers.clear();
    final safe = await NotificationService.sendSafeArrival(
        userName: 'Test', contacts: contacts);
    expect(safe.success, isTrue);
    expect(safe.sentCount, 2);
    expect(numbers, [first.phone, other.phone]);
  });

  test('a session change discards an SOS waiting for location or an SMS result',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const location = MethodChannel('flutter.baseflow.com/geolocator');
    const sms = MethodChannel('com.guardian/sms');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requestedLocation = Completer<void>();
    final requestedSms = Completer<void>();
    final smsResult = Completer<bool>();
    final position = Completer<Map<String, Object>>();
    var smsCalls = 0;
    messenger.setMockMethodCallHandler(location, (call) async {
      switch (call.method) {
        case 'checkPermission':
          return 2;
        case 'getCurrentPosition':
          if (!requestedLocation.isCompleted) requestedLocation.complete();
          return position.future;
        default:
          throw MissingPluginException(call.method);
      }
    });
    messenger.setMockMethodCallHandler(sms, (_) async {
      smsCalls++;
      if (!requestedSms.isCompleted) requestedSms.complete();
      return smsResult.future;
    });
    final service = SosService.instance;
    addTearDown(() {
      service.dispose();
      messenger.setMockMethodCallHandler(location, null);
      messenger.setMockMethodCallHandler(sms, null);
      debugDefaultTargetPlatformOverride = null;
    });

    const first = EmergencyContact(
      id: 'first',
      name: 'First',
      phone: '+12025550100',
      relation: 'Friend',
    );
    final contacts = [
      first,
      first.copyWith(id: 'alias', phone: '+1 (202) 555-0100'),
    ];
    final result =
        service.triggerSos(source: SosTriggerSource.button, contacts: contacts);
    await requestedLocation.future;
    expect(service.activeAlert?.status, SosAlertStatus.sending);
    expect(service.activeAlert?.contactStatuses.single.pending, isTrue);
    expect(
      (await service.triggerSos(
              source: SosTriggerSource.tripleTap, contacts: contacts))
          ?.id,
      service.activeAlert?.id,
    );
    service.clearSession();
    position.complete({
      'latitude': 28.6,
      'longitude': 77.2,
      'accuracy': 10.0,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    expect(await result, isNull);
    expect(smsCalls, 0);
    expect(service.activeAlert, isNull);

    final sending =
        service.triggerSos(source: SosTriggerSource.button, contacts: contacts);
    await requestedSms.future;
    expect(service.activeAlert?.contactStatuses.single.contact, first);
    expect(smsCalls, 1);
    service.clearSession();
    smsResult.complete(true);
    expect(await sending, isNull);
    expect(service.activeAlert, isNull);
  });

  test(
      'a failed recipient is visible while another send is pending and the location can recover',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const location = MethodChannel('flutter.baseflow.com/geolocator');
    const sms = MethodChannel('com.guardian/sms');
    const positionUpdates =
        MethodChannel('flutter.baseflow.com/geolocator_updates');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final delayedSms = Completer<bool>();
    var hasLocation = false;
    messenger.setMockMethodCallHandler(location, (call) async {
      if (call.method == 'checkPermission') return 2;
      if (call.method == 'getCurrentPosition' && hasLocation) {
        return {
          'latitude': 28.6,
          'longitude': 77.2,
          'accuracy': 10.0,
          'timestamp': DateTime.now().millisecondsSinceEpoch
        };
      }
      throw PlatformException(code: 'LOCATION_UNAVAILABLE');
    });
    messenger.setMockMethodCallHandler(positionUpdates, (_) async => null);
    messenger.setMockMethodCallHandler(sms, (call) async {
      final args = call.arguments as Map;
      expect(args['message'], contains('Location unavailable'));
      return args['phone'] == '+12025550100' ? false : delayedSms.future;
    });
    final service = SosService.instance;
    addTearDown(() {
      service.dispose();
      messenger.setMockMethodCallHandler(location, null);
      messenger.setMockMethodCallHandler(positionUpdates, null);
      messenger.setMockMethodCallHandler(sms, null);
      debugDefaultTargetPlatformOverride = null;
    });
    const first = EmergencyContact(
        id: 'one', name: 'One', phone: '+12025550100', relation: 'Friend');
    final second =
        first.copyWith(id: 'two', name: 'Two', phone: '+12025550101');
    final partial = Completer<SosAlert>();
    service.addAlertListener((alert) {
      if (!alert.contactStatuses.first.pending && !partial.isCompleted) {
        partial.complete(alert);
      }
    });
    final sending = service
        .triggerSos(source: SosTriggerSource.button, contacts: [first, second]);
    final progress = await partial.future;
    expect(progress.status, SosAlertStatus.sending);
    expect(progress.contactStatuses.first.error, 'Automatic SMS was not sent.');
    expect(progress.contactStatuses.last.pending, isTrue);
    expect(service.emergencyMessage(), contains('Location unavailable'));
    delayedSms.complete(true);
    final active = await sending;
    expect(active?.notifiedCount, 1);
    expect(active?.locationLink, isEmpty);
    hasLocation = true;
    expect(await service.refreshLocation(), isTrue);
    expect(service.activeAlert?.locationLink,
        'https://maps.google.com/?q=28.6,77.2');
    expect(service.emergencyMessage(),
        contains('https://maps.google.com/?q=28.6,77.2'));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(sms, (call) async {
      expect(call.method, 'composeEmergencySms');
      expect((call.arguments as Map)['phone'], first.phone);
      expect((call.arguments as Map)['message'], service.emergencyMessage());
      return true;
    });
    expect(await service.openEmergencyMessage(first), isTrue);
  });
}
