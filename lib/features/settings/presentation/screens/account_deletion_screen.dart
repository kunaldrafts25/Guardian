import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/services/nearby_help_availability_cache.dart';
import 'package:guardian/core/services/nearby_help_request_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AccountDeletionScreen extends ConsumerStatefulWidget {
  const AccountDeletionScreen({super.key});

  @override
  ConsumerState<AccountDeletionScreen> createState() =>
      _AccountDeletionScreenState();
}

class _AccountDeletionScreenState extends ConsumerState<AccountDeletionScreen> {
  bool _working = false;
  bool _freshSignInNeeded = false;
  String? _acceptedUid;
  String? _message;

  bool get _busyWithSos {
    final emergency = ref.read(emergencyProvider);
    return emergency.isActive ||
        emergency.state == SosState.countdown ||
        emergency.state == SosState.triggering ||
        emergency.state == SosState.resolving;
  }

  Future<void> _signInAgain() async {
    if (_working) return;
    if (_busyWithSos) {
      setState(() => _message = 'Close your active SOS first.');
      return;
    }
    setState(() => _working = true);
    try {
      await ref.read(signOutProvider)();
      if (mounted) context.go('${Routes.login}?deleteAccount=1');
    } catch (_) {
      if (mounted) setState(() => _message = 'Could not sign out. Try again.');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _delete(String uid) async {
    final auth = ref.read(firebaseAuthProvider);
    if (_working || auth.currentUser?.uid != uid) return;
    if (_busyWithSos) {
      setState(() => _message = 'Close your active SOS first.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Permanently delete this account?'),
        content: const Text('Your Guardian account and associated data will be '
            'deleted. Active Nearby Help requests will end.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete permanently'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _working ||
        auth.currentUser?.uid != uid) {
      return;
    }
    if (_busyWithSos) {
      setState(() => _message = 'Close your active SOS first.');
      return;
    }
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      final result = await GuardianBackend.callable('requestAccountDeletion',
              HttpsCallableOptions(timeout: const Duration(seconds: 120)))
          .call<Map<String, dynamic>>({'confirm': true, 'expectedOwner': uid});
      if (result.data['accepted'] != true) throw StateError('Missing receipt');
      if (mounted) setState(() => _acceptedUid = uid);
      if (auth.currentUser?.uid == uid) await auth.signOut();
      await _removeDeviceData(uid);
    } on FirebaseFunctionsException catch (error) {
      if (!mounted) return;
      setState(() {
        _freshSignInNeeded = error.code == 'failed-precondition';
        _message = _freshSignInNeeded
            ? 'Sign in again to confirm that this is your account.'
            : 'Could not confirm the deletion request. Try again.';
      });
    } catch (_) {
      if (mounted) {
        setState(() => _message = _acceptedUid == null
            ? 'Could not confirm the deletion request. Try again.'
            : 'Some data may remain on this device.');
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _removeDeviceData(String uid) async {
    const storage = FlutterSecureStorage();
    final preferences = await SharedPreferences.getInstance();
    final accountKeys = [
      'guardian_emergency_contacts_$uid',
      'check_in_$uid',
      'safe_zones_$uid',
    ];
    final encoded = Uri.encodeComponent(uid);
    await Future.wait([
      NearbyHelpAvailabilityCache.save(uid, null),
      for (final key in accountKeys) storage.delete(key: key),
      for (final key in accountKeys)
        if (preferences.containsKey(key))
          preferences.remove(key).then((removed) {
            if (!removed) throw StateError('Could not remove account data');
          }),
    ]);
    final saved = await storage.readAll();
    await Future.wait([
      for (final key in saved.keys)
        if (key.startsWith('nearby_close_$encoded:') ||
            key.startsWith('nearby_opt_out_$encoded:') ||
            key.startsWith(NearbyHelpRequestCache.prefix(uid)))
          storage.delete(key: key),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final user = authState.valueOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('Delete Guardian account')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ListView(
            padding: const EdgeInsets.all(24),
            shrinkWrap: true,
            children: [
              if (_acceptedUid != null)
                const Text('Deletion requested. Guardian will remove your '
                    'account and its associated data.')
              else ...[
                const Text(
                    'Delete your Guardian account, profile, SOS history, '
                    'saved account data, and Nearby Help registrations.'),
                const SizedBox(height: 16),
                if (authState.isLoading || _working)
                  const Center(child: CircularProgressIndicator())
                else if (user == null)
                  FilledButton(
                    onPressed: () =>
                        context.go('${Routes.login}?deleteAccount=1'),
                    child: const Text('Sign in to delete your account'),
                  )
                else ...[
                  Text(user.email ?? user.phoneNumber ?? 'Signed-in account'),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _freshSignInNeeded
                        ? _signInAgain
                        : () => _delete(user.uid),
                    child: Text(_freshSignInNeeded
                        ? 'Sign in again'
                        : 'Delete account'),
                  ),
                ],
              ],
              if (_message case final message?) ...[
                const SizedBox(height: 12),
                Semantics(liveRegion: true, child: Text(message)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
