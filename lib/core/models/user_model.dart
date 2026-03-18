/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * User Model
 */

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:guardian/core/utils/validation_utils.dart';

/// Location mode enum for privacy settings
enum LocationMode {
  ghost('Ghost Mode', 'Pause automatic Safe Zone monitoring'),
  smart('Smart Mode', 'Monitor Safe Zones from 10 PM to 6 AM while open'),
  guardian('Guardian Mode', 'Monitor Safe Zones whenever Guardian is open');

  const LocationMode(this.label, this.description);

  final String label;
  final String description;
}

/// Emergency contact model
class EmergencyContact {
  /// Keeps the first contact for each equivalent SMS recipient, in input order.
  static List<EmergencyContact> distinctSmsRecipients(
      Iterable<EmergencyContact> contacts) {
    final seen = <String>{};
    return contacts.where((contact) {
      final number = ValidationUtils.normalizeSmsRecipient(contact.phone);
      return number == null || seen.add(number);
    }).toList();
  }

  final String id;
  final String name;
  final String phone;
  final String relation;
  final bool isPrimary;

  const EmergencyContact({
    required this.id,
    required this.name,
    required this.phone,
    required this.relation,
    this.isPrimary = false,
  });

  factory EmergencyContact.fromJson(Map<String, dynamic> json) {
    return EmergencyContact(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      phone: json['phone'] as String? ?? '',
      relation: json['relation'] as String? ?? '',
      isPrimary: json['isPrimary'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'phone': phone,
        'relation': relation,
        'isPrimary': isPrimary,
      };

  EmergencyContact copyWith({
    String? id,
    String? name,
    String? phone,
    String? relation,
    bool? isPrimary,
  }) {
    return EmergencyContact(
      id: id ?? this.id,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      relation: relation ?? this.relation,
      isPrimary: isPrimary ?? this.isPrimary,
    );
  }
}

/// User profile model
class UserModel {
  final String uid;
  final String phoneNumber;
  final String? displayName;
  final String? photoUrl;
  final LocationMode locationMode;
  final List<EmergencyContact> emergencyContacts;
  final bool isPhoneVerified;
  final bool isIdVerified;
  final DateTime createdAt;
  final DateTime updatedAt;

  const UserModel({
    required this.uid,
    required this.phoneNumber,
    this.displayName,
    this.photoUrl,
    this.locationMode = LocationMode.smart,
    this.emergencyContacts = const [],
    this.isPhoneVerified = false,
    this.isIdVerified = false,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Create from Firestore document
  factory UserModel.fromFirestore(DocumentSnapshot doc) {
    final data = doc.data() as Map<String, dynamic>? ?? {};
    return UserModel.fromJson(data, doc.id);
  }

  /// Create from JSON
  factory UserModel.fromJson(Map<String, dynamic> json, String uid) {
    final contacts = (json['emergencyContacts'] as List<dynamic>?)
            ?.map((e) => EmergencyContact.fromJson(e as Map<String, dynamic>))
            .toList() ??
        [];

    return UserModel(
      uid: uid,
      phoneNumber: json['phoneNumber'] as String? ?? '',
      displayName: json['displayName'] as String?,
      photoUrl: json['photoUrl'] as String?,
      locationMode: LocationMode.values.firstWhere(
        (e) => e.name == json['locationMode'],
        orElse: () => LocationMode.smart,
      ),
      emergencyContacts: contacts,
      isPhoneVerified: json['isPhoneVerified'] as bool? ?? false,
      isIdVerified: json['isIdVerified'] as bool? ?? false,
      createdAt: (json['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
      updatedAt: (json['updatedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
    );
  }

  /// Convert to JSON for Firestore
  Map<String, dynamic> toJson() => {
        'phoneNumber': phoneNumber,
        'displayName': displayName,
        'photoUrl': photoUrl,
        'locationMode': locationMode.name,
        'emergencyContacts': emergencyContacts.map((e) => e.toJson()).toList(),
        'isPhoneVerified': isPhoneVerified,
        'isIdVerified': isIdVerified,
        'createdAt': Timestamp.fromDate(createdAt),
        'updatedAt': Timestamp.fromDate(updatedAt),
      };

  /// Copy with modifications
  UserModel copyWith({
    String? uid,
    String? phoneNumber,
    String? displayName,
    String? photoUrl,
    LocationMode? locationMode,
    List<EmergencyContact>? emergencyContacts,
    bool? isPhoneVerified,
    bool? isIdVerified,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return UserModel(
      uid: uid ?? this.uid,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      displayName: displayName ?? this.displayName,
      photoUrl: photoUrl ?? this.photoUrl,
      locationMode: locationMode ?? this.locationMode,
      emergencyContacts: emergencyContacts ?? this.emergencyContacts,
      isPhoneVerified: isPhoneVerified ?? this.isPhoneVerified,
      isIdVerified: isIdVerified ?? this.isIdVerified,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
