/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * Profile Screen - Shows user profile with real Firestore data
 */

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/user_provider.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userProfileAsync = ref.watch(userProfileStreamProvider);
    final firebaseUser = ref.watch(currentUserProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        actions: [
          TextButton(
            onPressed: firebaseUser == null
                ? null
                : () => _editName(
                      context,
                      ref,
                      userProfileAsync.valueOrNull?.displayName ??
                          firebaseUser.displayName ??
                          '',
                    ),
            child: const Text('Edit'),
          ),
        ],
      ),
      body: userProfileAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (profile) {
          // Fallback to Firebase user data if Firestore profile not found
          final displayName = profile?.displayName ??
              firebaseUser?.displayName ??
              'Guardian User';
          final phoneNumber =
              profile?.phoneNumber ?? firebaseUser?.phoneNumber ?? 'No phone';
          final photoUrl = profile?.photoUrl ?? firebaseUser?.photoURL;
          final isPhoneVerified = firebaseUser?.phoneNumber?.isNotEmpty == true;
          final isEmailVerified = firebaseUser?.emailVerified == true;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                // Profile Avatar
                Center(
                  child: Stack(
                    children: [
                      CircleAvatar(
                        radius: 60,
                        backgroundColor: AppColors.primary.withOpacity(0.2),
                        backgroundImage:
                            photoUrl != null ? NetworkImage(photoUrl) : null,
                        child: photoUrl == null
                            ? Text(
                                displayName.isEmpty
                                    ? '?'
                                    : displayName[0].toUpperCase(),
                                style: TextStyle(
                                  fontSize: 48,
                                  color: AppColors.primary,
                                  fontWeight: FontWeight.bold,
                                ),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // Name
                Text(
                  displayName,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),

                // Phone
                Text(
                  phoneNumber,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: Colors.grey,
                      ),
                ),

                const SizedBox(height: 24),

                // Verification Status
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: Icon(
                          Icons.phone_android,
                          color:
                              isPhoneVerified ? AppColors.success : Colors.grey,
                        ),
                        title: const Text('Phone Verified'),
                        trailing: Icon(
                          isPhoneVerified
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                          color:
                              isPhoneVerified ? AppColors.success : Colors.grey,
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.email_outlined),
                        title: Text(isEmailVerified
                            ? 'Email verified'
                            : 'Email verification'),
                        subtitle: Text(
                            firebaseUser?.email ?? 'No email on this account'),
                        trailing: isEmailVerified
                            ? const Icon(Icons.check_circle)
                            : null,
                        onTap: isEmailVerified || firebaseUser?.email == null
                            ? null
                            : () async {
                                try {
                                  await firebaseUser!.sendEmailVerification();
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                        content: Text(
                                            'Check your inbox for the verification email.')),
                                  );
                                } catch (_) {
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                        content: Text(
                                            'Could not send the verification email. Try again later.')),
                                  );
                                }
                              },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _editName(
      BuildContext context, WidgetRef ref, String initial) async {
    var name = initial;
    final form = GlobalKey<FormState>();
    final edited = await showDialog<String>(
        context: context,
        builder: (dialog) {
          return AlertDialog(
            title: const Text('Edit display name'),
            content: Form(
              key: form,
              child: TextFormField(
                initialValue: name,
                textCapitalization: TextCapitalization.words,
                maxLength: 60,
                autofocus: true,
                validator: (value) => (value?.trim().length ?? 0) < 2
                    ? 'Enter at least two characters.'
                    : null,
                onChanged: (value) => name = value.trim(),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('Cancel')),
              FilledButton(
                  onPressed: () {
                    if (form.currentState?.validate() == true)
                      Navigator.pop(dialog, name.trim());
                  },
                  child: const Text('Save')),
            ],
          );
        });
    if (edited == null || !context.mounted) return;
    final user = ref.read(currentUserProvider);
    if (user == null) return;
    try {
      final service = ref.read(userServiceProvider);
      if (!await service.userProfileExists(user.uid))
        await service.createUserProfile(user);
      await service.updateDisplayName(user.uid, edited);
      await user.updateDisplayName(edited);
      ref.invalidate(authStateProvider);
    } catch (_) {
      if (context.mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not save the display name. Try again.')),
        );
    }
  }
}
