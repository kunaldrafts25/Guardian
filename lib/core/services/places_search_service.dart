/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * Places Search Service - Google Places API integration
 */

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/services/maps_service.dart';

/// A place prediction from Places API autocomplete
class PlacePrediction {
  final String placeId;
  final String description;
  final String mainText;
  final String? secondaryText;

  const PlacePrediction({
    required this.placeId,
    required this.description,
    required this.mainText,
    this.secondaryText,
  });

  factory PlacePrediction.fromJson(Map<String, dynamic> json) {
    final structuredFormatting =
        json['structured_formatting'] as Map<String, dynamic>?;
    return PlacePrediction(
      placeId: json['place_id'] as String,
      description: json['description'] as String,
      mainText: structuredFormatting?['main_text'] as String? ??
          json['description'] as String,
      secondaryText: structuredFormatting?['secondary_text'] as String?,
    );
  }
}

/// Place details with coordinates
class PlaceDetails {
  final String placeId;
  final String name;
  final String address;
  final LatLng location;

  const PlaceDetails({
    required this.placeId,
    required this.name,
    required this.address,
    required this.location,
  });
}

/// Places search state
class PlacesSearchState {
  final bool isSearching;
  final List<PlacePrediction> predictions;
  final String? errorMessage;
  final PlaceDetails? selectedPlace;
  final bool isLoadingDetails;

  const PlacesSearchState({
    this.isSearching = false,
    this.predictions = const [],
    this.errorMessage,
    this.selectedPlace,
    this.isLoadingDetails = false,
  });

  PlacesSearchState copyWith({
    bool? isSearching,
    List<PlacePrediction>? predictions,
    String? errorMessage,
    PlaceDetails? selectedPlace,
    bool? isLoadingDetails,
  }) {
    return PlacesSearchState(
      isSearching: isSearching ?? this.isSearching,
      predictions: predictions ?? this.predictions,
      errorMessage: errorMessage,
      selectedPlace: selectedPlace ?? this.selectedPlace,
      isLoadingDetails: isLoadingDetails ?? this.isLoadingDetails,
    );
  }
}

/// Places search notifier
class PlacesSearchNotifier extends StateNotifier<PlacesSearchState> {
  PlacesSearchNotifier() : super(const PlacesSearchState());

  int _searchRevision = 0;

  Future<void> searchPlaces(String query, {LatLng? location}) async {
    final revision = ++_searchRevision;
    state = PlacesSearchState(isSearching: query.trim().isNotEmpty);
    if (!state.isSearching) return;
    try {
      final data = await MapsService.requestGoogleMaps('autocomplete', {
        'input': query.trim(),
        if (location != null)
          'location': '${location.latitude},${location.longitude}',
      });
      if (!mounted || revision != _searchRevision) return;
      final predictions = data['predictions'] as List? ?? [];
      state = PlacesSearchState(
        predictions:
            predictions.map((item) => PlacePrediction.fromJson(item)).toList(),
      );
    } catch (e) {
      if (mounted && revision == _searchRevision) {
        state = const PlacesSearchState(
            errorMessage: 'Place search is unavailable. Try again.');
      }
    }
  }

  Future<PlaceDetails?> getPlaceDetails(String placeId) async {
    final revision = ++_searchRevision;
    state = state.copyWith(isLoadingDetails: true, errorMessage: null);
    try {
      final data = await MapsService.requestGoogleMaps(
          'placeDetails', {'placeId': placeId});
      if (!mounted || revision != _searchRevision) return null;
      final result = data['result'];
      final location = result['geometry']['location'];
      final details = PlaceDetails(
        placeId: placeId,
        name: result['name'] ?? '',
        address: result['formatted_address'] ?? '',
        location: LatLng((location['lat'] as num).toDouble(),
            (location['lng'] as num).toDouble()),
      );
      state = state.copyWith(selectedPlace: details, isLoadingDetails: false);
      return details;
    } catch (e) {
      if (mounted && revision == _searchRevision) {
        state = state.copyWith(
            isLoadingDetails: false,
            errorMessage: 'Could not load this place.');
      }
      return null;
    }
  }

  void clearSearch() {
    ++_searchRevision;
    state = const PlacesSearchState();
  }
}

/// Places search provider
final placesSearchProvider =
    StateNotifierProvider.autoDispose<PlacesSearchNotifier, PlacesSearchState>(
        (ref) {
  final notifier = PlacesSearchNotifier();
  ref.listen(currentUserProvider.select((user) => user?.uid), (_, __) {
    notifier.clearSearch();
  });
  return notifier;
});
