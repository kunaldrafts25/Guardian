const assert = require("node:assert/strict");
const {createServer} = require("node:http");
const {once} = require("node:events");
const {mkdir} = require("node:fs/promises");
const path = require("node:path");
const {randomUUID} = require("node:crypto");
const {setTimeout: delay} = require("node:timers/promises");
const {chromium} = require("playwright-core");
const {
  startWebServer, authRequest, password, at, shown, textOrLabel, signIn, enterText, newDevice,
} = require("./nearby_help.cjs");

const backendURL = "https://guardian-ui-qa.invalid";
const work = path.resolve(__dirname, "../../build/guardian-ui-qa");
const geo = {latitude: 19.076, longitude: 72.8777, accuracy: 12};
const venue = "qa-library";
const now = () => Date.now();
const devices = [];
const button = (page, name) => page.getByRole("button", {name, exact: true});
const click = (page, name) => button(page, name).click({timeout: 20000});

async function account(role) {
  const email = `${role.toLowerCase().replaceAll(" ", "-")}-${randomUUID()}@example.test`;
  const {localId} = await authRequest("signUp", {email, password, returnSecureToken: true});
  await authRequest("update", {localId, emailVerified: true, displayName: role}, true);
  return {email, localId};
}

async function device(browser, origin, backend) {
  const result = await newDevice(browser, geo);
  await result.page.setViewportSize({width: 450, height: 1150});
  devices.push(result);
  await result.context.route(backendURL + "/**", async route => {
    const request = route.request();
    const url = new URL(request.url());
    const headers = {
      "access-control-allow-origin": origin,
      "access-control-allow-credentials": "true",
      "access-control-allow-methods": "POST, GET, OPTIONS",
      "access-control-allow-headers": request.headers()["access-control-request-headers"] ?? "*",
    };
    if (request.method() === "OPTIONS") {
      return route.fulfill({status: 204, headers});
    }
    const response = await route.fetch({url: backend + url.pathname + url.search, maxRedirects: 0});
    return route.fulfill({response, headers: {...response.headers(), ...headers}});
  });
  return result;
}

async function pageAt(page, origin, route, ready) {
  await page.bringToFront();
  await at(page, origin, route);
  if (ready) await shown(page, ready, 25000);
}

async function select(page, current, option) {
  const target = button(page, current);
  if (await target.count() === 1) await target.click();
  else await textOrLabel(page, current).click({timeout: 12000});
  const next = button(page, option);
  if (await next.count() === 1) await next.click();
  else await textOrLabel(page, option).click({timeout: 12000});
}

async function openCircle(page, origin, kind = "") {
  await pageAt(page, origin, "/circle" + kind, "Guardian Circle");
  await page.getByRole("button", {name: "Refresh", exact: true}).waitFor();
}

