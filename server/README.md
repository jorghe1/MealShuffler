# Recipe extraction service

One stateless Cloudflare Worker behind `POST /v1/recipes/extract`, plus the public share,
Bring!, privacy and support pages described below. No accounts, no database, no stored user
content.

It exists because the app's import paths were its weakest code: link import broke on
character encoding, user-agent blocking and any page without schema.org markup, and photo
import turned a cookbook page into twelve junk shopping-list rows. The app keeps its
on-device parsers as a fast path and only falls back to here, so an outage here degrades
import rather than breaking it.

## Why a server at all

The Anthropic API key cannot ship in the app. Anything inside an IPA is extractable, and a
leaked key is billed to you. The proxy also means the prompt can be fixed without an App
Store release, which matters for extraction quality far more than it sounds.

## What guards the model call

The model call is the only thing here that costs money, so two things stand in front of it.

**Only `application/json`.** Anything else is a 415 (`unsupported_media_type`) before the rate
limiters, the budget or the body are touched. A browser sends a cross-site `text/plain` POST
without a CORS preflight, so without this any web page could spend the shared daily budget from
its visitors' browsers. A JSON POST needs a preflight, and this Worker answers none.

**Rate limits, in order of how easy they are to dodge.** `X-Install-Id` is chosen by the
caller, so it is a courtesy limit — a fresh UUID per request walks straight past it. The
per-IP limiter is the one that holds. Both must pass. IPv6 callers are keyed by their /64
(`rateLimitAddressKey`): a phone or home connection is usually handed a whole /64 and could
otherwise rotate through it for fresh buckets. IPv4-mapped addresses count as the IPv4 address.

**A fetch that will not go where it should not.** `POST {"url": ...}` makes this endpoint
fetch an address somebody else picked, from our account. So: https only, no credentials in
the URL, no private, loopback, link-local, carrier-NAT or multicast addresses, no raw IPv6
literals, no `.local`/`.internal`/`localhost`, and no cloud metadata host — **re-checked on
every redirect hop**, because a public host answering `302 -> http://169.254.169.254/` is the
entire trick. Redirects are followed manually and capped at four. The body is read through a
cap rather than buffered whole, the content type must be HTML or plain text, and the whole
fetch has a 10-second timeout.

Page text is fenced inside a `<SOURCE-…>` block whose tag carries a fresh random suffix per
block, and the system prompt says everything up to the matching closing tag is data, not
instructions. Anything in the text shaped like a `SOURCE` tag (`</SOURCE>`, `< / source >`, an
unterminated `</SOURCE`) is defanged to square brackets first, so a page cannot close the fence
and continue as instructions. Structured output limits what a hostile page can do, but the
extracted name and steps land in somebody's meal library and their Reminders export, so the
fence is worth having.

## Deploy

```bash
cd server
npm ci
npx wrangler login
npx wrangler secret put ANTHROPIC_API_KEY
npx wrangler deploy
```

Then point the app at the deployed URL. The plist key `RecipeServiceBaseURL` now reads a
build setting rather than a hardcoded string, so the URL lives in `project.yml`:

```yaml
settings:
  base:
    RECIPE_SERVICE_BASE_URL: https://your-worker.workers.dev
```

or is passed per build, `xcodebuild ... RECIPE_SERVICE_BASE_URL=https://your-worker.workers.dev`.

**Setting the URL is not the whole switch, and that is deliberate.** There are two gates:

| Gate | Who sets it | What it means |
| --- | --- | --- |
| `RECIPE_SERVICE_BASE_URL` | the build | the feature exists at all |
| `online-extraction-enabled` | the household, in Settings | consent to send recipe text and photos off the device |

The Settings toggle (`OnlineExtractionSettingsView`) only appears once the build carries a
URL; before that the same row explains that recognition happens on-device. So after
deploying, expect the app to *still* use on-device parsing until someone opts in. That is
the correct order for a feature that sends someone's photos to a third party, not an
oversight -- do not collapse the two gates into one.
Leave it empty and the app stays on its on-device parsers, which is the correct behaviour
before the service exists. That is also the state the app shipped in, and it is why import
looked like it only ever extracted the name: every path fell back, and the fallbacks were
thin. They are no longer thin -- see the app README -- but this service still reads prose
better than they do, and it is the only path that reads a photo of a cookbook page as
anything but lines of text.

## Checks

```bash
npm run check        # tsc --noEmit, then the unit tests
npm run test:bundle  # run share-page tests against a real local Wrangler bundle
```

The 53 tests cover malformed and ambiguous requests, the JSON-only content type, multi-page
forwarding, null amounts, invalid output and output clipping, rate limits and IPv6 /64 keying,
actual body limits, the address rules, the redirect and size caps, the JSON-LD preference and the
source fence — the parts that can be got wrong quietly — plus the public pages below: payload
decoding with a decompression-bomb cap, the landing page's script run against a minimal DOM
(untrusted text stays text), and the Bring! list markup, and the privacy and support pages (language choice, contact line,
no external resources). They run on Node's built-in test
runner with runtime type stripping, so there is no build step and no test framework to
install. CI also starts the bundled Worker and repeats the 13 public-page tests against
the browser script it actually serves. Keep `keep_names = false`: serialized browser
functions must not depend on name-preservation helpers from the Worker bundle.
`tsconfig.json` covers `src/` only; the tests are checked by running them.

