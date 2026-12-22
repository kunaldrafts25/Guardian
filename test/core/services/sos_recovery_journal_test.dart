import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/sos_recovery_journal.dart';

const owner = 'synthetic:one';
const other = 'synthetic';
String id(int n) =>
    '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('owner-scoped opaque reservation persists stable start time', () async {
    final startedAt = DateTime.now().millisecondsSinceEpoch - 1000;
    final first = await SosRecoveryJournal.reserve(owner, id(1),
        startedAt: startedAt);
    await SosRecoveryJournal.reserve(other, id(2));
    final retry = await SosRecoveryJournal.reserve(owner, id(1));
    expect(retry.recordedAt, first.recordedAt);
    expect(first.recordedAt, startedAt);
    expect(retry.closeRequested, isFalse);
    expect((await SosRecoveryJournal.restore(other)).single.id, id(2));
    final stored = await const FlutterSecureStorage()
        .read(key: SosRecoveryJournal.key(owner));
    final decoded = (jsonDecode(stored!) as List).single as Map;
    expect(decoded.keys.toSet(), {'id', 'recordedAt', 'closeAction'});
    expect(decoded['closeAction'], isNull);
  });

  test('closure before dispatch cannot be overwritten and preserves cancel', () async {
    final startedAt = DateTime.now().millisecondsSinceEpoch - 1000;
    await SosRecoveryJournal.requestClose(owner, id(1),
        action: 'cancel', startedAt: startedAt);
    final reservation = await SosRecoveryJournal.reserve(owner, id(1));
    expect(reservation.closeRequested, isTrue);
    expect(reservation.closeAction, 'cancel');
    expect(reservation.recordedAt, startedAt);
    final repeated = await SosRecoveryJournal.requestClose(owner, id(1));
    expect(repeated.closeAction, 'cancel'); // Never silently mark safe.
  });

  test('concurrent reservation / close operations preserve all intentions', () async {
    await Future.wait([
      SosRecoveryJournal.reserve(owner, id(1)),
      SosRecoveryJournal.requestClose(owner, id(1)),
      SosRecoveryJournal.reserve(owner, id(2)),
      SosRecoveryJournal.requestClose(owner, id(3), action: 'cancel'),
    ]);
    final rows = {for (final item in await SosRecoveryJournal.restore(owner))
      item.id: item};
    expect(rows.length, 3);
    expect(rows[id(1)]!.closeAction, 'safe');
    expect(rows[id(2)]!.closeRequested, isFalse);
    expect(rows[id(3)]!.closeAction, 'cancel');
  });

  test('lost response, wrong kind, wrong id, expiry are not closure proof', () async {
    await SosRecoveryJournal.requestClose(owner, id(1));
    await SosRecoveryJournal.requestClose(other, id(1));
    for (final receipt in [
      <String, dynamic>{},
      {'id': id(1), 'state': 'open', 'kind': 'sos'},
      {'id': id(1), 'state': 'expired', 'kind': 'sos'},
      {'id': id(2), 'state': 'safe', 'kind': 'sos'},
      {'id': id(1), 'state': 'safe', 'kind': 'stay'},
      {'id': id(1), 'state': 'safe', 'kind': 'sos', 'terminal': false},
      {'id': id(1), 'state': 'safe', 'kind': 'sos', 'closureRecorded': false},
    ]) {
      await SosRecoveryJournal.confirmClosure(owner, id(1), receipt);
      expect((await SosRecoveryJournal.restore(owner)).length, 1);
    }
    await SosRecoveryJournal.confirmClosure(owner, id(1), {
      'id': id(1), 'kind': 'sos', 'state': 'safe', 'terminal': true,
    });
    expect(await SosRecoveryJournal.restore(owner), isEmpty);
    expect((await SosRecoveryJournal.restore(other)).length, 1);
  });

  test('expired local reminder removed but no delivered or safe state produced', () async {
    final old = DateTime.now().subtract(const Duration(hours: 3))
        .millisecondsSinceEpoch;
    FlutterSecureStorage.setMockInitialValues({
      SosRecoveryJournal.key(owner): jsonEncode([
        {'id': id(1), 'recordedAt': old, 'closeAction': 'safe'},
      ]),
    });
    expect(await SosRecoveryJournal.restore(owner), isEmpty);
    expect(await const FlutterSecureStorage().read(key: SosRecoveryJournal.key(owner)),
        isNull);
  });

  test('malformed journal fails closed rather than pretending empty', () async {
    FlutterSecureStorage.setMockInitialValues({
      SosRecoveryJournal.key(owner): jsonEncode([
        {'id': id(1), 'recordedAt': 1, 'closeAction': 'other'},
      ]),
    });
    await expectLater(SosRecoveryJournal.restore(owner), throwsFormatException);
    await expectLater(SosRecoveryJournal.reserve(owner, id(2)), throwsFormatException);
  });

  test('legacy fallback does not upgrade cancellation to safe or invent timestamps', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final previous = SosRecoveryFallback.decode('$now/${id(1)}', now - 1000)!;
    expect(previous.action, 'safe');
    expect(previous.startedAt, isNull);
    final sent = SosRecoveryFallback(id: id(2), issuedAt: now,
        action: 'cancel', startedAt: now - 100);
    final decoded = SosRecoveryFallback.decode(sent.encode(), now - 1000)!;
    expect(decoded.id, id(2)); expect(decoded.action, 'cancel');
    expect(decoded.startedAt, now - 100);
    expect(SosRecoveryFallback.decode('$now/cancel/0/${id(2)}', now - 1000)?.startedAt, isNull);
    expect(SosRecoveryFallback.decode('$now/fake/0/${id(2)}', now - 1000), isNull);
    expect(SosRecoveryFallback.decode(sent.encode(), now + 1), isNull);
  });

  test('bounded storage does not evict another unresolved active reminder', () async {
    for (var n = 1; n <= 32; n++) {
      await SosRecoveryJournal.reserve(owner, id(n));
    }
    await expectLater(SosRecoveryJournal.reserve(owner, id(33)), throwsStateError);
    expect((await SosRecoveryJournal.restore(owner)).length, 32);
    await expectLater(SosRecoveryJournal.reserve(owner, 'invalid'), throwsArgumentError);
  });
}
