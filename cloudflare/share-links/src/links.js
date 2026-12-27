// Short links for Loaf shares: loaf.muvex.dev/share/<code> redirects to the
// share's Cloudflare quick tunnel. Nothing here logs; targets grant access to
// the shared files.

export const MIN_TTL = 60;
export const MAX_TTL = 7 * 24 * 3600;
const CODE_LENGTH = 10;
// No 0/o or 1/l/i, so a code can be read out and typed.
const ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789";
const MAX_BODY = 1024;
const BLOCK_MS = 60_000;

// Anything looser would make this an open redirector.
const TARGET =
  /^https:\/\/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.trycloudflare\.com\/[a-z0-9]{16}\/$/;

export const validTarget = (t) => typeof t === "string" && TARGET.test(t);
export const validTtl = (t) => Number.isInteger(t) && t >= MIN_TTL && t <= MAX_TTL;

export function randomCode(length = CODE_LENGTH) {
  // Bytes past the last full multiple of the alphabet would skew the odds.
  const limit = 256 - (256 % ALPHABET.length);
  let code = "";
  while (code.length < length) {
    for (const b of crypto.getRandomValues(new Uint8Array(length * 2))) {
      if (b < limit && code.length < length) code += ALPHABET[b % ALPHABET.length];
    }
  }
  return code;
}

const hex = (bytes) => Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");

export async function hashToken(token) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token));
  return hex(new Uint8Array(digest));
}

/** One link's storage. The caller passes token hashes, never tokens. */
export class LinkRecord {
  constructor(storage, now = Date.now) {
    this.storage = storage;
    this.now = now;
  }

  /** The stored link unless it has lapsed; the alarm may not have run yet. */
  async live() {
    const link = await this.storage.get("link");
    return link && link.expiresAt > this.now() ? link : null;
  }

  async save(link) {
    await this.storage.put("link", link);
    await this.storage.setAlarm(link.expiresAt);
  }

  /** Returns the expiry time, or null when the code is taken. */
  async create(target, tokenHash, ttl) {
    if (await this.live()) return null;
    const expiresAt = this.now() + ttl * 1000;
    await this.save({ target, tokenHash, expiresAt });
    return expiresAt;
  }

  async update(tokenHash, ttl, target) {
    const link = await this.live();
    if (!link || link.tokenHash !== tokenHash) return null;
    const expiresAt = this.now() + ttl * 1000;
    await this.save({ ...link, target: target ?? link.target, expiresAt });
    return expiresAt;
  }

  async remove(tokenHash) {
    const link = await this.live();
    if (!link || link.tokenHash !== tokenHash) return false;
    await this.expire();
    return true;
  }

  async lookup() {
    return (await this.live())?.target ?? null;
  }

  async expire() {
    await this.storage.deleteAlarm();
    await this.storage.deleteAll();
  }
}

const HEADERS = {
  "Cache-Control": "no-store",
  "X-Robots-Tag": "noindex, nofollow",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
};

function reply(status, body, extra) {
  const headers = { ...HEADERS, ...extra };
  if (body === undefined) return new Response(null, { status, headers });
  if (typeof body === "string") {
    headers["Content-Type"] = "text/plain; charset=utf-8";
    return new Response(body, { status, headers });
  }
  headers["Content-Type"] = "application/json";
  return new Response(JSON.stringify(body), { status, headers });
}

const tooMany = () => reply(429, "Too many requests, try again in a minute", { "Retry-After": "60" });

/** An IPv6 visitor holds a whole /64, so that is what gets limited. */
export function clientKey(ip) {
  if (!ip.includes(":")) return ip;
  const [head, tail = ""] = ip.split("::");
  const groups = head ? head.split(":") : [];
  const rest = tail ? tail.split(":") : [];
  while (ip.includes("::") && groups.length + rest.length < 8) groups.push("0");
  return groups.concat(rest).slice(0, 4).join(":") + "::/64";
}

// The limiter only answers when it is charged, so a client that has run out is
// remembered here to stop its guesses before they reach storage.
const blocked = new Map();