async function checkSosMap(requester, recipient, origin, owner, friend, db, timestamp) {
  const {page: sender, context} = requester;
  const reader = recipient.page;
  const pair = randomUUID();
  await db.collection("circlePairs").doc(pair).set({
    owner: owner.localId, recipient: friend.localId,
    label: "QA trusted friend", senderName: "QA requester",
    expiresAt: timestamp(30 * 60000),
  });
  await context.clearPermissions();
  let tiles = 0;
  let closeupTiles = 0;
  await context.route("https://tile.openstreetmap.org/**", async route => {
    tiles++;
    if (new URL(route.request().url()).pathname.startsWith("/14/")) closeupTiles++;
    await route.fulfill({
      contentType: "image/png", headers: {"access-control-allow-origin": "*"},
      body: Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==", "base64"),
    });
  });
  await signIn(sender, origin, owner.email);
  await signIn(reader, origin, friend.email);
  await pageAt(sender, origin, "/map", "Safety Map");
  await shown(sender, "OpenStreetMap contributors");
  await shown(sender, "Storefront pins show verified public desks");
  assert.equal(await sender.evaluate(() => window.guardianLocationCalls), 0);
  assert.ok(tiles > 0, "The basemap must load before permission is granted");
  await context.grantPermissions(["geolocation"], {origin});
  await click(sender, "Use my location");
  const locateBy = Date.now() + 10000;
  while (!closeupTiles) {
    assert.ok(Date.now() < locateBy, "Use my location did not center the map");
    await delay(200);
  }
  await sender.getByRole("button", {name: /QA Public Library.*Staff roster on duty/}).click();
  await shown(sender, "East public entrance");
  await sender.keyboard.press("Escape");
  await sender.getByRole("button", {name: "Walking directions"}).click();
  await shown(sender, "Walking directions");
  await openCircle(sender, origin);
  await shown(sender, "Accepted");
  await textOrLabel(sender, "QA trusted friend").first().click();
  await click(sender, "Use for SOS");
  await shown(sender, "Automatic SOS contact");
  await pageAt(sender, origin, "/emergency", "Start SOS countdown");
  await click(sender, "Start SOS countdown");
  await shown(sender, "Circle SOS is open and your contact can see your location.", 20000);
  assert.equal(await button(sender, "Call 112 (India)").count(), 1);
  await openCircle(reader, origin);
  await shown(reader, "Location recorded at");
  let resolveMapURL;
  const mapURL = new Promise(resolve => { resolveMapURL = resolve; });
  await recipient.context.route("https://www.google.com/maps/search/**", async route => {
    resolveMapURL(new URL(route.request().url()));
    await route.fulfill({body: "Synthetic maps handoff"});
  });
  await click(reader, "View location in Google Maps");
  const destination = await Promise.race([
    mapURL,
    delay(8000, null, {ref: false}),
  ]);
  assert.equal(destination?.searchParams.get("query"), `${geo.latitude},${geo.longitude}`);
  assert.equal(await button(reader, "I’m safe").count(), 0);
  await click(reader, "I’m here");
  await shown(reader, "Contact acknowledged");

  const [record] = (await db.collection("circleRequests")
    .where("owner", "==", owner.localId).get()).docs;
  assert.equal(record.get("state"), "open");
  const circleURL = backendURL + "/v1/circle";
  await sender.route(circleURL, route => {
    if (route.request().postDataJSON()?.data?.action === "safe") return route.abort();
    return route.fallback();
  });
  await sender.bringToFront();
  await click(sender, "I'm Safe - Cancel");
  await shown(sender, "Start SOS countdown");
  await delay(400);
  assert.equal((await record.ref.get()).get("state"), "open");
  await sender.unroute(circleURL);
  await openCircle(sender, origin);
  const deadline = Date.now() + 10000;
  while ((await record.ref.get()).get("state") !== "safe") {
    assert.ok(Date.now() < deadline, "Circle must retry a locally queued closure");
    await delay(200);
  }
  await reader.bringToFront();
  await click(reader, "Refresh");
  await button(reader, "View location in Google Maps").waitFor({state: "detached"});
  await sender.clock.install();
  await pageAt(sender, origin, "/emergency", "Start SOS countdown");
  await click(sender, "Start SOS countdown");
  await shown(sender, "Circle SOS is open and your contact can see your location.", 20000);
  await sender.clock.fastForward(31 * 60 * 1000);
  await shown(sender, "This Circle SOS has expired. Send a text or use the emergency dialer if you still need help.");
  assert.equal(await button(sender, "Call 112 (India)").count(), 1);
  console.log("PASS map tiles, public staffed pin, directions, SOS opt-in, exact map link, acknowledgment, offline requester closure recovery and SOS expiry");
}

async function checkSimulation(page, origin) {
  await pageAt(page, origin, "/quick-actions", "Simulated call");
  await textOrLabel(page, "Simulated call").click();
  await shown(page, "Mom");
  async function schedule() {
    await page.getByRole("button", {name: /show menu/i}).first().click();
    await page.getByRole("menuitem", {name: "In 10 sec", exact: true}).click();
    await shown(page, "Incoming Call", 18000);
  }
  await schedule();
  await click(page, "Decline");
  await textOrLabel(page, "Incoming Call").waitFor({state: "detached"});
  await shown(page, "Quick Actions");
  await schedule();
  await click(page, "Answer");
  await shown(page, "00:01");
  await click(page, "End Call");
  await shown(page, "Quick Actions");
  console.log("PASS simulated call scheduling, Decline, Answer, duration and End Call");
}

