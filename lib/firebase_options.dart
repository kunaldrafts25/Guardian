import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) return web;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => android,
      TargetPlatform.iOS || TargetPlatform.macOS => ios,
      TargetPlatform.windows => windows,
      _ => throw UnsupportedError('Firebase is unavailable on this platform.'),
    };
  }

  static const _project = String.fromEnvironment('FIREBASE_PROJECT_ID',
      defaultValue: 'guardian-70059');
  static const _sender = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID',
      defaultValue: '530178096868');
  static const _bucket = String.fromEnvironment('FIREBASE_STORAGE_BUCKET',
      defaultValue: 'guardian-70059.firebasestorage.app');
  static const _authDomain = String.fromEnvironment('FIREBASE_AUTH_DOMAIN',
      defaultValue: 'guardian-70059.firebaseapp.com');

  static const web = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_WEB_API_KEY'),
    appId: String.fromEnvironment('FIREBASE_WEB_APP_ID',
        defaultValue: '1:530178096868:web:9779fe92f256c8182f36f1'),
    messagingSenderId: _sender,
    projectId: _project,
    authDomain: _authDomain,
    storageBucket: _bucket,
  );

  static const android = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_ANDROID_API_KEY'),
    appId: String.fromEnvironment('FIREBASE_ANDROID_APP_ID',
        defaultValue: '1:530178096868:android:b704b50d73adde892f36f1'),
    messagingSenderId: _sender,
    projectId: _project,
    storageBucket: _bucket,
  );

  static const ios = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_IOS_API_KEY'),
    appId: String.fromEnvironment('FIREBASE_IOS_APP_ID',
        defaultValue: '1:530178096868:ios:828f1a83ad34be612f36f1'),
    messagingSenderId: _sender,
    projectId: _project,
    storageBucket: _bucket,
    iosBundleId: 'com.company.guardian',
  );

  static const windows = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_WINDOWS_API_KEY'),
    appId: String.fromEnvironment('FIREBASE_WEB_APP_ID',
        defaultValue: '1:530178096868:web:9779fe92f256c8182f36f1'),
    messagingSenderId: _sender,
    projectId: _project,
    authDomain: _authDomain,
    storageBucket: _bucket,
  );
}
