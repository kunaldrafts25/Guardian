const assert = require("node:assert/strict");
const {randomInt, randomUUID} = require("node:crypto");
const {createServer} = require("node:http");
const {readFile} = require("node:fs/promises");
const path = require("node:path");
const {setTimeout: delay} = require("node:timers/promises");
const {chromium} = require("playwright-core");
const {loadFirestoreRules} = require("../test_support/firestore_rules");

const host = "127.0.0.1";
const auth = `http://${host}:9099/identitytoolkit.googleapis.com/v1/accounts`;
const emulator = `http://${host}:5001/demo-guardian/us-central1`;
// Keep this run outside range of the emulators' other test fixtures.
const location = {
  latitude: randomInt(-45000, -999) / 1000,
  longitude: randomInt(-150000, 150001) / 1000,
  accuracy: 10,
};
const password = "emulator-browser-test-only";
const output = path.resolve(__dirname, "../../build/emulator-web");

const contentTypes = {
  ".html": "text/html", ".js": "text/javascript", ".json": "application/json",
  ".wasm": "application/wasm", ".png": "image/png", ".ttf": "font/ttf",
};

async function startWebServer() {
  await readFile(path.join(output, "index.html"));
  const server = createServer(async (request, response) => {
    try {
      const pathname = new URL(request.url, "http://localhost").pathname;
      const file = path.resolve(output, "." + decodeURIComponent(pathname === "/" ? "/index.html" : pathname));
      if (!file.startsWith(output + path.sep)) throw new Error("Invalid asset path");
      const content = await readFile(file);
      response.writeHead(200, {"Content-Type": contentTypes[path.extname(file)] ?? "application/octet-stream"});
      response.end(content);
    } catch (_) {
      response.writeHead(404).end();
    }
  });
  await new Promise(resolve => server.listen(0, host, resolve));
  return server;
}

async function authRequest(action, body, admin = false) {
  const response = await fetch(`${auth}:${action}?key=demo`, {
    method: "POST",
    headers: {"Content-Type": "application/json", ...(admin && {Authorization: "Bearer owner"})},
    body: JSON.stringify(body),
  });
  assert.equal(response.status, 200, `Auth emulator rejected ${action}`);
  return response.json();
}

async function account() {
  const email = `${randomUUID()}@example.com`;
  const user = await authRequest("signUp", {email, password, returnSecureToken: true});
  const verified = await authRequest("update", {localId: user.localId, emailVerified: true}, true);
  assert.equal(verified.emailVerified, true);
  return email;
}

async function at(page, origin, route) {
  await page.goto(`${origin}/#${route}`, {waitUntil: "domcontentloaded"});
  await page.locator("flt-glass-pane").waitFor({state: "attached", timeout: 30000});
}

function label(page, value) {
  return page.locator("flt-semantics").filter({hasText: value}).last();
}

function textOrLabel(page, text) {
  const value = text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const byText = label(page, new RegExp(value));
  const byAria = page.locator(`[aria-label*=${JSON.stringify(text)}]`).last();
  return byText.or(byAria).first();
}

async function shown(page, text, timeout = 15000) {
  await textOrLabel(page, text).waitFor({state: "attached", timeout});
}

async function tapSosThreeTimes(page) {
  const sos = label(page, /^SOS$/);
  await sos.scrollIntoViewIfNeeded();
  const box = await sos.boundingBox();
  assert.ok(box, "The SOS control needs to be visible");
  for (let tap = 0; tap < 3; tap++) {
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
  }
}

async function signIn(page, origin, email, {fromNearbyHelp = false} = {}) {
  if (fromNearbyHelp) {
    await at(page, origin, "/nearby-help");
    await page.waitForURL(url => url.hash.startsWith("#/auth/login?") &&
      new URLSearchParams(url.hash.split("?")[1]).get("returnTo") === "/nearby-help");
  } else {
    await at(page, origin, "/auth/login");
  }
  await submitLogin(page, email, fromNearbyHelp ? "nearby-help" : "dashboard");
}

async function enterText(page, name, value) {
  const field = page.getByRole("textbox", {name, exact: true});
  for (let attempt = 0; attempt < 3; attempt++) {
    const semanticsId = await field.evaluate(input => input.closest("flt-semantics")?.id);
    assert.ok(semanticsId, `No Flutter semantics node for the ${name} text editor`);
    await field.click();
    await waitForTextEditing(page, semanticsId, name);
    await page.keyboard.press("ControlOrMeta+a");
    await page.keyboard.press("Backspace");
    await page.keyboard.insertText(value);
    try {
      await page.waitForFunction(expected => {
        let active = document.activeElement;
        while (active?.shadowRoot?.activeElement) active = active.shadowRoot.activeElement;
        return active?.value === expected;
      }, value, {timeout: 1000});
      return;
    } catch (error) {
      if (error.name !== "TimeoutError") throw error;
      if (name !== "Password" && (await field.ariaSnapshot()).includes(value)) return;
    }
  }
  assert.fail(`The browser did not enter text in the ${name} field`);
}

async function waitForTextEditing(page, semanticsId, name) {
  // Flutter's semantics input can have DOM focus before the engine connects
  // its input listener. Wait for that connection before typing into the field.
  const session = await page.context().newCDPSession(page);
  const objectGroup = "guardian-text-input";
  try {
    const deadline = Date.now() + 3000;
    while (Date.now() < deadline) {
      const {result} = await session.send("Runtime.evaluate", {
        expression: `(() => {
          let input = document.activeElement;
          while (input?.shadowRoot?.activeElement) input = input.shadowRoot.activeElement;
          const semantics = input?.closest('flt-semantics');
          return semantics?.id === ${JSON.stringify(semanticsId)} ? input : null;
        })()`,
        objectGroup,
      });
      if (result.objectId) {
        const {listeners} = await session.send("DOMDebugger.getEventListeners", {objectId: result.objectId});
        await session.send("Runtime.releaseObjectGroup", {objectGroup});
        if (listeners.some(listener => listener.type === "input")) return;
      }
      await delay(40);
    }
    assert.fail(`Flutter did not connect the ${name} text editor`);
  } finally {
    await session.detach();
  }
}