async function checkInjectedDetour(requester, origin, email) {
  const {page, context} = requester;
  await context.grantPermissions(["geolocation"], {origin});
  await context.addInitScript(() => {
    let next = 0;
    const watches = new Map();
    const geolocation = navigator.geolocation;
    geolocation.watchPosition = success => {
      const id = ++next;
      watches.set(id, success);
      return id;
    };
    geolocation.clearWatch = id => watches.delete(id);
    window.guardianQaWatches = () => watches.size;
    window.guardianQaEmit = ({latitude, longitude, accuracy, ago = 0}) => {
      for (const success of watches.values()) {
        success({
          coords: {latitude, longitude, accuracy, altitude: 0, altitudeAccuracy: 0, heading: 0, speed: 0},
          timestamp: Date.now() - ago,
        });
      }
    };
  });
  await signIn(page, origin, email);
  await openCircle(page, origin, "?kind=trip");
  await select(page, "Circle contact", "QA trusted friend");
  await click(page, "Start Safety Trip");
  await shown(page, "Timer synced");
  await click(page, "Check my planned route");
  await enterText(page, "Paste route data", JSON.stringify({
    type: "LineString", coordinates: [[72.87, 19.076], [72.89, 19.076]],
  }));
  await click(page, "Load route");
  await page.waitForFunction(() => window.guardianQaWatches() === 1);
  await page.evaluate(fix => window.guardianQaEmit(fix), {...geo, latitude: 19.084, accuracy: 120});
  assert.equal(await textOrLabel(page, "You may be off route").count(), 0);
  await page.evaluate(fix => window.guardianQaEmit(fix), {...geo, latitude: 19.084, ago: 45000});
  assert.equal(await textOrLabel(page, "You may be off route").count(), 0);
  for (const [index, latitude] of [19.082, 19.083, 19.084].entries()) {
    if (index) await delay(11000);
    await page.evaluate(fix => window.guardianQaEmit(fix), {...geo, latitude});
    if (!index) await shown(page, "Last accurate fix");
    if (index < 2) assert.equal(await textOrLabel(page, "You may be off route").count(), 0);
  }
  await shown(page, "You may be off route");
  await click(page, "Use timer only");
  await page.waitForFunction(() => window.guardianQaWatches() === 0);
  await shown(page, "Timer synced");
  await click(page, "I’m safe");
  await shown(page, "Requester marked themselves safe");
  console.log("PASS injected browser GPS stream ignored unusable samples, displayed the sustained detour warning, stopped on timer-only, and kept requester closure available");
}

async function accountEmailCode(email, requestType) {
  const response = await fetch("http://127.0.0.1:9099/emulator/v1/projects/demo-guardian/oobCodes");
  assert.equal(response.status, 200);
  const {oobCodes} = await response.json();
  const code = oobCodes.find(item => item.email === email && item.requestType === requestType);
  assert.ok(code?.oobCode, `Auth emulator must issue a ${requestType} code for the synthetic account`);
  return code.oobCode;
}

async function checkGoogleEmulatorLogin(page, origin) {
  const email = `google-ui-${randomUUID()}@example.test`;
  await pageAt(page, origin, "/auth/login", "Sign in to Guardian");
  const [popup] = await Promise.all([
    page.waitForEvent("popup"),
    click(page, "Continue with Google"),
  ]);
  await popup.waitForURL("http://127.0.0.1:9099/**");
  await popup.getByRole("button", {name: "Add new account"}).click();
  await popup.locator("#email-input").fill(email);
  await popup.locator("#display-name-input").fill("QA Google Sign-In");
  await popup.locator("#sign-in").click();
  await page.waitForURL("**/#/dashboard");
  await pageAt(page, origin, "/profile", email);
  await shown(page, "QA Google Sign-In");
  const {getAuth} = require("firebase-admin/auth");
  const user = await getAuth().getUserByEmail(email);
  assert.ok(user.providerData.some(provider => provider.providerId === "google.com"));
  console.log("PASS Google popup with a synthetic identity in the local Auth emulator");
}

