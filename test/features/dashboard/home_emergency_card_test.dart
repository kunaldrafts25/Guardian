import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/features/dashboard/presentation/widgets/home_emergency_card.dart';
import 'package:guardian/features/dashboard/presentation/widgets/safety_status_card.dart';

Widget _fixture({
  required SosState state,
  int seconds = 5,
  double scale = 1,
  Brightness brightness = Brightness.light,
  VoidCallback? onOpen,
  VoidCallback? onStart,
  VoidCallback? onCancel,
  VoidCallback? onDial,
}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness, useMaterial3: true),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: HomeEmergencyCard(
            state: state,
            countdownSeconds: seconds,
            openControls: onOpen ?? () {},
            startCountdown: onStart ?? () {},
            cancelCountdown: onCancel ?? () {},
            dialer: OutlinedButton(
              onPressed: onDial ?? () {},
              child: const Text('Call 112 (India)'),
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('idle tap opens controls; hold starts only the countdown',
      (tester) async {
    var opens = 0;
    var starts = 0;
    var dials = 0;
    await tester.pumpWidget(_fixture(
      state: SosState.idle,
      onOpen: () => opens++,
      onStart: () => starts++,
      onDial: () => dials++,
    ));
    final controls = find.byKey(const Key('home-sos-controls'));
    expect(find.text('Need help?'), findsOneWidget);
    expect(tester.getSize(controls).height, greaterThanOrEqualTo(48));
    await tester.tap(controls);
    expect(opens, 1);
    expect(starts, 0);
    await tester.longPress(controls);
    expect(opens, 1);
    expect(starts, 1);
    await tester.tap(find.text('Call 112 (India)'));
    expect(dials, 1); // Mock callback only.
    expect(find.text('Cancel countdown'), findsNothing);
  });

  testWidgets('countdown is visible and immediately cancelable', (tester) async {
    var cancelled = 0;
    var starts = 0;
    await tester.pumpWidget(_fixture(
      state: SosState.countdown,
      seconds: 4,
      onStart: () => starts++,
      onCancel: () => cancelled++,
    ));
    expect(find.text('SOS countdown'), findsOneWidget);
    expect(find.textContaining('4 seconds remaining'), findsOneWidget);
    await tester.tap(find.text('Cancel countdown'));
    expect(cancelled, 1);
    await tester.longPress(find.byKey(const Key('home-sos-controls')));
    expect(starts, 0);
  });

  testWidgets('all non-idle states retain dialer, no re-trigger on hold',
      (tester) async {
    var starts = 0;
    var dials = 0;
    for (final state in SosState.values.where(isHomeIncident)) {
      await tester.pumpWidget(_fixture(
        state: state,
        onStart: () => starts++,
        onDial: () => dials++,
      ));
      final controls = find.byKey(const Key('home-sos-controls'));
      expect(find.text(homeEmergencyTitle(state)), findsOneWidget);
      await tester.ensureVisible(controls);
      final button = tester.widget<FilledButton>(controls);
      expect(button.onLongPress, isNull);
      final dialer = find.text('Call 112 (India)');
      await tester.ensureVisible(dialer);
      await tester.tap(dialer);
      expect(tester.takeException(), isNull);
    }
    expect(starts, 0);
    expect(dials, SosState.values.length - 1);
  });

  testWidgets('narrow, large text and dark mode retain both emergency actions',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final brightness in Brightness.values) {
      for (final state in SosState.values) {
        await tester.pumpWidget(
          _fixture(state: state, scale: 2, brightness: brightness),
        );
        await tester.pumpAndSettle();
        final controls = find.byKey(const Key('home-sos-controls'));
        await tester.ensureVisible(controls);
        expect(controls.hitTestable(), findsOneWidget);
        final dialer = find.text('Call 112 (India)');
        await tester.ensureVisible(dialer);
        expect(dialer.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('legacy preference card does not invent monitoring or battery',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SafetyStatusCard(
          isSafetyModeEnabled: true,
          onToggleSafetyMode: (_) {},
        ),
      ),
    ));
    expect(find.textContaining('85%'), findsNothing);
    expect(find.textContaining('does not confirm active location sharing'),
        findsOneWidget);
  });
}
