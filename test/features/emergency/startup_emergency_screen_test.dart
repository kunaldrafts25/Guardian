import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/features/emergency/presentation/screens/startup_emergency_screen.dart';
import 'package:guardian/main.dart' as app;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
      'The app starts with an emergency dialer if Firebase is unavailable',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    app.main();
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();

    expect(find.text('Guardian could not start'), findsOneWidget);
    expect(find.text('Call emergency services'), findsOneWidget);
  });

  testWidgets('The dialer is available while Firebase is starting',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    String? dialed;
    await tester.pumpWidget(MaterialApp(
      home: StartupEmergencyScreen(
        preparing: true,
        openDialer: (number) async {
          dialed = number;
          return true;
        },
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Starting Guardian'), findsOneWidget);
    await tester.tap(find.text('Call emergency services'));
    await tester.pumpAndSettle();
    expect(dialed, isNull);
    await tester.tap(find.text('United States (911)'));
    await tester.pumpAndSettle();
    expect(dialed, '911');
    await tester.tap(find.text('Call 112 (India)'));
    await tester.pumpAndSettle();
    expect(dialed, '112');
  });

  testWidgets('Retry keeps the emergency dialer available during recovery',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final initial = Completer<void>();
    final retry = Completer<void>();
    await tester.pumpWidget(app.GuardianStartup(
      startup: initial.future,
      retryStartup: () => retry.future,
      readyApp: const MaterialApp(home: Text('Guardian ready')),
      openDialer: (_) async => true,
    ));
    initial.completeError(StateError('Unavailable'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry startup'));
    await tester.pump();
    expect(find.text('Starting Guardian'), findsOneWidget);
    expect(find.text('Call emergency services'), findsOneWidget);
    retry.complete();
    await tester.pumpAndSettle();
    expect(find.text('Guardian ready'), findsOneWidget);
  });

  testWidgets(
      'A startup failure uses the saved number and provides a manual fallback',
      (tester) async {
    SharedPreferences.setMockInitialValues({'sos_emergency_number': '102'});
    String? dialed;
    await tester.pumpWidget(MaterialApp(
      home: StartupEmergencyScreen(openDialer: (number) async {
        dialed = number;
        return false;
      }),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Guardian could not start'), findsOneWidget);
    await tester.tap(find.text('Call emergency services (102)'));
    await tester.pumpAndSettle();
    expect(dialed, '102');
    expect(find.text('Dial 102 using your phone.'), findsOneWidget);
    expect(find.text('Copy number'), findsOneWidget);
  });

  testWidgets('The emergency chooser remains open when startup finishes',
      (tester) async {
    SharedPreferences.setMockInitialValues({'sos_emergency_number': 'tel:911'});
    final startup = Completer<void>();
    String? dialed;
    await tester.pumpWidget(app.GuardianStartup(
      startup: startup.future,
      readyApp: const MaterialApp(home: Text('Guardian ready')),
      openDialer: (number) async {
        dialed = number;
        return false;
      },
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Call emergency services'));
    await tester.pumpAndSettle();
    startup.complete();
    await tester.pumpAndSettle();
    expect(find.text('Local emergency number'), findsOneWidget);
    expect(find.text('Guardian ready'), findsNothing);
    final field = find.byType(TextFormField);
    await tester.ensureVisible(field);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      expect(find.bySemanticsLabel('Other local number'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
    await tester.enterText(field, '17;2');
    await tester.tap(find.text('Open dialer'));
    await tester.pumpAndSettle();
    expect(dialed, isNull);
    expect(find.text('Enter a valid local emergency number.'), findsOneWidget);
    await tester.enterText(field, '17');
    await tester.tap(find.text('Open dialer'));
    await tester.pumpAndSettle();
    expect(dialed, '17');
    expect(find.text('Dial 17 using your phone.'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Guardian ready'), findsOneWidget);
  });

  test('automatic dialer requires an explicitly saved number', () async {
    SharedPreferences.setMockInitialValues({'sos_auto_call': true});
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final settings = container.read(sosSettingsProvider.notifier);
    await settings.setAutoCallEmergency(true);
    expect(container.read(sosSettingsProvider).autoCallEmergency, isFalse);
    await settings.setEmergencyNumber('9-1-1');
    expect(await SosSettingsNotifier.readEmergencyNumber(), '911');
    await settings.setAutoCallEmergency(true);
    expect(container.read(sosSettingsProvider).autoCallEmergency, isTrue);
    await settings.setEmergencyNumber('911,99');
    expect(await SosSettingsNotifier.readEmergencyNumber(), '911');
  });
}