async function checkAccountLifecycle(page, origin, db) {
  const email = `ui-created-${randomUUID()}@example.test`;
  await pageAt(page, origin, "/auth/signup", "Create Account");
  await enterText(page, "Enter your full name", "QA UI Created");
  await enterText(page, "Enter your email", "missing-at-sign");
  await enterText(page, "Enter your phone number", "+12025550123");
  await enterText(page, "Enter your password", password);
  await enterText(page, "Confirm your password", password + "-wrong");
  await click(page, "Sign Up");
  await shown(page, "Please enter a valid email");
  await shown(page, "Passwords do not match");
  const signUpFields = page.getByRole("textbox");
  await enterText(page, "Email", email, signUpFields.nth(1));
  await enterText(page, "Confirm Password", password, signUpFields.nth(4));
  await click(page, "Sign Up");
  await page.waitForURL("**/#/dashboard");
  await shown(page, "Stay with me");
  const {getAuth} = require("firebase-admin/auth");
  const user = await getAuth().getUserByEmail(email);
  assert.equal(user.displayName, "QA UI Created");
  await pageAt(page, origin, "/profile", email);
  await shown(page, "QA UI Created");
  await textOrLabel(page, "Email verification").click();
  await shown(page, "Check your inbox for the verification email.");
  await authRequest("update", {oobCode: await accountEmailCode(email, "VERIFY_EMAIL")});
  assert.equal((await getAuth().getUser(user.uid)).emailVerified, true);
  await pageAt(page, origin, "/settings", "About Guardian");
  await textOrLabel(page, "About Guardian").click();
  await shown(page, "3.0.0");
  assert.equal(await textOrLabel(page, "2.0.0").count(), 0);
  await page.getByRole("button", {name: /^close$/i}).click();
  await textOrLabel(page, "Sign Out").click();
  await page.waitForURL(url => url.hash.startsWith("#/auth/login"));
  await click(page, "Forgot password?");
  await shown(page, "Enter your email address above to reset your password.");
  await enterText(page, "Email address", email);
  await click(page, "Forgot password?");
  await shown(page, "check your email for a reset link.");
  await authRequest("resetPassword", {
    oobCode: await accountEmailCode(email, "PASSWORD_RESET"), newPassword: password,
  });
  await signIn(page, origin, email);
  await pageAt(page, origin, "/profile", "Email verified");
  await pageAt(page, origin, "/delete-account", "Delete account");
  await click(page, "Delete account");
  await shown(page, "Permanently delete this account?");
  await click(page, "Cancel");
  assert.equal((await db.collection("accountDeletions").doc(user.uid).get()).exists, false);
  await click(page, "Delete account");
  await click(page, "Delete permanently");
  await shown(page, "Deletion requested.");
  let deleted = false;
  for (let attempt = 0; attempt < 35; attempt++) {
    try {
      await getAuth().getUser(user.uid);
    } catch (error) {
      if (error.code !== "auth/user-not-found") throw error;
      deleted = true;
      break;
    }
    await delay(800);
  }
  assert.equal(deleted, true, "The local deletion worker must remove the synthetic user");
  assert.equal((await db.collection("users").doc(user.uid).get()).exists, false);
  console.log("PASS signup validation, account creation, email verification, password reset, profile, sign out, sign in, deletion cancellation and permanent local account deletion");
}

