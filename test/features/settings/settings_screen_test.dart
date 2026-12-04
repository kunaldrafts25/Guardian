import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/features/settings/presentation/screens/settings_screen.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Settings About still opens without platform version metadata',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SettingsScreen())));
    await tester.scrollUntilVisible(find.text('About Guardian'), 250);
    await tester.tap(find.text('About Guardian'));
    await tester.pumpAndSettle();
    expect(find.byType(AboutDialog), findsOneWidget);
    expect(find.text('2.0.0'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Settings displays the actual package version', (tester) async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Guardian',
      packageName: 'com.company.guardian',
      version: '9.8.7',
      buildNumber: '23',
      buildSignature: '',
    );
    await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SettingsScreen())));
    await tester.scrollUntilVisible(find.text('Guardian v9.8.7'), 250);
    expect(find.text('Guardian v9.8.7'), findsOneWidget);
    await tester.ensureVisible(find.text('About Guardian'));
    await tester.tap(find.text('About Guardian'));
    await tester.pumpAndSettle();
    expect(find.text('9.8.7'), findsOneWidget);
  });
}