## Public pages

Stateless `GET` routes that never touch the model and never store anything.

| Route | What it is |
| --- | --- |
| `/s/rules`, `/s/recipes` | The landing page for a share link from the app. The payload is in the URL **fragment** (`#1.<base64url raw-DEFLATE JSON>`), which browsers never send to a server: this Worker serves one static page, and the page decodes the fragment itself, renders it with `textContent` only, and offers "Open in Meal Shuffler" (`mealshuffler://share/<kind>#…`). CSP allows only the Worker's own script. |
| `/s/app.js` | That page's script. It is built from the same `decodeSharePayload` and `renderShare` functions the tests run. |
| `/v1/bring/list?d=…` | The week's shopping list as schema.org `Recipe` markup, for Bring! to import. Bring only imports from a URL its own servers fetch, so this list *does* pass through here: it is decoded, echoed back with `Cache-Control: no-store` and `X-Robots-Tag: noindex`, and forgotten. The access log records a fixed route label, never the URL. The app says so in a confirmation before sending. |

| `/privacy`, `/support` | The privacy policy and support page, in English or Norwegian Bokmål: `?lang=en` / `?lang=nb`, otherwise from `Accept-Language` (`nb`, `no`, `nn` → Norwegian, else English). Static HTML, no script or external resources, `Cache-Control: public, max-age=3600` with `Vary: Accept-Language`, and indexable, since they carry no user content. The text is [`docs/PRIVACY.md`](../docs/PRIVACY.md), embedded in `src/info.ts`: change both together. Logged as `info_page`. |

Set `APP_STORE_URL` (an `https://apps.apple.com/…` address) to show a download button on share
pages to people without the app. Without it the page shows only "Open in Meal Shuffler".

Set `SUPPORT_EMAIL` (a `[vars]` entry, empty by default) to show a contact address on
`/privacy` and `/support`. Empty, or not a plausible address, and the pages say "Contact us
through the App Store page for Meal Shuffler", linked when `APP_STORE_URL` is set.

With the service unconfigured in the app, share links fall back to `mealshuffler://share/…`,
which works between phones that have the app; the Bring! list item is hidden.

## Request

```jsonc
POST /v1/recipes/extract
Content-Type: application/json
X-Install-Id: <the app's DeviceIdentity UUID>

// exactly one of:
{ "url": "https://..." }
{ "text": "pasted recipe text" }
{ "images": [{ "data": "...", "mediaType": "image/jpeg" }], "text": "Optional context" }
```

The single-image `imageBase64`/`imageMediaType` pair was retired in November 2026: no shipped
build ever sent it (0.7.1, the first build with a service address, sends `images`).

A request accepts one source and optional text context with images or a URL. Up to five images
are read together in page order. The app redraws photos in display orientation, resizes them to
1800 pixels on the longest edge and encodes JPEGs capped at 2 MB each. The server independently
validates the JSON and caps the actual streamed body at 15 MB. Missing ingredient amounts,
yields and times are null. Ingredient records also preserve originalText, section, upperQuantity,
packageQuantity and packageUnit. prepMinutes means total elapsed time; activeMinutes is separate.
The client always opens the result for review. Invalid output is rejected with HTTP 502.

`X-Install-Id` is not authentication. It is an abuse key, and a weak one — see above.

## Response

```jsonc
{
  "name": "Fiskegrateng",
  "subtitle": "Med gulrotsalat",
  "emoji": "🐟",
  "prepMinutes": 40,
  "servings": 4,
  "ingredients": [
    { "name": "Torskefilet", "quantity": 600, "unit": "g", "aisle": "meatAndFish" }
  ],
  "instructions": ["Sett stekeovnen på 200 grader."],
  "tags": ["fish"],
  "confidence": "high",
  "heroImageURL": "https://..."
}
```

The shape is enforced by the model's structured output, so the client decodes a known type
rather than parsing prose. Length caps on cosmetic fields (`subtitle` 200, `emoji` one emoji
of at most 16 UTF-16 units, `unit` 24, `originalText` 500, `section` 120, `packageUnit` 24) are
applied by clipping after parsing, not in the schema: the API does not enforce string length,
and a schema cap would make the SDK reject an otherwise good, already paid-for extraction. `tags` matters more than it looks: imported recipes previously
arrived untagged, so a rule like "fish on Tuesday" could never match one.

## Cost and tuning

Extraction runs the model in `EXTRACTION_MODEL` (Haiku 5.5 in production) at `effort: "low"` — filling a fixed schema is not
reasoning-heavy, and this endpoint is the app's only per-call cost.

The largest lever is upstream of the model, not the model itself. Page text sent for
extraction is capped at 40,000 characters, down from 120,000: that was roughly 30k tokens of
stripped navigation, cookie notices and comment threads to read a recipe occupying two. When
the page carries a `Recipe` JSON-LD block, that block is sent instead of the page — a few
hundred tokens rather than tens of thousands.

