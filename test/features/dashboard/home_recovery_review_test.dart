import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/sos_recovery_journal.dart';
import 'package:guardian/features/dashboard/presentation/widgets/home_recovery_review.dart';

const owner = 'synthetic-owner';
const id = '00000000-0000-4000-8000-000000000001';
SosRecoveryEntry reminder({String? action}) => SosRecoveryEntry(
  id: id, recordedAt: 1, closeAction: action,
);

Widget app({
  required HomeRecoveryLoader loader,
  Future<void> Function()? review,
  String account = owner,
}) =>
    MaterialApp(
      home: Scaffold(
        body: HomeRecoveryReview(
          owner: account,
          loadEntries: loader,
          openReview: review ?? () async {},
        ),
      ),
    );

void main() {
  testWidgets('no local reminder does not assert safety or display a review',
      (tester) async {
    await tester.pumpWidget(app(loader: (account) async {
      expect(account, owner);
      return [];
    }));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-review-previous-sos')), findsNothing);
    expect(find.textContaining('safe'), findsNothing);
  });

  testWidgets('unconfirmed prior SOS has review only and reloads on return',
      (tester) async {
    var opened = 0;
    var loads = 0;
    await tester.pumpWidget(app(
      loader: (_) async => ++loads == 1 ? [reminder()] : [],
      review: () async { opened++; },
    ));
    await tester.pumpAndSettle();
    expect(find.text('Previous SOS may be unconfirmed'), findsOneWidget);
    expect(find.textContaining('does not confirm delivery'), findsOneWidget);
    expect(find.textContaining(id), findsNothing);
    expect(opened, 0);
    await tester.tap(find.text('Review Circle'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(loads, 2);
    expect(find.byKey(const Key('home-review-previous-sos')), findsNothing);
  });

  testWidgets('queued cancellation or safe request is still unconfirmed',
      (tester) async {
    await tester.pumpWidget(app(loader: (_) async => [reminder(action: 'cancel')]));
    await tester.pumpAndSettle();
    expect(find.textContaining('closure request may still need confirmation'), findsOneWidget);
    expect(find.text('Review Circle'), findsOneWidget);
    expect(find.textContaining('marked safe'), findsNothing);
    expect(find.textContaining('delivered'), findsNothing);
  });

  testWidgets('storage unavailable remains honest and provides review',
      (tester) async {
    await tester.pumpWidget(app(loader: (_) async => throw StateError('fixture unavailable')));
    await tester.pumpAndSettle();
    expect(find.text('Previous SOS status unavailable'), findsOneWidget);
    expect(find.textContaining('before assuming a request is closed'), findsOneWidget);
    expect(find.text('Review Circle'), findsOneWidget);
  });

  testWidgets('late prior-owner result does not leak into another account',
      (tester) async {
    final old = Completer<List<SosRecoveryEntry>>();
    final next = Completer<List<SosRecoveryEntry>>();
    Future<List<SosRecoveryEntry>> load(String account) =>
        account == owner ? old.future : next.future;
    await tester.pumpWidget(app(loader: load));
    await tester.pumpWidget(app(loader: load, account: 'other-synthetic'));
    next.complete([]);
    await tester.pumpAndSettle();
    old.complete([reminder()]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('home-review-previous-sos')), findsNothing);
    expect(find.textContaining(id), findsNothing);
  });
}
