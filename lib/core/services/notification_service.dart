import 'package:guardian/core/models/user_model.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:guardian/core/services/fcm_service.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/utils/logger.dart';

/// Result of a notification send attempt
class NotificationResult {
  final bool success;
  final int sentCount;
  final String? error;

  const NotificationResult({
    required this.success,
    required this.sentCount,
    this.error,
  });

  static NotificationResult ok(int count) =>
      NotificationResult(success: true, sentCount: count);

  static NotificationResult fail(String error) =>
      NotificationResult(success: false, sentCount: 0, error: error);
}

/// Types of notifications
enum NotificationType {
  sosAlert,
  sosResolved,
  safeArrival,
  checkInReminder,
  exitSafeZone,
}

/// NotificationService — wraps FcmService for push, SMS is handled by SosService
class NotificationService {
  static Future<bool> requestPermissions() async {
    try {
      return await FcmService.enable() != null;
    } catch (e) {
      Logger.error('Notification permission error', e);
      return false;
    }
  }

  static Future<String?> getFcmToken() async => FcmService.fcmToken;

  static Future<NotificationResult> _send(
    Iterable<EmergencyContact> contacts,
    String message,
  ) async {
    final recipients = EmergencyContact.distinctSmsRecipients(contacts);
    final confirmed = await _sendAndConfirm(recipients, message);
    final count = confirmed.length;
    return NotificationResult(
      success: recipients.isNotEmpty && count == recipients.length,
      sentCount: count,
      error: count == recipients.length
          ? null
          : 'Some SMS messages could not be confirmed.',
    );
  }

  static Future<NotificationResult> sendSosAlert({
    required String userName,
    required List<EmergencyContact> contacts,
    required double latitude,
    required double longitude,
    String? customMessage,
  }) =>
      _send(
          contacts,
          '$userName requested emergency help via Guardian. '
          '${customMessage ?? ""} https://maps.google.com/?q=$latitude,$longitude');

  static Future<NotificationResult> sendSosResolved({
    required String userName,
    required List<EmergencyContact> contacts,
  }) =>
      _send(contacts, '$userName marked the Guardian SOS as resolved.');

  static Future<NotificationResult> sendSafeArrival({
    required String userName,
    required List<EmergencyContact> contacts,
  }) =>
      _send(contacts, '$userName checked in safely via Guardian.');

  static Future<List<EmergencyContact>> sendCheckInReminder({
    required String userName,
    required List<EmergencyContact> contacts,
    required int minutesOverdue,
  }) =>
      _sendAndConfirm(EmergencyContact.distinctSmsRecipients(contacts),
          '$userName missed a Guardian check-in by $minutesOverdue minutes. Please call to check on them.');

  static Future<List<EmergencyContact>> _sendAndConfirm(
      List<EmergencyContact> contacts, String message) async {
    final results = await Future.wait([
      for (final contact in contacts)
        SosService.instance.sendContactMessage(contact.phone, message),
    ]);
    return [
      for (var index = 0; index < contacts.length; index++)
        if (results[index] == true) contacts[index],
    ];
  }

  static Future<NotificationResult> sendExitSafeZone({
    required String userName,
    required String zoneName,
    required EmergencyContact primaryContact,
  }) =>
      _send([primaryContact], '$userName left $zoneName. Sent by Guardian.');

  static String get currentUserName {
    final user = FirebaseAuth.instance.currentUser;
    return user?.displayName ?? user?.phoneNumber ?? 'Guardian User';
  }
}
