const assert = require("node:assert/strict");
const {createServer} = require("node:http");
const {readFile} = require("node:fs/promises");
const path = require("node:path");
const {chromium} = require("playwright-core");
const axePath = require.resolve("axe-core/axe.min.js");
const publicFiles = path.resolve(__dirname, "../../distribution/pages");
const assets = new Set(["index.html", "releases.html", "support.html", "privacy.html", "404.html", "style.css", "guardian-evening.jpg", "guardian-together.jpg"]);
const types = {html: "text/html; charset=utf-8", css: "text/css; charset=utf-8", jpg: "image/jpeg"};
async function run() {
  const server = createServer(async (request, response) => {
    const raw = new URL(request.url, "http://localhost").pathname.replace(/^\/guardian-downloads\//, "");
    const file = raw || "index.html";
    const known = assets.has(file);
    const asset = known ? file : "404.html";
    response.writeHead(known ? 200 : 404, {"Content-Type": types[asset.split(".").at(-1)]});
    response.end(await readFile(path.join(publicFiles, asset)));
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  const site = new URL(process.env.GUARDIAN_SITE_ORIGIN ?? `http://127.0.0.1:${server.address().port}/guardian-downloads/`);
  const browser = await chromium.launch({headless:true});
  try {
    const checkedLinks = new Map();
    const hashedLinks = new Set();
    for (const width of [320, 390, 768, 1024, 1440]) {
      const page = await browser.newPage({viewport:{width, height: 950}, reducedMotion: "reduce"});
      const failedAssets = [];
      page.on("response", response => {
        if (["stylesheet", "image"].includes(response.request().resourceType()) && !response.ok()) failedAssets.push(response.url());
      });
      for (const pageName of ["", "releases.html", "privacy.html", "support.html"]) {
        const address = new URL(pageName, site);
        const response = await page.goto(address.href, {waitUntil:"networkidle"});
        assert.equal(response.status(), 200);
        assert.equal(await page.getByRole("heading", {level: 1}).count(), 1);
        assert.ok(await page.getByRole("navigation", {name:"Main", exact:true}).isVisible());
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth > innerWidth), false, `Horizontal overflow on ${pageName} at ${width}`);
        if (width === 320 || width === 1440) {
          await page.addScriptTag({path: axePath});
          const violations = await page.evaluate(async () => {
            const results = await window.axe.run({runOnly: {type: "tag", values: [
              "wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa",
            ]}});
            return results.violations.map(({id, nodes}) => ({id, targets: nodes.map(node => node.target)}));
          });
          assert.deepEqual(violations, [], `Automated accessibility violations on ${pageName || "home"} at ${width}px`);
        }
        for (const image of await page.locator("main img").all()) {
          await image.scrollIntoViewIfNeeded();
          await image.evaluate(img => img.decode());
          assert.ok(await image.evaluate(img => img.naturalWidth > 0 && img.alt.length > 0));
        }
        for (const href of await page.locator("a[href]").evaluateAll(links => links.map(link => link.href))) {
          const url = new URL(href);
          if (url.origin !== site.origin) continue;
          checkedLinks.set(url.origin + url.pathname, null);
          if (url.hash) hashedLinks.add(url.href);
        }
        assert.equal(await page.locator('a[href$=".apk"]').count(), pageName === "releases.html" ? 1 : 0);
        if (pageName === "") {
          assert.ok(await page.getByText(/Free Android download/).isVisible());
          assert.equal(await page.locator(".hero-copy").getByRole("link", {name:"Download for Android", exact:true}).getAttribute("href"), "releases.html#download");
          const preview = await page.locator(".hero-image .phone").boundingBox();
          const hero = await page.locator(".hero-image").boundingBox();
          assert.ok(preview && hero && preview.y >= hero.y && preview.y + preview.height <= hero.y + hero.height, `App preview clipped at ${width}px`);
          await page.getByRole("link", {name:"See how an SOS works"}).click();
          await page.locator("summary").filter({hasText:"Choose who to alert"}).focus();
          await page.keyboard.press("Enter");
          assert.ok(await page.locator(".steps details[open]").getByText(/accepted your Guardian Circle invitation/).isVisible());
          assert.equal(await page.locator(".steps details[open]").count(), 1);
          await page.locator("summary").filter({hasText:"Ask a staffed desk"}).click();
          assert.ok(await page.locator(".steps details[open]").getByText(/public entrance/).isVisible());
          await page.locator("summary").filter({hasText:"What happens if there’s no internet?"}).click();
          assert.ok(await page.getByText(/Calls and texts still depend/).isVisible());
          assert.ok(await page.getByRole("link", {name:"112", exact:true}).isVisible());
          if (process.env.GUARDIAN_SITE_SCREENSHOTS && (width === 1440 || width === 390)) {
            await page.goto(address.href, {waitUntil:"networkidle"});
            await page.screenshot({path:path.join(process.env.GUARDIAN_SITE_SCREENSHOTS, "guardian-full-" + width + ".png"), fullPage:true});
          }
        }
        if (pageName === "releases.html") {
          assert.ok(await page.getByText("Public Android release", {exact:true}).isVisible());
          assert.equal(await page.getByRole("link", {name:"Download signed APK", exact:true}).getAttribute("href"),
            "https://github.com/kunaldrafts25/Guardian/releases/download/v3.0.0/Guardian-3.0.0-build10.apk");
          assert.equal(await page.getByRole("link", {name:"SHA-256 checksum", exact:true}).getAttribute("href"),
            "https://github.com/kunaldrafts25/Guardian/releases/download/v3.0.0/Guardian-3.0.0-build10.sha256");
        }
      }
      assert.deepEqual(failedAssets, []);
      await page.close();
    }
    const page = await browser.newPage();
    for (const url of checkedLinks.keys()) assert.equal((await page.request.get(url)).status(), 200, url);
    for (const url of hashedLinks) {
      await page.goto(url);
      const id = decodeURIComponent(new URL(url).hash.slice(1));
      assert.equal(await page.evaluate(target => Boolean(document.getElementById(target)), id), true, url);
    }
    const notFound = await page.goto(new URL("no-such-page/nested", site).href);
    assert.equal(notFound.status(), 404);
    assert.ok(await page.getByRole("link", {name:"Guardian home"}).isVisible());
    console.log(`Passed 4 pages at 5 widths, automated WCAG checks at 320 and 1440 px, image loads, keyboard and accordion controls, ${checkedLinks.size} page links, ${hashedLinks.size} jump links and custom 404.`);
  } finally { await browser.close(); server.close(); }
}
run().catch(error => {console.error(error);process.exitCode=1;});
