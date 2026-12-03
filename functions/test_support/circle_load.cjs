const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");
const {createServer} = require("node:http");
const {once} = require("node:events");
const {spawn} = require("node:child_process");
const {join} = require("node:path");
const {tmpdir} = require("node:os");
const {mkdtemp, rm, rmdir, writeFile} = require("node:fs/promises");

assert.equal(process.env.GCLOUD_PROJECT, "demo-guardian");
assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, "127.0.0.1:9099");
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, "127.0.0.1:8080");
const [k6] = process.argv.slice(2);
assert.ok(k6, "Pass the local k6 executable as the first argument.");
process.env.GUARDIAN_ENABLE_STAFFED_PILOT = "false";
const {handle, startWorkers} = require("../standalone");
const {getAuth} = require("firebase-admin/auth");

async function syntheticAccount() {
  const email = `load-${randomUUID()}@example.test`;
  const password = randomUUID();
  const {uid} = await getAuth().createUser({email, password, emailVerified: true});
  const signIn = await fetch("http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo", {
    method: "POST", headers: {"content-type": "application/json"},
    body: JSON.stringify({email, password, returnSecureToken: true}),
  });
  assert.equal(signIn.status, 200);
  const {idToken} = await signIn.json();
  return {uid, email, idToken};
}

async function main() {
  const server = createServer(handle);
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const origin = `http://127.0.0.1:${server.address().port}`;
  const worker = startWorkers();
  let fixtureDirectory;
  let fixtureFile;
  async function circle(account, data, expectedStatus = 200) {
    const response = await fetch(`${origin}/v1/circle`, {
      method: "POST",
      headers: {authorization: `Bearer ${account.idToken}`, "content-type": "application/json"},
      body: JSON.stringify({data: {...data, expectedOwner: account.uid}}),
    });
    assert.equal(response.status, expectedStatus, `Unexpected status for Circle ${data.action}`);
    return (await response.json()).result;
  }
  try {
    const health = await (await fetch(`${origin}/healthz`)).json();
    assert.equal(health.circleProtocol, 1);
    assert.equal(health.publicDispatch, false);
    assert.equal(health.inviteOnlyPilot, false);
    const pool = [];
    for (let index = 0; index < 24; index++) {
      const [owner, friend, outsider] = await Promise.all(Array.from({length: 3}, syntheticAccount));
      const pair = randomUUID();
      const id = randomUUID();
      await circle(owner, {action: "invite", id: pair, email: friend.email, label: "Synthetic load contact"});
      await circle(friend, {action: "allow", id: pair});
      await circle(owner, {action: "create", id, primary: pair, kind: "stay", quiet: "text", minutes: 5,
        privateFix: {latitude: 0, longitude: 0, accuracy: 10, time: Date.now()}});
      pool.push({owner, friend, outsider, id});
    }
    fixtureDirectory = await mkdtemp(join(tmpdir(), "guardian-circle-load-"));
    fixtureFile = join(fixtureDirectory, "fixtures.json");
    await writeFile(fixtureFile, JSON.stringify(pool), {mode: 0o600});
    const test = spawn(k6, ["run", join(__dirname, "circle_load.js")], {
      stdio: "inherit",
      env: {...process.env, GUARDIAN_LOAD_ORIGIN: origin, GUARDIAN_LOAD_FIXTURE_FILE: fixtureFile},
    });
    const [code] = await once(test, "exit");
    assert.equal(code, 0, "k6 reported a failed load or correctness threshold");
    await Promise.all(pool.map(async ({owner, friend, id}) => {
      await circle(friend, {action: "safe", id}, 404);
      await circle(owner, {action: "safe", id});
      const received = (await circle(friend, {action: "list"})).received.find(request => request.id === id);
      assert.equal(received?.state, "safe");
      assert.equal(received?.privateFix, undefined);
    }));
    const limited = await syntheticAccount();
    for (let call = 0; call < 60; call++) await circle(limited, {action: "list"});
    await circle(limited, {action: "list"}, 429);
    await circle(pool[0].owner, {action: "list"});
    console.log("PASS after load: requester-only closure, exact-fix removal, and per-account throttling without affecting another user.");
  } finally {
    clearInterval(worker);
    server.close();
    if (fixtureFile) await rm(fixtureFile, {force: true});
    if (fixtureDirectory) await rmdir(fixtureDirectory);
  }
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
