/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Map Screen - Location display with privacy modes
 */

import 'dart:async';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:guardian/core/widgets/guardian_map.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/models/safe_zone_model.dart';
import 'package:guardian/core/providers/location_provider.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/check_in_provider.dart';
import 'package:guardian/core/providers/safe_zone_provider.dart';
import 'package:guardian/core/providers/safe_route_provider.dart';
import 'package:guardian/core/services/places_search_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/providers/settings_provider.dart' as settings;
import 'package:guardian/app/routes.dart';
import 'direct_safety_map.dart';

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  final Completer<GoogleMapController> _mapController = Completer();

  static const CameraPosition _defaultPosition = CameraPosition(
    target: LatLng(0, 0),
    zoom: 2,
  );

  @override
  Widget build(BuildContext context) {
    if (GuardianBackend.directDownload) {
      return DirectSafetyMap(
        openDirections: () =>
            Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => const _WalkingLinks(),
        )),
      );
    }
    final locationState = ref.watch(locationProvider);
    final locationMode = ref.watch(settings.locationModeProvider);
    final safeZoneState = ref.watch(safeZoneProvider);
    final routeState = ref.watch(safeRouteProvider);
    final routePolylines = ref.watch(routePolylinesProvider);
    final routeMarkers = ref.watch(routeMarkersProvider);

    ref.listen(currentPositionProvider, (previous, next) {
      if (next != null)
        unawaited(_updateCameraPosition(next.latitude, next.longitude));
    });

    // Build safe zone circles
    final Set<Circle> circles = _buildSafeZoneCircles(safeZoneState);

    // Build markers including safe zone centers and route markers
    final Set<Marker> markers = {
      ..._buildMarkers(locationState, safeZoneState),
      ...routeMarkers,
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('Safety Map'),
        actions: [
          IconButton(
            tooltip: 'Verified staffed places',
            icon: const Icon(Icons.storefront_outlined),
            onPressed: () => context.push(Routes.staffedPlaces),
          ),
          IconButton(
            icon: const Icon(Icons.my_location),
            tooltip: 'Use my location',
            onPressed: locationState.isLoading ? null : _locateOnMap,
          ),
        ],
      ),
      body: Column(
        children: [
          // Location Mode Banner
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            color: _getModeColor(locationMode).withOpacity(0.1),
            child: Row(
              children: [
                Icon(_getModeIcon(locationMode),
                    color: _getModeColor(locationMode)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        locationMode.label,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: _getModeColor(locationMode),
                        ),
                      ),
                      Text(
                        locationMode.description,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Colors.grey[600],
                            ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () => _showModeSelector(context, ref),
                  child: const Text('Change'),
                ),
              ],
            ),
          ),

          // Google Map
          Expanded(
            child: Stack(
              children: [
                GuardianMap(
                  map: GoogleMap(
                    initialCameraPosition: locationState.hasLocation
                        ? CameraPosition(
                            target: LatLng(locationState.position!.latitude,
                                locationState.position!.longitude),
                            zoom: 15,
                          )
                        : _defaultPosition,
                    myLocationButtonEnabled: false,
                    zoomControlsEnabled: true,
                    mapToolbarEnabled: false,
                    onMapCreated: (GoogleMapController controller) {
                      if (!_mapController.isCompleted) {
                        _mapController.complete(controller);
                      }
                    },
                    markers: markers,
                    circles: circles,
                    polylines: routePolylines,
                  ),
                ),

                // Bottom info card - show route info or default card
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: !routeState.isLoading && routeState.destination != null
                      ? ConstrainedBox(
                          constraints: BoxConstraints(
                              maxHeight:
                                  MediaQuery.sizeOf(context).height * 0.45),
                          child: SingleChildScrollView(
                              child: _buildRouteInfoCard(
                                  context, ref, routeState)),
                        )
                      : _buildDefaultInfoCard(context, ref, safeZoneState),
                ),

                // Loading indicator for route
                if (routeState.isLoading)
                  Positioned(
                    top: 16,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: const [
                              SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                              SizedBox(width: 8),
                              Text('Finding walking directions...'),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Color _getModeColor(LocationMode mode) {
    switch (mode) {
      case LocationMode.ghost:
        return Colors.grey;
      case LocationMode.smart:
        return Colors.blue;
      case LocationMode.guardian:
        return AppColors.guardian;
    }
  }

  Future<void> _locateOnMap() async {
    final fix = await ref.read(locationProvider.notifier).refreshLocation();
    if (mounted && fix == null) _showLocationUnavailable();
  }

  void _showLocationUnavailable() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not get your location.')),
    );
  }

  Future<void> _requestRoute(LatLng destination, String name) async {
    final location = ref.read(locationProvider.notifier);
    await ref.read(safeRouteProvider.notifier).fetchRoute(
          findOrigin: () async {
            final fix = await location.refreshLocation();
            return fix == null ? null : LatLng(fix.latitude, fix.longitude);
          },
          destination: destination,
          destinationName: name,
        );
  }

  Future<void> _planCheckIn(SafeRouteState route) async {
    final owner = ref.read(currentUserProvider)?.uid;
    final timer = ref.read(checkInProvider.notifier);
    await timer.ready;
    if (!mounted ||
        ref.read(currentUserProvider)?.uid != owner ||
        ref.read(safeRouteProvider).destination != route.destination) return;
    if (ref.read(checkInProvider).isActive) {
      context.push(Routes.quickActions);
      return;
    }
    final duration = await showDialog<Duration>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('When will you arrive?'),
        children: [
          for (final duration in CheckInPresets.durations)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, duration),
              child: Text(CheckInPresets.formatDuration(duration)),
            ),
        ],
      ),
    );
    if (!mounted ||
        duration == null ||
        ref.read(currentUserProvider)?.uid != owner ||
        ref.read(safeRouteProvider).destination != route.destination) return;
    ref.read(checkInProvider.notifier).startTimer(
          duration: duration,
          destination: route.destinationName,
        );
    context.push(Routes.quickActions);
  }

  IconData _getModeIcon(LocationMode mode) {
    switch (mode) {
      case LocationMode.ghost:
        return Icons.visibility_off;
      case LocationMode.smart:
        return Icons.auto_awesome;
      case LocationMode.guardian:
        return Icons.visibility;
    }
  }

  Future<void> _updateCameraPosition(double lat, double lng) async {
    if (_mapController.isCompleted) {
      final controller = await _mapController.future;
      controller.animateCamera(
        CameraUpdate.newLatLng(LatLng(lat, lng)),
      );
    }
  }

  void _showModeSelector(BuildContext context, WidgetRef ref) {
    showModalBottomSheet(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Location Privacy Mode',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              _buildModeOption(
                context,
                ref,
                LocationMode.ghost,
                LocationMode.ghost.label,
                LocationMode.ghost.description,
                Icons.visibility_off,
                Colors.grey,
              ),
              _buildModeOption(
                context,
                ref,
                LocationMode.smart,
                LocationMode.smart.label,
                LocationMode.smart.description,
                Icons.auto_awesome,
                Colors.blue,
              ),
              _buildModeOption(
                context,
                ref,
                LocationMode.guardian,
                LocationMode.guardian.label,
                LocationMode.guardian.description,
                Icons.visibility,
                AppColors.guardian,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildModeOption(
    BuildContext context,
    WidgetRef ref,
    LocationMode modeValue,
    String title,
    String description,
    IconData icon,
    Color color,
  ) {
    final currentMode = ref.watch(settings.locationModeProvider);
    final isSelected = currentMode == modeValue;

    return ListTile(
      leading: Icon(icon, color: color),
      title: Text(title),
      subtitle: Text(description),
      trailing: isSelected ? Icon(Icons.check_circle, color: color) : null,
      onTap: () {
        ref
            .read(settings.locationModeProvider.notifier)
            .setLocationMode(modeValue);
        Navigator.pop(context);
      },
    );
  }

  /// Build the route info card when a route is active
  Widget _buildRouteInfoCard(
      BuildContext context, WidgetRef ref, SafeRouteState routeState) {
    final route = routeState.currentRoute;
    final checkInActive =
        ref.watch(checkInProvider.select((state) => state.isActive));

    return Card(
      color: AppColors.success.withValues(alpha: 0.1),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.success.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.directions_walk,
                      color: AppColors.success),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Route to ${routeState.destinationName ?? "Destination"}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (routeState.errorMessage != null)
                        Text(routeState.errorMessage!),
                      if (route != null)
                        Wrap(
                          spacing: 12,
                          children: [
                            Text(
                              route.duration,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                            Text(
                              route.distance,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      if (route != null) ...[
                        for (final warning in route.warnings) Text(warning),
                        const _GoogleMapsAttribution(),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Clear route',
                  onPressed: () {
                    ref.read(safeRouteProvider.notifier).clearRoute();
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () async {
                  final destination = routeState.destination!;
                  final url = Uri.https('www.google.com', '/maps/dir/', {
                    'api': '1',
                    'destination':
                        '${destination.latitude},${destination.longitude}',
                    'travelmode': 'walking',
                    'dir_action': 'navigate',
                  });
                  try {
                    if (await launchUrl(url,
                        mode: LaunchMode.externalApplication)) return;
                  } catch (_) {
                    // The browser or Maps app may be unavailable.
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                          content: Text('Could not open Google Maps.')),
                    );
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.success,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.navigation),
                label: const Text('Open walking directions'),
              ),
            ),
            TextButton.icon(
              onPressed: () => _planCheckIn(routeState),
              icon: const Icon(Icons.timer_outlined),
              label: Text(checkInActive
                  ? 'View current check-in'
                  : 'Set arrival check-in'),
            ),
          ],
        ),
      ),
    );
  }

  /// Build the default info card (no route active)
  Widget _buildDefaultInfoCard(
      BuildContext context, WidgetRef ref, SafeZoneState safeZoneState) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.guardian.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.shield, color: AppColors.guardian),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Safe Zones',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(
                        '${safeZoneState.zones.length} zones • ${safeZoneState.isInSafeZone ? "In safe zone" : "Outside zones"}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: safeZoneState.isInSafeZone
                                  ? AppColors.success
                                  : Colors.grey,
                            ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _showWalkingOptions,
                    icon: const Icon(Icons.route, size: 18),
                    label: const Text('Walking directions'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => context.push(Routes.safeZones),
                    icon: const Icon(Icons.shield, size: 18),
                    label: const Text('Safe Zones'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Build circles for safe zones visualization
  Set<Circle> _buildSafeZoneCircles(SafeZoneState safeZoneState) {
    final circles = <Circle>{};

    for (final zone in safeZoneState.zones) {
      if (!zone.isActive) continue;

      final isCurrentZone = safeZoneState.currentZone?.id == zone.id;

      circles.add(
        Circle(
          circleId: CircleId('zone_${zone.id}'),
          center: LatLng(zone.latitude, zone.longitude),
          radius: zone.radius,
          fillColor: isCurrentZone
              ? AppColors.success.withValues(alpha: 0.2)
              : AppColors.primary.withValues(alpha: 0.15),
          strokeColor: isCurrentZone ? AppColors.success : AppColors.primary,
          strokeWidth: 2,
        ),
      );
    }

    return circles;
  }

  /// Build markers including user location and safe zone centers
  Set<Marker> _buildMarkers(
      LocationState locationState, SafeZoneState safeZoneState) {
    final markers = <Marker>{};

    // Add user location marker
    if (locationState.hasLocation) {
      markers.add(
        Marker(
          markerId: const MarkerId('current_location'),
          position: LatLng(locationState.position!.latitude,
              locationState.position!.longitude),
          infoWindow: InfoWindow(
            title: 'Last location fix',
            snippet: locationState.displayCoordinates,
          ),
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose),
        ),
      );
    }

    // Add safe zone markers
    for (final zone in safeZoneState.zones) {
      if (!zone.isActive) continue;

      markers.add(
        Marker(
          markerId: MarkerId('zone_marker_${zone.id}'),
          position: LatLng(zone.latitude, zone.longitude),
          infoWindow: InfoWindow(
            title: zone.name,
            snippet: '${zone.radius.toInt()}m radius • ${zone.typeDisplayName}',
          ),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            safeZoneState.currentZone?.id == zone.id
                ? BitmapDescriptor.hueGreen
                : BitmapDescriptor.hueAzure,
          ),
        ),
      );
    }

    return markers;
  }

  Future<void> _showWalkingOptions() async {
    final owner = ref.read(currentUserProvider)?.uid;
    final select = await showModalBottomSheet<Future<void> Function()>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Walking directions',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                'Get walking directions from your current location',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Colors.grey,
                    ),
              ),
              const SizedBox(height: 16),
              // Quick destinations
              Text(
                'Quick Destinations',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Consumer(
                builder: (context, ref, child) {
                  final zones = ref.watch(safeZoneProvider).zones;

                  if (zones.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(8.0),
                      child: Column(
                        children: [
                          const Text(
                              'No saved locations. Add Safe Zones first.'),
                          const SizedBox(height: 8),
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop<Future<void> Function()>(context,
                                  () async {
                                await this.context.push(Routes.safeZones);
                              });
                            },
                            icon: const Icon(Icons.add),
                            label: const Text('Add Safe Zone'),
                          ),
                        ],
                      ),
                    );
                  }

                  return Column(
                    children: zones
                        .take(3)
                        .map((zone) => ListTile(
                              leading: Icon(_getZoneTypeIcon(zone.type)),
                              title: Text(zone.name),
                              subtitle: Text('${zone.radius.toInt()}m radius'),
                              trailing: const Icon(Icons.directions,
                                  color: AppColors.primary),
                              onTap: () {
                                Navigator.pop<Future<void> Function()>(
                                    context,
                                    () => _requestRoute(
                                        LatLng(zone.latitude, zone.longitude),
                                        zone.name));
                              },
                            ))
                        .toList(),
                  );
                },
              ),
              const SizedBox(height: 8),
              const Divider(),
              // Custom destination search
              ListTile(
                leading: const Icon(Icons.search),
                title: const Text('Search destination'),
                subtitle: const Text('Enter an address or place'),
                trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () {
                  Navigator.pop<Future<void> Function()>(
                      context, _showDestinationSearchDialog);
                },
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted &&
        ref.read(currentUserProvider)?.uid == owner &&
        select != null) {
      await select();
    }
  }

  IconData _getZoneTypeIcon(SafeZoneType type) {
    switch (type) {
      case SafeZoneType.home:
        return Icons.home;
      case SafeZoneType.work:
        return Icons.work;
      case SafeZoneType.school:
        return Icons.school;
      case SafeZoneType.gym:
        return Icons.fitness_center;
      case SafeZoneType.custom:
        return Icons.place;
    }
  }

  Future<void> _showDestinationSearchDialog() async {
    final owner = ref.read(currentUserProvider)?.uid;
    final place = await showModalBottomSheet<PlaceDetails>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: const _DestinationSearchSheet(),
        ),
      ),
    );
    if (mounted &&
        ref.read(currentUserProvider)?.uid == owner &&
        place != null) {
      await _requestRoute(place.location, place.name);
    }
  }
}

