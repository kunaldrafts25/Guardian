const assert = require("node:assert/strict");
const {test} = require("node:test");
const {startWorkers} = require("../standalone");

test("idle expiry scans back off while due Circle work and cleanup retries stay scheduled", async t => {
  t.mock.timers.enable({apis: ["Date", "setInterval"]});
  t.mock.method(console, "error", () => {});
  const queries = new Map();
  const deleted = [];
  const db = {
    collection(name) {
      return {
        where(field) {
          return {
            where() { return this; },
            limit(limit) {
              return {
                async get() {
                  const key = `${name}:${field}`;
                  const calls = (queries.get(key) ?? 0) + 1;
                  queries.set(key, calls);
                  if (field !== "expiresAt" || calls !== 1) return {docs: []};
                  if (name === "circleLimits") throw Error("temporary query failure");
                  const count = name === "circlePush" ? limit : name === "circlePairs" ? 1 : 0;
                  return {docs: Array.from({length: count}, () => ({
                    updateTime: "last-update",
                    ref: {async delete(options) {
                      assert.deepEqual(options, {lastUpdateTime: "last-update"});
                      if (name === "circlePairs") throw Error("temporary delete failure");
                      deleted.push(name);
                    }},
                  }))};
                },
              };
            },
          };
        },
      };
    },
  };
  const timer = startWorkers(db);
  t.after(() => clearInterval(timer));

  for (let tick = 1; tick <= 21; tick++) {
    t.mock.timers.tick(15_000);
    await new Promise(resolve => setImmediate(resolve));
    if (tick === 5) {
      assert.equal(queries.get("venueRequests:expiresAt"), 1);
      assert.equal(queries.get("circleLimits:expiresAt"), 2);
      assert.equal(queries.get("circlePairs:expiresAt"), 2);
      assert.equal(queries.get("circlePush:expiresAt"), 2);
    }
  }
  assert.equal(queries.get("venueRequests:expiresAt"), 2);
  assert.equal(queries.get("circleRequests:backupAt"), 21);
  assert.equal(queries.get("circleRequests:nextPushAt"), 21);
  assert.equal(queries.get("accountDeletions:pending"), 21);
  assert.equal(deleted.length, 25);
});
