const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const {test} = require("node:test");
const vm = require("node:vm");

const worker = fs.readFileSync(path.join(__dirname, "../../web/firebase-messaging-sw.js"), "utf8");

function loadWorker() {
  const shown = [];
  const opened = [];
  let onBackgroundMessage;
  let onClick;
  vm.runInNewContext(worker, {
    URL,
    importScripts() {
      assert.equal(typeof onClick, "function", "Register clicks before loading Firebase");
    },
    firebase: {
      messaging: () => ({onBackgroundMessage: callback => { onBackgroundMessage = callback; }}),
    },
    self: {
      location: {origin: "https://guardian.example"},
      addEventListener: (name, callback) => {
        assert.equal(name, "notificationclick");
        onClick = callback;
      },
      registration: {showNotification: async (title, options) => shown.push({title, ...options})},
      clients: {openWindow: async url => opened.push(url)},
    },
  });
  return {shown, opened, onBackgroundMessage, onClick};
}

test("the web worker shows only current Nearby Help pushes", async () => {
  const {shown, onBackgroundMessage} = loadWorker();
  await onBackgroundMessage({data: {type: "nearby_help", expiresAt: "bad"}});
  await onBackgroundMessage({data: {type: "nearby_help", expiresAt: String(Date.now() - 1)}});
  await onBackgroundMessage({data: {type: "unrelated", expiresAt: String(Date.now() + 60000)}});
  assert.equal(shown.length, 0);
  await onBackgroundMessage({data: {type: "nearby_help", expiresAt: String(Date.now() + 60000)}});
  assert.equal(shown.length, 1);
  assert.equal(shown[0].title, "Nearby help requested");
  assert.equal(shown[0].data.type, "nearby_help");
  assert.deepEqual(Object.keys(shown[0].data), ["type"]);
});

test("clicking a Nearby Help notification opens its page on Guardian's own origin", async () => {
  const {opened, onClick} = loadWorker();
  let closed = false;
  let stopped = false;
  let work;
  onClick({
    notification: {data: {type: "unrelated"}, close: () => assert.fail("Unrelated notification")},
    stopImmediatePropagation: () => assert.fail("Unrelated notification"),
    waitUntil: () => assert.fail("Unrelated notification"),
  });
  onClick({
    notification: {
      data: {type: "nearby_help", url: "https://another.example/"},
      close: () => { closed = true; },
    },
    stopImmediatePropagation: () => { stopped = true; },
    waitUntil: value => { work = value; },
  });
  await work;
  assert.equal(closed && stopped, true);
  assert.deepEqual(opened, ["https://guardian.example/#/nearby-help"]);
});