class _WalkingLinks extends ConsumerStatefulWidget {
  const _WalkingLinks();

  @override
  ConsumerState<_WalkingLinks> createState() => _WalkingLinksState();
}

class _WalkingLinksState extends ConsumerState<_WalkingLinks> {
  final _destination = TextEditingController();
  String? _coordinates;

  @override
  void dispose() {
    _destination.dispose();
    super.dispose();
  }

  Future<void> _open(String path, Map<String, String> parameters) async {
    final uri = Uri.https('www.google.com', path, {'api': '1', ...parameters});
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
        mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open Google Maps.')),
      );
    }
  }

  Future<void> _checkIn(String destination) async {
    final owner = ref.read(currentUserProvider)?.uid;
    final timer = ref.read(checkInProvider.notifier);
    await timer.ready;
    if (!mounted || owner != ref.read(currentUserProvider)?.uid) return;
    if (!ref.read(checkInProvider).isActive) {
      final duration = await showDialog<Duration>(
        context: context,
        builder: (dialog) => SimpleDialog(
          title: const Text('When will you arrive?'),
          children: [
            for (final duration in CheckInPresets.durations)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialog, duration),
                child: Text(CheckInPresets.formatDuration(duration)),
              ),
          ],
        ),
      );
      if (!mounted ||
          duration == null ||
          owner != ref.read(currentUserProvider)?.uid) return;
      if (!ref.read(checkInProvider).isActive) {
        timer.startTimer(duration: duration, destination: destination);
      }
    }
    if (mounted) context.push(Routes.quickActions);
  }

  @override
  Widget build(BuildContext context) {
    final zones = ref.watch(safeZoneProvider).zones;
    final name = _destination.text.trim();
    final destination = _coordinates ?? name;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Walking directions'),
        actions: [
          IconButton(
            tooltip: 'Verified staffed places',
            icon: const Icon(Icons.storefront_outlined),
            onPressed: () => context.push(Routes.staffedPlaces),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _destination,
            maxLength: 200,
            decoration:
                const InputDecoration(labelText: 'Destination or address'),
            onChanged: (_) => setState(() => _coordinates = null),
          ),
          for (final zone in zones)
            ListTile(
              leading: const Icon(Icons.place_outlined),
              title: Text(zone.name),
              onTap: () => setState(() {
                _destination.text = zone.name;
                _coordinates = '${zone.latitude},${zone.longitude}';
              }),
            ),
          FilledButton(
            onPressed: destination.isEmpty
                ? null
                : () => _open('/maps/dir/', {
                      'destination': destination,
                      'travelmode': 'walking',
                    }),
            child: const Text('Open walking directions'),
          ),
          OutlinedButton(
            onPressed: destination.isEmpty
                ? null
                : () => _open('/maps/search/', {'query': destination}),
            child: const Text('Search in Google Maps'),
          ),
          TextButton(
            onPressed: name.isEmpty ? null : () => _checkIn(name),
            child: const Text('Set arrival check-in'),
          ),
        ],
      ),
    );
  }
}

