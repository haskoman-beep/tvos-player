// Uploads an IPA to atvloadly and installs it on the Apple TV, using the Apple ID account stored in atvloadly
// (no password here).
//
//   ATV_BASE=<atvloadly address> [APP_ID=<n>] [WAIT_MIN=<n>] node tools/atv_install.mjs <ipa> [display name]
//   node tools/atv_install.mjs --check <ipa>
//
// ATV_BASE    atvloadly web address, e.g. http://<host>:5533. Required, there is no default.
// APP_ID      update this atvloadly entry; otherwise the entry with the same bundle ID on the same device, else a new one.
// WAIT_MIN    minutes to wait for a sleeping Apple TV to become visible (default 0).
// display name defaults to "Player".
//
// --check prints the SHA-256 of the IPA without any network access. When a file SHA256SUMS lies beside the IPA and
// lists its base name, the hash is compared with that entry. The install path runs the same check first and, after
// "Installation Succeeded", appends "<ISO time>\t<base name>\t<sha256>" to INSTALLED.log beside the IPA.
//
// Exit codes: 0 ok · 1 install failed, timeout, connection error or closed without a result, no account stored
//             2 usage (IPA or ATV_BASE missing, WAIT_MIN no number)
//             3 no Apple TV visible · 4 SHA-256 does not match SHA256SUMS
import { appendFileSync, existsSync, readFileSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { basename, dirname, join } from "node:path";

const args = process.argv.slice(2);
const checkOnly = args[0] === "--check";
const ipaPath = checkOnly ? args[1] : args[0];
const name = (checkOnly ? undefined : args[1]) || "Player";

const usage = "usage: ATV_BASE=<atvloadly address> node tools/atv_install.mjs <ipa> [display name]\n"
  + "       node tools/atv_install.mjs --check <ipa>";

if (!ipaPath) { console.error(`IPA path missing\n${usage}`); process.exit(2); }
if (!existsSync(ipaPath) || !statSync(ipaPath).isFile()) { console.error(`IPA not found: ${ipaPath}`); process.exit(2); }

/** SHA-256 of the IPA; compared with SHA256SUMS beside it when that file lists the IPA. Exits 4 on a mismatch. */
function checkIpa(path) {
  const sha = createHash("sha256").update(readFileSync(path)).digest("hex");
  const base = basename(path);
  console.log(`SHA-256 ${sha}  ${base}`);
  const sums = join(dirname(path), "SHA256SUMS");
  if (!existsSync(sums)) { console.log("No SHA256SUMS beside the IPA, nothing to compare."); return sha; }
  // sha256sum format: "<hex>  <name>" (text) or "<hex> *<name>" (binary).
  const entry = readFileSync(sums, "utf8").split(/\r?\n/)
    .map((line) => line.match(/^([0-9a-fA-F]{64}) [ *](.+)$/))
    .find((m) => m && m[2] === base);
  if (!entry) { console.log(`SHA256SUMS does not list ${base}, nothing to compare.`); return sha; }
  if (entry[1].toLowerCase() !== sha) {
    console.error(`SHA-256 mismatch: SHA256SUMS lists ${entry[1].toLowerCase()}`);
    process.exit(4);
  }
  console.log("SHA-256 matches SHA256SUMS.");
  return sha;
}

if (checkOnly) { checkIpa(ipaPath); process.exit(0); }

const BASE = (process.env.ATV_BASE || "").replace(/\/+$/, "");
if (!BASE) { console.error(`ATV_BASE is not set: give the atvloadly address\n${usage}`); process.exit(2); }

const waitMin = Number(process.env.WAIT_MIN || 0);
if (!Number.isFinite(waitMin) || waitMin < 0) { console.error(`WAIT_MIN is not a number of minutes: ${process.env.WAIT_MIN}`); process.exit(2); }

const sha = checkIpa(ipaPath);

const j = async (r) => { const x = await r.json(); if (x.code !== 200) throw new Error(JSON.stringify(x)); return x.data; };

// A sleeping Apple TV is invisible to atvloadly: wait up to WAIT_MIN minutes (default 0).
let dev;
for (let t = 0; ; t++) {
  const devices = await j(await fetch(`${BASE}/api/devices`));
  dev = devices.find((d) => d.device_class ? d.device_class === "AppleTV" : /tv/i.test(d.name));   // the name counts only without a class
  if (dev) break;
  if (t * 0.5 >= waitMin) { console.error("No Apple TV visible (asleep?). Wake the Apple TV and start again."); process.exit(3); }
  if (t === 0) console.log(`No Apple TV visible, waiting up to ${waitMin} min ...`);
  await new Promise((r) => setTimeout(r, 30000));
}
const accounts = await j(await fetch(`${BASE}/api/accounts`));
const account = Array.isArray(accounts) ? (accounts[0]?.account || accounts[0]?.email) : Object.keys(accounts || {})[0];
if (!account) { console.error("No Apple ID account stored in atvloadly. Add one there and start again."); process.exit(1); }
console.log(`Device: ${dev.name} (${dev.ip}) · account stored: yes`);

const fd = new FormData();
fd.append("files", new Blob([readFileSync(ipaPath)]), basename(ipaPath));
const up = await j(await fetch(`${BASE}/api/upload`, { method: "POST", body: fd }));
const ipa = Array.isArray(up) ? up[0] : up;
console.log(`Uploaded: ${ipa.name} → ${ipa.path} (${ipa.bundle_identifier} ${ipa.version})`);

// Update the existing atvloadly entry instead of adding a second one:
// APP_ID forces an ID, otherwise look for the same bundle ID on the same device; 0 = new entry.
let appId = Number(process.env.APP_ID || 0);
if (!appId && ipa.bundle_identifier) {
  const apps = await j(await fetch(`${BASE}/api/apps`)).catch(() => []);
  const hit = (Array.isArray(apps) ? apps : []).filter((a) => a.bundle_identifier === ipa.bundle_identifier && a.udid === dev.udid);
  if (hit.length > 1) console.log(`Note: ${hit.length} entries with this bundle ID, taking the oldest.`);
  if (hit.length) appId = Math.min(...hit.map((a) => a.ID));
}
console.log(appId ? `Updating entry ${appId}` : "New entry");

const payload = {
  ID: appId, ipa_name: ipa.name || name, ipa_path: ipa.path, device: dev.mac_addr || "",
  device_class: dev.device_class || "AppleTV", udid: dev.udid, account, password: "",
  icon: ipa.icon || "", bundle_identifier: ipa.bundle_identifier || "", version: ipa.version || "",
  custom_name: name, remove_extensions: false, custom_identifier: "", custom_icon_path: "",
  signing_mode: "apple_id", signing_identity_id: 0, allow_missing_entitlements: false,
  revoke_certificate_serial: "", source: undefined,
};

/** One line per successful install, beside the IPA, so a rollback knows what ran before. */
function recordInstall() {
  const log = join(dirname(ipaPath), "INSTALLED.log");
  appendFileSync(log, `${new Date().toISOString()}\t${basename(ipaPath)}\t${sha}\n`);
  console.log(`Recorded in ${log}`);
}

const ws = new WebSocket(BASE.replace(/^http/, "ws") + "/ws/install");
const timer = setTimeout(() => { console.error("Timeout"); process.exit(1); }, 10 * 60 * 1000);
ws.onopen = () => ws.send(JSON.stringify({ t: 1, d: JSON.stringify(payload) }));
ws.onmessage = (e) => {
  const s = String(e.data);
  if (s.includes("sealing regular file")) return;
  process.stdout.write(s.endsWith("\n") ? s : s + "\n");
  if (s.includes("Installation Succeeded")) { clearTimeout(timer); recordInstall(); console.log("OK"); process.exit(0); }
  if (s.includes("Installation Failed")) { clearTimeout(timer); process.exit(1); }
};
ws.onerror = (e) => { console.error("WebSocket error", e.message || e); process.exit(1); };
// Success and failure exit above; anything else that ends the connection left the old app in place, or an unknown state.
ws.onclose = () => { clearTimeout(timer); console.error("Connection closed without a result: not installed, or unknown."); process.exit(1); };