async function submitLogin(page, email, destination) {
  await page.bringToFront();
  await enterText(page, "Email address", email);
  await enterText(page, "Password", password);
  await page.keyboard.press("Tab");
  const authStatuses = [];
  const recordAuth = response => {
    if (new URL(response.url()).pathname.endsWith("accounts:signInWithPassword")) {
      authStatuses.push(response.status());
    }
  };
  page.on("response", recordAuth);
  try {
    await page.getByRole("button", {name: "Login", exact: true}).click();
    await page.waitForURL(`**/#/${destination}`);
  } catch (error) {
    const screen = await page.locator("body").ariaSnapshot();
    console.error("Emulator login ended on", new URL(page.url()).hash, {
      authStatuses, screen: screen.replaceAll(password, "[redacted]"),
    });
    throw error;
  } finally {
    page.off("response", recordAuth);
  }
}

async function enterPhoneNumber(page, value) {
  const phone = page.getByRole("textbox", {name: "Phone Number", exact: true});
  for (let attempt = 0; attempt < 3; attempt++) {
    await enterText(page, "Phone Number", value);
    await page.keyboard.press("Tab");
    if ((await phone.ariaSnapshot()).includes(value)) return;
  }
  assert.fail("Guardian did not receive the phone number in the contact form");
}

async function checkContacts(page, origin) {
  await page.bringToFront();
  await at(page, origin, "/contacts");
  await shown(page, "No Emergency Contacts");
  await page.getByRole("button", {name: "Add Contact", exact: true}).click();
  await enterText(page, "Name", "QA Contact");
  await enterPhoneNumber(page, "+1 (202) 555-0100 ext 5");
  await page.getByRole("button", {name: "Add", exact: true}).click();
  await shown(page, "Enter a valid phone number.");
  await page.getByRole("button", {name: "Cancel", exact: true}).click();
  await page.getByRole("button", {name: "Add Contact", exact: true}).click();
  await enterText(page, "Name", "QA Contact");
  await enterPhoneNumber(page, "+1 (202) 555-0100");
  await page.getByRole("button", {name: "Add", exact: true}).click();
  try {
    await shown(page, "+12025550100");
  } catch (error) {
    console.error("Contacts accessibility tree:", await page.locator("body").ariaSnapshot());
    throw error;
  }
  await page.getByRole("button", {name: "Add Contact", exact: true}).click();
  await enterText(page, "Name", "Duplicate QA Contact");
  await enterPhoneNumber(page, "+1 202-555-0100");
  await page.getByRole("button", {name: "Add", exact: true}).click();
  await shown(page, "That phone number is already saved.");
  await page.getByRole("button", {name: "Cancel", exact: true}).click();
  await page.waitForFunction(() => Object.keys(localStorage)
    .some(key => key.includes("guardian_emergency_contacts_") && !key.endsWith("_guest") && localStorage.getItem(key)));
  await page.reload({waitUntil: "domcontentloaded"});
  try {
    await shown(page, "+12025550100", 25000);
  } catch (error) {
    console.error("Contacts after reload:", page.url(),
      await page.evaluate(() => Object.keys(localStorage).filter(key => key.includes("guardian_emergency_contacts_"))),
      await page.locator("body").ariaSnapshot());
    throw error;
  }
  await textOrLabel(page, "QA Contact").click();
  await shown(page, "Edit Contact");
  await enterText(page, "Name", "Edited QA Contact");
  await page.getByRole("button", {name: "Save", exact: true}).click();
  await shown(page, "Edited QA Contact");
  await page.getByRole("button", {name: "Show menu", exact: true}).click();
  await textOrLabel(page, "Delete").click();
  await page.getByRole("button", {name: "Remove", exact: true}).click();
  await shown(page, "No Emergency Contacts");
}

async function checkManualEmergencyText(browser, origin) {
  const {page, context} = await newDevice(browser, location);
  try {
    await signIn(page, origin, await account());
    await verifyManualEmergencyText(page, context, origin);
  } finally {
    await context.close();
  }
}

async function verifyManualEmergencyText(page, context, origin) {
  await page.bringToFront();
  let sosAttempts = 0;
  const create = emulator + "/requestNearbyHelp";
  await page.route(create, route => {
    sosAttempts++;
    return route.abort();
  });
  await at(page, origin, "/contacts");
  await shown(page, "No Emergency Contacts");
  await page.getByRole("button", {name: "Add Contact", exact: true}).click();
  await enterText(page, "Name", "Manual SOS Contact");
  await enterPhoneNumber(page, "+1 (202) 555-0100");
  await page.getByRole("button", {name: "Add", exact: true}).click();
  try {
    await shown(page, "+12025550100");
    await shown(page, "Manual SOS Contact");
  } catch (error) {
    console.error("Manual SOS contact setup:", await page.locator("body").ariaSnapshot());
    throw error;
  }
  await context.grantPermissions(["geolocation", "clipboard-read", "clipboard-write"], {origin});
  await at(page, origin, "/emergency");
  await page.evaluate(() => {
    const geo = navigator.geolocation;
    const current = geo.getCurrentPosition.bind(geo);
    geo.getCurrentPosition = (success, failure, options) => {
      window.releaseGuardianLocation = () => new Promise(resolve => {
        geo.getCurrentPosition = current;
        current(position => { success(position); resolve(); },
          error => { failure(error); resolve(); }, options);
      });
    };
  });
  await page.getByRole("button", {name: "Start SOS countdown"}).click();
  await page.waitForFunction(() => typeof window.releaseGuardianLocation === "function");
  await shown(page, "Send contact texts manually");
  await page.getByRole("button", {name: "Copy SOS text", exact: true}).click();
  await shown(page, "copied. Paste it into a message to share it.");
  const manualAlert = await page.evaluate(() => navigator.clipboard.readText());
  assert.match(manualAlert, /needs help/);
  assert.match(manualAlert, /Location unavailable/);
  assert.doesNotMatch(manualAlert, /maps\.google\.com/);
  await page.getByRole("button", {name: "Cancel SOS", exact: true}).click();
  await shown(page, "Emergency Mode");
  await page.evaluate(() => window.releaseGuardianLocation());
  assert.equal(sosAttempts, 0);
  console.log("A manual contact text was available during location lookup and cancelling prevented a late SOS request.");
  await page.unroute(create);
}

