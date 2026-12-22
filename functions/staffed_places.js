const {getFirestore, Timestamp} = require("firebase-admin/firestore");
const {HttpsError} = require("firebase-functions/v2/https");
const {requireOpenAccount} = require("./account_deletion");
const {blockRef} = require("./nearby_safety");
const {staffedPilotEnabled: enabled, pilotMember, dispatchAllowed, verifiedPilot} = require("./pilot_policy");

const minute = 60_000;
const day = 1440 * minute;
const siteId = /^[a-z0-9-]{3,48}$/;
const requestId = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const time = value => value instanceof Timestamp ? value.toMillis() : 0;
const missing = () => new HttpsError("not-found", "This staffed request is unavailable.");
const paused = () => new HttpsError("failed-precondition", "Staffed help is unavailable. Use Circle or the emergency dialer.");

function verified(place, now) {
  return Boolean(place?.active && time(place.verifiedAt) <= now &&
    time(place.verifiedAt) > now - 30 * day && typeof place.name === "string" &&
    typeof place.entrance === "string" && typeof place.hours === "string" &&
    Number.isFinite(place.latitude) && Math.abs(place.latitude) <= 90 &&
    Number.isFinite(place.longitude) && Math.abs(place.longitude) <= 180);
}

function publicPlace(doc) {
  const place = doc.data();
  return {id: doc.id, name: place.name, entrance: place.entrance, hours: place.hours,
    stepFree: place.stepFree === true, verifiedAt: time(place.verifiedAt),
    latitude: place.latitude, longitude: place.longitude};
}

async function dutyFor(db, uid, now = Date.now(), tx = null) {
  if (!dispatchAllowed(uid)) return null;
  const get = ref => tx ? tx.get(ref) : ref.get();
  if ((await get(db.collection("accountDeletions").doc(uid))).exists) return null;
  const duty = (await get(db.collection("pilotDuty").doc(uid))).data();
  if (!duty?.issuer || !duty.adultVerified || !duty.trainingApproved ||
      duty.status !== "approved" || !["staff", "volunteer", "moderator"].includes(duty.role) ||
      typeof duty.venue !== "string" || !siteId.test(duty.venue) ||
      time(duty.startsAt) > now || !time(duty.startsAt) || time(duty.expiresAt) <= now) return null;
  const place = (await get(db.collection("pilotVenues").doc(duty.venue))).data();
  if (!verified(place, now) || duty.issuer !== place.issuer) return null;
  return {id: duty.venue, role: duty.role, until: time(duty.expiresAt), place};
}

function status(request, now, staffAvailable) {
  if (["safe", "cancelled", "declined", "suspended"].includes(request.state)) return request.state;
  if (time(request.replyBy) <= now && request.state === "waiting") return "noReply";
  if (request.state === "confirmed" && (!staffAvailable || time(request.until) <= now)) return "unavailable";
  return request.state;
}

function requestView(id, request, place, now, staffAvailable) {
  const state = status(request, now, staffAvailable);
  return {
    id, state, venue: request.venue, name: place?.name ?? "Staffed place",
    replyBy: time(request.replyBy),
    ...(state === "confirmed" && {entrance: place.entrance, until: time(request.until)}),
    ...(request.stepFree && {stepFree: true}),
    ...(request.cannotMove && {cannotMove: true}),
  };
}

