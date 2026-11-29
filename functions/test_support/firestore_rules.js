const assert = require("node:assert/strict");
const {readFile} = require("node:fs/promises");
const {resolve} = require("node:path");

const project = "demo-guardian";

async function loadFirestoreRules() {
  // Firebase CLI 14 starts the emulator without rules for multi-database projects.
  for (const [database, name] of [["(default)", "firestore.rules"], ["community", "community.rules"]]) {
    const content = await readFile(resolve(__dirname, "../..", name), "utf8");
    const response = await fetch(
      `http://127.0.0.1:8080/emulator/v1/projects/${project}/databases/${database}:securityRules`,
      {
        method: "PUT",
        headers: {"Content-Type": "application/json"},
        body: JSON.stringify({rules: {files: [{name, content}]}}),
      },
    );
    const result = await response.json();
    assert.equal(response.status, 200, JSON.stringify(result));
    assert.deepEqual(result.issues ?? [], []);
  }
}

module.exports = {loadFirestoreRules};