async function newDevice(browser, geo) {
  const context = await browser.newContext({
    permissions: ["geolocation"], geolocation: geo, viewport: {width: 430, height: 900},
  });
  await context.addInitScript(() => {
    window.guardianLocationCalls = 0;
    for (const method of ["getCurrentPosition", "watchPosition"]) {
      const original = navigator.geolocation[method].bind(navigator.geolocation);
      navigator.geolocation[method] = (...args) => {
        window.guardianLocationCalls++;
        return original(...args);
      };
    }
  });
  // FlutterFire can restore a persisted session before the Dart emulator setup
  // runs on reload. Keep all auth lookups and refreshes on the emulator.
  await context.route(/^https:\/\/(?:identitytoolkit|securetoken)\.googleapis\.com\//, async route => {
    const url = new URL(route.request().url());
    assert.equal(url.searchParams.get("key"), "demo-guardian-test-key");
    const response = await route.fetch({url: `http://${host}:9099/${url.host}${url.pathname}${url.search}`});
    await route.fulfill({response});
  });
  await context.route("https://maps.googleapis.com/**", route => route.abort());
  await context.route("https://www.google.com/maps/dir/**", route =>
    route.fulfill({status: 200, contentType: "text/plain", body: "Directions verified locally."}));
  return {context, page: await context.newPage()};
}

async function volunteer(device, origin, email, {fromNearbyHelp = false} = {}) {
  await device.page.bringToFront();
  await signIn(device.page, origin, email, {fromNearbyHelp});
  if (!fromNearbyHelp) await at(device.page, origin, "/nearby-help");
  try {
    await shown(device.page, "No active requests", 60000);
  } catch (error) {
    console.error("Volunteer screen:", device.page.url(), await device.page.locator("body").ariaSnapshot());
    throw error;
  }
  await device.page.getByRole("switch", {name: /Available to help/}).click();
  await shown(device.page, "Update location and renew availability");
}

async function refresh(page) {
  await page.getByRole("button", {name: "Refresh requests"}).click();
}

async function checkWalkingRoute(device) {
  const {page, context} = device;
  const mapData = emulator + "/googleMapData";
  const destination = {lat: location.latitude + 0.003, lng: location.longitude};
  const operations = [];
  await context.route(mapData, async route => {
    const headers = {"access-control-allow-origin": "*", "access-control-allow-headers": "authorization,content-type"};
    if (route.request().method() === "OPTIONS") return route.fulfill({status: 204, headers});
    const request = route.request().postDataJSON().data;
    operations.push(request.operation);
    let result;
    switch (request.operation) {
    case "autocomplete":
      assert.equal(request.input, "Central Library");
      result = {predictions: [{place_id: "qa-library", description: "Central Library"}]};
      break;
    case "placeDetails":
      assert.equal(request.placeId, "qa-library");
      result = {result: {name: "Central Library", geometry: {location: destination}}};
      break;
    case "directions":
      assert.equal(request.mode, "walking");
      assert.deepEqual(request.destination.split(",").map(Number), [destination.lat, destination.lng]);
      result = {status: "OK", routes: [{overview_polyline: {points: "??"},
        warnings: ["A section of this walk has no sidewalk."],
        legs: [{distance: {text: "350 m"}, duration: {text: "5 min"}, start_address: "Start",
          end_address: "Central Library", steps: []}]}]};
      break;
    default:
      assert.fail(`Unexpected Maps operation ${request.operation}`);
    }
    return route.fulfill({headers, json: {result}});
  });
  try {
    await page.getByRole("button", {name: "Walking directions", exact: true}).click();
    await textOrLabel(page, "Search destination").click();
    await enterText(page, "Search for a destination", "Central Library");
    await page.getByRole("button", {name: "Central Library", exact: true}).click();
    await shown(page, "Route to Central Library");
    await shown(page, "A section of this walk has no sidewalk.");
    assert.deepEqual(operations, ["autocomplete", "placeDetails", "directions"]);
    const link = context.waitForEvent("request", {
      predicate: request => request.url().startsWith("https://www.google.com/maps/dir/"),
    });
    const [maps] = await Promise.all([link, page.getByRole("button", {name: "Open walking directions"}).click()]);
    const query = new URL(maps.url()).searchParams;
    assert.equal(query.get("travelmode"), "walking");
    assert.equal(query.get("dir_action"), "navigate");
    assert.deepEqual(query.get("destination").split(",").map(Number), [destination.lat, destination.lng]);
    for (const extra of context.pages().filter(candidate => candidate !== page)) await extra.close();
    await page.bringToFront();
    await page.getByRole("button", {name: "Set arrival check-in"}).click();
    await textOrLabel(page, "15 min").click();
    await shown(page, "Check-In Active");
    await shown(page, "To: Central Library");
    await page.getByRole("button", {name: "Back", exact: true}).click();
    await page.getByRole("button", {name: "View current check-in"}).click();
    await shown(page, "To: Central Library");
    await page.getByRole("button", {name: "I'm Safe", exact: true}).click();
    await shown(page, "How long until you arrive?");
  } finally {
    await context.unroute(mapData);
  }
}

