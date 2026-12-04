/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Route Constants
 */

/// Application route paths
abstract class Routes {
  // Initial
  static const splash = '/';
  static const onboarding = '/onboarding';

  // Auth
  static const login = '/auth/login';
  static const signup = '/auth/signup';
  static const deleteAccount = '/delete-account';

  static String afterSignIn(Uri uri) {
    final destination = uri.queryParameters['returnTo'];
    if (_privateDestinations.contains(destination)) return destination!;
    if (uri.queryParameters['deleteAccount'] == '1') return deleteAccount;
    if (uri.queryParameters['nearbyHelp'] == '1') return nearbyHelp;
    return dashboard;
  }

  static String loginFor(String path) =>
      Uri(path: login, queryParameters: {'returnTo': path}).toString();

  static const _privateDestinations = {
    deleteAccount,
    nearbyHelp,
    staffedPlaces,
    contacts,
    circle,
    map,
    settings,
    sosSettings,
    profile,
    safeZones,
    quickActions,
  };

  // Main
  static const dashboard = '/dashboard';
  static const nearbyHelp = '/nearby-help';
  static const staffedPlaces = '/staffed-places';
  static const emergency = '/emergency';
  static const contacts = '/contacts';
  static const circle = '/circle';
  static const map = '/map';
  static const settings = '/settings';
  static const sosSettings = '/settings/sos';
  static const profile = '/profile';

  // Features
  static const safeZones = '/safe-zones';
  static const quickActions = '/quick-actions';
}
