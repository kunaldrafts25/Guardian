import 'dart:async';

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/safe_route_provider.dart';

void main() {
  const destination = LatLng(28.619, 77.208);

  test('an unavailable origin keeps the selected destination', () async {
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(MockFirebaseAuth(signedIn: true)),
    ]);
    addTearDown(container.dispose);
    await container.read(authStateProvider.future);
    await container.read(safeRouteProvider.notifier).fetchRoute(
          findOrigin: () async => null,
          destination: destination,
          destinationName: 'Clinic',
        );
    final route = container.read(safeRouteProvider);
    expect(route.isLoading, isFalse);
    expect(route.destination, destination);
    expect(route.destinationName, 'Clinic');
    expect(route.errorMessage, contains('Open Google Maps'));
  });

  test('signing out drops a walking destination and any late location fix',
      () async {
    final auth = MockFirebaseAuth(signedIn: true);
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
    ]);
    addTearDown(container.dispose);
    await container.read(authStateProvider.future);
    final fix = Completer<LatLng?>();
    final pending = container.read(safeRouteProvider.notifier).fetchRoute(
          findOrigin: () => fix.future,
          destination: destination,
        );
    expect(container.read(safeRouteProvider).isLoading, isTrue);
    await auth.signOut();
    await container.pump();
    fix.complete(const LatLng(28.61, 77.21));
    await pending;
    expect(container.read(safeRouteProvider).destination, isNull);
    expect(container.read(safeRouteProvider).isLoading, isFalse);
  });
}
