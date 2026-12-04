import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/fcm_service.dart';

void main() {
  const message = {
    'type': 'circle',
    'owner': 'recipient',
    'delivery': 'android_sos_v1',
    'expiresAt': '1000',
  };

  test('Android SOS can only be displayed for its active owner before expiry',
      () {
    expect(
        FcmService.canDisplayCircleMessage(message, 'recipient', 999), isTrue);
    expect(FcmService.canDisplayCircleMessage(message, 'recipient', 1000),
        isFalse);
    expect(
        FcmService.canDisplayCircleMessage(message, 'different', 999), isFalse);
    expect(FcmService.canDisplayCircleMessage(message, null, 999), isFalse);
    expect(
        FcmService.canDisplayCircleMessage(
            {...message, 'expiresAt': 'invalid'}, 'recipient', 999),
        isFalse);
  });

  test('existing Circle notifications still open for the signed-in recipient',
      () {
    const routine = {'type': 'circle', 'owner': 'recipient'};
    expect(
        FcmService.canDisplayCircleMessage(routine, 'recipient', 1000), isTrue);
    expect(FcmService.canDisplayCircleMessage(routine, 'different', 1000),
        isFalse);
    expect(
        FcmService.canDisplayCircleMessage(
            {...routine, 'delivery': 'unknown'}, 'recipient', 1000),
        isFalse);
  });
}
