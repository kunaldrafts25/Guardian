const {createHash} = require("node:crypto");
const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {getMessaging} = require("firebase-admin/messaging");
const {HttpsError} = require("firebase-functions/v2/https");
const {requireOpenAccount} = require("./account_deletion");
const {blockRef} = require("./nearby_safety");
const {freshSosCreate, recoverableSosClosure, terminal, terminalRecord} = require("./circle_intent");

const minute = 60_000;
const day = 1440 * minute;
const kinds = new Set(["sos", "stay", "practice", "trip"]);
const quietOptions = new Set(["any", "text", "noCall", "noReply"]);
const replies = new Set(["acknowledged", "unavailable", "contactedHelp"]);
const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const hash = value => createHash("sha256").update(value).digest("hex");
const emailKey = value => hash(value.trim().toLowerCase());
const invalid = () => new HttpsError("invalid-argument", "Check the details and try again.");
const unavailable = () => new HttpsError("not-found", "This request is unavailable.");
const live = (data, now) => data && data.expiresAt.toMillis() > now;
const isId = value => typeof value === "string" && uuid.test(value);
const contactLabel = token => String(token.name || token.email || "Circle member").slice(0, 120);

function validFix(fix, now) {
  return fix && Number.isFinite(fix.latitude) && Math.abs(fix.latitude) <= 90 &&
    Number.isFinite(fix.longitude) && Math.abs(fix.longitude) <= 180 &&
    Number.isFinite(fix.accuracy) && fix.accuracy > 0 && fix.accuracy <= 200 &&
    Number.isSafeInteger(fix.time) && fix.time <= now + 10000 && fix.time >= now - 120000;
}

const fixFields = ({latitude, longitude, accuracy, time}) => ({latitude, longitude, accuracy, time});

function view(id, data, now, owner) {
  const state = data.state !== "open" ? data.state
    : !live(data, now) ? "expired" : data.dueAt > now ? "scheduled" : "open";
  return {
    id, state, kind: data.kind, quiet: data.quiet, dueAt: data.dueAt,
    expiresAt: data.expiresAt.toMillis(), reply: data.reply ?? null,
    ...(owner && terminal(state) && {terminal: true, closureRecorded: true}),
    ...(owner && {sentToBackup: data.activeRole === "backup"}),
    ...(data.senderName && {senderName: data.senderName}),
    ...(!owner && state === "open" && data.activeRole === "primary" &&
      data.privateFix && {privateFix: data.privateFix}),
  };
}

async function allowedPair(db, tx, owner, id, now) {
  if (!isId(id)) throw invalid();
  const pair = (await tx.get(db.collection("circlePairs").doc(id))).data();
  if (!live(pair, now) || pair.owner !== owner || !pair.recipient || pair.revoked ||
      (await tx.get(blockRef(db, owner, pair.recipient))).exists) throw unavailable();
  await requireOpenAccount(db, pair.recipient, tx);
  return pair;
}

const createsInFlight = new Map();

function circle(context) {
  const {auth, data} = context;
  if (data.action !== "create" || data.expectedOwner !== auth.uid || !isId(data.id)) {
    return runCircle(context);
  }
  const key = `${auth.uid}/${data.id}`;
  const existing = createsInFlight.get(key);
  if (existing) return existing.catch(() => circle(context));
  const work = runCircle(context).finally(() => createsInFlight.delete(key));
  createsInFlight.set(key, work);
  return work;
}

