"use strict";

const [id, code] = window.location.hash.slice(1).split(".");
const statusText = document.querySelector("#status");
const responsePanel = document.querySelector("#response");
const quiet = {
  any: "Contact the person who sent you this request.",
  text: "Text the sender. They asked for text only.",
  noCall: "The sender asked you not to call them.",
  noReply: "The sender cannot safely reply.",
};

async function send(reply) {
  responsePanel.hidden = true;
  statusText.textContent = "Checking this link…";
  try {
    const response = await fetch("/v1/circleGuest", {
      method: "POST", headers: {"Content-Type": "application/json"},
      body: JSON.stringify({data: {id, code, reply}}),
    });
    if (!response.ok) throw new Error();
    const {result} = await response.json();
    if (result.recorded || result.replied) {
      statusText.textContent = "A reply was recorded. Only the sender can mark themselves safe.";
      window.history.replaceState(null, "", "/circle");
    } else {
      statusText.textContent = "Stay with me. " + quiet[result.quiet];
      responsePanel.hidden = false;
    }
  } catch {
    statusText.textContent = "This request expired, was closed, or could not be reached.";
    if (reply) responsePanel.hidden = false;
  }
}

if (id && code) {
  responsePanel.addEventListener("click", event => {
    if (event.target instanceof HTMLButtonElement) void send(event.target.value);
  });
  void send();
} else {
  statusText.textContent = "Open the full link the sender shared with you.";
}
