import { z } from "zod";
import { HttpError, readCapped } from "./page.ts";

/**
 * Optional Norwegian grocery price estimation backed by Kassalapp's free API v1.
 *
 * Inactive (returns HTTP 503 `prices_unavailable`) unless `KASSALAPP_API_TOKEN` is configured
 * as a Worker secret. When active, caches normalised ingredient lookups in `PRICE_CACHE` for
 * 24 hours so repeated shopping lists stay well inside Kassalapp's free rate limits and
 * never send user-identifiable data upstream.
 */

export interface PriceEnv {
  KASSALAPP_API_TOKEN?: string;
  PRICE_CACHE?: Pick<KVNamespace, "get" | "put">;
}

const MAX_PRICE_REQUEST_BYTES = 64_000;
const MAX_UPSTREAM_LOOKUPS_PER_REQUEST = 20;
const PRICE_CACHE_TTL_SECONDS = 60 * 60 * 24;
const UPSTREAM_TIMEOUT_MS = 6_000;

const PREFERRED_CHAINS = new Set([
  "rema 1000", "kiwi", "meny", "coop extra", "extra", "coop obs", "obs",
  "coop prix", "coop mega", "spar", "eurospar", "bunnpris", "joker", "oda",
]);

const PriceRequestSchema = z.object({
  items: z.array(z.object({
    name: z.string().trim().min(1).max(120),
    quantity: z.number().positive().max(100_000).nullable().optional(),
    unit: z.string().max(24).optional(),
  })).min(1).max(60),
}).strict();

export interface StorePriceQuote {
  name: string;
  priceNOK: number | null;
  store: string | null;
  productName: string | null;
  unitPriceNOK: number | null;
  unit: string | null;
}

export interface BasketPriceEstimate {
  currency: "NOK";
  totalNOK: number;
  pricedCount: number;
  unpricedCount: number;
  cachedCount: number;
  items: StorePriceQuote[];
}

interface KassalProduct {
  name?: string;
  current_price?: number | { price?: number } | null;
  current_unit_price?: number | null;
  weight_unit?: string | null;
  store?: { name?: string } | null;
}

interface CachedQuote {
  priceNOK: number;
  store: string;
  productName: string;
  unitPriceNOK: number | null;
  unit: string | null;
}

/** Normalises an ingredient name into a stable, ASCII-safe cache key. */
export function normalizePriceKey(name: string): string {
  return name
    .trim()
    .toLowerCase()
    .replace(/\([^)]*\)/g, " ")
    .replace(/[^a-zæøå0-9]+/g, " ")
    .trim()
    .slice(0, 80);
}

function numericPrice(raw: KassalProduct["current_price"]): number | null {
  if (typeof raw === "number" && Number.isFinite(raw) && raw > 0) return raw;
  if (raw && typeof raw === "object" && typeof raw.price === "number" && Number.isFinite(raw.price) && raw.price > 0) {
    return raw.price;
  }
  return null;
}

/** Picks the lowest-priced in-stock Norwegian grocery match from a Kassalapp product array. */
export function selectBestMatch(products: KassalProduct[]): CachedQuote | null {
  const candidates: Array<CachedQuote & { preferred: boolean }> = [];
  for (const product of products) {
    const price = numericPrice(product.current_price);
    const store = product.store?.name?.trim();
    const productName = product.name?.trim();
    if (!price || !store || !productName) continue;
    // Skip absurdly low/high non-grocery noise.
    if (price < 2 || price > 2_000) continue;
    const unitPrice = typeof product.current_unit_price === "number" && Number.isFinite(product.current_unit_price) && product.current_unit_price > 0
      ? product.current_unit_price
      : null;
    candidates.push({
      priceNOK: Math.round(price * 100) / 100,
      store,
      productName: productName.slice(0, 120),
      unitPriceNOK: unitPrice ? Math.round(unitPrice * 100) / 100 : null,
      unit: product.weight_unit?.trim().slice(0, 16) || null,
      preferred: PREFERRED_CHAINS.has(store.toLowerCase()),
    });
  }
  if (candidates.length === 0) return null;
  const pool = candidates.some(c => c.preferred) ? candidates.filter(c => c.preferred) : candidates;
  pool.sort((a, b) => a.priceNOK - b.priceNOK);
  const { preferred: _ignored, ...best } = pool[0];
  return best;
}

