import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/app/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb || Uri.base.host != '127.0.0.1') {
    throw StateError('The test build must be served from 127.0.0.1.');
  }

  const host = '127.0.0.1';
  await Firebase.initializeApp(
    options: const FirebaseOptions(
      projectId: 'demo-guardian',
      appId: '1:123456789:web:0123456789abcdef',
      apiKey: 'demo-guardian-test-key',
      messagingSenderId: '123456789',
      authDomain: host,
    ),
  );
  await FirebaseAuth.instance.useAuthEmulator(host, 9099);
  FirebaseFirestore.instance.settings =
      const Settings(persistenceEnabled: false);
  FirebaseFirestore.instance.useFirestoreEmulator(host, 8080);
  FirebaseFunctions.instance.useFunctionsEmulator(host, 5001);

  // Keep accessible controls present for browser automation.
  SemanticsBinding.instance.ensureSemantics();
  runApp(const ProviderScope(child: GuardianApp()));
}
