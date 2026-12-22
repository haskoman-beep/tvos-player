// tools/atv_install.mjs against a fake atvloadly on 127.0.0.1: never touches a real server or device.
// Run: node --test tools/tests/atv_install_test.mjs   (Node 22 or newer, for the global WebSocket)
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const TOOL = join(dirname(fileURLToPath(import.meta.url)), "..", "atv_install.mjs");
const TV = { name: "Living room", device_class: "AppleTV", udid: "u1", ip: "127.0.0.2", mac_addr: "m1" };
const PHONE = { name: "Phone", device_class: "iPhone", udid: "u2", ip: "127.0.0.3", mac_addr: "m2" };

const frame = (text) => { const b = Buffer.from(text); return Buffer.concat([Buffer.from([0x81, b.length]), b]); };
const CLOSE = Buffer.from([0x88, 0x02, 0x03, 0xe8]);

/** Runs the tool; `messages` are sent over /ws/install, then the server closes the connection. */
async function install({ devices = [TV], accounts = [{ account: "a" }], messages = [], env = {} } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "atv-install-"));
  const ipa = join(dir, "Player-test.ipa");
  writeFileSync(ipa, "not a real ipa");
  const seen = [];
  const sockets = new Set();
  const server = createServer((req, res) => {
    seen.push(req.url);
    const data = { "/api/devices": devices, "/api/accounts": accounts, "/api/apps": [],
                   "/api/upload": [{ name: "Player", path: "/x.ipa", bundle_identifier: "b", version: "1" }] }[req.url];
    req.resume().on("end", () => res.end(JSON.stringify({ code: 200, data })));
  });
  server.on("connection", (s) => { sockets.add(s); s.on("close", () => sockets.delete(s)); });
  server.on("upgrade", (req, socket) => {
    seen.push(req.url);
    const key = createHash("sha1").update(req.headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest("base64");
    socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${key}\r\n\r\n`);
    socket.on("error", () => {});
    socket.once("data", () => { for (const m of messages) socket.write(frame(m)); socket.write(CLOSE); socket.end(); });
  });
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const child = spawn(process.execPath, [TOOL, ipa], {
    env: { PATH: process.env.PATH, ATV_BASE: `http://127.0.0.1:${server.address().port}`, ...env } });
  let out = "";
  child.stdout.on("data", (d) => { out += d; });
  child.stderr.on("data", (d) => { out += d; });
  const guard = setTimeout(() => child.kill("SIGKILL"), 8000);
  const code = await new Promise((r) => child.on("close", (c) => r(c)));
  clearTimeout(guard);
  for (const s of sockets) s.destroy();
  server.close();
  const log = join(dir, "INSTALLED.log");
  const recorded = existsSync(log) ? readFileSync(log, "utf8") : "";
  rmSync(dir, { recursive: true });
  return { code, out, seen, recorded };
}

test("success is recorded and exits 0", async () => {
  const r = await install({ messages: ["Installing", "Installation Succeeded"] });
  assert.equal(r.code, 0, r.out);
  assert.match(r.recorded, /Player-test\.ipa/);
});

test("a failed installation exits 1", async () => {
  const r = await install({ messages: ["Installation Failed"] });
  assert.equal(r.code, 1, r.out);
  assert.equal(r.recorded, "");
});

test("a connection closed without a result exits 1", async () => {
  const r = await install({ messages: ["Installing"] });
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /without a result/);
  assert.equal(r.recorded, "");
});

test("a phone with TV in its name is not taken for the Apple TV", async () => {
  const phone = { ...PHONE, name: "TV-Fernbedienung" };
  const only = await install({ devices: [phone] });
  assert.equal(only.code, 3, only.out);
  assert.ok(!only.seen.includes("/api/upload"), "nothing may be uploaded");
  const both = await install({ devices: [phone, TV], messages: ["Installation Succeeded"] });
  assert.match(both.out, /Device: Living room/);
});

test("another device is never used instead of the Apple TV", async () => {
  const r = await install({ devices: [PHONE] });
  assert.equal(r.code, 3, r.out);
  assert.ok(!r.seen.includes("/api/upload"), "nothing may be uploaded");
});

test("the Apple TV is found beside other devices", async () => {
  const r = await install({ devices: [PHONE, TV], messages: ["Installation Succeeded"] });
  assert.equal(r.code, 0, r.out);
  assert.match(r.out, /Living room/);
});

test("no stored account is a clear error before the upload", async () => {
  for (const accounts of [[], {}]) {
    const r = await install({ accounts });
    assert.equal(r.code, 1, r.out);
    assert.match(r.out, /No Apple ID account/);
    assert.ok(!r.seen.includes("/api/upload"));
  }
});

test("WAIT_MIN must be a number", async () => {
  const r = await install({ devices: [], env: { WAIT_MIN: "five" } });
  assert.equal(r.code, 2, r.out);
});
