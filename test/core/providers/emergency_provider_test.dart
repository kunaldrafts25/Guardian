import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/features/dashboard/presentation/screens/dashboard_screen.dart';
import 'package:guardian/features/emergency/presentation/screens/emergency_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DelayedContacts extends ContactsNotifier {
  final load = Completer<void>();

  @override
  Future<void> get ready => load.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('signing out clears the countdown and pending SOS trigger', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final contacts = _DelayedContacts();
    final service = SosService.instance;
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
      contactsProvider.overrideWith((_) => contacts),
    ]);
    addTearDown(() {
      container.dispose();
      service.dispose();
    });
    final notifier = container.read(emergencyProvider.notifier);
    await container.read(authStateProvider.future);

    expect(notifier.startHoldCountdown(), isNotNull);
    expect(container.read(emergencyProvider).state, SosState.countdown);
    final trigger = notifier.triggerEmergency();
    expect(container.read(emergencyProvider).state, SosState.triggering);
    await auth.signOut();
    await container.pump();
    expect(container.read(emergencyProvider).state, SosState.idle);

    notifier.updateCountdown(0);
    contacts.load.complete();
    await trigger;
    expect(container.read(emergencyProvider).state, SosState.idle);
    expect(service.activeAlert, isNull);
  });

  test('cancelling while contacts load prevents the delayed SOS from starting',
      () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final contacts = _DelayedContacts();
    final service = SosService.instance;
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
      contactsProvider.overrideWith((_) => contacts),
    ]);
    addTearDown(() {
      container.dispose();
      service.dispose();
    });
    await container.read(authStateProvider.future);
    final notifier = container.read(emergencyProvider.notifier);
    final trigger = notifier.triggerEmergency();
    expect(container.read(emergencyProvider).state, SosState.triggering);
    await notifier.cancelEmergency();
    expect(container.read(emergencyProvider).state, SosState.idle);
    contacts.load.complete();
    await trigger;
    expect(container.read(emergencyProvider).state, SosState.idle);
    expect(service.activeAlert, isNull);
  });

  testWidgets('removing the Emergency screen cancels only the active hold',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
    ]);
    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: EmergencyScreen()),
      ));
      await tester.pumpAndSettle();

      final press =
          await tester.startGesture(tester.getCenter(find.text('SOS')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(container.read(emergencyProvider).state, SosState.countdown);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(container.read(emergencyProvider).state, SosState.idle);
      await press.up();

      final notifier = container.read(emergencyProvider.notifier);
      final nextHold = notifier.startHoldCountdown()!;
      notifier.cancelHoldCountdown(Object());
      expect(notifier.isHoldCountdown(nextHold), isTrue);
      notifier.cancelHoldCountdown(nextHold);
    } finally {
      container.dispose();
    }
  });

  testWidgets('Home exposes Nearby Help and keeps an SOS tap safe',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
    ]);
    final router = GoRouter(
      initialLocation: Routes.dashboard,
      routes: [
        GoRoute(
          path: Routes.dashboard,
          builder: (context, state) => const DashboardScreen(),
        ),
        GoRoute(
          path: Routes.emergency,
          builder: (context, state) => const Text('Emergency controls'),
        ),
        GoRoute(
          path: Routes.nearbyHelp,
          builder: (context, state) => const Text('Nearby requests'),
        ),
      ],
    );
    try {
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Emergency contacts'), findsOneWidget);
      expect(find.text('Safety check-in'), findsOneWidget);
      expect(find.text('Call 112 (India)'), findsOneWidget);

      await tester.tap(find.text('Nearby Help'));
      await tester.pumpAndSettle();
      expect(find.text('Nearby requests'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();

      final controls = find.byKey(const Key('home-sos-controls'));
      await tester.ensureVisible(controls);
      await tester.pumpAndSettle();
      expect(controls.hitTestable(), findsOneWidget);
      expect(
        find.descendant(
          of: controls,
          matching: find.text('SOS · Open controls'),
        ),
        findsOneWidget,
      );
      expect(container.read(emergencyProvider).state, SosState.idle);
      await tester.tap(controls);
      await tester.pumpAndSettle();
      expect(find.text('Emergency controls'), findsOneWidget);
      expect(container.read(emergencyProvider).state, SosState.idle);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      router.dispose();
      container.dispose();
    }
  });
}
