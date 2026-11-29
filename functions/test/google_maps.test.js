const {test} = require("node:test");
const assert = require("node:assert/strict");
const {mapRequest} = require("../google_maps");

test("Places autocomplete preserves real labels and validates its optional bias", () => {
  const request = mapRequest({operation: "autocomplete", input: " Library ", location: "5,6"});
  assert.match(request.url, /places\.googleapis\.com\/v1\/places:autocomplete$/);
  assert.deepEqual(request.body.locationBias.circle.center, {latitude: 5, longitude: 6});
  assert.equal(request.body.input, "Library");
  assert.deepEqual(request.convert({suggestions: [{placePrediction: {
    placeId: "example", text: {text: "City Library, Elm Road"},
    structuredFormat: {mainText: {text: "City Library"}, secondaryText: {text: "Elm Road"}},
  }}]}).predictions[0].structured_formatting,
  {main_text: "City Library", secondary_text: "Elm Road"});
  assert.equal(request.convert({}).status, "ZERO_RESULTS");
  assert.throws(() => mapRequest({operation: "autocomplete", input: "a", location: "91,0"}),
    {code: "invalid-argument"});
});

test("Walking Routes response supplies a warning and keeps the previous client format", () => {
  const request = mapRequest({operation: "directions", origin: "1,2", destination: "3,4", mode: "walking"});
  assert.equal(request.body.travelMode, "WALK");
  assert.equal(request.convert({}).status, "ZERO_RESULTS");
  const [route] = request.convert({routes: [{
    polyline: {encodedPolyline: "??"},
    localizedValues: {distance: {text: "300 m"}, duration: {text: "4 min"}},
    legs: [{steps: [{navigationInstruction: {instructions: "Walk north"}}]}],
  }]}).routes;
  assert.equal(route.overview_polyline.points, "??");
  assert.match(route.warnings[0], /walking/);
  assert.equal(route.legs[0].distance.text, "300 m");
  assert.equal(route.legs[0].steps[0].html_instructions, "Walk north");
});
