import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const first = EmergencyContact(
      id: '3', name: 'Sister', phone: '+919999988888', relation: 'Sibling');
  const second = EmergencyContact(
      id: '4', name: 'Brother', phone: '+919999988887', relation: 'Sibling');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('Fresh installs have no emergency contacts', () async {
    final notifier = ContactsNotifier();
    await notifier.ready;
    expect(notifier.state.contacts, isEmpty);
    notifier.dispose();
  });

  test('Legacy migration drops sample numbers and keeps user-entered contacts',
      () async {
    SharedPreferences.setMockInitialValues({
      'guardian_emergency_contacts': jsonEncode([
        const EmergencyContact(
          id: '1',
          name: 'Mom',
          phone: '+91 98765 43210',
          relation: 'Parent',
          isPrimary: true,
        ).toJson(),
        first.toJson(),
      ]),
    });
    final notifier = ContactsNotifier(userId: 'owner');
    await notifier.ready;
    expect(notifier.state.contacts.single.id, first.id);
    expect(notifier.state.primaryContact?.id, first.id);
    final other = ContactsNotifier(userId: 'another');
    await other.ready;
    expect(other.state.contacts, isEmpty);
    notifier.dispose();
    other.dispose();
  });

  test('Contacts can be added, promoted and removed', () async {
    final notifier = ContactsNotifier();
    await notifier.ready;
    expect(await notifier.addContact(first), isTrue);
    expect(await notifier.addContact(second), isTrue);
    expect(notifier.state.contacts.length, 2);
    expect(notifier.state.primaryContact?.id, first.id);
    expect(await notifier.setPrimaryContact(second.id), isTrue);
    expect(notifier.state.primaryContact?.id, second.id);
    expect(await notifier.removeContact(second.id), isTrue);
    expect(notifier.state.contacts.length, 1);
    expect(notifier.state.primaryContact?.id, first.id);
    notifier.dispose();
  });

  test('Concurrent writes preserve both contacts after reopening', () async {
    final notifier = ContactsNotifier(userId: 'owner');
    expect(
        await Future.wait(
            [notifier.addContact(first), notifier.addContact(second)]),
        [true, true]);
    notifier.dispose();

    final reopened = ContactsNotifier(userId: 'owner');
    await reopened.ready;
    expect(reopened.state.contacts.map((contact) => contact.id),
        [first.id, second.id]);
    expect(reopened.state.primaryContact?.id, first.id);
    reopened.dispose();
  });

  test('Concurrent adds and edits cannot introduce a duplicate SMS number',
      () async {
    final notifier = ContactsNotifier(userId: 'owner');
    addTearDown(notifier.dispose);
    final alias = first.copyWith(id: 'alias', phone: '+91 (99999) 88888');
    expect(
        await Future.wait(
            [notifier.addContact(first), notifier.addContact(alias)]),
        [true, false]);
    expect(await notifier.addContact(second), isTrue);
    expect(await notifier.updateContact(second.copyWith(phone: first.phone)),
        isFalse);
    expect(notifier.state.contacts.map((contact) => contact.phone),
        [first.phone, second.phone]);
    expect(notifier.state.errorMessage, 'That phone number is already saved.');
  });

  test('A legacy duplicate can be renamed while keeping the saved number',
      () async {
    const key = 'guardian_emergency_contacts_owner';
    final alias = first.copyWith(id: 'alias', phone: '+91 (99999) 88888');
    FlutterSecureStorage.setMockInitialValues({
      key: jsonEncode([first.toJson(), alias.toJson()]),
    });
    final notifier = ContactsNotifier(userId: 'owner');
    addTearDown(notifier.dispose);
    expect(
        await notifier.updateContact(alias.copyWith(name: 'Personal number')),
        isTrue);
    expect(notifier.state.contacts.length, 2);
    expect(notifier.state.contacts.last.name, 'Personal number');
  });

  test('An unreadable contacts record is kept for recovery', () async {
    const key = 'guardian_emergency_contacts_owner';
    FlutterSecureStorage.setMockInitialValues({key: 'invalid JSON'});
    final notifier = ContactsNotifier(userId: 'owner');
    expect(await notifier.addContact(first), isFalse);
    expect(notifier.state.errorMessage, 'Could not load emergency contacts.');
    expect(await const FlutterSecureStorage().read(key: key), 'invalid JSON');
    notifier.dispose();
  });

  test('A failed secure write leaves contacts unchanged and can be retried',
      () async {
    FlutterSecureStorage.setMockInitialValues(const {});
    final notifier = ContactsNotifier(userId: 'owner');
    expect(await notifier.addContact(first), isFalse);
    expect(notifier.state.contacts, isEmpty);
    expect(notifier.state.errorMessage, 'Could not save emergency contacts.');

    FlutterSecureStorage.setMockInitialValues({});
    expect(await notifier.addContact(first), isTrue);
    expect(notifier.state.contacts.single.id, first.id);
    expect(notifier.state.errorMessage, isNull);
    notifier.dispose();
  });
}
