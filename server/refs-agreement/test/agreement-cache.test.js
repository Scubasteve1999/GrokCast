import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { agreementCacheKey } from "../src/agreement-cache.js";
import worker from "../src/index.js";

const hi = readFileSync(new URL("./fixtures/hi-eas-apcp0254.grib2", import.meta.url));
const NOW = new Date("2026-12-24T19:10:00Z");
const KANSAS = "https://refs.example/v1/agreement?lat=37&lon=-97&tz=America/Chicago";

/** The Hawaii fixture with its grid origin moved to 35N 100W, so a CONUS point lands on it. */
const conus = (() => {
  const bytes = Buffer.from(hi);
  let section = 16;
  while (bytes[section + 4] !== 3) section += bytes.readUInt32BE(section);
  bytes.writeInt32BE(35_000_000, section + 38);
  bytes.writeInt32BE(260_000_000, section + 42);
  return bytes;
})();

function memoryKV() {
  const store = new Map();
  const puts = [];
  return {
    store,
    puts,
    get: async (key, type) => {
      const value = store.get(key) ?? null;
      return value != null && type === "json" ? JSON.parse(value) : value;
    },
    put: async (key, value, options) => {
      puts.push({ key, options });
      store.set(key, value);
    },
  };
}

/** Serves the moved fixture for every REFS and HRRR hour and counts NOAA requests. */
function stubNOAA(t, { down = false, hrrr = true } = {}) {
  const calls = { count: 0 };
  t.mock.timers.enable({ apis: ["Date"], now: NOW });
  t.mock.method(globalThis, "fetch", async (url) => {
    calls.count += 1;
    const isHrrr = url.includes("noaa-hrrr");
    if (down || (isHrrr && !hrrr)) return new Response("", { status: 404 });
    if (!url.endsWith(".idx")) return new Response(conus, { status: 206 });
    const end = Number(url.match(isHrrr ? /wrfsfcf(\d+)/ : /\.f(\d+)\./)[1]);
    if (isHrrr) {
      return new Response(`1:0:d=2026122419:APCP:surface:${end - 1}-${end} hour acc fcst:`);
    }
    return new Response(
      `1:0:d=2026122418:APCP:surface:${end - 1}-${end} hour acc fcst:prob >0.254:prob fcst 0/14:process=197`,
    );
  });
  return calls;
}

test("a repeat request in the same hour is served without touching NOAA", async (t) => {
  const calls = stubNOAA(t);
  const env = { ERA_NOTICE: memoryKV() };
  const first = await worker.fetch(new Request(KANSAS), env);
  assert.equal(first.status, 200);
  const body = await first.json();
  assert.deepEqual(body.sources.labels, ["REFS", "HRRR"]);
  assert.ok(calls.count > 0);
  assert.equal(env.ERA_NOTICE.puts.length, 1);
  assert.equal(env.ERA_NOTICE.puts[0].options.expirationTtl, 3600);

  const live = calls.count;
  const second = await worker.fetch(new Request(KANSAS), env);
  assert.equal(second.status, 200);
  assert.equal(second.headers.get("cache-control"), "public, max-age=600");
  assert.deepEqual(await second.json(), body);
  assert.equal(calls.count, live);

  t.mock.timers.setTime(NOW.getTime() + 3_600_000);
  await worker.fetch(new Request(KANSAS), env);
  assert.ok(calls.count > live);
});

test("the key separates place, time zone, hours and clock hour", () => {
  const key = agreementCacheKey(39.0, -95.01, "America/Chicago", 12, NOW);
  assert.equal(agreementCacheKey(39.005, -95.005, "America/Chicago", 12, NOW), key);
  const later = new Date(NOW.getTime() + 3_600_000);
  for (const other of [
    agreementCacheKey(39.1, -95.01, "America/Chicago", 12, NOW),
    agreementCacheKey(39.0, -95.11, "America/Chicago", 12, NOW),
    agreementCacheKey(39.0, -95.01, "America/Denver", 12, NOW),
    agreementCacheKey(39.0, -95.01, "America/Chicago", 6, NOW),
    agreementCacheKey(39.0, -95.01, "America/Chicago", 12, later),
  ]) {
    assert.notEqual(other, key);
  }
});

test("a KV failure still returns the live answer", async (t) => {
  stubNOAA(t);
  const fail = async () => {
    throw new Error("kv_down");
  };
  const response = await worker.fetch(new Request(KANSAS), {
    ERA_NOTICE: { get: fail, put: fail },
  });
  assert.equal(response.status, 200);
});

test("a REFS-only answer is not cached, so HRRR can join in the same hour", async (t) => {
  stubNOAA(t, { hrrr: false });
  const env = { ERA_NOTICE: memoryKV() };
  const response = await worker.fetch(new Request(KANSAS), env);
  assert.equal(response.status, 200);
  assert.deepEqual((await response.json()).sources.labels, ["REFS"]);
  assert.equal(env.ERA_NOTICE.puts.length, 0);

  t.mock.restoreAll();
  t.mock.timers.reset();
  stubNOAA(t);
  const next = await worker.fetch(new Request(KANSAS), env);
  assert.deepEqual((await next.json()).sources.labels, ["REFS", "HRRR"]);
  assert.equal(env.ERA_NOTICE.puts.length, 1);
});

test("an unavailable answer is not cached", async (t) => {
  stubNOAA(t, { down: true });
  const env = { ERA_NOTICE: memoryKV() };
  const response = await worker.fetch(new Request(KANSAS), env);
  assert.equal(response.status, 503);
  assert.equal(env.ERA_NOTICE.puts.length, 0);
});
