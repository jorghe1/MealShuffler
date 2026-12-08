import { test } from "node:test";
import assert from "node:assert/strict";
import { handleRequest } from "../src/index.ts";
import { handlePriceEstimate, normalizePriceKey, selectBestMatch } from "../src/prices.ts";

const env = {
  MODEL_BUDGET: { idFromName: (name: string) => name as never, get: () => ({ fetch: async () => new Response(null, { status: 204 }) }) as never },
  ANTHROPIC_API_KEY: "unused-in-tests",
  RATE_LIMITER: { limit: async () => ({ success: true }) },
  IP_RATE_LIMITER: { limit: async () => ({ success: true }) },
};

function priceRequest(body: unknown, headers: Record<string, string> = { "content-type": "application/json" }) {
  return new Request("https://example.com/v1/prices/estimate", {
    method: "POST",
    body: JSON.stringify(body),
    headers,
  });
}

test("prices endpoint returns 503 prices_unavailable when KASSALAPP_API_TOKEN is unset", async () => {
  const response = await handleRequest(priceRequest({ items: [{ name: "Laks" }] }), env);
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), {
    error: "Store pricing is not configured.",
    code: "prices_unavailable",
  });
});

test("prices endpoint rejects non-JSON and malformed payloads cleanly", async () => {
  const badType = await handleRequest(priceRequest({ items: [{ name: "Laks" }] }, { "content-type": "text/plain" }), {
    ...env,
    KASSALAPP_API_TOKEN: "test-token",
  });
  assert.equal(badType.status, 415);

  const badBody = await handlePriceEstimate(priceRequest({ items: [] }), { KASSALAPP_API_TOKEN: "test-token" });
  assert.equal(badBody.status, 400);
});

test("selectBestMatch chooses the cheapest preferred Norwegian chain and filters noise", () => {
  assert.equal(normalizePriceKey("Laksefilet (400 g)"), "laksefilet");
  const best = selectBestMatch([
    { name: "Tiny noise", current_price: 0.5, store: { name: "Kiwi" } },
    { name: "Obscure shop", current_price: 49, store: { name: "Unknown Shop" } },
    { name: "Meny Laks", current_price: 149.9, store: { name: "Meny" } },
    { name: "Rema Laksefilet", current_price: 119.5, current_unit_price: 239, weight_unit: "kg", store: { name: "Rema 1000" } },
  ]);
  assert.deepEqual(best, {
    priceNOK: 119.5,
    store: "Rema 1000",
    productName: "Rema Laksefilet",
    unitPriceNOK: 239,
    unit: "kg",
  });
});

test("prices endpoint aggregates totals and reuses PRICE_CACHE KV", async () => {
  const kv = new Map<string, string>();
  let upstreamCalls = 0;
  const priceEnv = {
    KASSALAPP_API_TOKEN: "test-token",
    PRICE_CACHE: {
      get: async (key: string) => kv.get(key) ?? null,
      put: async (key: string, value: string) => { kv.set(key, value); },
    } as never,
  };
  const fakeLookup = async (query: string) => {
    upstreamCalls++;
    if (query === "laks") {
      return { priceNOK: 119.5, store: "Rema 1000", productName: "Laksefilet", unitPriceNOK: 239, unit: "kg" };
    }
    if (query === "poteter") {
      return { priceNOK: 29.9, store: "Kiwi", productName: "Poteter 1kg", unitPriceNOK: 29.9, unit: "kg" };
    }
    return null;
  };

  const first = await handlePriceEstimate(
    priceRequest({ items: [{ name: "Laks" }, { name: "Poteter" }, { name: "Ukjent krydder" }] }),
    priceEnv,
    fakeLookup,
  );
  assert.equal(first.status, 200);
  const firstBody = await first.json() as { totalNOK: number; pricedCount: number; unpricedCount: number; cachedCount: number };
  assert.equal(firstBody.totalNOK, 149.4);
  assert.equal(firstBody.pricedCount, 2);
  assert.equal(firstBody.unpricedCount, 1);
  assert.equal(firstBody.cachedCount, 0);
  assert.equal(upstreamCalls, 3);

  const second = await handlePriceEstimate(
    priceRequest({ items: [{ name: "laks" }, { name: "poteter" }] }),
    priceEnv,
    fakeLookup,
  );
  assert.equal(second.status, 200);
  const secondBody = await second.json() as { totalNOK: number; cachedCount: number };
  assert.equal(secondBody.totalNOK, 149.4);
  assert.equal(secondBody.cachedCount, 2);
  assert.equal(upstreamCalls, 3, "Both priced ingredients served from KV cache");
});

test("optional APP_ATTEST_REQUIRED rejects unattested extraction calls before model budget", async () => {
  const response = await handleRequest(
    new Request("https://example.com/v1/recipes/extract", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ text: "Soup" }),
    }),
    { ...env, APP_ATTEST_REQUIRED: "true" },
    async () => { throw new Error("must not call model"); },
  );
  assert.equal(response.status, 401);
  assert.equal((await response.json() as { code: string }).code, "attestation_required");
});
