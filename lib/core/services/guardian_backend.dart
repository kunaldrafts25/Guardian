import 'package:cloud_functions/cloud_functions.dart';

class GuardianBackend {
  static const directDownload =
      bool.fromEnvironment('GUARDIAN_DIRECT_DOWNLOAD');
  static const _endpoint = String.fromEnvironment('GUARDIAN_BACKEND_URL');

  static Uri? get httpsOrigin {
    final uri = Uri.tryParse(_endpoint);
    return uri?.scheme == 'https' && uri!.hasAuthority ? uri : null;
  }

  static HttpsCallable callable(String name, HttpsCallableOptions options) {
    final functions = FirebaseFunctions.instance;
    if (_endpoint.isEmpty) {
      if (directDownload) {
        throw const FormatException(
            'Nearby Help is not configured on this build.');
      }
      return functions.httpsCallable(name, options: options);
    }
    final base = Uri.parse(_endpoint);
    return functions.httpsCallableFromUri(
      base.resolve('/v1/$name'),
      options: options,
    );
  }
}
