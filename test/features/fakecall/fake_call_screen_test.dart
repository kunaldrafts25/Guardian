import 'dart:ui';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/services/fake_call_service.dart';
import 'package:guardian/features/fakecall/presentation/screens/fake_call_screen.dart';

void main() {
  testWidgets('Call labels act as accessible buttons and stop the ringtone',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const ringtone = MethodChannel('com.guardian/simulated_call');
    final methods = <String>[];
    messenger.setMockMethodCallHandler(ringtone, (call) async {
      methods.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ringtone, null));

    await tester.pumpWidget(ProviderScope(
      overrides: [firebaseAuthProvider.overrideWithValue(MockFirebaseAuth())],
      child: MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Builder(builder: (context) {
          return TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const FakeCallScreen(caller: FakeCaller.mom),
            )),
            child: const Text('Open simulation'),
          );
        }),
      ),
    ));

    Future<void> openSimulation() async {
      await tester.tap(find.text('Open simulation'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Incoming Call'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        for (final label in ['Decline', 'Answer']) {
          final button = find.bySemanticsLabel(label);
          expect(button, findsOneWidget);
          final data = tester.getSemantics(button).getSemanticsData();
          expect(data.hasFlag(SemanticsFlag.isButton), isTrue);
          expect(data.hasAction(SemanticsAction.tap), isTrue);
        }
      } finally {
        semantics.dispose();
      }
    }

    await openSimulation();
    expect(methods, ['startRinging']);
    await tester.tap(find.text('Decline'));
    await tester.pumpAndSettle();
    expect(find.text('Incoming Call'), findsNothing);
    expect(methods, ['startRinging', 'stopRinging']);

    methods.clear();
    await openSimulation();
    await tester.tap(find.text('Answer'));
    await tester.pump();
    expect(find.text('00:00'), findsOneWidget);
    expect(find.text('Incoming Call'), findsNothing);
    expect(methods, ['startRinging', 'stopRinging']);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('00:01'), findsOneWidget);
    await tester.tap(find.text('End Call'));
    await tester.pumpAndSettle();
    expect(find.text('Open simulation'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));
}
