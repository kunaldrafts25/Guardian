import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/app/routes.dart';

void main() {
  test('private destination survives the login redirect', () {
    expect(Routes.afterSignIn(Uri.parse(Routes.loginFor(Routes.sosSettings))),
        Routes.sosSettings);
  });

  test('return destination is restricted to known internal routes', () {
    for (final path in [
      'https://example.com',
      '//example.com',
      '/settings?other=1',
      '/auth/login',
    ]) {
      expect(Routes.afterSignIn(Uri.parse(Routes.loginFor(path))),
          Routes.dashboard);
    }
    expect(Routes.afterSignIn(Uri.parse('/auth/login?deleteAccount=1')),
        Routes.deleteAccount);
  });
}
