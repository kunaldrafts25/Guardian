import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/nearby_help_request_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('restores only unexpired requests owned by the signed-in account',
      () async {
    const storage = FlutterSecureStorage();
    final expiry =
        DateTime.now().add(const Duration(minutes: 15)).millisecondsSinceEpoch;
    final prefix = NearbyHelpRequestCache.prefix('account:one');
    FlutterSecureStorage.setMockInitialValues({
      '${prefix}expired': '1',
      '${prefix}corrupt': 'bad expiry',
    });

    await NearbyHelpRequestCache.remember('account:one', 'earlier', expiry);
    await NearbyHelpRequestCache.remember('account:one', 'later', expiry);
    await NearbyHelpRequestCache.remember('account', 'other', expiry);
    expect(await NearbyHelpRequestCache.restore('account:one'),
        {'earlier': expiry, 'later': expiry});
    expect(await NearbyHelpRequestCache.restore('account'), {'other': expiry});
    expect(await storage.read(key: '${prefix}expired'), isNull);
    expect(await storage.read(key: '${prefix}corrupt'), isNull);

    await NearbyHelpRequestCache.forget('account:one', 'earlier');
    expect(
        await NearbyHelpRequestCache.restore('account:one'), {'later': expiry});
  });
}
