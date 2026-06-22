/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * Contacts Provider - Emergency contacts management
 */

import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/utils/logger.dart';
import 'package:guardian/core/utils/validation_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Contact state with list management
class ContactsState {
  final List<EmergencyContact> contacts;
  final bool isLoading;
  final String? errorMessage;

  const ContactsState({
    this.contacts = const [],
    this.isLoading = false,
    this.errorMessage,
  });

  ContactsState copyWith({
    List<EmergencyContact>? contacts,
    bool? isLoading,
    String? errorMessage,
  }) {
    return ContactsState(
      contacts: contacts ?? this.contacts,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: errorMessage,
    );
  }

  /// Get primary contact
  EmergencyContact? get primaryContact =>
      contacts.where((c) => c.isPrimary).firstOrNull;

  /// Number of contacts
  int get count => contacts.length;

  /// Max contacts allowed
  static const int maxContacts = 5;

  /// Can add more contacts
  bool get canAddMore => contacts.length < maxContacts;
}

/// Contacts state notifier with persistent storage
class ContactsNotifier extends StateNotifier<ContactsState> {
  static const _legacyKey = 'guardian_emergency_contacts';
  static const _storage = FlutterSecureStorage();
  final String _storageKey;
  final String? _uid;
  late final Future<void> ready;
  Future<void> _write = Future.value();
  bool _loaded = false;

  ContactsNotifier({String? userId})
      : _uid = userId,
        _storageKey = '${_legacyKey}_${userId ?? "guest"}',
        super(const ContactsState(isLoading: true)) {
    ready = _loadContacts();
  }

  Future<void> _loadContacts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = await _storage.read(key: _storageKey);
      final legacy = _uid == null ? null : prefs.getString(_legacyKey);
      final stored = saved ?? legacy;
      final contacts = stored == null
          ? <EmergencyContact>[]
          : (jsonDecode(stored) as List)
              .map((item) =>
                  EmergencyContact.fromJson(item as Map<String, dynamic>))
              .where((contact) => !_isLegacySample(contact))
              .toList();
      if (!mounted) return;
      if (contacts.isNotEmpty &&
          !contacts.any((contact) => contact.isPrimary)) {
        final first = contacts.first;
        contacts[0] = EmergencyContact(
            id: first.id,
            name: first.name,
            phone: first.phone,
            relation: first.relation,
            isPrimary: true);
      }
      if (saved == null && legacy != null) {
        try {
          await _storage.write(key: _storageKey, value: _encode(contacts));
          await prefs.remove(_legacyKey);
        } catch (error) {
          Logger.warning(
              'Could not migrate emergency contacts: ${error.runtimeType}');
          if (mounted) {
            state = ContactsState(
              contacts: contacts,
              errorMessage:
                  'Could not move emergency contacts to secure storage.',
            );
          }
          return;
        }
      }
      _loaded = true;
      if (mounted) state = ContactsState(contacts: contacts);
    } catch (error) {
      Logger.warning('Could not read emergency contacts: ${error.runtimeType}');
      if (mounted)
        state = state.copyWith(
            isLoading: false,
            errorMessage: 'Could not load emergency contacts.');
    }
  }

  bool _isLegacySample(EmergencyContact contact) =>
      (contact.id == '1' &&
          contact.name == 'Mom' &&
          contact.phone == '+91 98765 43210') ||
      (contact.id == '2' &&
          contact.name == 'Dad' &&
          contact.phone == '+91 98765 43211');

  String _encode(List<EmergencyContact> contacts) =>
      jsonEncode(contacts.map((c) => c.toJson()).toList());

  bool isDuplicatePhone(String phone, {String? exceptId}) {
    if (!mounted) return false;
    final number = ValidationUtils.normalizeSmsRecipient(phone);
    return number != null &&
        state.contacts.any((contact) =>
            contact.id != exceptId &&
            ValidationUtils.normalizeSmsRecipient(contact.phone) == number);
  }

  Future<bool> _saveContacts(
      List<EmergencyContact>? Function(List<EmergencyContact>) update) {
    final write = _write.then((_) async {
      await ready;
      if (!mounted || !_loaded) return false;
      final contacts = update(state.contacts);
      if (contacts == null) return false;
      try {
        await _storage.write(key: _storageKey, value: _encode(contacts));
        if (mounted) state = state.copyWith(contacts: contacts);
        return true;
      } catch (error) {
        Logger.warning(
            'Could not save emergency contacts: ${error.runtimeType}');
        if (mounted) {
          state = state.copyWith(
              errorMessage: 'Could not save emergency contacts.');
        }
        return false;
      }
    });
    _write = write.then<void>((_) {});
    return write;
  }

  /// Add a new contact
  Future<bool> addContact(EmergencyContact contact) =>
      _saveContacts((contacts) {
        if (contacts.length >= ContactsState.maxContacts) return null;
        if (isDuplicatePhone(contact.phone)) {
          state = state.copyWith(
              errorMessage: 'That phone number is already saved.');
          return null;
        }
        final primary = contacts.isEmpty || contact.isPrimary;
        return [
          ...contacts.map((item) => primary ? _withPrimary(item, false) : item),
          EmergencyContact(
            id: contact.id.isEmpty
                ? DateTime.now().microsecondsSinceEpoch.toString()
                : contact.id,
            name: contact.name,
            phone: contact.phone,
            relation: contact.relation,
            isPrimary: primary,
          ),
        ];
      });

  /// Update a contact
  Future<bool> updateContact(EmergencyContact contact) =>
      _saveContacts((contacts) {
        final previous =
            contacts.where((item) => item.id == contact.id).firstOrNull;
        if (previous == null) return null;
        if (ValidationUtils.normalizeSmsRecipient(previous.phone) !=
                ValidationUtils.normalizeSmsRecipient(contact.phone) &&
            isDuplicatePhone(contact.phone, exceptId: contact.id)) {
          state = state.copyWith(
              errorMessage: 'That phone number is already saved.');
          return null;
        }
        return [
          for (final item in contacts)
            if (item.id == contact.id)
              _withPrimary(contact, item.isPrimary)
            else
              item,
        ];
      });

  /// Remove a contact
  Future<bool> removeContact(String id) => _saveContacts((contacts) {
        final remaining = contacts.where((item) => item.id != id).toList();
        if (remaining.length == contacts.length) return null;
        if (remaining.isNotEmpty && !remaining.any((item) => item.isPrimary)) {
          remaining[0] = _withPrimary(remaining.first, true);
        }
        return remaining;
      });

  /// Set primary contact
  Future<bool> setPrimaryContact(String id) => _saveContacts((contacts) {
        if (!contacts.any((item) => item.id == id)) return null;
        return contacts
            .map((item) => _withPrimary(item, item.id == id))
            .toList();
      });

  /// Clear all contacts
  Future<bool> clearContacts() => _saveContacts((_) => []);

  EmergencyContact _withPrimary(EmergencyContact contact, bool primary) =>
      EmergencyContact(
        id: contact.id,
        name: contact.name,
        phone: contact.phone,
        relation: contact.relation,
        isPrimary: primary,
      );
}

/// Contacts provider
final contactsProvider =
    StateNotifierProvider<ContactsNotifier, ContactsState>((ref) {
  return ContactsNotifier(
      userId: ref.watch(currentUserProvider.select((user) => user?.uid)));
});

/// Primary contact provider
final primaryContactProvider = Provider<EmergencyContact?>((ref) {
  return ref.watch(contactsProvider).primaryContact;
});

/// Contacts count provider
final contactsCountProvider = Provider<int>((ref) {
  return ref.watch(contactsProvider).count;
});
