const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {before, test} = require("node:test");
const {initializeApp} = require("firebase-admin/app");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {getStorage} = require("firebase-admin/storage");
const {loadFirestoreRules} = require("../test_support/firestore_rules");

const project = "demo-guardian";
const auth = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signUp?key=demo";
const firestore = `http://127.0.0.1:8080/v1/projects/${project}/databases`;

before(loadFirestoreRules);

async function account(anonymous = false) {
  const data = anonymous ? {} : {
    email: `${randomUUID()}@example.com`,
    password: "guardian-emulator-only",
  };
  const response = await fetch(auth, {
    method: "POST",
    headers: {"Content-Type": "application/json"},
    body: JSON.stringify({...data, returnSecureToken: true}),
  });
  assert.equal(response.status, 200);
  return response.json();
}

async function request(method, path, account, data, expected, database = "(default)") {
  const response = await fetch(`${firestore}/${database}/documents${path}`, {
    method,
    headers: {
      ...(account && {Authorization: `Bearer ${account.idToken}`}),
      ...(data && {"Content-Type": "application/json"}),
    },
    ...(data && {body: JSON.stringify(data)}),
  });
  const body = await response.json();
  assert.equal(response.status, expected, `${method} ${path}: ${JSON.stringify(body)}`);
  return body;
}

const fields = values => ({fields: Object.fromEntries(
  Object.entries(values).map(([key, value]) => [key, {stringValue: value}]),
)});

const query = (collection, owner) => ({
  structuredQuery: {
    from: [{collectionId: collection}],
    ...(owner && {where: {fieldFilter: {
      field: {fieldPath: "userId"}, op: "EQUAL", value: {stringValue: owner},
    }}}),
  },
});

test("Default Firestore keeps accounts, contacts and SOS history private", async () => {
  const [owner, other, guest] = await Promise.all([account(), account(), account(true)]);
  const profile = `/users/${owner.localId}`;
  await request("PATCH", profile, owner, fields({displayName: "Guardian"}), 200);
  await request("GET", profile, owner, null, 200);
  await request("GET", "/users", owner, null, 403);
  await request("GET", profile, other, null, 403);
  await request("GET", profile, null, null, 403);
  await request("PATCH", `/users/${guest.localId}`, guest, fields({displayName: "Guest"}), 403);
  await request("PATCH", profile, other, fields({displayName: "Other"}), 403);

  const contact = profile + "/emergency_contacts/contact";
  await request("PATCH", contact, owner, fields({name: "Contact"}), 200);
  await request("GET", contact, owner, null, 200);
  await request("GET", contact, other, null, 403);

  const collection = "sos_alerts";
  const alert = `/${collection}/${randomUUID()}`;
  await request("PATCH", alert, other, fields({userId: owner.localId}), 403);
  await request("PATCH", alert, owner, {
    fields: {...fields({userId: owner.localId, status: "active"}).fields,
      startedAt: {timestampValue: new Date().toISOString()}},
  }, 200);
  await request("GET", alert, other, null, 403);
  await request("DELETE", alert, other, null, 403);
  await request("PATCH", alert + "?updateMask.fieldPaths=userId",
    owner, fields({userId: other.localId}), 403);
  await request("PATCH", alert + "?updateMask.fieldPaths=status",
    owner, fields({status: "resolved"}), 200);
  await request("POST", ":runQuery", owner, query(collection), 403);
  await request("POST", ":runQuery", other, query(collection, owner.localId), 403);
  const history = query(collection, owner.localId);
  history.structuredQuery.orderBy = [{field: {fieldPath: "startedAt"}, direction: "DESCENDING"}];
  history.structuredQuery.limit = 10;
  const results = await request("POST", ":runQuery", owner, history, 200);
  assert.equal(results[0].document.fields.status.stringValue, "resolved");

  const circle = "/guardian_circles/" + randomUUID();
  await request("PATCH", circle, owner, fields({ownerId: owner.localId}), 200);
  await request("GET", circle, other, null, 403);
  await request("GET", circle, owner, null, 200);
});

test("Community collections require privileged backend access", async () => {
  const member = await account();
  const path = `/communityHelpers/${member.localId}`;
  await request("PATCH", path, member, fields({owner: member.localId}), 403, "community");
  await request("GET", path, member, null, 403, "community");
  const installation = `/communityInstallations/${randomUUID()}`;
  await request("PATCH", installation, member, fields({owner: member.localId}), 403, "community");
  await request("GET", installation, member, null, 403, "community");
});

test("Only the backend can queue deletion, and the marker blocks stale account writes", async () => {
  const user = await account();
  const uid = user.localId;
  const path = `/accountDeletions/${uid}`;
  const profile = `/users/${uid}`;
  await request("PATCH", profile, user, fields({displayName: "Before"}), 200);
  await request("PATCH", path, user, fields({uid}), 403);
  const app = initializeApp({projectId: project});
  const db = getFirestore(app);
  const bucket = getStorage(app).bucket(`${project}.appspot.com`);
  const object = `profile_pictures/${uid}.jpg`;
  await bucket.file(object).save("deletion rules fixture", {resumable: false});
  const photo = () => fetch(
    `http://127.0.0.1:9199/v0/b/${bucket.name}/o/${encodeURIComponent(object)}`,
    {headers: {Authorization: `Firebase ${user.idToken}`}},
  );
  assert.equal((await photo()).status, 200);
  // A completed marker prevents the worker from running in this rules-only test.
  await db.doc(path.slice(1)).set({completedAt: Timestamp.now()});
  await request("GET", path, user, null, 403);
  await request("DELETE", path, user, null, 403);
  await request("PATCH", profile, user, fields({displayName: "Stale"}), 403);
  await request("GET", profile, user, null, 403);
  await request("PATCH", `/sos_alerts/${randomUUID()}`, user, fields({userId: uid}), 403);
  assert.equal((await photo()).status, 403);
});
