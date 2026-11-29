import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/nearby_help_service.dart';

class _CallableFailure extends FirebaseFunctionsException {
  _CallableFailure(String code) : super(code: code, message: '');
}

void main() {
  test('retries uncertain delivery and timeouts', () {
    for (final code in [
      'unavailable',
      'deadline-exceeded',
      'internal',
      'unknown',
      'aborted'
    ]) {
      expect(NearbyHelpService.isRetryable(_CallableFailure(code)), isTrue,
          reason: code);
    }
    expect(NearbyHelpService.isRetryable(TimeoutException('GPS time limit')),
        isTrue);
  });

  test(
      'leaves permission, account, expired and unknown quota errors for user action',
      () {
    for (final code in [
      'permission-denied',
      'unauthenticated',
      'failed-precondition',
      'invalid-argument',
      'resource-exhausted'
    ]) {
      expect(NearbyHelpService.isRetryable(_CallableFailure(code)), isFalse,
          reason: code);
    }
    expect(
        NearbyHelpService.isRetryable(const FormatException('location denied')),
        isFalse);
  });

  test('a Nearby Help cooldown retries while the same SOS stays active', () {
    final cooldown = FirebaseFunctionsException(
      code: 'resource-exhausted',
      message: '',
      details: const {'reason': 'nearby-request-limit'},
    );
    expect(NearbyHelpService.isRetryable(cooldown), isTrue);
    expect(NearbyHelpService.isRequestRateLimit(cooldown), isTrue);
  });
}
