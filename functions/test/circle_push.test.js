const assert = require("node:assert/strict");
const test = require("node:test");
const {circleNotification} = require("../circle");

const now = 1_700_000_000_000;
const target = {token: "test-token", recipient: "test-recipient", expiresAt: now + 87_500};

test("Circle SOS uses high priority with a private notification and no incident data", () => {
  const message = circleNotification({
    ...target, kind: "sos", senderName: "Private name", privateFix: {latitude: 10, longitude: 20},
  }, now);
  assert.deepEqual(message.notification, {title: "Guardian", body: "Open Guardian for a private update."});
  assert.deepEqual(message.data, {type: "circle", owner: "test-recipient"});
  assert.equal(message.android.priority, "high");
  assert.equal(message.android.notification.visibility, "private");
  assert.notEqual(message.android.notification.tag,
    circleNotification({...target, kind: "practice"}, now).android.notification.tag);
});

test("Circle push expires with the alert and keeps the previous five-minute maximum", () => {
  const message = circleNotification({...target, kind: "practice"}, now);
  assert.equal(message.android.priority, undefined);
  assert.equal(message.android.ttl, 87_500);
  assert.equal(message.apns.headers["apns-expiration"], String(Math.floor(target.expiresAt / 1000)));
  assert.equal(message.webpush.headers.TTL, "87");
  assert.equal(circleNotification({...target, expiresAt: now + 9_000_000}, now).android.ttl, 300_000);
  assert.equal(circleNotification(target, target.expiresAt), null);
});

test("compatible Android SOS uses its own data queue without exposing incident details", () => {
  const prepared = { ...target, androidSosDataV1: true };
  const urgent = circleNotification({...prepared, kind: "sos",
    privateFix: {latitude: 10, longitude: 20}, senderName: "Private name"}, now);
  assert.deepEqual(urgent, {
    token: "test-token",
    data: {type: "circle", owner: "test-recipient", delivery: "android_sos_v1",
      expiresAt: String(target.expiresAt)},
    android: {priority: "high", ttl: 87_500, collapseKey: "guardian_circle_sos"},
  });
  const routine = circleNotification({...prepared, kind: "practice"}, now);
  assert.ok(routine.notification);
  assert.equal(routine.android.collapseKey, undefined);
  const long = circleNotification({...prepared, kind: "sos", expiresAt: now + 600_000}, now);
  assert.equal(long.data.expiresAt, String(now + 300_000));
  assert.equal(circleNotification({...prepared, kind: "sos", expiresAt: now}, now), null);
});
