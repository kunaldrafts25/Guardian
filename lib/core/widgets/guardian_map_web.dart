import 'dart:js_interop';

@JS('loadGuardianMaps')
external JSPromise<JSAny?> _loadGuardianMaps(JSString key);

Future<void> loadMaps(String key) async {
  await _loadGuardianMaps(key.toJS).toDart;
}