async function checkAccountDeletion(browser, origin) {
  const {context, page} = await newDevice(browser, location);
  try {
    const email = await account();
    await at(page, origin, "/emergency");
    await tapSosThreeTimes(page);
    await shown(page, "EMERGENCY ACTIVE");
    await page.getByRole("button", {name: "I'm Safe - Cancel"}).click();
    await shown(page, "Emergency Mode");
    console.log("An unattended triple-tap countdown started SOS.");
    await at(page, origin, "/delete-account");
    await page.getByRole("button", {name: "Sign in to delete your account"}).click();
    await submitLogin(page, email, "delete-account");
    const deleteAccount = page.getByRole("button", {name: "Delete account", exact: true});
    await deleteAccount.click();
    await shown(page, "Permanently delete this account?");
    await page.getByRole("button", {name: "Cancel", exact: true}).click();
    await deleteAccount.click();
    const [receipt] = await Promise.all([
      page.waitForResponse(response => response.url() === emulator + "/requestAccountDeletion" &&
        response.request().method() === "POST", {timeout: 150000}),
      page.getByRole("button", {name: "Delete permanently", exact: true}).click(),
    ]);
    assert.equal(receipt.ok(), true);
    assert.equal((await receipt.json()).result?.accepted, true);
    await shown(page, "Deletion requested.");
    console.log("Signed-out account deletion link, sign-in return, and confirmed request verified in the app.");
  } finally {
    await context.close();
  }
}

