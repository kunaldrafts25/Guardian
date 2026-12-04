import 'dart:async';

import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:guardian/core/services/fcm_service.dart';
import 'package:guardian/core/services/power_optimization_service.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/utils/logger.dart';
import 'package:guardian/features/emergency/presentation/screens/startup_emergency_screen.dart';
import 'app/app.dart';
import 'firebase_options.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await initializeFirebase();
  await FcmService.displayBackgroundCircleSos(message);
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  LicenseRegistry.addLicense(() async* {
    final license = await rootBundle.loadString('assets/fonts/poppins/OFL.txt');
    yield LicenseEntryWithLineBreaks(['Poppins'], license);
  });
  // Paint the emergency fallback before starting platform and Firebase work.
  final startup = Completer<void>();

  unawaited(SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]).catchError((Object error) {
    Logger.warning('Could not set the preferred orientation: $error');
  }));

  runApp(GuardianStartup(
    startup: startup.future,
    retryStartup: _startGuardian,
    readyApp: const ProviderScope(child: GuardianApp()),
    openDialer: (number) =>
        SosService.instance.callEmergencyServices(number: number),
  ));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    startup.complete(_startGuardian());
  });
}

class GuardianStartup extends StatefulWidget {
  const GuardianStartup({
    super.key,
    required this.startup,
    required this.readyApp,
    required this.openDialer,
    this.retryStartup,
  });

  final Future<void> startup;
  final Widget readyApp;
  final Future<bool> Function(String) openDialer;
  final Future<void> Function()? retryStartup;

  @override
  State<GuardianStartup> createState() => _GuardianStartupState();
}

class _GuardianStartupState extends State<GuardianStartup> {
  bool _choosingNumber = false;
  late Future<void> _startup = widget.startup;

  @override
  void didUpdateWidget(covariant GuardianStartup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.startup != widget.startup) _startup = widget.startup;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
        future: _startup,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.done &&
              !snapshot.hasError &&
              !_choosingNumber) {
            return widget.readyApp;
          }
          return MaterialApp(
            home: StartupEmergencyScreen(
              preparing: !snapshot.hasError ||
                  snapshot.connectionState != ConnectionState.done,
              openDialer: widget.openDialer,
              onRetry: snapshot.connectionState == ConnectionState.done &&
                      snapshot.hasError &&
                      widget.retryStartup != null
                  ? () => setState(() {
                        _startup = widget.retryStartup!();
                      })
                  : null,
              onDialerActive: (active) {
                if (mounted) setState(() => _choosingNumber = active);
              },
            ),
          );
        },
      );
}

Future<void> _startGuardian() async {
  try {
    await initializeFirebase().timeout(const Duration(seconds: 10));
  } catch (error) {
    final reason = switch (error) {
      FirebaseException(:final code) => code,
      PlatformException(:final code) => code,
      _ => error.runtimeType,
    };
    debugPrint('Guardian Firebase startup failed ($reason).');
    rethrow;
  }

  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
  }

  if (const bool.fromEnvironment('GUARDIAN_ENABLE_APP_CHECK')) {
    const webSiteKey = String.fromEnvironment('GUARDIAN_RECAPTCHA_SITE_KEY');
    try {
      await FirebaseAppCheck.instance
          .activate(
            webProvider: kIsWeb && webSiteKey.isNotEmpty
                ? ReCaptchaEnterpriseProvider(webSiteKey)
                : null,
            androidProvider: AndroidProvider.playIntegrity,
            appleProvider: AppleProvider.deviceCheck,
          )
          .timeout(const Duration(seconds: 5));
    } catch (error) {
      Logger.warning('App Check initialization failed: ${error.runtimeType}');
    }
  }

  if (!kIsWeb) {
    try {
      await PowerOptimizationService.instance
          .initialize()
          .timeout(const Duration(seconds: 3));
    } catch (e) {
      Logger.warning('Power optimization init failed: $e');
    }
  }
}

Future<FirebaseApp> initializeFirebase() {
  final options = DefaultFirebaseOptions.currentPlatform;
  return options.apiKey.isEmpty && !kIsWeb
      ? Firebase.initializeApp()
      : Firebase.initializeApp(options: options);
}
