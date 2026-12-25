/**
 * Finished agreement payloads, one per place per UTC hour.
 * Shares the ERA_NOTICE namespace; the "agreement:" prefix keeps clear of its "current" key.
 * Any KV failure is a miss. The live extract still answers.
 */

const CELL_DEGREES = 0.03; // about 3 km
const TTL_SECONDS = 3600;

function cell(degrees) {
  return Math.round(degrees / CELL_DEGREES);
}

export function agreementCacheKey(lat, lon, timeZone, hours, now) {
  const hour = now.toISOString().slice(0, 13);
  return `agreement:${hour}:${cell(lat)}:${cell(lon)}:${timeZone}:${hours}`;
}

export async function readCachedAgreement(env, key) {
  try {
    return (await env?.ERA_NOTICE?.get(key, "json")) ?? null;
  } catch {
    return null;
  }
}

export async function writeCachedAgreement(env, key, payload) {
  try {
    await env?.ERA_NOTICE?.put(key, JSON.stringify(payload), { expirationTtl: TTL_SECONDS });
  } catch {
    // The answer is already computed; a failed write only costs the next request.
  }
}
