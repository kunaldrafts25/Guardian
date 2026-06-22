/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * Location Picker Screen - Select any location on the map
 */

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:guardian/core/widgets/guardian_map.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/providers/location_provider.dart';
import 'package:guardian/core/services/maps_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/services/places_search_service.dart';

/// Result from the location picker
class PickedLocation {
  final double latitude;
  final double longitude;
  final String? address;

  const PickedLocation({
    required this.latitude,
    required this.longitude,
    this.address,
  });
}

/// Location picker screen for selecting a location on the map
class LocationPickerScreen extends ConsumerStatefulWidget {
  final LatLng? initialLocation;
  final String title;

  const LocationPickerScreen({
    super.key,
    this.initialLocation,
    this.title = 'Select Location',
  });

  @override
  ConsumerState<LocationPickerScreen> createState() =>
      _LocationPickerScreenState();
}

class _LocationPickerScreenState extends ConsumerState<LocationPickerScreen> {
  final Completer<GoogleMapController> _mapController = Completer();
  final TextEditingController _searchController = TextEditingController();
  LatLng? _selectedLocation;
  String? _address;
  bool _isLoadingAddress = false;
  int _selectionRevision = 0;
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _selectedLocation = widget.initialLocation;
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (GuardianBackend.directDownload) {
      final selected = _selectedLocation;
      return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (selected != null)
              Text(
                  '${selected.latitude.toStringAsFixed(5)}, ${selected.longitude.toStringAsFixed(5)}'),
            OutlinedButton(
              onPressed: _pickCurrentLocation,
              child: const Text('Use current location'),
            ),
            FilledButton(
              onPressed: selected == null ? null : _confirmLocation,
              child: const Text('Confirm location'),
            ),
          ],
        ),
      );
    }
    final locationState = ref.watch(locationProvider);
    final search = ref.watch(placesSearchProvider);

    // Default to current location or a fallback
    final initialPosition = widget.initialLocation ??
        (locationState.hasLocation
            ? LatLng(locationState.position!.latitude,
                locationState.position!.longitude)
            : const LatLng(0, 0));

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (_selectedLocation != null)
            TextButton(
              onPressed: _confirmLocation,
              child: const Text('CONFIRM',
                  style: TextStyle(fontWeight: FontWeight.bold)),
            ),
        ],
      ),
      body: Column(
        children: [
          // Search bar
          Container(
            padding: const EdgeInsets.all(12),
            color: Theme.of(context).scaffoldBackgroundColor,
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search for a place or address',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchController.clear();
                          _onSearchChanged('');
                        },
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                filled: true,
                fillColor: Theme.of(context).colorScheme.surface,
              ),
              onChanged: _onSearchChanged,
            ),
          ),

          // Search results or map
          Expanded(
            child: Stack(
              children: [
                // Map
                GuardianMap(
                  map: GoogleMap(
                    initialCameraPosition: CameraPosition(
                      target: initialPosition,
                      zoom: widget.initialLocation != null ||
                              locationState.hasLocation
                          ? 15
                          : 2,
                    ),
                    myLocationButtonEnabled: false,
                    zoomControlsEnabled: true,
                    onMapCreated: (controller) {
                      if (!_mapController.isCompleted) {
                        _mapController.complete(controller);
                      }
                    },
                    onTap: _onMapTapped,
                    markers: _selectedLocation != null
                        ? {
                            Marker(
                              markerId: const MarkerId('selected'),
                              position: _selectedLocation!,
                              icon: BitmapDescriptor.defaultMarkerWithHue(
                                  BitmapDescriptor.hueRose),
                            ),
                          }
                        : {},
                  ),
                ),

                // Search results overlay
                if (search.isSearching ||
                    search.isLoadingDetails ||
                    search.predictions.isNotEmpty ||
                    search.errorMessage != null ||
                    _searchController.text.trim().isNotEmpty)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: Container(
                      constraints: const BoxConstraints(maxHeight: 250),
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: [
                          BoxShadow(color: Colors.black26, blurRadius: 4)
                        ],
                      ),
                      child: search.isSearching ||
                              search.isLoadingDetails ||
                              (_searchDebounce?.isActive ?? false)
                          ? const Center(
                              child: Padding(
                                padding: EdgeInsets.all(16),
                                child: CircularProgressIndicator(),
                              ),
                            )
                          : search.predictions.isEmpty ||
                                  search.errorMessage != null
                              ? Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(search.errorMessage ??
                                      'No places found. You can still choose a pin.'),
                                )
                              : ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: search.predictions.length,
                                  itemBuilder: (context, index) {
                                    final place = search.predictions[index];
                                    return ListTile(
                                      leading: const Icon(Icons.location_on),
                                      title: Text(place.mainText),
                                      subtitle: Text(place.secondaryText ??
                                          place.description),
                                      onTap: () => _selectSearchResult(place),
                                    );
                                  },
                                ),
                    ),
                  ),

                // Center marker hint
                if (_selectedLocation == null && _searchController.text.isEmpty)
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.touch_app,
                            size: 48,
                            color: AppColors.primary.withValues(alpha: 0.7)),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surface,
                            borderRadius: BorderRadius.circular(8),
                            boxShadow: const [
                              BoxShadow(color: Colors.black26, blurRadius: 4)
                            ],
                          ),
                          child: const Text('Search or tap on the map'),
                        ),
                      ],
                    ),
                  ),

                // Current location button
                Positioned(
                  right: 16,
                  bottom: _selectedLocation != null ? 180 : 16,
                  child: FloatingActionButton.small(
                    heroTag: 'current_location',
                    tooltip: 'Use my location',
                    onPressed:
                        locationState.isLoading ? null : _pickCurrentLocation,
                    child: const Icon(Icons.my_location),
                  ),
                ),

                // Bottom info card
                if (_selectedLocation != null)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 16,
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.location_on,
                                    color: AppColors.primary),
                                const SizedBox(width: 8),
                                const Text(
                                  'Selected Location',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            if (_isLoadingAddress)
                              const Row(
                                children: [
                                  SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2)),
                                  SizedBox(width: 8),
                                  Text('Getting address...'),
                                ],
                              )
                            else if (_address != null)
                              Text(_address!,
                                  style: TextStyle(color: Colors.grey[600]))
                            else
                              Text(
                                '${_selectedLocation!.latitude.toStringAsFixed(6)}, ${_selectedLocation!.longitude.toStringAsFixed(6)}',
                                style: TextStyle(
                                    color: Colors.grey[600],
                                    fontFamily: 'monospace'),
                              ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: _confirmLocation,
                                icon: const Icon(Icons.check),
                                label: const Text('Use This Location'),
                              ),
                            ),
                          ],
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

  void _onSearchChanged(String query) {
    _searchDebounce?.cancel();
    ++_selectionRevision;
    final search = ref.read(placesSearchProvider.notifier);
    search.clearSearch();
    if (query.trim().isEmpty) {
      setState(() => _isLoadingAddress = false);
      return;
    }
    final revision = _selectionRevision;
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted && revision == _selectionRevision) {
        unawaited(search.searchPlaces(query, location: _selectedLocation));
      }
    });
    setState(() => _isLoadingAddress = false);
  }

  Future<void> _selectSearchResult(PlacePrediction place) async {
    final revision = ++_selectionRevision;
    final details = await ref
        .read(placesSearchProvider.notifier)
        .getPlaceDetails(place.placeId);
    if (!mounted || revision != _selectionRevision || details == null) return;
    _selectPin(details.location, address: details.address, moveCamera: true);
  }

  void _onMapTapped(LatLng position) => _selectPin(position);

  void _selectPin(LatLng position, {String? address, bool moveCamera = false}) {
    final revision = ++_selectionRevision;
    _searchDebounce?.cancel();
    _searchController.clear();
    ref.read(placesSearchProvider.notifier).clearSearch();
    setState(() {
      _selectedLocation = position;
      _address = address;
      _isLoadingAddress = address == null;
    });
    if (moveCamera && _mapController.isCompleted) {
      unawaited(_mapController.future.then<void>((controller) async {
        if (!mounted || revision != _selectionRevision) return;
        await controller
            .animateCamera(CameraUpdate.newLatLngZoom(position, 16));
      }).catchError((Object _) {}));
    }
    if (address == null) unawaited(_lookUpAddress(position, revision));
  }

  Future<void> _lookUpAddress(LatLng position, int revision) async {
    final address = await MapsService.getAddressFromCoordinates(position);
    if (mounted && revision == _selectionRevision) {
      setState(() {
        _address = address;
        _isLoadingAddress = false;
      });
    }
  }

  Future<void> _pickCurrentLocation() async {
    final revision = ++_selectionRevision;
    _searchDebounce?.cancel();
    _searchController.clear();
    ref.read(placesSearchProvider.notifier).clearSearch();
    setState(() => _isLoadingAddress = false);
    final fix = await ref.read(locationProvider.notifier).refreshLocation();
    if (!mounted || revision != _selectionRevision) return;
    if (fix == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not get your location.')),
      );
      return;
    }
    final position = LatLng(fix.latitude, fix.longitude);
    if (GuardianBackend.directDownload) {
      setState(() {
        _selectedLocation = position;
        _address = null;
      });
    } else {
      _selectPin(position, moveCamera: true);
    }
  }

  void _confirmLocation() {
    if (_selectedLocation != null) {
      Navigator.pop(
        context,
        PickedLocation(
          latitude: _selectedLocation!.latitude,
          longitude: _selectedLocation!.longitude,
          address: _address,
        ),
      );
    }
  }
}
