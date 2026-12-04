/*
 * Guardian — Main Application Widget
 */

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/services/fcm_service.dart';
import 'package:guardian/core/services/circle_service.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/services/nearby_help_service.dart';
import 'package:guardian/core/services/connectivity_orchestrator.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/services/nearby_help_pending_actions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:guardian/app/router/app_router.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/providers/settings_provider.dart';
import 'package:guardian/core/providers/safe_zone_provider.dart';
import 'package:guardian/core/providers/check_in_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/providers/sos_trigger_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';

class GuardianApp extends ConsumerStatefulWidget {
  const GuardianApp({super.key});

  @override
  ConsumerState<GuardianApp> createState() => _GuardianAppState();
}

class _GuardianAppState extends ConsumerState<GuardianApp> {
  final _messages = GlobalKey<ScaffoldMessengerState>();
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<ConnectivityLayer>? _nearbyConnection;
  StreamSubscription<String>? _pushTokenChanges;
  @override
  void initState() {
    super.initState();
    ref.listenManual(currentUserProvider.select((user) => user?.uid), (_, uid) {
      if (uid != null) unawaited(NearbyHelpService.syncPushRegistration());
    }, fireImmediately: true);
    ref.listenManual(checkInProvider, (_, __) {});
    ref.listenManual(emergencyProvider.select((state) => state.countdownSource),
        (_, source) {
      if (source != null && mounted)
        ref.read(appRouterProvider).go(Routes.emergency);
    });
    ref.listenManual(safeZoneProvider, (_, __) {});
    _lifecycle = AppLifecycleListener(onHide: () {
      ref.read(safeZoneProvider.notifier).setForeground(false);
      ref.read(sosTriggerProvider.notifier).setSensorsVisible(false);
    }, onResume: () {
      ref.read(checkInProvider.notifier).refresh();
      ref.read(safeZoneProvider.notifier).setForeground(true);
      ref.read(sosTriggerProvider.notifier).setSensorsVisible(true);
      unawaited(ref.read(sosSettingsProvider.notifier).refreshHardwareStatus());
      unawaited(NearbyHelpService.syncPushRegistration());
      unawaited(ref.read(nearbyHelpClosuresProvider).flush());
      unawaited(ref.read(nearbyHelpOptOutsProvider).flush());
      unawaited(SosService.instance.retryNearbyHelp(automatic: true));
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(FcmService.initialize(() {
        if (mounted) ref.read(appRouterProvider).go(Routes.nearbyHelp);
      }, onForegroundWebAlert: () {
        if (!mounted) return;
        _messages.currentState?.showSnackBar(SnackBar(
          content: const Text('Nearby help requested'),
          action: SnackBarAction(
            label: 'Open',
            onPressed: () => ref.read(appRouterProvider).go(Routes.nearbyHelp),
          ),
        ));
      }, onCircle: () {
        if (mounted) ref.read(appRouterProvider).go(Routes.circle);
      }));
      _pushTokenChanges = FcmService.tokenChanges.listen(
        (token) {
          unawaited(
              NearbyHelpService.syncPushRegistration(refreshedToken: token));
          final uid = ref.read(currentUserProvider)?.uid;
          if (uid != null)
            unawaited(CircleService.refreshNotifications(uid, token));
        },
        onError: (Object error) =>
            unawaited(NearbyHelpService.syncPushRegistration()),
      );
      // Initialize shake-detection SOS trigger
      ref.read(sosTriggerProvider);
      ref.read(nearbyHelpClosuresProvider);
      ref.read(nearbyHelpOptOutsProvider);
      _nearbyConnection =
          ref.read(connectivityProvider).connectivityStream.listen((layer) {
        if (layer.canReachFirebase) {
          unawaited(SosService.instance.retryNearbyHelp(automatic: true));
          unawaited(NearbyHelpService.syncPushRegistration());
        }
      });
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _nearbyConnection?.cancel();
    _pushTokenChanges?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp.router(
      title: 'Guardian',
      scaffoldMessengerKey: _messages,
      debugShowCheckedModeBanner: false,

      // Theme
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,

      // Routing
      routerConfig: router,

      // Localization
      supportedLocales: const [Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
    );
  }
}
