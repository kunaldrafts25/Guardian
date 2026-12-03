/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Contacts Screen - Guardian Circle Management with CRUD
 */

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/utils/validation_utils.dart';

class ContactsScreen extends ConsumerWidget {
  const ContactsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final contactsState = ref.watch(contactsProvider);
    final contacts = contactsState.contacts;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Emergency contacts'),
        actions: [
          if (contacts.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.info_outline),
              onPressed: () => _showInfoDialog(context),
            ),
        ],
      ),
      body: Column(
        children: [
          // Header Card
          Padding(
            padding: const EdgeInsets.all(16),
            child: Card(
              color: AppColors.primary.withOpacity(0.1),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Icon(Icons.shield, color: AppColors.primary, size: 40),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Your Trusted Contacts',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                          ),
                          Text(
                            '${contacts.length}/${ContactsState.maxContacts} contacts added',
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: Colors.grey,
                                    ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (contactsState.isLoading) const LinearProgressIndicator(),
          if (contactsState.errorMessage != null)
            ListTile(title: Text(contactsState.errorMessage!)),
          // Contacts List
          Expanded(
            child: contacts.isEmpty
                ? _buildEmptyState(context)
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    itemCount: contacts.length,
                    itemBuilder: (context, index) {
                      final contact = contacts[index];
                      return _buildContactCard(context, ref, contact);
                    },
                  ),
          ),
        ],
      ),
      floatingActionButton: !contactsState.isLoading && contactsState.canAddMore
          ? FloatingActionButton.extended(
              onPressed: () => _showContactEditor(context, ref),
              icon: const Icon(Icons.person_add),
              label: const Text('Add Contact'),
            )
          : null,
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.people_outline, size: 80, color: Colors.grey[400]),
            const SizedBox(height: 16),
            Text(
              'No Emergency Contacts',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: Colors.grey[600],
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              'Add up to 5 trusted contacts who will be notified during emergencies',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Colors.grey,
                  ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContactCard(
      BuildContext context, WidgetRef ref, EmergencyContact contact) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: contact.isPrimary
              ? AppColors.primary.withOpacity(0.2)
              : AppColors.secondary.withOpacity(0.2),
          child: Text(
            contact.name.isEmpty ? '?' : contact.name[0].toUpperCase(),
            style: TextStyle(
              color:
                  contact.isPrimary ? AppColors.primary : AppColors.secondary,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        title: Row(
          children: [
            Flexible(
              child: Text(contact.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            if (contact.isPrimary) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  'Primary',
                  style: TextStyle(fontSize: 10, color: AppColors.primary),
                ),
              ),
            ],
          ],
        ),
        subtitle: Text(contact.phone),
        trailing: PopupMenuButton<String>(
          onSelected: (value) {
            switch (value) {
              case 'primary':
                ref
                    .read(contactsProvider.notifier)
                    .setPrimaryContact(contact.id);
                break;
              case 'edit':
                _showContactEditor(context, ref, contact);
                break;
              case 'delete':
                _showDeleteConfirmation(context, ref, contact);
                break;
            }
          },
          itemBuilder: (context) => [
            if (!contact.isPrimary)
              const PopupMenuItem(
                value: 'primary',
                child: Row(
                  children: [
                    Icon(Icons.star, size: 20),
                    SizedBox(width: 8),
                    Text('Set as Primary'),
                  ],
                ),
              ),
            const PopupMenuItem(
              value: 'edit',
              child: Row(
                children: [
                  Icon(Icons.edit, size: 20),
                  SizedBox(width: 8),
                  Text('Edit'),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'delete',
              child: Row(
                children: [
                  Icon(Icons.delete, size: 20, color: AppColors.error),
                  const SizedBox(width: 8),
                  Text('Delete', style: TextStyle(color: AppColors.error)),
                ],
              ),
            ),
          ],
        ),
        onTap: () => _showContactEditor(context, ref, contact),
      ),
    );
  }

  Future<void> _showContactEditor(BuildContext context, WidgetRef ref,
      [EmergencyContact? contact]) async {
    final notifier = ref.read(contactsProvider.notifier);
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _ContactEditor(
        contact: contact,
        save: contact == null ? notifier.addContact : notifier.updateContact,
        isDuplicate: (number) =>
            number != ValidationUtils.normalizeSmsRecipient(contact?.phone) &&
            notifier.isDuplicatePhone(number, exceptId: contact?.id),
      ),
    );
    if (saved == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content:
                Text(contact == null ? 'Contact added' : 'Contact updated')),
      );
    }
  }

  Future<void> _showDeleteConfirmation(
      BuildContext context, WidgetRef ref, EmergencyContact contact) async {
    final notifier = ref.read(contactsProvider.notifier);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove Contact?'),
        content: Text('Remove ${contact.name} from your Guardian Circle?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirm != true || !context.mounted) return;
    final removed = await notifier.removeContact(contact.id);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(removed
                ? 'Contact removed'
                : 'Could not remove this contact.')),
      );
    }
  }

  void _showInfoDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Guardian Circle'),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                'Your Guardian Circle includes trusted contacts who will be notified during emergencies.\n'),
            Text('• Primary contact is notified first'),
            Text('• All contacts receive location'),
            Text('• Maximum 5 contacts allowed'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }
}

class _ContactEditor extends StatefulWidget {
  const _ContactEditor(
      {this.contact, required this.save, required this.isDuplicate});

  final EmergencyContact? contact;
  final Future<bool> Function(EmergencyContact) save;
  final bool Function(String number) isDuplicate;

  @override
  State<_ContactEditor> createState() => _ContactEditorState();
}

class _ContactEditorState extends State<_ContactEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.contact?.name);
  late final _phone = TextEditingController(text: widget.contact?.phone);
  late String _relation = widget.contact?.relation ?? 'Family';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await widget.save(EmergencyContact(
      id: widget.contact?.id ?? '',
      name: _name.text.trim(),
      phone:
          ValidationUtils.normalizeSmsRecipient(_phone.text, minimumDigits: 7)!,
      relation: _relation,
    ));
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = 'Could not save this contact. Try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final relations = {
      'Family',
      'Friend',
      'Partner',
      'Colleague',
      'Other',
      _relation
    };
    return AlertDialog(
      title: Text(
          widget.contact == null ? 'Add Emergency Contact' : 'Edit Contact'),
      content: Form(
        key: _form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _name,
                enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (value) =>
                    (value ?? '').trim().isEmpty ? 'Enter a name.' : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _phone,
                enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Phone Number'),
                keyboardType: TextInputType.phone,
                validator: (value) {
                  final number = ValidationUtils.normalizeSmsRecipient(value,
                      minimumDigits: 7);
                  if (number == null) return 'Enter a valid phone number.';
                  return widget.isDuplicate(number)
                      ? 'That phone number is already saved.'
                      : null;
                },
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: _relation,
                decoration: const InputDecoration(labelText: 'Relation'),
                items: relations
                    .map((relation) => DropdownMenuItem(
                        value: relation, child: Text(relation)))
                    .toList(),
                onChanged: _saving
                    ? null
                    : (relation) => setState(() => _relation = relation!),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: Text(widget.contact == null ? 'Add' : 'Save'),
        ),
      ],
    );
  }
}