async function runCircle({auth, data}) {
  const db = getFirestore();
  const uid = auth.uid;
  const {token} = auth;
  const now = Date.now();
  if (data.expectedOwner !== uid) throw unavailable();
  const pairs = db.collection("circlePairs");
  const requests = db.collection("circleRequests");
  await requireOpenAccount(db, uid);

  if (["register", "refreshRegistration"].includes(data.action)) {
    const push = data.token;
    if (push !== null && (typeof push !== "string" || push.length < 20 || push.length > 4096 ||
        !/^[A-Za-z0-9_:\-]+$/.test(push))) throw invalid();
    const ref = db.collection("circlePush").doc(uid);
    await db.runTransaction(async tx => {
      await requireOpenAccount(db, uid, tx);
      if (data.action === "refreshRegistration" && !(await tx.get(ref)).exists) return;
      if (push) tx.set(ref, {
        token: push,
        androidSosDataV1: data.androidSosDataV1 === true,
        expiresAt: Timestamp.fromMillis(now + 30 * day),
      });
      else tx.delete(ref);
    });
    return {};
  }

  if (data.action === "list") {
    const [out, incoming, own, inbox] = await Promise.all([
      pairs.where("owner", "==", uid).limit(30).get(),
      token.email_verified && token.email
        ? pairs.where("emailKey", "==", emailKey(token.email)).limit(30).get()
        : Promise.resolve({docs: []}),
      requests.where("owner", "==", uid).orderBy("expiresAt", "desc").limit(20).get(),
      requests.where("audience", "array-contains", uid).orderBy("expiresAt", "desc").limit(20).get(),
    ]);
    const publicPair = doc => {
      const p = doc.data();
      return {id: doc.id, name: p.owner === uid ? p.label : p.senderName, accepted: !!p.recipient};
    };
    const activePairs = docs => docs.filter(doc => live(doc.data(), now) && !doc.get("revoked"));
    const received = await Promise.all(inbox.docs.map(async doc => {
      const request = doc.data();
      const pair = (await pairs.doc(request[request.activeRole]).get()).data();
      if (!live(request, now) || request.dueAt > now || !live(pair, now) ||
          pair.revoked || pair.recipient !== uid ||
          (await blockRef(db, uid, request.owner).get()).exists ||
          (await db.collection("accountDeletions").doc(request.owner).get()).exists) return null;
      return view(doc.id, request, now, false);
    }));
    return {
      contacts: activePairs(out.docs).map(publicPair),
      invitations: activePairs(incoming.docs).map(publicPair),
      sent: own.docs.map(doc => view(doc.id, doc.data(), now, true)),
      received: received.filter(Boolean),
    };
  }

  const id = data.id;
  if (!isId(id)) throw invalid();
  if (["invite", "allow", "revoke"].includes(data.action)) {
    await db.runTransaction(async tx => {
      await requireOpenAccount(db, uid, tx);
      const ref = pairs.doc(id);
      const pair = (await tx.get(ref)).data();
      if (data.action === "invite") {
        if (!token.email_verified || typeof token.email !== "string") {
          throw new HttpsError("failed-precondition", "Verify your email first.");
        }
        const email = typeof data.email === "string" ? data.email.trim() : "";
        const label = typeof data.label === "string" ? data.label.trim() : "";
        if (!label || label.length > 80 || email.length > 254 ||
            !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) ||
            emailKey(email) === emailKey(token.email)) throw invalid();
        if (pair?.owner === uid) return;
        if (pair) throw unavailable();
        const existing = await tx.get(pairs.where("owner", "==", uid).limit(30));
        const active = existing.docs.filter(doc => live(doc.data(), now) && !doc.get("revoked"));
        if (active.some(doc => doc.get("emailKey") === emailKey(email)) || active.length >= 5) {
          throw new HttpsError("failed-precondition", "Remove a contact or pending invitation first.");
        }
        tx.create(ref, {owner: uid, emailKey: emailKey(email), label,
          senderName: contactLabel(token), expiresAt: Timestamp.fromMillis(now + 7 * day)});
        return;
      }
      const invited = token.email_verified && token.email &&
        pair?.emailKey === emailKey(token.email);
      if (!live(pair, now) || (pair.owner !== uid && !invited && pair.recipient !== uid)) {
        throw unavailable();
      }
      if (data.action === "revoke") {
        tx.update(ref, {revoked: true, expiresAt: Timestamp.fromMillis(now)});
      } else {
        if (!invited || pair.revoked || (pair.recipient && pair.recipient !== uid) ||
            (await tx.get(blockRef(db, uid, pair.owner))).exists) throw unavailable();
        await requireOpenAccount(db, pair.owner, tx);
        tx.update(ref, {recipient: uid, expiresAt: Timestamp.fromMillis(now + 365 * day)});
      }
    });
    return {};
  }

  const ref = requests.doc(id);
  return db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const saved = (await tx.get(ref)).data();
    if (data.action === "create") {
      if (saved?.owner === uid) return view(id, saved, now, true);
      if (saved || !kinds.has(data.kind) || !quietOptions.has(data.quiet)) throw invalid();
      if (data.kind === "sos" && !freshSosCreate(data, now)) {
        throw new HttpsError("failed-precondition", "SOS intent is missing or too old; use a current SOS.");
      }
      const guest = data.guest;
      if (guest != null && (!isId(guest) || data.kind !== "stay" || data.primary || data.backup)) throw invalid();
      const fix = data.privateFix;
      if (fix != null && (guest || !["stay", "sos"].includes(data.kind) || !validFix(fix, now))) throw invalid();
      const primary = guest ? null : await allowedPair(db, tx, uid, data.primary, now);
      const backup = data.backup ? await allowedPair(db, tx, uid, data.backup, now) : null;
      if (backup && (data.kind !== "stay" || backup.recipient === primary.recipient)) throw invalid();
      const delay = data.minutes;
      if (!Number.isInteger(delay) || delay < 5 || delay > 180) throw invalid();
      const dueAt = data.kind === "trip" ? now + delay * minute : now;
      const expiresAt = Timestamp.fromMillis(dueAt + (data.kind === "stay" ? delay : 30) * minute);
      const limit = db.collection("circleLimits").doc(uid);
      const bucket = (await tx.get(limit)).data();
      const count = live(bucket, now) ? bucket.count : 0;
      if (count >= 12) {
        throw new HttpsError("resource-exhausted", "Circle is temporarily limited. Use a text draft or the emergency dialer.");
      }
      tx.set(limit, {
        count: count + 1, expiresAt: count ? bucket.expiresAt : Timestamp.fromMillis(now + 60 * minute),
      });
      const request = {
        owner: uid, kind: data.kind, quiet: data.quiet, state: "open", dueAt, expiresAt,
        ...(data.kind === "sos" && {startedAt: Math.min(data.startedAt, now)}),
        ...(primary && {primary: data.primary, senderName: contactLabel(token),
          nextPushAt: dueAt, activeRole: "primary", audience: [primary.recipient]}),
        ...(backup && {backup: data.backup, backupAt: now + 2 * minute}),
        ...(guest && {guestHash: hash(guest)}),
        ...(fix && {privateFix: fixFields(fix)}),
      };
      tx.create(ref, request);
      return view(id, request, now, true);
    }
    // A recovered client can close the original intent even if the create ACK was lost
    // or create never arrived. The same transaction/document fences late creates.
    if (["safe", "cancel"].includes(data.action) && saved?.owner === uid && terminal(saved.state)) {
      return view(id, saved, now, true);
    }
    if (!saved && recoverableSosClosure(data, now)) {
      const limit = db.collection("circleClosureLimits").doc(uid);
      const bucket = (await tx.get(limit)).data();
      const count = live(bucket, now) ? bucket.count : 0;
      if (count >= 24) throw new HttpsError("resource-exhausted", "Could not confirm closure; try again.");
      tx.set(limit, {count: count + 1, expiresAt: count ? bucket.expiresAt : Timestamp.fromMillis(now + 60 * minute)});
      const tombstone = terminalRecord(uid, data, now, value => Timestamp.fromMillis(value));
      tx.create(ref, tombstone);
      return view(id, tombstone, now, true);
    }
    if (!live(saved, now)) throw unavailable();
    if (data.action === "attachSosFix") {
      if (saved.owner !== uid || saved.kind !== "sos" || saved.state !== "open" ||
          saved.activeRole !== "primary" || saved.guestHash) throw unavailable();
      await allowedPair(db, tx, uid, saved.primary, now);
      if (!saved.privateFix) {
        if (!validFix(data.privateFix, now)) throw invalid();
        tx.update(ref, {privateFix: fixFields(data.privateFix)});
      }
      return {shared: true};
    }
    if (saved.owner === uid && ["safe", "cancel", "extend", "sendNow"].includes(data.action)) {
      if (saved.state !== "open") return view(id, saved, now, true);
      let change;
      if (data.action === "extend" || data.action === "sendNow") {
        if (saved.kind !== "trip" || saved.dueAt <= now) throw unavailable();
        const dueAt = data.action === "extend" ? saved.dueAt + 10 * minute : now;
        if (dueAt > now + 180 * minute) throw invalid();
        change = {dueAt, nextPushAt: dueAt, expiresAt: Timestamp.fromMillis(dueAt + 30 * minute)};
      } else {
        change = {
          state: data.action === "safe" ? "safe" : "cancelled",
          backupAt: null, nextPushAt: null, privateFix: null,
        };
      }
      tx.update(ref, change);
      return view(id, {...saved, ...change}, now, true);
    }
    if (data.action !== "reply" || !replies.has(data.reply) ||
        saved.state !== "open" || saved.dueAt > now || !saved.audience?.includes(uid)) throw unavailable();
    const pair = await allowedPair(db, tx, saved.owner, saved[saved.activeRole], now);
    if (pair.recipient !== uid) throw unavailable();
    const change = {reply: data.reply};
    if (data.reply === "unavailable" && saved.activeRole === "primary" && saved.backup) {
      change.backupAt = now;
    } else {
      change.backupAt = null;
    }
    tx.update(ref, change);
    return view(id, {...saved, ...change}, now, false);
  });
}