class _DestinationSearchSheet extends ConsumerStatefulWidget {
  const _DestinationSearchSheet();

  @override
  ConsumerState<_DestinationSearchSheet> createState() =>
      _DestinationSearchSheetState();
}

class _DestinationSearchSheetState
    extends ConsumerState<_DestinationSearchSheet> {
  final _search = TextEditingController();
  Timer? _debounce;

  void _searchFor(String value) {
    _debounce?.cancel();
    ref.read(placesSearchProvider.notifier).clearSearch();
    final query = value.trim();
    setState(() {
      _debounce = query.isEmpty
          ? null
          : Timer(const Duration(milliseconds: 500), () {
              if (!mounted) return;
              final position = ref.read(locationProvider).position;
              unawaited(ref.read(placesSearchProvider.notifier).searchPlaces(
                  query,
                  location: position == null
                      ? null
                      : LatLng(position.latitude, position.longitude)));
            });
    });
  }

  Future<void> _select(PlacePrediction prediction) async {
    final place = await ref
        .read(placesSearchProvider.notifier)
        .getPlaceDetails(prediction.placeId);
    if (place != null && mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, place);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final result = ref.watch(placesSearchProvider);
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.45,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _search,
            autofocus: true,
            onChanged: _searchFor,
            decoration: InputDecoration(
              labelText: 'Search for a destination',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _search.clear();
                        _searchFor('');
                      },
                    ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          if (result.isSearching || result.isLoadingDetails)
            const LinearProgressIndicator(),
          if (result.errorMessage case final String message)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(message)),
          if (!result.isSearching &&
              result.errorMessage == null &&
              result.predictions.isEmpty &&
              _search.text.trim().isNotEmpty &&
              _debounce?.isActive != true)
            const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No destinations found')),
          for (final prediction in result.predictions)
            ListTile(
              leading: const Icon(Icons.location_on),
              title: Text(prediction.mainText),
              subtitle: prediction.secondaryText == null
                  ? null
                  : Text(prediction.secondaryText!),
              onTap: result.isLoadingDetails ? null : () => _select(prediction),
            ),
          if (result.predictions.isNotEmpty) const _GoogleMapsAttribution(),
        ],
      ),
    );
  }
}

class _GoogleMapsAttribution extends StatelessWidget {
  const _GoogleMapsAttribution();

  @override
  Widget build(BuildContext context) => Text('Google Maps',
      maxLines: 1,
      style: TextStyle(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white
            : const Color(0xFF1F1F1F),
        fontSize: 12,
        fontWeight: FontWeight.w400,
      ));
}
