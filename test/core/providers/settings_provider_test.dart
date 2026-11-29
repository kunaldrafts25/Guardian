import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/providers/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('out-of-range cached theme uses the system theme', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 500});
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(themeModeProvider), ThemeMode.system);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(themeModeProvider), ThemeMode.system);
  });

  test('a theme selected during initialization wins over the cached theme',
      () async {
    SharedPreferences.setMockInitialValues(
        {'theme_mode': ThemeMode.light.index});
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container
        .read(themeModeProvider.notifier)
        .setThemeMode(ThemeMode.dark);
    expect(container.read(themeModeProvider), ThemeMode.dark);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getInt('theme_mode'), ThemeMode.dark.index);
  });
}