async function guestReply(data) {
  if (!isId(data.id) || !isId(data.code) ||
      (data.reply != null && !replies.has(data.reply))) throw invalid();
  const db = getFirestore();
  return db.runTransaction(async tx => {
    const ref = db.collection("circleRequests").doc(data.id);
    const request = (await tx.get(ref)).data();
    if (!live(request, Date.now()) || request.state !== "open" ||
        request.guestHash !== hash(data.code)) throw unavailable();
    await requireOpenAccount(db, request.owner, tx);
    if (data.reply == null) return {quiet: request.quiet, replied: !!request.reply};
    if (request.reply && request.reply !== data.reply) throw unavailable();
    if (!request.reply) tx.update(ref, {reply: data.reply});
    return {recorded: true};
  });
}

function circleNotification({token, recipient, kind, expiresAt, androidSosDataV1}, now) {
  const ttl = Math.min(5 * minute, expiresAt - now);
  if (ttl <= 0) return null;
  if (kind === "sos" && androidSosDataV1) {
    return {
      token,
      data: {type: "circle", owner: recipient, delivery: "android_sos_v1",
        expiresAt: String(now + ttl)},
      android: {priority: "high", ttl, collapseKey: "guardian_circle_sos"},
    };
  }
  return {
    token,
    notification: {title: "Guardian", body: "Open Guardian for a private update."},
    data: {type: "circle", owner: recipient},
    android: {
      ...(kind === "sos" && {priority: "high"}),
      ttl,
      notification: {channelId: "guardian_circle",
        tag: kind === "sos" ? "guardian_circle_sos" : "guardian_circle", visibility: "private"},
    },
    apns: {headers: {"apns-expiration": String(Math.floor((now + ttl) / 1000))}},
    webpush: {headers: {TTL: String(Math.floor(ttl / 1000))}},
  };
}

