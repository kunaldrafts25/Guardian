/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Application Router Configuration
 */

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/features/community/presentation/screens/nearby_help_screen.dart';
import 'package:guardian/features/community/presentation/screens/staffed_places_screen.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/services/guardian_backend.dart';

// Splash Screen
import 'package:guardian/features/splash/presentation/screens/splash_screen.dart';

// Auth Screens
import 'package:guardian/features/auth/presentation/screens/login_screen.dart';
import 'package:guardian/features/auth/presentation/screens/signup_screen.dart';

// Onboarding
import 'package:guardian/features/onboarding/presentation/screens/onboarding_screen.dart';

// Main Screens
import 'package:guardian/features/dashboard/presentation/screens/dashboard_screen.dart';
import 'package:guardian/features/emergency/presentation/screens/emergency_screen.dart';
import 'package:guardian/features/contacts/presentation/screens/contacts_screen.dart';
import 'package:guardian/features/contacts/presentation/screens/circle_screen.dart';
import 'package:guardian/features/map/presentation/screens/map_screen.dart';
import 'package:guardian/features/settings/presentation/screens/settings_screen.dart';
import 'package:guardian/features/profile/presentation/screens/profile_screen.dart';
import 'package:guardian/features/safezone/presentation/screens/safe_zones_screen.dart';
import 'package:guardian/features/quickactions/presentation/screens/quick_actions_screen.dart';
import 'package:guardian/features/settings/presentation/screens/sos_settings_screen.dart';
import 'package:guardian/features/settings/presentation/screens/account_deletion_screen.dart';

const _legacyProfileSetup = 'profile-setup';