async function staffedPlaces({auth, data}) {
  const uid = auth.uid;
  const db = getFirestore();
  const now = Date.now();
  if (data.expectedOwner !== uid) throw missing();
  if (!["safe", "cancel"].includes(data.action) && !pilotMember(uid)) throw missing();
  if (!["safe", "cancel"].includes(data.action) && !(auth.token?.email_verified === true || auth.token?.phone_number)) throw missing();
  if (data.action === "request" && !verifiedPilot(uid, auth.token)) throw paused();
  await requireOpenAccount(db, uid);
  const venues = db.collection("pilotVenues");
  const requests = db.collection("venueRequests");
  if (data.action === "mapCoverage") {
    if (!enabled()) return {places: [], enabled: false};
    const listed = await venues.where("active", "==", true).limit(25).get();
    const activePlaces = listed.docs.filter(doc => verified(doc.data(), now));
    if (!activePlaces.length) return {places: [], enabled: true};
    const issuers = new Map(activePlaces.map(doc => [doc.id, doc.get("issuer")]));
    const roster = await db.collection("pilotDuty")
      .where("venue", "in", [...issuers.keys()]).limit(100).get();
    const onDuty = new Set();
    for (const entry of roster.docs) {
      const duty = entry.data();
      if (pilotMember(entry.id) && duty.role === "staff" && duty.status === "approved" && duty.adultVerified &&
          duty.trainingApproved && duty.issuer === issuers.get(duty.venue) &&
          time(duty.startsAt) > 0 && time(duty.startsAt) <= now && time(duty.expiresAt) > now + 2 * minute) {
        if (await dutyFor(db, entry.id, now)) onDuty.add(duty.venue);
      }
    }
    const places = activePlaces.map(doc => ({...publicPlace(doc), onDuty: onDuty.has(doc.id)}));
    return {places, enabled: true};
  }
  if (data.action === "directory") {
    if (!enabled()) return {places: [], requests: [], staffQueue: []};
    const [listed, own, duty] = await Promise.all([
      venues.where("active", "==", true).limit(25).get(),
      requests.where("owner", "==", uid)
        .where("expiresAt", ">", Timestamp.fromMillis(now)).limit(10).get(),
      dutyFor(db, uid, now),
    ]);
    const places = listed.docs.filter(doc => verified(doc.data(), now)).map(publicPlace);
    const bySite = new Map(places.map(place => [place.id, place]));
    const activeStaff = request => request.handler && enabled()
      ? dutyFor(db, request.handler, now) : Promise.resolve(null);
    const ownViews = await Promise.all(own.docs.map(async doc => {
      const request = doc.data();
      const duty = request.state === "confirmed" ? await activeStaff(request) : null;
      const place = bySite.get(request.venue);
      const blocked = request.handler
        ? (await blockRef(db, uid, request.handler).get()).exists : false;
      return requestView(doc.id, request, place, now,
        Boolean(!blocked && place && duty?.id === request.venue && duty.role === "staff"));
    }));
    let staffQueue = [];
    if (duty && ["staff", "moderator"].includes(duty.role)) {
      const queued = await requests.where("venue", "==", duty.id)
        .where("expiresAt", ">", Timestamp.fromMillis(now)).limit(30).get();
      const allowed = await Promise.all(queued.docs.map(async doc => {
        const request = doc.data();
        if (request.owner === uid || (await blockRef(db, uid, request.owner).get()).exists ||
            (await db.collection("accountDeletions").doc(request.owner).get()).exists) return null;
        if (request.state === "waiting" && time(request.replyBy) > now ||
            request.state === "confirmed" && time(request.until) > now &&
              (request.handler === uid || duty.role === "moderator")) {
          return requestView(doc.id, request, duty.place, now, true);
        }
        return null;
      }));
      staffQueue = allowed.filter(Boolean);
    }
    return {places, requests: ownViews, staffQueue, role: duty?.role ?? null};
  }
  if (typeof data.id !== "string" || !requestId.test(data.id)) throw missing();
  const ref = requests.doc(data.id);
  return db.runTransaction(async tx => {
    await requireOpenAccount(db, uid, tx);
    const request = (await tx.get(ref)).data();
    if (data.action === "request") {
      if (request?.owner === uid) return {received: true};
      if (!enabled()) throw paused();
      if (request || typeof data.venue !== "string" || !siteId.test(data.venue)) throw missing();
      const place = (await tx.get(venues.doc(data.venue))).data();
      if (!verified(place, now)) throw paused();
      const roster = await tx.get(db.collection("pilotDuty").where("venue", "==", data.venue).limit(30));
      const staffing = await Promise.all(roster.docs.filter(doc => doc.id !== uid &&
        doc.get("role") === "staff").map(async doc => {
        if ((await tx.get(blockRef(db, uid, doc.id))).exists ||
            (await tx.get(db.collection("accountDeletions").doc(doc.id))).exists) return null;
        return dutyFor(db, doc.id, now, tx);
      }));
      if (!staffing.some(duty => duty && duty.until > now + 2 * minute)) throw paused();
      const open = await tx.get(requests.where("owner", "==", uid)
        .where("expiresAt", ">", Timestamp.fromMillis(now)).limit(5));
      if (open.size >= 5 || open.docs.some(doc =>
        ["waiting", "confirmed"].includes(status(doc.data(), now, true)))) {
        throw new HttpsError("resource-exhausted", "Finish your open staffed request first.");
      }
      tx.create(ref, {
        owner: uid, venue: data.venue, state: "waiting",
        stepFree: data.stepFree === true, cannotMove: data.cannotMove === true,
        replyBy: Timestamp.fromMillis(now + 2 * minute),
        expiresAt: Timestamp.fromMillis(now + 30 * minute),
      });
      return {received: true};
    }

    if (!request || time(request.expiresAt) <= now) throw missing();
    if (request.owner === uid && ["safe", "cancel"].includes(data.action)) {
      if (["waiting", "confirmed"].includes(request.state)) {
        tx.update(ref, {state: data.action === "safe" ? "safe" : "cancelled"});
      }
      return {saved: true};
    }
    if (request.owner === uid || !enabled()) throw missing();
    const duty = await dutyFor(db, uid, now, tx);
    if (duty?.id !== request.venue || (await tx.get(blockRef(db, uid, request.owner))).exists) throw missing();
    await requireOpenAccount(db, request.owner, tx);
    if (duty.role === "moderator" && data.action === "suspend" &&
        ["waiting", "confirmed"].includes(request.state)) {
      tx.update(ref, {state: "suspended"});
    } else {
      if (duty.role !== "staff" || request.state !== "waiting" || time(request.replyBy) <= now ||
          !["accept", "decline"].includes(data.action)) throw missing();
      tx.update(ref, data.action === "accept" ? {
        handler: uid, state: "confirmed",
        until: Timestamp.fromMillis(Math.min(duty.until, now + 10 * minute)),
      } : {state: "declined"});
    }
    return {saved: true};
  });
}

module.exports = {staffedPlaces, dutyFor, staffedPilotEnabled: enabled};
