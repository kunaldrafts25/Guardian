import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/nearby_help_availability_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('restores an unexpired window only for the original account', () async {
    final expiresAt =
        DateTime.now().add(const Duration(minutes: 15)).millisecondsSinceEpoch;
    await NearbyHelpAvailabilityCache.save(
        'owner', NearbyHelpAvailability('window', expiresAt));
    await NearbyHelpAvailabilityCache.save(
        'expired', const NearbyHelpAvailability('old', 0));

    final restored = await NearbyHelpAvailabilityCache.restore('owner');
    expect(restored?.id, 'window');
    expect(restored?.expiresAt, expiresAt);
    expect(await NearbyHelpAvailabilityCache.restore('other'), isNull);
    expect(await NearbyHelpAvailabilityCache.restore('expired'), isNull);
  });

  test('a delayed opt-out cannot clear a saved newer window', () async {
    final expiresAt =
        DateTime.now().add(const Duration(minutes: 15)).millisecondsSinceEpoch;
    final newer = NearbyHelpAvailabilityCache.save(
        'owner', NearbyHelpAvailability('new', expiresAt));
    await NearbyHelpAvailabilityCache.clearIfMatches('owner', 'old');
    await newer;
    expect((await NearbyHelpAvailabilityCache.restore('owner'))?.id, 'new');

    await NearbyHelpAvailabilityCache.clearIfMatches('owner', 'new');
    expect(await NearbyHelpAvailabilityCache.restore('owner'), isNull);
  });
}
