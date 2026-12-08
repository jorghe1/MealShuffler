# Roadmap

The one status and backlog file. What shipped, what is next, and what is parked. Dated
reviews and implementation reports from September 2026 are kept in [history/](history/) as
records; this file replaces them as the current status.

How the code is organised: [ARCHITECTURE.md](ARCHITECTURE.md). Store listing:
[APP_STORE.md](APP_STORE.md).

---

## Shipped in 0.5.0

0.5.0 is the first release meant for the App Store. It is local-first: no account, no
backend required, recipe service and iCloud sharing off.

### Phase 1 — release blockers (90972f1)

- **Privacy.** Privacy manifests for the app, widget and share extension (App Group reason
  `1C8F.1`, install id declared, all listed as bundle resources). Missing photo-library and
  camera usage strings added in both languages. In-app privacy page,
  [PRIVACY.md](PRIVACY.md), and `/privacy` + `/support` pages on the Worker.
- **Online recipe reading is opt-in.** Off by default, names Anthropic, asks once before it
  is turned on.
- **Worker hardening.** Non-JSON extraction requests rejected (415) before any budget is
  spent; IPv6 rate limits keyed on the /64; random per-request fence around untrusted page
  text; overlong model output clamped after parsing.
- **Rule parser rewrite.** `IngredientVocabulary` knows Norwegian and English food words,
  their forms, what they find on the shelf and their category ("laks" is also fish). Clauses
  split at "men/but" and "og/and"; negated limits, several banned foods, compounds,
  inflections, "-fri" words, "hver 2. fredag", member dislikes and one-letter typos are read.
  Every reading reports what each word did, what was ignored and the alternative readings.
- iCloud household sharing is off behind `FeatureFlags.householdSyncEnabled`.

### Phase 2 — reliability while the app is closed (e969fad)

- One shared store (`AppStoreHost`) for the scene, notification actions and background
  refresh. "Vi lagde den" from the lock screen is recorded on a cold launch.
- `AppRouter`: reminders, the widget and links open the right tab.
- `BGAppRefreshTask` turns the week over and reschedules reminders when the app is not
  opened. An unplanned week gets one plain reminder on its first evening as a fallback.
- Still at most one notification a day, but merged rather than dropped: shopping day carries
  tonight's dinner, the empty-next-week nudge rides on the last day's reminder, and the
  evening before a freezer dinner says to take it out.
- Widget timeline with an entry at every midnight until the week turns.

### Phase 3 — four tabs and redesign (0a0bd35)

- Tabs **Uke · Retter · Handle · Familie**, bound to the router.
- Week: tonight card, seven compact rows (one-tap lock, swipe to redraw), rule chips, this/next
  week switch, one "Stokk N dager" button with the rows spinning and landing.
- Husregler: what the rules decide as a week strip, the composer that highlights what it
  understood and asks about ambiguous foods, rules grouped by kind with Må/Helst.
- Retter: photo grid, filters, "Lengst siden sist", freezer, five import sources.
- Handle: progress, quick add with aisle guessing, folded bought/at-home items, one ⋯ menu.
- Familie: household, portions, tastes, reminders and sharing; settings behind a gear.
- Design tokens and three button styles in `AppTheme` (see [DESIGN.md](../DESIGN.md)).

Decisions, the import model choice, the launch checklist and what comes later are collected
in [PRODUCT_DIRECTION.md](PRODUCT_DIRECTION.md).

## Added in 0.9.0

Full **Proven · Better · New** pass over the app and Worker: UX polish, new daily-magic
features, architectural cleanup, and optional zero-cost foundations for the multi-week bets.

- **New — 1-tap leftovers ("Cook double for tomorrow").** One tap in the day sheet doubles
  today's servings for tomorrow's diners, sets tomorrow to leftovers from today, locks both,
  rescales the shopping list, and supports undo.
- **New — "Use up what's in the fridge" (`UseUpSheet`).** Accessible directly from the Week
  rule strip and from House rules: type or pick an ingredient, preview matching library
  dinners, pick one onto a day, or add a one-week-only soft rule and shuffle.