async function run() {
  assert.equal(process.env.FIREBASE_AUTH_EMULATOR_HOST, `${host}:9099`);
  assert.equal(process.env.FIRESTORE_EMULATOR_HOST, `${host}:8080`);
  assert.equal(process.env.GCLOUD_PROJECT, "demo-guardian");
  await loadFirestoreRules();

  const server = await startWebServer();
  let browser;
  try {
    const origin = `http://${host}:${server.address().port}`;
    browser = await chromium.launch({
      headless: true, executablePath: process.env.GUARDIAN_BROWSER_PATH || undefined,
      ignoreDefaultArgs: ["--disable-popup-blocking"],
    });
    if (process.argv.includes("--account-deletion")) {
      await checkAccountDeletion(browser, origin);
      return;
    }
    if (process.argv.includes("--manual-emergency-text")) {
      await checkManualEmergencyText(browser, origin);
      return;
    }
    const [requester, first, second] = await Promise.all([
      newDevice(browser, location),
      newDevice(browser, {...location, latitude: location.latitude + 0.001}),
      newDevice(browser, {...location, latitude: location.latitude + 0.002}),
    ]);
    const [requesterEmail, firstEmail, secondEmail] = await Promise.all([account(), account(), account()]);
    let mapLoads = 0;
    await requester.context.route("https://maps.googleapis.com/maps/api/js?**", route => {
      assert.equal(new URL(route.request().url()).searchParams.get("key"), "emulator-maps-test-key");
      mapLoads++;
      return route.abort();
    });
    await at(requester.page, origin, "/auth/login/profile-setup");
    await requester.page.waitForURL(url => url.hash.startsWith("#/auth/login?") &&
      new URLSearchParams(url.hash.split("?")[1]).get("returnTo") === "/profile");
    await at(requester.page, origin, "/unavailable-bookmark");
    try {
      await shown(requester.page, "Page not found");
    } catch (error) {
      console.error("Unknown-route screen:", requester.page.url(),
        await requester.page.locator("body").ariaSnapshot());
      throw error;
    }
    await requester.page.getByRole("button", {name: "Open emergency tools"}).click();
    await requester.page.waitForURL("**/#/emergency");
    await requester.page.getByRole("button", {name: "Call emergency services", exact: true}).click();
    await shown(requester.page, "Local emergency number");
    await shown(requester.page, "United States (911)");
    await shown(requester.page, "India and European Union (112)");
    await requester.page.getByRole("button", {name: "Cancel", exact: true}).click();
    await textOrLabel(requester.page, "Local emergency number").waitFor({state: "detached"});
    await at(requester.page, origin, "/onboarding");
    for (const title of ["Community Protection", "Privacy First"]) {
      await requester.page.getByRole("button", {name: "Next", exact: true}).click();
      const heading = await textOrLabel(requester.page, title).elementHandle();
      try {
        await requester.page.waitForFunction(node => {
          const bounds = node.getBoundingClientRect();
          return node.isConnected && bounds.width > 0 &&
            Math.abs(bounds.left + bounds.width / 2 - window.innerWidth / 2) <= 2;
        }, heading);
      } finally {
        await heading.dispose();
      }
    }
    await requester.page.getByRole("button", {name: "Get Started", exact: true}).click();
    await requester.page.waitForURL("**/#/auth/login");
    console.log("Signed-out emergency dialing control and onboarding verified in the app.");
    const policyUrl = "https://guardian-policy.example/privacy";
    const policyResponse = await fetch(`${origin}/privacy.html`);
    assert.equal(policyResponse.status, 200);
    assert.match(policyResponse.headers.get("content-type"), /^text\/html/);
    const policy = await policyResponse.text();
    await requester.context.route(policyUrl, route => route.fulfill({
      contentType: "text/html", body: policy,
    }));
    const [policyPage] = await Promise.all([
      requester.context.waitForEvent("page"),
      requester.page.getByRole("button", {name: "Privacy policy"}).click(),
    ]);
    await policyPage.getByRole("heading", {name: "Guardian Privacy Policy"}).waitFor();
    assert.equal(policyPage.url(), policyUrl);
    assert.match(await policyPage.getByRole("link", {name: "kunalsingh2514@gmail.com"})
      .getAttribute("href"), /^mailto:.+@.+$/);
    await policyPage.getByRole("link", {name: "How to delete your Guardian account"}).click();
    assert.equal(new URL(policyPage.url()).hash, "#delete-account");
    await policyPage.getByRole("heading", {name: "Delete your Guardian account and data"}).waitFor();
    assert.equal(await policyPage.getByRole("link", {name: "Delete your Guardian account", exact: true})
      .getAttribute("href"), "/#/delete-account");
    assert.match(await policyPage.getByRole("link", {name: "email the Guardian developer to request deletion"})
      .getAttribute("href"), /^mailto:.+@.+\?subject=Guardian%20account%20deletion%20request$/);
    await policyPage.close();
    console.log("The configured privacy policy opened from the signed-out screen.");
    await requester.page.getByRole("button", {name: "Open emergency tools"}).click();
    await requester.page.waitForURL("**/#/emergency");
    await requester.page.getByRole("button", {name: "Call emergency services", exact: true}).waitFor();
    console.log("Sign-in opened the Emergency screen without an account.");
    await signIn(requester.page, origin, requesterEmail);
    await volunteer(first, origin, firstEmail, {fromNearbyHelp: true});
    console.log("A signed-out Nearby Help deep link returned to the request list after login.");
    await second.page.bringToFront();
    await signIn(second.page, origin, secondEmail);
    await at(second.page, origin, "/nearby-help");
    await shown(second.page, "No active requests");
    console.log("Emulator sign-in and helper opt-in verified in the app.");
    await checkContacts(requester.page, origin);
    console.log("Contact validation, persistence, editing, and removal verified in the app.");
    const viewport = requester.page.viewportSize();
    await requester.page.setViewportSize({...viewport, height: 1350});
    await at(requester.page, origin, "/safe-zones");
    await requester.page.getByRole("button", {name: "Add Zone", exact: true}).click();
    await enterText(requester.page, "Zone Name", "QA Safe Zone");
    await requester.page.getByRole("button", {name: "Current", exact: true}).click();
    await shown(requester.page, "Current location");
    await requester.page.getByRole("button", {name: "Add", exact: true}).click();
    await shown(requester.page, "QA Safe Zone");
    await requester.page.waitForFunction(() => Object.keys(localStorage)
      .some(key => key.includes("safe_zones_") && !key.endsWith("_guest") && localStorage.getItem(key)));
    await requester.page.reload({waitUntil: "domcontentloaded"});
    try {
      await shown(requester.page, "QA Safe Zone", 25000);
    } catch (error) {
      console.error("Safe Zones after reload:", requester.page.url(),
        await requester.page.locator("body").ariaSnapshot());
      throw error;
    }
    await requester.page.getByRole("switch").click();
    await shown(requester.page, "No enabled safe zones");
    console.log("Safe Zone creation, persistence, and disabling verified in the app.");
    await at(requester.page, origin, "/quick-actions");
    await shown(requester.page, "This build does not send automatic check-in texts.");
    try {
      await shown(requester.page, "How long until you arrive?");
      await requester.page.getByRole("button", {name: "15 min", exact: true}).click({timeout: 10000});
    } catch (error) {
      console.error("Quick Actions accessibility tree:", await requester.page.locator("body").ariaSnapshot());
      throw error;
    }
    await shown(requester.page, "Check-In Active");
    await requester.page.waitForFunction(() => {
      const key = Object.keys(localStorage).find(key => key.includes("check_in_"));
      if (!key) return false;
      window.initialCheckIn = localStorage.getItem(key);
      return true;
    });
    await requester.page.getByRole("button", {name: "+15 min", exact: true}).click();
    const extended = textOrLabel(requester.page, "29m remaining")
      .or(textOrLabel(requester.page, "30m remaining")).first();
    await extended.waitFor({state: "attached"});
    await requester.page.waitForFunction(() => {
      const key = Object.keys(localStorage).find(key => key.includes("check_in_"));
      return key && localStorage.getItem(key) !== window.initialCheckIn;
    });
    await requester.page.reload({waitUntil: "domcontentloaded"});
    await extended.waitFor({state: "attached"});
    await requester.page.getByRole("button", {name: "I'm Safe", exact: true}).click();
    await shown(requester.page, "How long until you arrive?");
    await requester.page.setViewportSize(viewport);
    console.log("The extended check-in timer survived reload and closed from the browser.");
    assert.equal(mapLoads, 0, "Maps is independent of browser startup");
    const previousLocationCalls = await requester.page.evaluate(() => window.guardianLocationCalls);
    await at(requester.page, origin, "/map");
    await shown(requester.page, "Could not load Google Maps.");
    assert.equal(await requester.page.evaluate(() => window.guardianLocationCalls), previousLocationCalls);
    await requester.page.getByRole("button", {name: "Use my location"}).click();
    await requester.page.waitForFunction(previous => window.guardianLocationCalls > previous, previousLocationCalls);
    console.log("The Safety Map requested location only after the user selected it.");
    assert.equal(mapLoads, 1);
    const retry = requester.page.waitForEvent("requestfailed", {
      predicate: request => request.url().startsWith("https://maps.googleapis.com/maps/api/js?"),
    });
    await requester.page.getByRole("button", {name: "Retry map"}).click();
    await retry;
    await shown(requester.page, "Could not load Google Maps.");
    assert.equal(mapLoads, 2);
    console.log("A Maps network failure exposed a retry and the SOS flow stayed available.");
    await checkWalkingRoute(requester);
    console.log("Walking directions showed the route warning, opened the correct Maps destination, and set an arrival check-in.");

    const create = emulator + "/requestNearbyHelp";
    let sosAttempts = 0;
    let interruptedNearbyRequest;
    await requester.context.route(create, async route => {
      sosAttempts++;
      if (route.request().method() === "POST") {
        interruptedNearbyRequest = {
          authorization: await route.request().headerValue("authorization"),
          body: route.request().postData(),
        };
      }
      await route.abort();
    });
    await requester.page.bringToFront();
    await at(requester.page, origin, "/dashboard");
    const homeSos = textOrLabel(requester.page, "Hold for countdown");
    await homeSos.scrollIntoViewIfNeeded();
    const homeButton = await homeSos.boundingBox();
    assert.ok(homeButton);
    await requester.page.mouse.move(homeButton.x + homeButton.width / 2, homeButton.y + homeButton.height / 2);
    await requester.page.mouse.down();
    try {
      await shown(requester.page, "SOS requested");
    } finally {
      await requester.page.mouse.up();
    }
    await requester.page.getByRole("button", {name: "Cancel countdown"}).click();
    assert.equal(sosAttempts, 0);
    console.log("Holding Home SOS opened the cancellable countdown.");
    await at(requester.page, origin, "/settings/sos");
    await shown(requester.page, "Trigger Methods");
    assert.equal(await requester.page.getByRole("switch", {name: /Shake to SOS/}).count(), 0);
    try {
      await requester.page.getByRole("button", {name: /Practise SOS triggers/})
        .click({position: {x: 80, y: 24}, timeout: 10000});
      const practiceTap = requester.page.getByRole("button", {name: "Tap three times to test"});
      await practiceTap.waitFor({timeout: 8000});
      for (let tap = 0; tap < 3; tap++) await practiceTap.click();
      await shown(requester.page, "Three taps detected");
      assert.equal(sosAttempts, 0);
      await requester.page.getByRole("button", {name: "Exit practice"}).click();
    } catch (error) {
      console.error("SOS practice accessibility tree:", await requester.page.locator("body").ariaSnapshot());
      throw error;
    }
    console.log("Practising three taps detected the gesture without dispatching SOS.");
    await at(requester.page, origin, "/emergency");
    const sos = label(requester.page, /^SOS$/);
    await tapSosThreeTimes(requester.page);
    await shown(requester.page, "SOS requested");
    await requester.page.getByRole("button", {name: "Cancel countdown"}).click();
    await requester.page.getByRole("button", {name: "Start SOS countdown"}).click();
    await requester.page.getByRole("tab", {name: "Home", exact: true}).click({timeout: 2000});
    await requester.page.waitForURL("**/#/dashboard");
    await shown(requester.page, "Sending SOS in");
    await requester.page.getByRole("button", {name: "Cancel countdown"}).click();
    assert.equal(sosAttempts, 0);
    console.log("The SOS countdown stayed visible and cancellable after changing tabs.");
    await at(requester.page, origin, "/emergency");

    await tapSosThreeTimes(requester.page);
    await shown(requester.page, "Request unconfirmed. Guardian will retry");
    assert.ok(interruptedNearbyRequest?.authorization && interruptedNearbyRequest.body);
    const [receipt] = await Promise.all([
      requester.page.waitForResponse(response => response.url() === emulator + "/closeNearbyHelp" &&
        response.request().method() === "POST", {timeout: 45000}),
      requester.page.getByRole("button", {name: "I'm Safe - Cancel", exact: true}).click(),
    ]);
    assert.equal((await receipt.json()).result?.closed, true);
    const lateCreate = await fetch(create, {
      method: "POST",
      headers: {authorization: interruptedNearbyRequest.authorization, "content-type": "application/json"},
      body: interruptedNearbyRequest.body,
    });
    assert.equal((await lateCreate.json()).error?.status, "FAILED_PRECONDITION");
    await shown(requester.page, "Emergency Mode");
    console.log("An interrupted Nearby Help request could not reopen after the user ended SOS.");

    await sos.scrollIntoViewIfNeeded();
    const hold = await sos.boundingBox();
    assert.ok(hold, "The SOS control needs to be visible after cancelling");
    await requester.page.mouse.move(hold.x + hold.width / 2, hold.y + hold.height / 2);
    await requester.page.mouse.down();
    try {
      await shown(requester.page, "EMERGENCY ACTIVE");
    } finally {
      await requester.page.mouse.up();
    }
    await shown(requester.page, "Request unconfirmed. Guardian will retry");
    await requester.context.unroute(create);
    await requester.context.route(create, route => {
      if (route.request().method() !== "POST") return route.continue();
      return route.fulfill({
        status: 429,
        headers: {"access-control-allow-origin": origin},
        json: {error: {status: "RESOURCE_EXHAUSTED", message: "Try again shortly.",
          details: {reason: "nearby-request-limit"}}},
      });
    });
    await shown(requester.page, "Nearby Help is temporarily limited after a recent request.", 45000);
    await requester.context.unroute(create);
    await shown(requester.page, "Request created.", 45000);
    console.log("SOS recovered automatically after a simulated connection failure and Nearby Help cooldown.");
    await requester.page.bringToFront();
    await requester.context.grantPermissions(["geolocation", "clipboard-read", "clipboard-write"], {origin});
    await requester.page.getByRole("button", {name: "Copy location link"}).click();
    await shown(requester.page, "Location link copied.");
    const mapPin = new URL(await requester.page.evaluate(() => navigator.clipboard.readText()));
    assert.equal(`${mapPin.origin}${mapPin.pathname}`, "https://maps.google.com/");
    assert.deepEqual(mapPin.searchParams.get("q").split(",").map(Number),
      [location.latitude, location.longitude]);
    await shown(requester.page, "Last recorded location");
    console.log("Emergency copied the SOS map pin and marked it as a recorded location.");

    await refresh(first.page);
    await first.page.bringToFront();
    await first.page.getByRole("button", {name: "I can help safely"}).click();
    await shown(first.page, "Waiting for another helper", 45000);
    assert.equal(await first.page.getByRole("button", {name: "Open Google Maps directions"}).count(), 0);
    await requester.page.bringToFront();
    await shown(requester.page, "1 volunteer accepted and is available nearby.", 45000);

    await refresh(second.page);
    await shown(second.page, "No active requests");
    await second.page.bringToFront();
    await second.page.getByRole("switch", {name: /Available to help/}).click();
    await shown(second.page, "I can help safely", 45000);
    await second.page.getByRole("button", {name: "I can help safely"}).click();
    console.log("A helper who opted in after the SOS could accept the same request.");
    await shown(second.page, "Waiting for the requester to share their exact pin.");
    await requester.page.bringToFront();
    await shown(requester.page, "2 volunteers accepted and are available nearby.", 45000);
    const statusCall = emulator + "/listNearbyHelp";
    await requester.page.route(statusCall, route => route.abort());
    try {
      await shown(requester.page, "Could not check current helper responses.", 45000);
      assert.equal(await textOrLabel(requester.page, "2 volunteers accepted and are available nearby.").count(), 0);
    } finally {
      await requester.page.unroute(statusCall);
    }
    await shown(requester.page, "2 volunteers accepted and are available nearby.", 45000);
    console.log("The Emergency screen updated as volunteers accepted and recovered from a failed status refresh.");
    await at(requester.page, origin, "/nearby-help");
    await requester.page.getByRole("button", {name: "Share exact pin with helper 1", exact: true}).click();
    await requester.page.getByRole("button", {name: "Share exact pin", exact: true}).click();
    await shown(requester.page, "Stop sharing exact pin");
    await first.page.bringToFront();
    await refresh(first.page);
    const directionsButton = first.page.getByRole("button", {name: "Open Google Maps directions"});
    await directionsButton.waitFor();
    const checkDestination = emulator + "/acceptNearbyHelp";
    await first.page.route(checkDestination, async route => {
      if (route.request().method() === "POST") {
        assert.equal(route.request().postDataJSON()?.data?.accept, false);
        await first.page.waitForFunction(() => !navigator.userActivation.isActive, null, {timeout: 12000});
      }
      await route.continue();
    });
    try {
      await Promise.all([
        first.page.waitForURL("https://www.google.com/maps/dir/**", {timeout: 20000}),
        directionsButton.click(),
      ]);
    } finally {
      await first.page.unroute(checkDestination);
    }
    const url = new URL(first.page.url());
    assert.equal(url.searchParams.get("destination"), `${location.latitude},${location.longitude}`);
    assert.equal(url.searchParams.get("travelmode"), "walking");
    assert.equal(first.context.pages().length, 1);
    await first.page.goBack({waitUntil: "domcontentloaded"});
    await first.page.waitForURL("**/#/nearby-help");
    await directionsButton.waitFor({timeout: 30000});
    console.log("The requester's exact-pin share opened Google Maps in the current tab and Back returned to Nearby Help.");

    const list = emulator + "/listNearbyHelp";
    const helperViewport = first.page.viewportSize();
    await first.page.setViewportSize({...helperViewport, height: 1200});
    await first.page.bringToFront();
    let failedLists = 0;
    await first.page.route(list, route => {
      failedLists++;
      return route.abort();
    });
    try {
      const failing = first.page.waitForEvent("requestfailed", {
        predicate: request => request.url() === list && request.method() === "POST",
        timeout: 20000,
      });
      await Promise.all([failing, refresh(first.page)]);
      await shown(first.page, "Showing the last confirmed update.", 20000);
    } catch (error) {
      console.error("Failed Nearby Help requests:", failedLists);
      console.error("Nearby Help accessibility tree:", await first.page.locator("body").ariaSnapshot());
      throw error;
    }
    assert.equal(await first.page.getByRole("button", {name: "Open Google Maps directions"}).isDisabled(), true);
    assert.equal(await textOrLabel(first.page, "No active requests").count(), 0);
    await first.page.unroute(list);
    await refresh(first.page);
    await textOrLabel(first.page, "Showing the last confirmed update.").waitFor({state: "detached"});
    await at(requester.page, origin, "/nearby-help");
    await shown(requester.page, "2 accepted helpers are currently available nearby.");
    const setAvailability = emulator + "/setHelperAvailability";
    await second.page.waitForFunction(() =>
      Object.keys(localStorage).some(key => key.includes("nearby_availability_")));
    await second.page.route(list, route => route.abort());
    await second.page.route(setAvailability, route => route.abort());
    await second.page.reload({waitUntil: "domcontentloaded"});
    await shown(second.page, "Showing your last confirmed availability.");
    const availability = second.page.getByRole("switch", {name: /Available to help/});
    assert.equal(await availability.isChecked(), true);
    assert.equal(await second.page.getByRole("button", {name: "Open Google Maps directions"}).count(), 0);
    await availability.click();
    await shown(second.page, "Turning off availability is pending.");
    assert.equal(await second.page.getByRole("switch", {name: /Available to help/}).isDisabled(), true);
    await second.page.reload({waitUntil: "domcontentloaded"});
    await shown(second.page, "Turning off availability is pending.");
    const confirmedOptOut = second.page.waitForResponse(response =>
      response.url() === setAvailability && response.request().method() === "POST" && response.ok(),
    {timeout: 45000});
    await second.page.unroute(list);
    await second.page.unroute(setAvailability);
    await confirmedOptOut;
    await shown(second.page, "No active requests");
    console.log("Offline volunteer opt-out worked after reopening and synced after reconnecting.");
    await refresh(first.page);
    await shown(first.page, "Waiting for another helper");
    assert.equal(await first.page.getByRole("button", {name: "Open Google Maps directions"}).count(), 0);
    await first.page.setViewportSize(helperViewport);
    console.log("A failed refresh kept prior requests visibly stale, and lost buddy availability hid directions.");

    await refresh(requester.page);
    await shown(requester.page, "2 accepted out of 2 matched helpers.");
    await shown(requester.page, "1 accepted helper is currently available nearby.");
    await shown(requester.page, "Two available helpers are needed before they can open directions.");
    console.log("The requester saw current helper availability fall when a volunteer opted out.");
    await second.page.getByRole("switch", {name: /Available to help/}).click();
    await shown(second.page, "I can help safely");
    assert.equal(await second.page.getByRole("button", {name: "Open Google Maps directions"}).count(), 0);
    await refresh(requester.page);
    await shown(requester.page, "1 accepted helper is currently available nearby.");
    await second.page.getByRole("button", {name: "I can help safely"}).click();
    await shown(second.page, "Waiting for the requester to share their exact pin.");
    await refresh(requester.page);
    await shown(requester.page, "2 accepted helpers are currently available nearby.");
    console.log("Turning availability back on required a new acceptance. The helper still needed the requester's pin share.");
    await at(requester.page, origin, "/settings");
    await shown(requester.page, "Privacy & Location");
    await requester.page.getByRole("button", {name: "Privacy policy"}).waitFor();
    await requester.page.mouse.move(190, 580);
    await requester.page.mouse.wheel(0, 480);
    await textOrLabel(requester.page, "SOS settings").click();
    await shown(requester.page, "Trigger Methods");
    console.log("Settings opens the SOS trigger controls.");
    await requester.page.getByRole("button", {name: "Back", exact: true}).click();
    await requester.page.mouse.move(190, 580);
    await requester.page.mouse.wheel(0, 900);
    await textOrLabel(requester.page, "Sign Out").click();
    await shown(requester.page, "Close your active SOS before signing out.");
    console.log("An active SOS blocks sign-out from Settings.");
    await textOrLabel(requester.page, "Delete Account").click();
    await requester.page.getByRole("button", {name: "Delete account", exact: true}).click();
    await shown(requester.page, "Close your active SOS first.");
    console.log("Settings opens account deletion and an active SOS blocks the request.");
    await at(requester.page, origin, "/emergency");

    const close = emulator + "/closeNearbyHelp";
    const lookup = emulator + "/listNearbyHelp";
    await requester.page.waitForFunction(() => Object.keys(localStorage)
      .some(key => key.includes("nearby_open_")));
    await requester.context.route(close, route => route.abort());
    await requester.context.route(lookup, route => route.abort());
    await requester.page.reload({waitUntil: "domcontentloaded"});
    await shown(requester.page, "Earlier Nearby Help request");
    await shown(requester.page, "Current status unconfirmed.");
    await requester.page.getByRole("button", {name: "Mark safe", exact: true}).click();
    await shown(requester.page, "Nearby Help closure pending");
    console.log("The requester sees the pending closure before reloading.");
    const diagnostics = [];
    requester.page.on("pageerror", error => diagnostics.push(error.message));
    requester.page.on("console", message => {
      if (["error", "warning"].includes(message.type())) diagnostics.push(message.text());
    });
    await requester.page.reload({waitUntil: "domcontentloaded"});
    try {
      await shown(requester.page, "Nearby Help closure pending");
    } catch (error) {
      const saved = await requester.page.evaluate(() =>
        Object.keys(localStorage).some(key => key.includes("nearby_close_")));
      console.error("Closure saved in browser storage:", saved, diagnostics);
      throw error;
    }
    const acknowledgement = requester.page.waitForResponse(
      response => response.url() === close && response.request().method() === "POST" && response.ok(),
      {timeout: 45000},
    );
    await requester.context.unroute(close);
    await requester.context.unroute(lookup);
    const closed = await (await acknowledgement).json();
    assert.equal(closed.result?.closed, true);
    await textOrLabel(requester.page, "Nearby Help closure pending").waitFor({
      state: "detached", timeout: 15000,
    });
    await first.page.bringToFront();
    const listing = first.page.waitForResponse(
      response => response.url() === emulator + "/listNearbyHelp" &&
        response.request().method() === "POST" && response.ok(),
      {timeout: 20000},
    );
    await refresh(first.page);
    const body = await (await listing).json();
    assert.deepEqual(body.result?.requests, []);
    try {
      await shown(first.page, "No active requests");
    } catch (error) {
      const labels = await first.page.locator("flt-semantics, [aria-label]").evaluateAll(nodes =>
        [...new Set(nodes.map(node => node.getAttribute("aria-label") || node.innerText).filter(Boolean))]
          .slice(-35));
      console.error("Helper UI after confirmed closure:", labels);
      throw error;
    }
    assert.equal(await first.page.getByRole("button", {name: "Open Google Maps directions"}).count(), 0);
    console.log("A prior SOS recovered offline after reload, and its queued closure survived another reload.");
    await checkManualEmergencyText(browser, origin);
    await checkAccountDeletion(browser, origin);

  } finally {
    await browser?.close();
    server.close();
  }
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
