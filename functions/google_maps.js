const {HttpsError} = require("firebase-functions/v2/https");

function coordinates(value) {
  const parts = typeof value === "string" && value.length <= 80 ? value.split(",") : [];
  const [latitude, longitude] = parts.map(Number);
  if (parts.length !== 2 || parts.some(part => !part.trim()) ||
      !Number.isFinite(latitude) || !Number.isFinite(longitude) ||
      Math.abs(latitude) > 90 || Math.abs(longitude) > 180) {
    throw new HttpsError("invalid-argument", "Invalid map coordinates.");
  }
  return {latitude, longitude};
}

// Keep the callable response stable for previously released clients.
function mapRequest(data) {
  switch (data.operation) {
    case "autocomplete": {
      if (typeof data.input !== "string" || !data.input.trim() || data.input.length > 200) {
        throw new HttpsError("invalid-argument", "Enter a place to search for.");
      }
      const body = {input: data.input.trim()};
      if (data.location != null) {
        body.locationBias = {circle: {center: coordinates(data.location), radius: 50000}};
      }
      return {
        url: "https://places.googleapis.com/v1/places:autocomplete",
        mask: "suggestions.placePrediction.placeId,suggestions.placePrediction.text,suggestions.placePrediction.structuredFormat",
        body,
        convert: result => {
          const predictions = (result.suggestions ?? [])
            .map(item => item.placePrediction)
            .filter(place => place?.placeId && place.text?.text)
            .map(place => ({
              place_id: place.placeId,
              description: place.text.text,
              structured_formatting: {
                main_text: place.structuredFormat?.mainText?.text ?? place.text.text,
                secondary_text: place.structuredFormat?.secondaryText?.text,
              },
            }));
          return {status: predictions.length ? "OK" : "ZERO_RESULTS", predictions};
        },
      };
    }
    case "placeDetails": {
      if (typeof data.placeId !== "string" || !/^[A-Za-z0-9_-]{1,240}$/.test(data.placeId)) {
        throw new HttpsError("invalid-argument", "Invalid place.");
      }
      return {
        url: `https://places.googleapis.com/v1/places/${data.placeId}`,
        mask: "displayName,formattedAddress,location",
        convert: place => ({
          status: "OK",
          result: {
            name: place.displayName?.text ?? "",
            formatted_address: place.formattedAddress ?? "",
            geometry: {location: {lat: place.location.latitude, lng: place.location.longitude}},
          },
        }),
      };
    }
    case "directions": {
      const walking = data.mode === "walking";
      const origin = coordinates(data.origin);
      const destination = coordinates(data.destination);
      const waypoint = latLng => ({location: {latLng}});
      return {
        url: "https://routes.googleapis.com/directions/v2:computeRoutes",
        mask: "routes.polyline.encodedPolyline,routes.localizedValues,routes.legs.steps.navigationInstruction.instructions",
        body: {origin: waypoint(origin), destination: waypoint(destination), travelMode: walking ? "WALK" : "DRIVE"},
        convert: result => {
          const route = result.routes?.[0];
          if (!route?.polyline?.encodedPolyline) return {status: "ZERO_RESULTS", routes: []};
          return {status: "OK", routes: [{
            overview_polyline: {points: route.polyline.encodedPolyline},
            warnings: walking ? [
              "Google walking directions may omit sidewalks or pedestrian paths. Follow signs and local conditions.",
            ] : [],
            legs: [{
              distance: {text: route.localizedValues?.distance?.text ?? ""},
              duration: {text: route.localizedValues?.duration?.text ?? ""},
              start_address: data.origin,
              end_address: data.destination,
              steps: (route.legs ?? []).flatMap(leg => (leg.steps ?? [])
                .map(step => step.navigationInstruction?.instructions)
                .filter(Boolean)
                .map(instructions => ({html_instructions: instructions}))),
            }],
          }]};
        },
      };
    }
    case "geocode": {
      const {latitude, longitude} = coordinates(data.location);
      const params = new URLSearchParams({latlng: `${latitude},${longitude}`});
      return {
        url: `https://maps.googleapis.com/maps/api/geocode/json?${params}`,
        convert: result => {
          if (!["OK", "ZERO_RESULTS"].includes(result.status)) throw new Error("Geocoding failed");
          return result;
        },
      };
    }
    default:
      throw new HttpsError("invalid-argument", "Unknown Maps operation.");
  }
}

async function fetchMapData(request, key) {
  try {
    const url = new URL(request.url);
    const headers = {"Content-Type": "application/json"};
    if (request.mask) {
      headers["X-Goog-Api-Key"] = key;
      headers["X-Goog-FieldMask"] = request.mask;
    } else {
      url.searchParams.set("key", key);
    }
    const response = await fetch(url, {
      headers,
      ...(request.body ? {method: "POST", body: JSON.stringify(request.body)} : {}),
      signal: AbortSignal.timeout(8000),
    });
    if (!response.ok) throw new Error("Maps request failed");
    return request.convert(await response.json());
  } catch {
    throw new HttpsError("unavailable", "Google Maps is temporarily unavailable.");
  }
}

module.exports = {mapRequest, fetchMapData};