- **Better — UI, UX & dark mode.** Fixed dark-mode swipe contrast on `"Already have it"` in
  the shopping list (`AppTheme.swipeAction`); rendered extracted `Ingredient.section` headers
  in recipe detail and cook mode; displayed hands-on `activeMinutes` in recipe detail; added a
  `"Start cooking"` action bar inside tonight's recipe sheet; moved the household-size selector
  to Step 1 of onboarding so solo `"du"` copy works from launch; showed rule chips and
  explanations on Next Week too; added a `"Plan next week"` bridge once this week is finished;
  added a confirmation dialog to `"Discard next week"`; removed the opaque `"Something
  cheaper"` swap until real store prices ship; hid Kids view and attendance toggles for solo
  households; scaled & cancelled shuffle haptics cleanly.
- **Better — Architecture & Worker.** Migrated `AppRouter` to `@Observable`; extracted
  `MealDetailView.swift` and `GroceryListBuilder.swift`; memoized per-week rules and
  `matchContext` in `WeekPlanView`; softened Worker ingredient validation so minor amount
  glitches clamp and flag `confidence: "low"` instead of throwing `502`; added optional
  `RECIPE_CACHE` KV caching (7-day TTL, stripped tracking params) and cookbook photo fixture
  support in `server/eval/run-eval.mjs`.
- **Multi-week foundations (optional, off by default, zero cost until configured):**
  - **ADR 0001 Entity Sync foundation (`FeatureFlags.entitySyncEnabled = false`):**
    `SyncEntities.swift` (`HLC`, `EntityMeta`, date-keyed `SyncPlanDay`, `SyncShoppingMark`,
    `SyncFlagRecord`, `SyncFreezerUse`, `EntityMergePolicy`) and `EntityStoreMigration.swift`
    (`EntityExporter`, `DeterministicWeekRollover`), backed by `EntitySyncFoundationTests`.
  - **Kassalapp Norwegian store pricing (`FeatureFlags.storePricesEnabled = false`):**
    Worker `POST /v1/prices/estimate` (`server/src/prices.ts`, gated on `KASSALAPP_API_TOKEN` +
    optional `PRICE_CACHE` KV, returns `503 prices_unavailable` when unset) and iOS
    `GroceryPriceService.swift` + optional `GroceryListView` summary row.
  - **Optional App Attest header gate** (`APP_ATTEST_REQUIRED`) on the Worker.

### Check on a device (0.9.0)

- [ ] Onboarding Step 1: pick `1` person and confirm solo Norwegian copy (`du/mine`) appears
      through onboarding and the first week is sized for 1.
- [ ] Week tab: `"Use up"` chip opens the fridge sheet, shows matching dinners, adds a
      this-week rule and shuffles; Next Week shows its active rule chips and explanations.
- [ ] Day sheet: `"Cook double for <tomorrow>"` locks both days, updates tomorrow to leftovers,
      scales shopping quantities, and undoes cleanly.
- [ ] Recipe detail & Cook mode: recipes with ingredient sections show section headings;
      recipes with hands-on time show `"X min aktiv · Y min totalt"`; tonight's recipe sheet
      shows `"Start cooking"`.
- [ ] Shopping list in dark mode: `"Already have it"` swipe action has high-contrast white on
      dark green.

## Added in 0.8.0

The follow-up to the November audit ([history/AUDIT_2026-11-14.md](history/AUDIT_2026-11-14.md)):
its 85 review items, decided and done, plus the fixes the audit made itself.

- **Nothing is lost by accident.** Deleting a recipe, a family member, a rule, a draft or a
  collection asks first, and a deleted recipe no longer re-draws days already cooked. Opening
  the editor no longer leaves an "unfinished recipe" behind. Undo no longer reverts a freezer
  batch or history cleared after the shuffle. A full backup exports and restores even when one
  recipe is odd. Hand-typed shopping items survive the week turning.
- **Planning.** Required "at least N per week" rules steer the first pass, and the repair
  search respects tastes. "Tåler ikke" and "spiser ikke" are bans, not preferences. "No pasta
  and pizza on weekdays" bans both. "Bare en gang i uka", "gluten fri", "en gang i måneden",
  "1,5 timer" and full dish names are read correctly. A swap never returns the dinner just
  swapped away. Assigning a cook no longer freezes that day's diners.
- **Import.** Norwegian ingredients land in the right aisle; imported recipes are tagged by
  whole words; tracking parameters are stripped from links; photos are resized without loading
  the full bitmap; service errors for links say what went wrong.
- **Reminders and widget.** Prep reminders use the hands-on time and never fire at dawn; the
  shopping reminder counts the shopping period; ticking groceries updates the widget's count;
  the widget decodes the saved state once per timeline.
