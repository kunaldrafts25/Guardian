import {check} from "k6";
import execution from "k6/execution";
import http from "k6/http";

const origin = __ENV.GUARDIAN_LOAD_ORIGIN;
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(origin ?? "")) {
  throw new Error("Guardian load QA requires its isolated loopback server.");
}
const fixtures = JSON.parse(open(__ENV.GUARDIAN_LOAD_FIXTURE_FILE));
if (fixtures.length !== 24) throw new Error("Run with the synthetic Circle load fixture.");

export const options = {
  scenarios: {
    commute: {
      executor: "ramping-arrival-rate",
      startRate: 3,
      timeUnit: "1s",
      preAllocatedVUs: 18,
      maxVUs: 40,
      stages: [
        {target: 8, duration: "10s"},
        {target: 16, duration: "20s"},
        {target: 20, duration: "15s"},
        {target: 0, duration: "10s"},
      ],
    },
  },
  thresholds: {
    checks: ["rate==1"],
    http_req_failed: ["rate==0"],
    http_req_duration: ["p(95)<2000"],
    dropped_iterations: ["count==0"],
  },
};

function circle(actor, data) {
  return http.post(`${origin}/v1/circle`, JSON.stringify({data: {...data, expectedOwner: actor.uid}}), {
    headers: {Authorization: `Bearer ${actor.idToken}`, "Content-Type": "application/json"},
    tags: {name: `circle_${data.action}`},
    timeout: "8s",
  });
}

export default function () {
  const iteration = execution.scenario.iterationInTest;
  const {owner, friend, outsider, id} = fixtures[iteration % fixtures.length];
  const ownerList = circle(owner, {action: "list"});
  check(ownerList, {"owner sees the open request": res => res.status === 200 &&
    res.json("result.sent").some(item => item.id === id && item.state === "open")});
  if (Math.floor(iteration / fixtures.length) % 4 === 0) {
    const reply = circle(friend, {action: "reply", id, reply: "acknowledged"});
    check(reply, {"authorized acknowledgement leaves the request open": res =>
      res.status === 200 && res.json("result.reply") === "acknowledged" && res.json("result.state") === "open"});
  } else {
    const inbox = circle(friend, {action: "list"});
    check(inbox, {"selected contact sees the opted-in fix": res => res.status === 200 &&
      res.json("result.received").some(item => item.id === id && item.privateFix?.accuracy === 10)});
  }
  const otherInbox = circle(outsider, {action: "list"});
  check(otherInbox, {"unrelated synthetic account has no Circle request or fix": res =>
    res.status === 200 && res.json("result.received").length === 0});
}