/// Provider for the app router
final appRouterProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.listen(authStateProvider, (_, __) => refresh.value++);
  ref.onDispose(refresh.dispose);

  final router = GoRouter(
    initialLocation: Routes.splash,
    refreshListenable: refresh,
    debugLogDiagnostics:
        false, // Never log routes in production (contains sensitive navigation)

    // Redirect logic based on auth state
    redirect: (context, state) {
      if (state.topRoute == null) return null;
      final authState = ref.read(authStateProvider);
      final isLoggedIn = authState.valueOrNull != null;
      final isGoingToAuth = state.matchedLocation.startsWith('/auth');
      final isGoingToSplash = state.matchedLocation == Routes.splash;
      final isGoingToOnboarding = state.matchedLocation == Routes.onboarding;
      final isGoingToDashboard = state.matchedLocation == Routes.dashboard ||
          state.matchedLocation == Routes.emergency;

      // Keep the emergency tools and public entry points available to guests.
      if (isGoingToDashboard ||
          isGoingToSplash ||
          isGoingToOnboarding ||
          state.matchedLocation == Routes.deleteAccount) {
        return null;
      }

      // Redirect to login if not authenticated and trying to access private sub-routes
      if (!isLoggedIn && !isGoingToAuth) {
        if (authState.isLoading) return null;
        return Routes.loginFor(state.matchedLocation);
      }

      if (isLoggedIn &&
          isGoingToAuth &&
          state.matchedLocation != '${Routes.login}/$_legacyProfileSetup') {
        return Routes.afterSignIn(state.uri);
      }

      return null;
    },

    routes: [
      GoRoute(
        path: Routes.deleteAccount,
        builder: (context, state) => const AccountDeletionScreen(),
      ),
      // Splash
      GoRoute(
        path: Routes.splash,
        name: 'splash',
        builder: (context, state) => const SplashScreen(),
      ),

      // Onboarding
      GoRoute(
        path: Routes.onboarding,
        name: 'onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),

      // Auth Routes
      GoRoute(
        path: Routes.login,
        name: 'login',
        builder: (context, state) => const LoginScreen(),
        routes: [
          GoRoute(
            path: _legacyProfileSetup,
            name: 'profile-setup',
            redirect: (context, state) => Routes.profile,
          ),
        ],
      ),

      // Signup Route
      GoRoute(
        path: Routes.signup,
        name: 'signup',
        builder: (context, state) => const SignupScreen(),
      ),

      // Main App Shell
      ShellRoute(
        builder: (context, state, child) {
          return MainShell(
              onEmergencyScreen: state.uri.path == Routes.emergency,
              child: child);
        },
        routes: [
          // Dashboard (Home)
          GoRoute(
            path: Routes.dashboard,
            name: 'dashboard',
            builder: (context, state) => const DashboardScreen(),
          ),

          GoRoute(
            path: Routes.nearbyHelp,
            name: 'nearby-help',
            builder: (context, state) => const NearbyHelpScreen(),
          ),
          GoRoute(
            path: Routes.staffedPlaces,
            builder: (context, state) => const StaffedPlacesScreen(),
          ),
          // Emergency
          GoRoute(
            path: Routes.emergency,
            name: 'emergency',
            builder: (context, state) => const EmergencyScreen(),
          ),

          // Contacts
          GoRoute(
            path: Routes.contacts,
            name: 'contacts',
            builder: (context, state) => const ContactsScreen(),
          ),
          GoRoute(
            path: Routes.circle,
            builder: (context, state) {
              final kind = state.uri.queryParameters['kind'];
              return CircleScreen(
                key: state.pageKey,
                initialKind:
                    const ['trip', 'practice'].contains(kind) ? kind! : 'stay',
              );
            },
          ),

          // Map
          GoRoute(
            path: Routes.map,
            name: 'map',
            builder: (context, state) => const MapScreen(),
          ),

          // Settings
          GoRoute(
            path: Routes.settings,
            name: 'settings',
            builder: (context, state) => const SettingsScreen(),
          ),

          // SOS Settings
          GoRoute(
            path: Routes.sosSettings,
            name: 'sos-settings',
            builder: (context, state) => const SosSettingsScreen(),
          ),

          // Profile
          GoRoute(
            path: Routes.profile,
            name: 'profile',
            builder: (context, state) => const ProfileScreen(),
          ),

          // Safe Zones
          GoRoute(
            path: Routes.safeZones,
            name: 'safe-zones',
            builder: (context, state) => const SafeZonesScreen(),
          ),

          // Quick Actions
          GoRoute(
            path: Routes.quickActions,
            name: 'quick-actions',
            builder: (context, state) => const QuickActionsScreen(),
          ),
        ],
      ),
    ],

    errorBuilder: (context, state) => Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Page not found'),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => context.go(Routes.emergency),
                  child: const Text('Open emergency tools'),
                ),
                TextButton(
                  onPressed: () => context.go(Routes.dashboard),
                  child: const Text('Go home'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  ref.onDispose(router.dispose);
  return router;
});

/// Main shell with bottom navigation
class MainShell extends ConsumerWidget {
  final Widget child;
  final bool onEmergencyScreen;

  const MainShell(
      {super.key, required this.child, required this.onEmergencyScreen});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final countdown = onEmergencyScreen
        ? null
        : ref.watch(emergencyProvider.select(
            (state) =>
                state.countdownSource == null ? null : state.countdownSeconds,
          ));
    return Scaffold(
      body: child,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (countdown != null)
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                        child: Semantics(
                      liveRegion: true,
                      child: Text('Sending SOS in $countdown seconds'),
                    )),
                    TextButton(
                      onPressed:
                          ref.read(emergencyProvider.notifier).cancelCountdown,
                      child: const Text('Cancel countdown'),
                    ),
                  ],
                ),
              ),
            ),
          const MainBottomNavigation(),
        ],
      ),
    );
  }
}

/// Bottom navigation bar
class MainBottomNavigation extends ConsumerWidget {
  const MainBottomNavigation({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentLocation = GoRouterState.of(context).matchedLocation;

    int currentIndex = 0;
    if (currentLocation.startsWith(Routes.dashboard)) currentIndex = 0;
    if (currentLocation.startsWith(Routes.map)) currentIndex = 1;
    if (currentLocation == Routes.contacts || currentLocation == Routes.circle) {
      currentIndex = 2;
    }
    if (currentLocation.startsWith(Routes.settings)) currentIndex = 3;

    return NavigationBar(
      selectedIndex: currentIndex,
      onDestinationSelected: (index) {
        switch (index) {
          case 0:
            context.go(Routes.dashboard);
            break;
          case 1:
            context.go(Routes.map);
            break;
          case 2:
            context.go(
              GuardianBackend.directDownload ? Routes.circle : Routes.contacts,
            );
            break;
          case 3:
            context.go(Routes.settings);
            break;
        }
      },
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home),
          label: 'Home',
        ),
        NavigationDestination(
          icon: Icon(Icons.map_outlined),
          selectedIcon: Icon(Icons.map),
          label: 'Map',
        ),
        NavigationDestination(
          icon: Icon(Icons.people_outline),
          selectedIcon: Icon(Icons.people),
          label: 'Circle',
        ),
        NavigationDestination(
          icon: Icon(Icons.settings_outlined),
          selectedIcon: Icon(Icons.settings),
          label: 'Settings',
        ),
      ],
    );
  }
}