- **Screens.** The Retter tab has one row of chips instead of a segmented control and a sort
  row; a recipe from a link is four taps with a paste button; the rule builder has one "Target"
  control; History shows ten dishes with "Show all" and plans through the same sheet as the
  library; the kitchen board scrolls, wraps its days and notices midnight; the toast sits at
  the bottom; swipe actions are readable in dark mode; cook mode cannot be finished by a
  double-tap; the photo prompt is offered once per dish.
- **Worker.** Falls back to Haiku if the model variable is missing, answers link failures with
  codes of their own, redirects the bare address to `/support`, and no longer accepts the
  retired single-image fields.
- **Policy.** The children paragraph describes the kids view (effective 15 November 2026).

### Check on a device

Nothing on this list was seen on a screen before release; it was built and unit-tested on
GitHub's Mac runner only.

- [ ] Welcome screen: content centred with the button at the bottom, on a small phone too.
- [ ] Retter: chips row (Favourites, Mine, categories), sort inside the layout menu.
- [ ] Recipe from a link: field focused, paste button starts the fetch.
- [ ] Delete a recipe from the library and from an open recipe: both ask first.
- [ ] Edit a recipe and cancel: no draft card appears.
- [ ] History: one row per dish, heart and dish are separate targets, long-press opens the sheet.
- [ ] Rule builder: the "Target" row with its menu above the sentence token, at large text.
- [ ] Week: toast above the shuffle button; swipe colours in dark mode; titles fade while the
      pictures spin; day sheet's "More like…" menu.
- [ ] Cook mode: last step needs a deliberate tap; closing with a timer running cancels it.
- [ ] Kitchen board on iPad, landscape and portrait; tick and untick an item.
- [ ] Widgets, medium and large: "Vi lagde denne" beside "Bytt".
- [ ] Year poster on a narrow screen; member page "Remove from the household".
- [ ] Shopping list: quick-add clears after Details → Save; Bring! button; hint under the
      first aisle.

## Added in 0.7.1

- **The recipe service is live** (Cloudflare Worker, workers.dev for now) and set in the build:
  "Send the list to Bring!", online recipe reading after opt-in, and the share landing pages
  work. Extraction runs on Haiku 5.5, picked with `server/eval/` (24 Norwegian recipes).
- **A separate key for the service.** It no longer sees the ID that marks recipes.
- **"du" for one person.** With one member and usually one at dinner, copy that says "dere" and
  "våre" says "du" and "mine" (`L10n.household`, `Solo.strings`).

## Added in 0.7.0

Second TestFlight round. Navigation is planned in [NAVIGATION.md](NAVIGATION.md): each tab
answers one question and every feature has one place.

- **Navigation.** Family keeps people, rules, wishes and "together"; reminders, sharing the
  week and sharing house rules left it (Settings, the week, the rules screen). Meals has a ⋯
  menu for history, collections, freezer and recipe files (from Settings); its filter menu only
  filters. The kids view offers children; the kitchen board shows on iPad.
- **Home patterns.** Per member: every week, even or odd ISO weeks, and fixed days away.
  Untouched days start from them (diners and attendance, so dislikes of someone away do not
  count). "Usually N at dinner" sits with the people it counts.
- **Guests on the day.** The day sheet's stepper keeps and scales the dinner.
- **Printing.** A4 PDF of the week (this or next, optionally with the shopping list) and of the
  shopping list; print, or save/send the PDF.
- **Small things.** 44pt hit areas on rule chips and grocery rows, icon buttons visible on
  white cards, one-column library at accessibility sizes, rule badges no longer hide a day's
  facts, shake to shuffle can be turned off, add-recipe sheet can grow.
- **Data safety.** A restore can no longer be overwritten by an older queued save; a backup
  restore puts files back if the state fails; out-of-range values are repaired instead of the
  whole state being refused; daily backups (last 7) as a further fallback; shopping sessions
  older than 8 weeks are pruned; 10 recovery packages instead of 3.
- **Release pipeline.** An `ios-*` tag starts Codemagic through its API from GitHub Actions
  (there is no webhook), checked against `MARKETING_VERSION`; the build number comes from App
  Store Connect + 1. See [CODEMAGIC.md](CODEMAGIC.md).
- **Privacy.** The install ID, the IP rate-limit key and the Bring! list's path through the
  service are disclosed in the policy, the Worker's page and the app.
- **Sync design** for later: [ADR 0001](adr/0001-entity-sync-and-store-split.md).