async function processCircleWork(doc, field) {
  const db = getFirestore();
  const now = Date.now();
  const push = await db.runTransaction(async tx => {
    const request = (await tx.get(doc.ref)).data();
    if (!request || !Number.isFinite(request[field]) || request[field] > now) return;
    if (!live(request, now) || request.state !== "open") {
      tx.update(doc.ref, {[field]: null});
      return;
    }
    const role = field === "backupAt" ? "backup" : request.activeRole;
    let pair;
    try {
      await requireOpenAccount(db, request.owner, tx);
      pair = await allowedPair(db, tx, request.owner, request[role], now);
    } catch (error) {
      if (!(error instanceof HttpsError)) throw error;
      tx.update(doc.ref, {[field]: null});
      return;
    }
    if (field === "backupAt") {
      tx.update(doc.ref, {backupAt: null, activeRole: "backup", audience: [pair.recipient],
        reply: null, nextPushAt: now, privateFix: null});
      return;
    }
    const registration = (await tx.get(db.collection("circlePush").doc(pair.recipient))).data();
    if (!live(registration, now) || process.env.FIRESTORE_EMULATOR_HOST) {
      tx.update(doc.ref, {nextPushAt: null});
      return;
    }
    // Claim this attempt before leaving the transaction. The inbox is already readable.
    tx.update(doc.ref, {nextPushAt: now + minute});
    return {token: registration.token, recipient: pair.recipient,
      kind: request.kind, expiresAt: request.expiresAt.toMillis(),
      androidSosDataV1: registration.androidSosDataV1 === true};
  });
  if (!push) return;
  try {
    const message = circleNotification(push, Date.now());
    const current = (await doc.ref.get()).data();
    if (message && current?.state === "open" && live(current, Date.now()) &&
        current.nextPushAt === now + minute && current.audience?.includes(push.recipient)) {
      await getMessaging().send(message);
    }
  } catch (error) {
    if (!["messaging/registration-token-not-registered", "messaging/invalid-registration-token"]
      .includes(error.code)) throw error;
  }
  await db.runTransaction(async tx => {
    const latest = await tx.get(doc.ref);
    if (latest.get("nextPushAt") === now + minute) tx.update(doc.ref, {nextPushAt: null});
  });
}

module.exports = {circle, guestReply, processCircleWork, circleNotification};
