import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/nearby_help_pending_actions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();
  const owner = 'original-account';
  const id = 'example-sos-id';
  const key = 'nearby_close_original-account:example-sos-id';

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('persists an offline closure before sending and restores it on restart',
      () async {
    final attempted = Completer<void>();
    final offline =
        NearbyHelpPendingActions(apply: (request, {expectedOwner}) async {
      expect(await storage.read(key: key), 'pending');
      expect(request, id);
      expect(expectedOwner, owner);
      if (!attempted.isCompleted) attempted.complete();
      throw StateError('offline');
    });
    offline.setAccount(owner);
    await offline.enqueue(owner, id);
    await attempted.future;
    expect(offline.contains(id), isTrue);
    expect(offline.pendingCount, 1);
    expect(offline.hasUnsaved, isFalse);
    offline.dispose();

    final reopened =
        NearbyHelpPendingActions(apply: (request, {expectedOwner}) async {
      expect(request, id);
      expect(expectedOwner, owner);
    });
    reopened.setAccount(owner);
    await reopened.flush();
    expect(reopened.pendingCount, 0);
    expect(await storage.read(key: key), isNull);
    reopened.dispose();
  });

  test('waits for the original account before retrying a saved closure',
      () async {
    await storage.write(key: key, value: 'pending');
    var calls = 0;
    final queue =
        NearbyHelpPendingActions(apply: (request, {expectedOwner}) async {
      calls++;
      expect(expectedOwner, owner);
      expect(request, id);
    });
    queue.setAccount('other-account');
    await queue.flush();
    expect(calls, 0);
    expect(queue.pendingCount, 0);
    expect(await storage.read(key: key), 'pending');

    queue.setAccount(owner);
    await queue.flush();
    expect(calls, 1);
    expect(queue.pendingCount, 0);
    expect(await storage.read(key: key), isNull);
    queue.dispose();
  });

  test(
      'keeps pending status until Firebase confirms and suppresses duplicate sends',
      () async {
    final sending = Completer<void>();
    final confirm = Completer<void>();
    final cleared = Completer<void>();
    var calls = 0;
    final queue =
        NearbyHelpPendingActions(apply: (request, {expectedOwner}) async {
      calls++;
      sending.complete();
      await confirm.future;
    });
    queue.setAccount(owner);
    await queue.enqueue(owner, id);
    await sending.future;
    await queue.enqueue(owner, id);
    await queue.flush();
    expect(queue.pendingCount, 1);
    expect(calls, 1);
    queue.addListener(() {
      if (queue.pendingCount == 0 && !cleared.isCompleted) cleared.complete();
    });
    confirm.complete();
    await cleared.future;
    expect(await storage.read(key: key), isNull);
    queue.dispose();
  });

  test('restores an opt-out only for its account and leaves SOS closures alone',
      () async {
    const optOutKey = 'nearby_opt_out_original-account:old-availability';
    await storage.write(key: key, value: 'pending');
    await storage.write(key: optOutKey, value: 'pending');
    final sent = <String>[];
    final queue = NearbyHelpPendingActions(
      storagePrefix: 'nearby_opt_out_',
      apply: (id, {expectedOwner}) async {
        expect(expectedOwner, owner);
        sent.add(id);
      },
    );
    addTearDown(queue.dispose);
    queue.setAccount('other-account');
    await queue.flush();
    expect(queue.isReady, isTrue);
    expect(sent, isEmpty);

    queue.setAccount(owner);
    await queue.flush();
    expect(sent, ['old-availability']);
    expect(await storage.read(key: optOutKey), isNull);
    expect(await storage.read(key: key), 'pending');
  });
}