### Check on a device

- [ ] Family → a member → even/odd weeks and a day away: the preview lines match the calendar,
      and the week's portions on those days drop by one.
- [ ] Day sheet: + and − on "at dinner" keep the dinner; the guest line reads right.
- [ ] Week → share → Print and PDF, with and without the shopping list; next week too.
- [ ] Handle → share → Print the list (several aisles, a long list runs to page 2).
- [ ] Meals → ⋯ → History, Collections, Freezer, Recipe files all open.
- [ ] Settings → Shake to shuffle off: shaking does nothing.

## Fixed in 0.6.1

From the first TestFlight round of 0.6.0 (build 29).

- **One-tap lock is back.** Every day still to come has a lock button on its row and on
  tonight's card (open when unlocked, filled when locked). The swipe and the day sheet still
  work; the swipe no longer toggles on a full swipe. When every dinner left is locked, the
  shuffle button says so instead of disappearing.
- **"Plan this day" keeps the dinner.** More guests, portion size and extra servings rescale
  the planned dinner instead of drawing a new one -- also on a locked day and in next week.
  Only a change of evening (takeaway, away, leftovers), a time limit the dish breaks or seating
  someone who dislikes it picks a new dinner, and the last two say so.
- **Seating a member moves the count by one.** It used to set the count to the number of
  members, wiping added guests.
- **Tonight's card is compact.** The picture sits beside the dinner, about half the height.
- **Recipe: "Legg i uka".** The bottom of a recipe no longer hides behind the bar. The day
  picker covers this and next week, skips days gone or cooked, shows what each day has, and
  confirms with a short message that fades by itself.
- **Library views.** Pictures, list, or names only; remembered. Unknown time reads "Tid ikke
  oppgitt" instead of "0 min".
- **Shopping list.** "Send listen til Bring!" sits on the list when the service is configured;
  sending and sharing have their own button, apart from the list settings. Single dinners for
  Bring! follow the shopping period.

## Added in 0.6.0

Built on the same branch and shipped together with 0.5.0's scope as the first App Store
version (marketing version 0.6.0). Everything works on the device alone; nothing here needs a
server. Check each item on an iPhone and an iPad before submitting.

### Phase 4 — the family around the week

- **Who cooks.** Chosen per day in the day sheet; it stays with the day through reshuffles.
  Shown on tonight's card, the day rows, the widget, the kitchen board, and in the dinner and
  prep reminders ("Kari lager", "På tide å begynne å lage mat, Kari").
