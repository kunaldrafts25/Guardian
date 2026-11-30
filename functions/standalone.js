const {createServer} = require("node:http");
const {getAuth} = require("firebase-admin/auth");
const {getAppCheck} = require("firebase-admin/app-check");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {parseArgs} = require("node:util");

process.env.GUARDIAN_STANDALONE = "true";
const endpoints = require("./index");
const operations = new Set([
  "setHelperAvailability", "syncHelperPushRegistration", "requestNearbyHelp", "listNearbyHelp",
  "acceptNearbyHelp", "setNearbyPinSharing", "submitNearbyConcern", "closeNearbyHelp",
  "requestAccountDeletion",
]);
const pilot = new Set([
  process.env.GUARDIAN_PILOT_UIDS ?? "",
  process.env.GUARDIAN_ADDITIONAL_PILOT_UIDS ?? "",
].flatMap(value => value.split(",").map(uid => uid.trim()).filter(Boolean)));
const publicPilot = process.env.GUARDIAN_PUBLIC_PILOT === "true";
const enforceAppCheck = process.env.GUARDIAN_ENFORCE_APP_CHECK === "true";
const quotas = new Map();
const maxRequests = 60;
const minute = 60_000;

async function readBody(request) {
  let size = 0;
  const chunks = [];
  for await (const chunk of request) {
    size += chunk.length;
    if (size > 8192) return null;
    chunks.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"));
  } catch {
    return null;
  }
}

function send(response, code, payload) {
  response.writeHead(code, {"Content-Type": "application/json", "Cache-Control": "no-store"});
  response.end(JSON.stringify(payload));
}

function fail(response, code, status, message, details) {
  return send(response, code, {error: {status, message, details}});
}

async function handle(request, response) {
  const dispatchEnabled = process.env.GUARDIAN_PAUSE_DISPATCH !== "true";
  if (request.method === "GET" && request.url === "/healthz") {
    return send(response, 200, {
      service: "guardian-nearby-help",
      publicDispatch: publicPilot && dispatchEnabled,
      inviteOnlyPilot: !publicPilot && pilot.size > 0 && dispatchEnabled,
    });
  }
  const name = request.url?.match(/^\/v1\/([a-zA-Z]+)$/)?.[1];
  if (request.method !== "POST" || !operations.has(name)) {
    return fail(response, 404, "NOT_FOUND", "Unknown operation.");
  }
  const idToken = request.headers.authorization?.match(/^Bearer ([^\s]+)$/i)?.[1];
  let token;
  try {
    if (idToken) token = await getAuth().verifyIdToken(idToken, true);
  } catch {
    // Verification failures carry no identifying details in the response or logs.
  }
  if (!token || token.firebase?.sign_in_provider === "anonymous") {
    return fail(response, 401, "UNAUTHENTICATED", "Sign in again.");
  }
  const memberRequired = !["requestAccountDeletion", "closeNearbyHelp", "setHelperAvailability"].includes(name);
  if (memberRequired && !publicPilot && !pilot.has(token.uid)) {
    return fail(response, 403, "PERMISSION_DENIED", "Nearby Help is available to invited pilot accounts.",
      {reason: "nearby-invite-required"});
  }
  if (publicPilot && name === "requestNearbyHelp" && !token.email_verified && !token.phone_number) {
    return fail(response, 403, "PERMISSION_DENIED", "Verify your email or phone before requesting Nearby Help.",
      {reason: "nearby-verification-required"});
  }
  const now = Date.now();
  for (const [uid, quota] of quotas) {
    if (quota.until <= now) quotas.delete(uid);
  }
  const quota = quotas.get(token.uid) ?? {until: now + minute, count: 0};
  if (quota.count >= maxRequests || (!quotas.has(token.uid) && quotas.size >= 500)) {
    return fail(response, 429, "RESOURCE_EXHAUSTED", "Try again shortly.");
  }
  quota.count++;
  quotas.set(token.uid, quota);
  const body = await readBody(request);
  if (body == null || typeof body.data !== "object" || body.data === null || Array.isArray(body.data)) {
    return fail(response, 400, "INVALID_ARGUMENT", "Send a callable data object under 8 KB.");
  }
  if (name === "setHelperAvailability" && body.data.available !== false && !publicPilot && !pilot.has(token.uid)) {
    return fail(response, 403, "PERMISSION_DENIED", "Nearby Help is available to invited pilot accounts.",
      {reason: "nearby-invite-required"});
  }
  let app;
  if (enforceAppCheck && !["requestAccountDeletion", "closeNearbyHelp"].includes(name)) {
    try {
      app = await getAppCheck().verifyToken(request.headers["x-firebase-appcheck"]);
    } catch {
      return fail(response, 403, "PERMISSION_DENIED", "Use a supported Guardian installation.");
    }
  }
  try {
    if (name === "setHelperAvailability" && body.data.available === true && !dispatchEnabled) {
      return fail(response, 400, "FAILED_PRECONDITION", "Nearby Help dispatch is paused.",
        {reason: "nearby-dispatch-paused"});
    }
    const result = await endpoints[name].run({auth: {uid: token.uid, token}, app, data: body.data});
    return send(response, 200, {
      result: name === "listNearbyHelp" ? {...result, dispatchEnabled} : result,
    });
  } catch (error) {
    const code = error.httpErrorCode;
    if (code) return fail(response, code.status, code.canonicalName, error.message, error.details);
    console.error("Guardian operation failed", name);
    return fail(response, 500, "INTERNAL", "Guardian could not finish the request. Try again.");
  }
}