async function fetchKassalProduct(query: string, token: string): Promise<CachedQuote | null> {
  const url = `https://kassal.app/api/v1/products?search=${encodeURIComponent(query)}&size=10&sort=price_asc`;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), UPSTREAM_TIMEOUT_MS);
  try {
    const response = await fetch(url, {
      headers: {
        authorization: `Bearer ${token}`,
        accept: "application/json",
      },
      signal: controller.signal,
    });
    if (!response.ok) return null;
    const body = await response.json() as { data?: KassalProduct[] };
    return selectBestMatch(Array.isArray(body.data) ? body.data : []);
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

export async function handlePriceEstimate(
  request: Request,
  env: PriceEnv,
  lookup: (query: string, token: string) => Promise<CachedQuote | null> = fetchKassalProduct,
): Promise<Response> {
  const token = env.KASSALAPP_API_TOKEN?.trim();
  if (!token) {
    return new Response(
      JSON.stringify({ error: "Store pricing is not configured.", code: "prices_unavailable" }),
      { status: 503, headers: { "content-type": "application/json; charset=utf-8" } },
    );
  }

  let parsed: z.infer<typeof PriceRequestSchema>;
  try {
    const bytes = await readCapped(new Response(request.body), MAX_PRICE_REQUEST_BYTES);
    parsed = PriceRequestSchema.parse(JSON.parse(new TextDecoder().decode(bytes)));
  } catch (error) {
    if (error instanceof HttpError) {
      return new Response(
        JSON.stringify({ error: "That request is too large.", code: "too_large" }),
        { status: error.status, headers: { "content-type": "application/json; charset=utf-8" } },
      );
    }
    return new Response(
      JSON.stringify({ error: "Malformed request.", code: "invalid_request" }),
      { status: 400, headers: { "content-type": "application/json; charset=utf-8" } },
    );
  }

  const resolved = new Map<string, CachedQuote | null>();
  let cachedCount = 0;
  let upstreamLookups = 0;

  for (const item of parsed.items) {
    const key = normalizePriceKey(item.name);
    if (!key || resolved.has(key)) continue;

    if (env.PRICE_CACHE) {
      const raw = await env.PRICE_CACHE.get(`v1:price:${key}`);
      if (raw) {
        try {
          resolved.set(key, JSON.parse(raw) as CachedQuote);
          cachedCount++;
          continue;
        } catch {
          // Ignore malformed cache entries and refetch.
        }
      }
    }

    if (upstreamLookups >= MAX_UPSTREAM_LOOKUPS_PER_REQUEST) {
      resolved.set(key, null);
      continue;
    }
    upstreamLookups++;
    const quote = await lookup(key, token);
    resolved.set(key, quote);
    if (quote && env.PRICE_CACHE) {
      await env.PRICE_CACHE.put(`v1:price:${key}`, JSON.stringify(quote), {
        expirationTtl: PRICE_CACHE_TTL_SECONDS,
      });
    }
  }

  let totalNOK = 0;
  let pricedCount = 0;
  let unpricedCount = 0;
  const items: StorePriceQuote[] = parsed.items.map(item => {
    const key = normalizePriceKey(item.name);
    const quote = key ? resolved.get(key) ?? null : null;
    if (quote) {
      totalNOK += quote.priceNOK;
      pricedCount++;
      return {
        name: item.name,
        priceNOK: quote.priceNOK,
        store: quote.store,
        productName: quote.productName,
        unitPriceNOK: quote.unitPriceNOK,
        unit: quote.unit,
      };
    }
    unpricedCount++;
    return {
      name: item.name,
      priceNOK: null,
      store: null,
      productName: null,
      unitPriceNOK: null,
      unit: null,
    };
  });

  const estimate: BasketPriceEstimate = {
    currency: "NOK",
    totalNOK: Math.round(totalNOK * 100) / 100,
    pricedCount,
    unpricedCount,
    cachedCount,
    items,
  };
  return new Response(JSON.stringify(estimate), {
    status: 200,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}
