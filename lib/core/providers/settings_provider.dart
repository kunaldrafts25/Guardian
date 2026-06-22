/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Settings provider for appearance and location monitoring
 */

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:guardian/core/models/user_model.dart';

// Keys for SharedPreferences
const _themeModeKey = 'theme_mode';
const _locationModeKey = 'location_mode';

/// Theme mode state
final themeModeProvider =
    StateNotifierProvider<ThemeModeNotifier, ThemeMode>((ref) {
  return ThemeModeNotifier();
});

class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier() : super(ThemeMode.system) {
    _loadThemeMode();
  }

  bool _changed = false;

  Future<void> _loadThemeMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final themeIndex = prefs.getInt(_themeModeKey);
      if (mounted &&
          !_changed &&
          themeIndex != null &&
          themeIndex >= 0 &&
          themeIndex < ThemeMode.values.length) {
        state = ThemeMode.values[themeIndex];
      }
    } catch (_) {
      // The system theme is available even if saved preferences cannot load.
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _changed = true;
    state = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_themeModeKey, mode.index);
    } catch (_) {
      // Keep the selected theme for the current session.
    }
  }
}

/// Location mode state
final locationModeProvider =
    StateNotifierProvider<LocationModeNotifier, LocationMode>((ref) {
  return LocationModeNotifier();
});

class LocationModeNotifier extends StateNotifier<LocationMode> {
  LocationModeNotifier() : super(LocationMode.smart) {
    ready = _loadLocationMode();
  }

  late final Future<void> ready;
  Future<void> _write = Future.value();

  Future<void> _loadLocationMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final modeIndex = prefs.getInt(_locationModeKey);
      if (mounted && modeIndex != null) {
        state = modeIndex >= 0 && modeIndex < LocationMode.values.length
            ? LocationMode.values[modeIndex]
            : LocationMode.ghost;
      }
    } catch (_) {
      if (mounted) state = LocationMode.ghost;
    }
  }

  Future<bool> setLocationMode(LocationMode mode, {LocationMode? onlyFrom}) {
    final write = _write.then((_) async {
      await ready;
      if (!mounted) return false;
      if (onlyFrom != null && state != onlyFrom) return false;
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = await prefs.setInt(_locationModeKey, mode.index);
        if (saved && mounted) state = mode;
        return saved;
      } catch (_) {
        return false;
      }
    });
    _write = write.then<void>((_) {});
    return write;
  }
}