Prompt caching is deliberately **not** used: the system prompt is a few hundred tokens, well
under the minimum cacheable prefix, so a breakpoint there would do nothing but look diligent.

If extraction quality disappoints, raise `effort` to `"medium"` in `src/index.ts` before
reaching for anything else.

**Choosing the model.** `EXTRACTION_MODEL` (a `[vars]` entry; the default in `src/index.ts` is
the same `claude-haiku-5-5`, so a deploy that loses the variable does not move to a dearer
model) picks the model without a code change. `eval/recipes-nb.json` holds 24
Norwegian recipes with expected servings, ingredient counts, times and key amounts, and
`node eval/run-eval.mjs <base url> <label>` scores a deployment against them (each recipe is one
real model call, spaced for the rate limits; `--rescore <label>` re-scores a saved run). This
Worker has Durable Objects, so preview URLs are unavailable: try a model by deploying a version
with `--var EXTRACTION_MODEL:<model>` for the length of a run, then deploy the winner through
`wrangler.toml`. First run, 12 October 2026: `claude-opus-5` 98.8 % at 8.9 s a recipe, `claude-sonnet-5-5`
98.8 % at 5.1 s, `claude-haiku-5-5` 97.7 % at 4.2 s (its one miss left out a side dish written as
"til servering", which the prompt asks for). Production runs Haiku 5.5 since then, at about
1/20 of Sonnet's price. The set has no photo pages yet; add some before relying on Haiku for
cookbook photos, and switch back through `EXTRACTION_MODEL` if they read worse.

A policy decline is handled explicitly (`stop_reason: "refusal"` becomes a 422 the app shows
in plain language, and `ChainedRecipeExtractor` then falls back to on-device OCR). Server-side
`fallbacks` would reroute such a request to another model instead; it is not wired up because
it requires the beta messages endpoint rather than the `messages.parse` helper this uses, and
recipe text rarely trips policy. Worth revisiting if refusals ever show up in practice.

## Dependency note

`@anthropic-ai/sdk` must be recent enough to have `messages.parse` and `helpers/zod`, and
`zod` must be v4 — the helper's types require it. The pins were `^0.71.0` and `^3.25.0`, which
predate both, so the committed source could not have compiled. Nothing in CI was running
`tsc`; there is now.

## Before real users

- Update `PrivacyInfo.xcprivacy` and the App Store data disclosure. Recipe text and photos
  leave the device the moment this is switched on.
- Anthropic is a data processor for anything sent here. For EU users that needs a processing
  agreement in place before launch, not after.
- Nothing is logged or stored today beyond Cloudflare's own request metrics, and the error
  path logs an error's name and status rather than its message, which can carry the request
  back out with it. Keep it that way unless there is a reason not to, and say so in the
  privacy policy.
- **Request URLs must never be logged for `/v1/bring/list`**: the shopping list is in its
  query string. `wrangler.toml` sets `observability.redact_query_string = true` and
  `observability.logs.invocation_logs = false` (so `X-Install-Id` and `CF-Connecting-IP` are
  not kept either). Check the dashboard agrees after the first deploy, and do not add Logpush,
  a Tail Worker or zone request logs on a custom domain without stripping the query. The
  operator requirements at the top of [`docs/PRIVACY.md`](../docs/PRIVACY.md) list what the
  policy depends on.
- The per-IP limiter is a floor, not an identity. App Attest or DeviceCheck is the real
  answer if this ever gets popular enough to be worth abusing.


## September 10 operational controls

`MODEL_BUDGET` is a Durable Object binding with one transactional counter for the entire
deployment. `DAILY_MODEL_CALL_LIMIT` defaults to 200 attempted calls per UTC day; failed model
calls still consume a reservation. Invalid configuration or an unavailable budget service
fails closed. This limits calls, not a precise currency amount: token usage still affects cost.
The included migration creates `ModelBudget`; provision it along with the Worker before use.

A link that cannot be read answers with a code of its own, because the status alone would be
translated wrongly by the app: `page_unreachable` (502/504: not found, timed out, redirected too
often), `not_a_page` (415) and `page_too_large` (413, as opposed to `too_large` for the request
itself). `GET /` redirects to `/support`.

Each production request logs only `event`, HTTP `status` and `durationMs`. Unexpected errors
log their type/status, never recipe text, images, source URLs, IPs or request headers. Aggregate
those outcome and latency fields in Cloudflare logs for monitoring. Error responses include
stable `code` values for app localization.

The app's online-reading setting requires both a configured service URL and explicit opt-in.
The September 29 follow-up passes TypeScript, 34 unit tests, 13 bundled-page tests and a
production deployment dry run. Production upload remains blocked by missing Cloudflare
authentication. No live model-quality/cost benchmark is claimed.


### Development dependency override

Wrangler 4.143.0 pins Miniflare's Undici to 7.29.0. The package override selects
7.29.1 to address GHSA-3wwx-pv8p-q78v. Recheck this override when updating Wrangler;
the packaged Worker does not include this local development server dependency.
