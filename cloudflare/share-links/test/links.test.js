import { test } from "node:test";
import assert from "node:assert/strict";
import {
  handle, LinkRecord, clientKey, randomCode, validTarget, validTtl, MAX_TTL,
} from "../src/links.js";

const TARGET = "https://some-quick-tunnel.trycloudflare.com/abcdefgh23456789/";
let clock = 1_000_000;

function storage() {
  const data = new Map();
  return {
    data,
    alarm: null,
    async get(k) { return data.get(k); },
    async put(k, v) { data.set(k, v); },
    async deleteAll() { data.clear(); },
    async setAlarm(t) { this.alarm = t; },
    async deleteAlarm() { this.alarm = null; },
  };
}

function limiter(max) {
  const counts = new Map();
  return {
    async limit({ key }) {
      counts.set(key, (counts.get(key) ?? 0) + 1);
      return { success: counts.get(key) <= max };
    },
  };
}

function environment() {
  const objects = new Map();
  return {
    objects,
    LINKS: {
      getByName(name) {
        if (!objects.has(name)) objects.set(name, new LinkRecord(storage(), () => clock));
        return objects.get(name);
      },
    },
    CREATE_LIMIT: limiter(10),
    MISS_LIMIT: limiter(20),
  };
}

function send(env, method, path, { body, token, ip = "203.0.113.1" } = {}) {
  const headers = { "cf-connecting-ip": ip };
  if (token) headers.authorization = `Bearer ${token}`;
  return handle(
    new Request(`https://loaf.muvex.dev${path}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    }),
    env,
  );
}

async function make(env, extra = {}) {
  const res = await send(env, "POST", "/share/api/links", {
    body: { target: TARGET, ttl: 3600 },
    ...extra,
  });
  assert.equal(res.status, 201);
  return res.json();
}

function assertPrivate(res) {
  assert.equal(res.headers.get("cache-control"), "no-store");
  assert.equal(res.headers.get("referrer-policy"), "no-referrer");
  assert.match(res.headers.get("x-robots-tag"), /noindex/);
}

test("only quick tunnel share URLs are accepted", () => {
  assert.ok(validTarget(TARGET));
  for (const bad of [
    "http://a.trycloudflare.com/abcdefgh23456789/",
    "https://a.trycloudflare.com/abcdefgh23456789",
    "https://a.trycloudflare.com/abcdefgh2345678/",
    "https://a.b.trycloudflare.com/abcdefgh23456789/",
    "https://a.trycloudflare.com.evil.example/abcdefgh23456789/",
    "https://evil.example/?x=https://a.trycloudflare.com/abcdefgh23456789/",
    "https://user@a.trycloudflare.com/abcdefgh23456789/",
    "https://a.trycloudflare.com:8443/abcdefgh23456789/",
    "https://a.trycloudflare.com/abcdefgh23456789/?next=x",
    "https://a.trycloudflare.com/abcdefgh23456789/\n",
    42,
  ]) {
    assert.ok(!validTarget(bad), String(bad));
  }
});

test("ttl is mandatory and bounded", async () => {
  const env = environment();
  assert.ok(validTtl(60) && validTtl(MAX_TTL));
  for (const ttl of [undefined, 0, 59, MAX_TTL + 1, "3600", 90.5]) {
    const res = await send(env, "POST", "/share/api/links", { body: { target: TARGET, ttl } });
    assert.equal(res.status, 400, String(ttl));
  }
});

test("codes are long, typable and distinct", () => {
  const codes = new Set(Array.from({ length: 200 }, () => randomCode()));
  assert.equal(codes.size, 200);
  for (const code of codes) assert.match(code, /^[a-hjkmnp-z2-9]{10}$/);
});

test("a new link redirects, in either case, with private headers", async () => {
  const env = environment();
  const link = await make(env);
  assert.equal(link.url, `https://loaf.muvex.dev/share/${link.code}`);
  for (const path of [link.code, `${link.code}/`, link.code.toUpperCase()]) {
    const res = await send(env, "GET", `/share/${path}`);
    assert.equal(res.status, 302);
    assert.equal(res.headers.get("location"), TARGET);
    assertPrivate(res);
  }
  assert.notEqual(env.objects.get(link.code).storage.data.get("link").tokenHash, link.token);
});

test("links lapse and the alarm clears them", async () => {
  const env = environment();
  const link = await make(env);
  const record = env.objects.get(link.code);
  assert.equal(record.storage.alarm, clock + 3600_000);
  clock += 3600_000;
  assert.equal((await send(env, "GET", `/share/${link.code}`)).status, 404);
  await record.expire();
  assert.equal(record.storage.data.size, 0);
});

test("updating and deleting need the edit token", async () => {
  const env = environment();
  const link = await make(env);
  const path = `/share/api/links/${link.code}`;
  const wrong = "0".repeat(64);
  assert.equal((await send(env, "DELETE", path)).status, 404);
  assert.equal((await send(env, "DELETE", path, { token: wrong })).status, 404);
  assert.equal((await send(env, "PUT", path, { token: wrong, body: { ttl: 600 } })).status, 404);
  const bad = { ttl: 600, target: "https://evil.example/" };
  assert.equal((await send(env, "PUT", path, { token: link.token, body: bad })).status, 400);
  const put = await send(env, "PUT", path, { token: link.token, body: { ttl: 600 } });
  assert.equal((await put.json()).expiresAt, Math.floor((clock + 600_000) / 1000));
  assert.equal((await send(env, "DELETE", path, { token: link.token })).status, 204);
  assert.equal((await send(env, "GET", `/share/${link.code}`)).status, 404);
});

test("creation is limited per address", async () => {
  const env = environment();
  for (let i = 0; i < 10; i++) await make(env, { ip: "198.51.100.1" });
  const res = await send(env, "POST", "/share/api/links", {
    body: { target: TARGET, ttl: 3600 },
    ip: "198.51.100.1",
  });
  assert.equal(res.status, 429);
  await make(env, { ip: "198.51.100.2" });
});

test("guessing gets an address blocked, including for real codes", async () => {
  const env = environment();
  const link = await make(env);
  const ip = "198.51.100.9";
  for (let i = 0; i < 20; i++) {
    assert.equal((await send(env, "GET", "/share/zzzzzzzzzz", { ip })).status, 404);
  }
  assert.equal((await send(env, "GET", "/share/zzzzzzzzzz", { ip })).status, 429);
  assert.equal((await send(env, "GET", `/share/${link.code}`, { ip })).status, 429);
  assert.equal((await send(env, "GET", `/share/${link.code}`)).status, 302);
});

test("IPv6 addresses are limited by /64", () => {
  assert.equal(clientKey("2001:db8:1:2:aaaa::1"), clientKey("2001:db8:1:2::9"));
  assert.notEqual(clientKey("2001:db8:1:2::1"), clientKey("2001:db8:1:3::1"));
  assert.equal(clientKey("2001:db8::1"), "2001:db8:0:0::/64");
});

test("health and plain http", async () => {
  const env = environment();
  assert.equal((await send(env, "GET", "/share/api/health")).status, 204);
  const read = await handle(new Request("http://loaf.muvex.dev/share/abcdefghjk"), env);
  assert.equal(read.headers.get("location"), "https://loaf.muvex.dev/share/abcdefghjk");
  const write = new Request("http://loaf.muvex.dev/share/api/links", { method: "POST" });
  assert.equal((await handle(write, env)).status, 403);
});