- **Barnevisning (kids view).** Tonight's dinner in large type, a way to help, the week as
  pictures, thumbs up or down on six dishes (stored as that child's taste), and one wish for
  next week. Leaving it needs the phone's code or Face ID. Wishes appear under Familie, where
  a grown-up puts them on a day of next week or declines them.
- **Kjøkkenmodus (kitchen board).** Seven day columns with a side panel for groceries still
  to buy and the children's wishes. The screen does not go to sleep while it is open. The app
  now runs on iPad (`TARGETED_DEVICE_FAMILY` 1,2, all orientations).
- **Interactive widgets.** Small, medium, large and three lock-screen families. "Vi lagde den"
  works from the widget: the tap goes into an App Group inbox that the app records on its
  next activation, background refresh or notification response. The large widget shows the
  grocery count and first items. A medium widget's "Bytt" opens that day.
- **Cook-timer Live Activity** on the lock screen and in the Dynamic Island, from cook mode.
- **Siri phrases in Norwegian** (`AppShortcuts.strings`).
- **Photos after cooking.** After "Vi lagde den" or leaving cook mode, an optional sheet
  offers the camera or the photo library; the photo then replaces the drawing everywhere.
- **Middagsåret.** Dinners cooked this year, distinct and new dishes, fish and vegetarian
  counts, the top three and the busiest weekday, with a shareable card. From History and
  Familie.

### Phase 5 — planning that knows more

- **Busy evenings from the calendar** (Settings → Planlegging, off by default). An evening
  with an event from two hours before dinner until an hour after gets a time limit (25 min by
  default) when the week is drawn. The limit is never saved into the day.
- **"Bruk opp rømme" / "use up the cream"** makes a preferred rule for this week only
  (`PlanningRule.expiresAfter`).
- **Rules that cannot hold are refused when written**, with the reason: two kinds on one
  evening that no dish is both, a time limit no fitting dish meets, or protein minimums
  that add up to more than the cooked evenings.
- **Tight days.** Husregler lists days the required rules leave two or fewer dinners for.
- **Fewer things to buy** (opt-in): the generator nudges towards dinners that share
  ingredients with the rest of the week.
- **Shuffle feel.** Ticks while the reels roll, a firmer tap as each day lands, an optional
  click sound, and shake to shuffle.
- **Share card.** QR code to the App Store page (once `APP_STORE_URL` is set), "N av N
  husregler holdt ✓", and the week as one line of emoji.
- **Drawn dish illustrations** by dish form, with a household photo taking precedence.

### Engineering

- UI test target with screenshot smoke flows (own scheme, not on the release path).
- Versioned JSON migration step in front of every state decode (`StateMigrations`).
- Recovery packages pruned to the newest three.
- The community store is created only when Explore is opened.
- Strict concurrency checking (`complete`, warnings in Swift 5 mode).
- Dynamic Type: fixed frames on the week rows, onboarding and recipe steps scale.

### Already in place from earlier releases

Natural-language rules, the shuffle reel, the week as a 9:16 image, friend-to-friend sharing
of rules and recipes in the link fragment, the whole shopping list to Bring! (needs the
service), four import paths with on-device parsers, shopping periods, freezer portions,
collections, cook mode, full device backup, and complete Norwegian Bokmål localization.

---

## Before submitting

- [ ] 0.6.0 built by `ios-smoke`/TestFlight and checked on an iPhone and an iPad
      (widgets, Live Activity, kids view exit, kitchen board in landscape, calendar prompt).
- [ ] Set `APP_STORE_URL` in project.yml once the App Store record exists, so the share card
      carries its QR code.
- [ ] Manual test round from [IPHONE_TESTING.md](IPHONE_TESTING.md), including migration
      over an existing install.
- [ ] **Privacy policy and support URLs.** App Review needs both. They are served by the
      Worker at `/privacy` and `/support`, so either deploy the Worker (it can run with
      online reading unused) or host [PRIVACY.md](PRIVACY.md) elsewhere.
- [ ] App Store Connect record filled from [APP_STORE.md](APP_STORE.md); screenshots taken.
- [ ] Privacy nutrition label answered as in APP_STORE.md, matching the manifests.

---

## Next release — network

Everything here needs a server, a second account or a domain, which is why it was kept out
of 0.5.0. Rough order: the first item unblocks most of the rest.

### Deploy the recipe service

**Why.** Import stops guessing: the Worker reads prose, cookbook photos and pages with no
markup. It also hosts share landing pages, the Bring! list and the privacy pages. **Deployed
12 October 2026** at `https://mealshuffler-extract.jorgen-hemnes.workers.dev` and set in
`project.yml` from 0.7.1. Left: move it to a custom domain before a public release (the
workers.dev host carries the owner's name), set `SUPPORT_EMAIL`, and add cookbook photos to
`server/eval/` before relying on the model for photo import (see server/README.md).

**Needs.** A Cloudflare account and an Anthropic API key. Then:

1. `cd server && npm ci`
2. `npx wrangler login`
3. `npx wrangler secret put ANTHROPIC_API_KEY`
4. `npx wrangler deploy` — prints the URL.
5. Set `RECIPE_SERVICE_BASE_URL` in `project.yml`, regenerate the project.
6. Optionally set `APP_STORE_URL` and `SUPPORT_EMAIL` in `wrangler.toml`.
7. Watch the first real import with `npx wrangler tail` -- live only, never saved: it shows
   full URLs, and a Bring! list travels in one.

**Done when** a link from a site without schema.org markup imports with ingredients, and
switching the service off degrades import instead of breaking it.

**Also before EU users:** a data processing agreement with Anthropic, who processes what is
sent.

**Cost.** One `claude-haiku-5-5` call at `effort: "low"` per import (`EXTRACTION_MODEL` in
`server/wrangler.toml`), capped by `DAILY_MODEL_CALL_LIMIT` (200/day), plus Cloudflare's free
tier.

### Bring! whole-list check

**Why.** Built in September (`GET /v1/bring/list`, `BringExport.listLink`, confirmation in the
Handle ⋯ menu) but never exercised against Bring's own parser.

**Needs.** The deployed Worker and a phone with Bring! installed. Test a 7-dinner week for
eight people: Bring opens with the items staged and the quantities match. The app must refuse
a list too long for the URL rather than truncate it. The free alternative stays: "Del som
tekst" to Bring's share extension.

### AI fallback for rule parsing

**Why.** The grammar is deterministic and offline, and it should stay first. Some sentences it
will never read ("noe lett etter trening på tirsdager"). A model can turn those into a
`RuleConstraint` that the composer shows back like any other reading.

**Needs.** The deployed Worker and Anthropic key; a new endpoint with the same guards as
extraction (JSON only, rate limits, budget); a fixed output schema of `RuleConstraint`; the
same opt-in as online recipe reading, and a line in PRIVACY.md and the nutrition label
(typed rule text leaves the device). A test set of real sentences in both languages.

### Per-entity iCloud sync (`CKSyncEngine`)

**Why.** Today's `CloudHouseholdSync` moves the whole household as one JSON asset every
30 seconds and resolves conflicts for everything at once — two people ticking groceries get
"choose a version". That is why it is off.

**Needs.** Records per meal, rule, plan day and shopping item on `CKSyncEngine`, with push so
changes arrive without polling; local notifications when a partner changes tonight's dinner or
the list. A two-account acceptance run on two physical iPhones with distinct Apple IDs
([ICLOUD_SHARING.md](ICLOUD_SHARING.md)), then the production schema deployed before
TestFlight. Remove the old snapshot sync once this replaces it.

**Design:** [ADR 0001 — entity sync and splitting the store](adr/0001-entity-sync-and-store-split.md):
entity model, merge policy per entity, deterministic rollover, migration from the blob, the
`AppStore` split and the phased plan with its "before turning sync on" gate.

### App Clip and universal links

**Why.** Share links open a web page or `mealshuffler://`. Universal links open the app
directly, and an App Clip lets someone without the app see and keep a shared recipe or rule
set.

**Needs.** A domain we control (not `workers.dev`), an
`apple-app-site-association` file served from it, Associated Domains entitlements on the app
(and a clip target), and App Clip experience setup in App Store Connect. Share links must keep
the payload in the fragment.

### Worker hardening for real traffic

**Why.** `X-Install-Id` is chosen by the caller, so the per-install limit is a courtesy; the
per-IP limit and daily budget are the real floor. Fine for a small launch, not for a popular
app.

**Needs.** App Attest (DeviceCheck as fallback) on extraction calls; per-install quotas keyed
on attested ids; KV caching of extractions by normalised recipe URL so popular recipes cost one
call; a model evaluation set (pages, photos, pasted text in both languages) run before any
prompt or model change. Logs stay free of content.

### Anonymous cooking statistics

**Why.** "Most cooked dinners in Norway this week" and better built-in defaults.

**Needs.** A decision first: the app currently promises no analytics. Opt-in only, counts of
built-in meal ids per week with no install id, an aggregate-only endpoint, and updates to
PRIVACY.md, the manifests and the nutrition label before it ships.

### Shareable rule packs

**Why.** Rule sharing between friends exists; packs ("Kjøttfri mandag-pakken", "Småbarn") make
a good set easy to start from.

**Needs.** A pack format on top of the existing `SharedRules` link payload; curated packs can
be bundled with no server. Public packs depend on the community work below.

### Public community

**Why.** Recipes from other households, with ratings. The friend-to-friend half already works
without any of this.

**Needs, in this order:** Sign in with Apple, so a post has an author; a backend behind
`CommunityRepository`; moderation before publication (report queue, someone reading it,
takedown); visible attribution for the source; only then flip
`FeatureFlags.communityEnabled`. Do not flip the flag to demo it.

---

## Later

### Prices, if households want them

Removed on 2026-09-09 because none of the built-in meals has a real price; the totals were
four hard-coded guesses. `Meal.estimatedCost` still decodes and `planningCost` still orders
"Noe billigere". To bring it back honestly:

1. Show a price only where a person typed one; built-ins show none unless priced for real.
2. Restore the price field in `RecipeEditorView` (see git history).
3. Show a weekly total only when every cooked dinner that week has a typed price.
4. Reintroduce `RuleConstraint.maximumCostPerWeek` under the same gate; `LenientRule`
   decoding makes adding a case safe.
5. Consider per-portion prices so household size compares fairly.

### Smaller ideas

- Per-field merge for any remaining whole-household conflicts.
- Paid tier for AI features, if the owner decides on one (see
  [APP_STORE.md](APP_STORE.md#business-model)).