function isBlocked(client) {
  const until = blocked.get(client);
  if (until === undefined) return false;
  if (until > Date.now()) return true;
  blocked.delete(client);
  return false;
}

async function miss(env, client) {
  const { success } = await env.MISS_LIMIT.limit({ key: client });
  if (success) return reply(404, "Link not found or expired");
  if (blocked.size > 10_000) blocked.clear();
  blocked.set(client, Date.now() + BLOCK_MS);
  return tooMany();
}

async function readBody(request) {
  if (Number(request.headers.get("content-length")) > MAX_BODY) return null;
  const text = await request.text();
  if (text.length > MAX_BODY) return null;
  try {
    const body = JSON.parse(text);
    return body && typeof body === "object" ? body : null;
  } catch {
    return null;
  }
}

async function create(request, env, client) {
  if (!(await env.CREATE_LIMIT.limit({ key: client })).success) return tooMany();
  const body = await readBody(request);
  if (!body || !validTarget(body.target) || !validTtl(body.ttl)) {
    return reply(400, "Bad target or ttl");
  }
  const token = hex(crypto.getRandomValues(new Uint8Array(32)));
  const tokenHash = await hashToken(token);
  for (let attempt = 0; attempt < 3; attempt++) {
    const code = randomCode();
    const expiresAt = await env.LINKS.getByName(code).create(body.target, tokenHash, body.ttl);
    if (expiresAt !== null) {
      const url = `${new URL(request.url).origin}/share/${code}`;
      return reply(201, { code, url, token, expiresAt: Math.floor(expiresAt / 1000) });
    }
  }
  return reply(503, "No free code");
}

/** Update and delete. A wrong token looks the same as a missing link. */
async function modify(request, env, client, code) {
  const token = /^Bearer ([0-9a-f]{64})$/.exec(request.headers.get("authorization") ?? "")?.[1];
  if (!token) return miss(env, client);
  const stub = env.LINKS.getByName(code);
  const tokenHash = await hashToken(token);
  if (request.method === "DELETE") {
    return (await stub.remove(tokenHash)) ? reply(204) : miss(env, client);
  }
  const body = await readBody(request);
  if (!body || !validTtl(body.ttl) || (body.target !== undefined && !validTarget(body.target))) {
    return reply(400, "Bad target or ttl");
  }
  const expiresAt = await stub.update(tokenHash, body.ttl, body.target);
  if (expiresAt === null) return miss(env, client);
  return reply(200, { expiresAt: Math.floor(expiresAt / 1000) });
}

export async function handle(request, env) {
  const url = new URL(request.url);
  const path = url.pathname;
  const { method } = request;
  if (url.protocol === "http:" && url.hostname !== "localhost") {
    url.protocol = "https:";
    // Only reads follow a redirect safely; a write has already leaked.
    return method === "GET" || method === "HEAD"
      ? reply(301, undefined, { Location: url.href })
      : reply(403, "Use https");
  }
  const client = clientKey(request.headers.get("cf-connecting-ip") ?? "unknown");

  if (path === "/share/api/health" && method === "GET") return reply(204);
  if (path === "/share/api/links") {
    return method === "POST" ? create(request, env, client) : reply(405, "Method not allowed");
  }
  if (isBlocked(client)) return tooMany();

  const api = /^\/share\/api\/links\/([a-z0-9]{10})$/.exec(path);
  if (api) {
    if (method !== "PUT" && method !== "DELETE") return reply(405, "Method not allowed");
    return modify(request, env, client, api[1]);
  }

  const visit = /^\/share\/([A-Za-z0-9]{10})\/?$/.exec(path);
  if (visit) {
    if (method !== "GET" && method !== "HEAD") return reply(405, "Method not allowed");
    const target = await env.LINKS.getByName(visit[1].toLowerCase()).lookup();
    // Checked again on the way out in case the rule tightens after storage.
    if (validTarget(target)) return reply(302, undefined, { Location: target });
  }
  return miss(env, client);
}