function startWorkers() {
  const db = getFirestore();
  const {matchHelper, sendNearbyPush} = endpoints.standaloneWorkers;
  const collections = ["communityAlerts", "communityHelpers", "communityInstallations",
    "communityReports", "communitySenders", "communitySafetyLimits", "accountDeletions"];
  let running = false;
  let cleanupDue = 0;

  async function batch(label, query, work) {
    try {
      for (const doc of (await query.limit(25).get()).docs) {
        try { await work(doc); } catch { console.error("Guardian worker will retry", label); }
      }
    } catch {
      console.error("Guardian worker query failed", label);
    }
  }

  return setInterval(async () => {
    if (running) return;
    running = true;
    try {
      const now = Date.now();
      if (process.env.GUARDIAN_PAUSE_DISPATCH !== "true") {
        await batch("matching", db.collection("communityHelpers").where("matchPending", "==", true), async doc => {
          if (doc.get("expiresAt").toMillis() > now) await matchHelper(doc.id, doc.data());
          await doc.ref.update({matchPending: false}, {lastUpdateTime: doc.updateTime});
        });
        if (!process.env.FIRESTORE_EMULATOR_HOST) {
          await batch("push", db.collection("communityAlerts").where("push.complete", "==", false)
            .where("push.nextAttemptAt", "<=", now), async doc => {
            if (doc.get("expiresAt").toMillis() > now) await sendNearbyPush(doc.ref);
            else await doc.ref.delete({lastUpdateTime: doc.updateTime});
          });
        }
      }
      await batch("account deletion", db.collection("accountDeletions").where("pending", "==", true),
        data => endpoints.processAccountDeletion.run({data, params: {uid: data.id}}));
      if (cleanupDue <= now) {
        cleanupDue = now + minute;
        for (const name of collections) {
          await batch("expiry", db.collection(name).where("expiresAt", "<=", Timestamp.fromMillis(now)),
            doc => doc.ref.delete({lastUpdateTime: doc.updateTime}));
        }
      }
    } finally {
      running = false;
    }
  }, 15_000);
}

if (require.main === module) {
  const {values} = parseArgs({options: {
    port: {type: "string", default: process.env.PORT || "8085"},
    host: {type: "string", default: "127.0.0.1"},
  }});
  const port = Number(values.port);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("Invalid backend port");
  if (!["127.0.0.1", "0.0.0.0"].includes(values.host)) throw new Error("Invalid backend bind address");
  const server = createServer({requestTimeout: 15_000}, (request, response) => {
    handle(request, response).catch(() => {
      if (!response.headersSent) fail(response, 500, "INTERNAL", "Guardian could not finish the request.");
    });
  });
  const timer = startWorkers();
  server.listen(port, values.host, () => console.log(`Guardian backend listening on ${values.host}:${port}`));
  for (const signal of ["SIGINT", "SIGTERM"]) {
    process.once(signal, () => {
      clearInterval(timer);
      server.close();
    });
  }
}

module.exports = {handle, startWorkers};