async function main() {
  assert.equal(process.env.GCLOUD_PROJECT, "demo-guardian");
  assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, "127.0.0.1:9099");
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, "127.0.0.1:8080");
  const owner = await account("QA requester");
  const friend = await account("QA friend");
  const staff = await account("QA staff");
  process.env.GUARDIAN_PILOT_UIDS = [owner, staff].map(user => user.localId).join(",");
  process.env.GUARDIAN_ENABLE_STAFFED_PILOT = "true";
  const {handle, startWorkers} = require("../standalone");
  const {getFirestore, Timestamp} = require("firebase-admin/firestore");
  const db = getFirestore();
  const timestamp = offset => Timestamp.fromMillis(now() + offset);
  await db.collection("pilotVenues").doc(venue).set({
    active: true, issuer: "qa-partner", name: "QA Public Library", entrance: "East public entrance",
    hours: "QA shift", verifiedAt: timestamp(-1000), stepFree: true, ...geo,
  });
  await db.collection("pilotDuty").doc(staff.localId).set({
    role: "staff", venue, issuer: "qa-partner", status: "approved",
    adultVerified: true, trainingApproved: true, startsAt: timestamp(-1000),
    expiresAt: timestamp(45 * 60000),
  });
  const backendServer = createServer(handle);
  backendServer.listen(0, "127.0.0.1");
  await once(backendServer, "listening");
  const backend = `http://127.0.0.1:${backendServer.address().port}`;
  const server = await startWebServer(process.env.GUARDIAN_UI_WEB_DIR
    ? path.resolve(process.env.GUARDIAN_UI_WEB_DIR) : path.join(work, "web"));
  const origin = `http://127.0.0.1:${server.address().port}`;
  const worker = startWorkers();
  let browser;
  try {
    browser = await chromium.launch({headless: true});
    const requester = await device(browser, origin, backend);
    const recipient = await device(browser, origin, backend);
    const desk = await device(browser, origin, backend);
    const one = requester.page;
    const two = recipient.page;
    const three = desk.page;
    if (process.argv.includes("--sos-map-only")) {
      await checkSosMap(requester, recipient, origin, owner, friend, db, timestamp);
      return;
    }
    if (process.argv.includes("--simulated-call-only")) {
      await signIn(one, origin, owner.email);
      await checkSimulation(one, origin);
      return;
    }
    if (process.argv.includes("--detour-only")) {
      await db.collection("circlePairs").doc(randomUUID()).set({
        owner: owner.localId,
        recipient: friend.localId,
        label: "QA trusted friend",
        senderName: "QA requester",
        expiresAt: timestamp(30 * 60000),
      });
      await checkInjectedDetour(requester, origin, owner.email);
      return;
    }
    if (process.argv.includes("--account-lifecycle-only")) {
      await checkAccountLifecycle(one, origin, db);
      return;
    }
    if (process.argv.includes("--google-login-only")) {
      await checkGoogleEmulatorLogin(one, origin);
      return;
    }
    await pageAt(one, origin, "/onboarding", "Continue");
    await click(one, "Continue");
    await shown(one, "Ask someone nearby for help");
    await shown(one, "Nearby Help is available during approved staffed pilots.");
    await click(one, "Continue");
    await shown(one, "Know what Guardian can do");
    assert.equal(await button(one, "Continue to sign in").isEnabled(), false);
    await one.getByRole("checkbox", {name: "I understand how Guardian works"}).click();
    await click(one, "Continue to sign in");
    await one.waitForURL("**/#/auth/login");
    await pageAt(one, origin, "/emergency", "Call 112 (India)");
    await click(one, "Call emergency services");
    await shown(one, "Local emergency number");
    await click(one, "Cancel");
    await click(one, "Show this screen for help");
    await shown(one, "Please help me.");
    await one.getByRole("button", {name: /हिन्दी/}).click();
    await shown(one, "कृपया मेरी मदद करें।");
    await click(one, "Back");
    await one.mouse.move(215, 680);
    await one.mouse.wheel(0, 500);
    await click(one, "Start SOS countdown");
    await click(one, "Cancel countdown");
    await one.mouse.wheel(0, 500);
    await shown(one, "Start SOS countdown");
    console.log("PASS onboarding acknowledgement, signed-out emergency chooser, bilingual card and SOS cancellation");

    for (const [page, user] of [[one, owner], [two, friend], [three, staff]]) {
      await page.bringToFront();
      await signIn(page, origin, user.email);
    }
    await one.bringToFront();
    const circleTab = one.getByRole("tab", {name: "Circle", exact: true});
    await circleTab.click();
    await one.waitForURL("**/#/circle");
    await shown(one, "Guardian Circle");
    await click(one, "Emergency contacts");
    await one.getByRole("heading", {name: "Emergency contacts", exact: true})
      .waitFor({state: "visible"});
    await shown(one, "Your Trusted Contacts");
    await circleTab.click();
    await shown(one, "Guardian Circle");
    await click(one, "Invite contact");
    await enterText(one, "Contact name", "QA trusted friend");
    await enterText(one, "Email address", friend.email);
    await click(one, "Invite");
    await shown(one, "Waiting for consent");
    assert.equal(await button(one, "Send request").isEnabled(), false);
    await openCircle(two, origin);
    await shown(two, "Wants to send you Circle requests");
    await two.getByRole("button", {name: /show menu/i}).click();
    await textOrLabel(two, "Allow requests").click();
    await shown(two, "Allowed to send you Circle requests");
    await one.bringToFront();
    await click(one, "Refresh");
    await shown(one, "Accepted");
    await select(one, "Circle contact", "QA trusted friend");
    await select(one, "Any reply", "Text only");
    await one.getByRole("checkbox", {name: /Include my current location once/}).click();
    await click(one, "Send request");
    await shown(one, "No reply yet");
    await two.bringToFront();
    await click(two, "Refresh");
    await shown(two, "Stay with me · QA requester");
    await shown(two, "Text only");
    await shown(two, "Location recorded at");
    assert.equal(await button(two, "I’m safe").count(), 0);
    await click(two, "I’m here");
    await shown(two, "Contact acknowledged");
    const circleEndpoint = backendURL + "/v1/circle";
    await two.route(circleEndpoint, route => route.abort());
    await click(two, "Refresh");
    await shown(two, "Guardian could not confirm the update. Refresh or retry.");
    assert.equal(await textOrLabel(two, "internal").count(), 0);
    assert.equal(await button(two, "View location in Google Maps").count(), 0);
    await two.unroute(circleEndpoint);
    await click(two, "Refresh");
    await shown(two, "Contact acknowledged");
    await one.bringToFront();
    await click(one, "Refresh");
    await shown(one, "Contact acknowledged · open until");
    await click(one, "I’m safe");
    await shown(one, "Requester marked themselves safe");
    await two.bringToFront();
    await click(two, "Refresh");
    await shown(two, "Requester marked themselves safe");
    assert.equal(await button(two, "View location in Google Maps").count(), 0);
    console.log("PASS Circle enrollment, consent, quiet choice, scoped location, acknowledgement, disconnect/reconnect and owner-only closure");

    await one.bringToFront();
    await requester.context.grantPermissions(["clipboard-read", "clipboard-write", "geolocation"], {origin});
    await click(one, "Create link for a contact without Guardian");
    await shown(one, "Share with one trusted person");
    await click(one, "Copy link");
    const link = await one.evaluate(() => navigator.clipboard.readText());
    assert.match(link, /^https:\/\/guardian-ui-qa\.invalid\/circle#[a-f\d.-]+$/);
    const guest = await device(browser, origin, backend);
    await guest.page.goto(link);
    await guest.page.getByRole("button", {name: "I’m unavailable"}).click();
    await guest.page.getByText(/A reply was recorded/).waitFor();
    await one.bringToFront();
    await click(one, "Refresh");
    await shown(one, "Contact is unavailable");
    await click(one, "Cancel");
    await shown(one, "Cancelled by requester");
    const forwarded = await guest.context.newPage();
    await forwarded.goto(link);
    await forwarded.getByText(/This request expired, was closed/).waitFor();
    console.log("PASS guest response without sign-in and forwarded-link revocation");

    await openCircle(one, origin, "?kind=trip");
    await button(one, "Start Safety Trip").waitFor();
    await select(one, "Circle contact", "QA trusted friend");
    await click(one, "Start Safety Trip");
    await shown(one, "Timer synced");
    await click(one, "Extend 10 minutes");
    await shown(one, "Timer synced");
    await click(one, "Check my planned route");
    await shown(one, "Load a planned route");
    await enterText(one, "Paste route data", "broken");
    await click(one, "Load route");
    await shown(one, "This route could not be read");
    await enterText(one, "Paste route data", JSON.stringify({
      type: "LineString", coordinates: [[72.87, 19.076], [72.89, 19.076]],
    }));
    await click(one, "Load route");
    await textOrLabel(one, "Load a planned route").waitFor({state: "detached"});
    const timerOnly = button(one, "Use timer only");
    await timerOnly.waitFor({timeout: 12000});
    await requester.context.setGeolocation({...geo, latitude: 19.082});
    let gotStreamFix = false;
    try {
      await shown(one, "Last accurate fix", 5500);
      gotStreamFix = true;
    } catch (error) {
      if (error.name !== "TimeoutError") throw error;
    }
    if (gotStreamFix) {
      for (const latitude of [19.083, 19.084]) {
        await delay(11000);
        await requester.context.setGeolocation({...geo, latitude});
      }
      await shown(one, "You may be off route");
      console.log("PASS sustained detour warning from three synthetic foreground fixes");
    } else {
      assert.equal(await textOrLabel(one, "You may be off route").count(), 0);
      await shown(one, "Timer synced");
      console.log("FINDING Foreground monitoring armed but no stream fix was verified in headless Chromium. The synced timer remained available.");
    }
    if (await timerOnly.count()) await timerOnly.click();
    await requester.context.setGeolocation(geo);
    await click(one, "Send help request now");
    await shown(one, "No reply yet");
    await openCircle(two, origin);
    await click(two, "Refresh");
    await shown(two, "Safety Trip · QA requester");
    await click(two, "I’m here");
    await shown(two, "Contact acknowledged");
    await one.bringToFront();
    await click(one, "Refresh");
    await shown(one, "Contact acknowledged · open until");
    await click(one, "I’m safe");
    console.log("PASS synced trip, extension, route input validation, timer fallback, manual escalation and reply");

    await pageAt(one, origin, "/staffed-places", "QA Public Library");
    const qaDesk = one.getByRole("group", {name: /QA Public Library/})
      .getByRole("button", {name: "Ask this desk", exact: true});
    await qaDesk.click();
    await one.getByRole("checkbox", {name: "I need step-free access"}).click();
    await click(one, "Send");
    await shown(one, "Waiting for the desk");
    await pageAt(three, origin, "/staffed-places", "Desk queue");
    await shown(three, "Step-free access requested");
    assert.equal(await button(three, "I’m safe").count(), 0);
    await click(three, "Confirm entrance");
    await one.bringToFront();
    await click(one, "Refresh");
    await shown(one, "Desk confirmed East public entrance");
    await click(one, "I’m safe");
    await shown(one, "Requester marked themselves safe");
    await qaDesk.click();
    await click(one, "Send");
    await shown(one, "Waiting for the desk");
    const tickets = await db.collection("venueRequests").where("owner", "==", owner.localId).get();
    const waiting = tickets.docs.find(doc => doc.get("state") === "waiting");
    assert.ok(waiting, "A new desk request should still be waiting");
    await waiting.ref.update({replyBy: timestamp(-1000)});
    await click(one, "Refresh");
    await shown(one, "The desk did not reply. Use Circle or the emergency dialer.");
    console.log("PASS staffed desk invitation, accessibility option, confirmation, owner-only close and no-reply fallback");
    await recipient.page.bringToFront();
    await at(two, origin, "/nearby-help");
    await shown(two, "Nearby Help is invite-only");
    assert.equal(await button(two, "Ask Nearby Help").count(), 0);
    await pageAt(three, origin, "/nearby-help", "No active requests");
    await shown(three, "Uses your verified duty location for matching for 15 minutes.");
    await three.getByRole("switch", {name: /Available to help/}).click();
    await shown(three, "Renew availability");
    await pageAt(one, origin, "/nearby-help", "Ask Nearby Help");
    await click(one, "Ask Nearby Help");
    await shown(one, "Your SOS request");
    await three.bringToFront();
    await click(three, "Refresh requests");
    await shown(three, "Nearby SOS request");
    await click(three, "I can help safely");
    await shown(three, "You accepted. The request stays open.");
    assert.equal(await button(three, "Open Google Maps directions").count(), 0);
    assert.equal(await button(three, "I’m safe").count(), 0);
    await click(three, "Withdraw");
    await button(three, "I can help safely").waitFor();
    await one.bringToFront();
    await click(one, "Refresh requests");
    await click(one, "I’m safe");
    await shown(one, "No active requests");
    console.log("PASS staffed handoff, accessibility request, invite gate, responder accept/withdraw and requester closure");

    await checkSimulation(one, origin);
  } catch (error) {
    await mkdir(work, {recursive: true});
    for (const [index, {page}] of devices.entries()) {
      if (page.isClosed()) continue;
      try {
        await page.screenshot({path: path.join(work, `failure-${index + 1}.png`), timeout: 8000});
        const snapshot = await page.locator("body").ariaSnapshot({timeout: 5000});
        console.error("UI on device", index + 1, snapshot.replaceAll(password, "[redacted]"));
      } catch {}
    }
    throw error;
  } finally {
    clearInterval(worker);
    await browser?.close();
    server.close();
    backendServer.close();
  }
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
