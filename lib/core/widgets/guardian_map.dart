import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'guardian_map_stub.dart'
    if (dart.library.js_interop) 'guardian_map_web.dart';

class GuardianMap extends StatefulWidget {
  const GuardianMap({super.key, required this.map});

  final GoogleMap map;

  @override
  State<GuardianMap> createState() => _GuardianMapState();
}

class _GuardianMapState extends State<GuardianMap> {
  static const _webKey = String.fromEnvironment('GOOGLE_MAPS_API_KEY_WEB');
  late Future<void> _load;

  @override
  void initState() {
    super.initState();
    if (kIsWeb && _webKey.isNotEmpty) _load = loadMaps(_webKey);
  }

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) {
      return switch (defaultTargetPlatform) {
        TargetPlatform.android || TargetPlatform.iOS => widget.map,
        _ => const Center(child: Text('Maps are unavailable on this device.')),
      };
    }
    if (_webKey.isEmpty) {
      return const Center(child: Text('Maps are unavailable on this site.'));
    }
    return FutureBuilder<void>(
      future: _load,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(
            child: CircularProgressIndicator(semanticsLabel: 'Loading map'),
          );
        }
        if (snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Could not load Google Maps.'),
                TextButton(
                  onPressed: () => setState(() => _load = loadMaps(_webKey)),
                  child: const Text('Retry map'),
                ),
              ],
            ),
          );
        }
        return widget.map;
      },
    );
  }
}
