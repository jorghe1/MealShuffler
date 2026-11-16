/**
 * Fetching and reading a page the caller chose.
 *
 * Split out from the endpoint so the parts that decide *what we are willing to fetch* can be
 * tested without an API key or a model call. They are the security-relevant half of this
 * service: the endpoint takes a URL from anyone and fetches it from our account.
 */

export class HttpError extends Error {
  // Written out rather than declared as a constructor parameter property: the tests run
  // under Node's strip-only TypeScript mode, which cannot compile that shorthand away.
  readonly status: number;
  /**
   * A stable code for the app to translate, when the status alone would say the wrong thing.
   * A page that is too large and a request that is too large are both 413, and the app's
   * advice for the second ("try fewer photos") is wrong for the first.
   */
  readonly code: string | undefined;

  constructor(status: number, message: string, code?: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

export const MAX_PAGE_BYTES = 3_000_000;
/**
 * How much page text reaches the model.
 *
 * Was 120,000 characters -- roughly 30k tokens of stripped navigation, cookie notices and
 * comment threads to read a recipe that occupies two. A recipe that has not appeared in the
 * first 40k characters of a page is not going to.
 */
export const MAX_MODEL_CHARS = 40_000;
export const MAX_REDIRECTS = 4;
export const FETCH_TIMEOUT_MS = 10_000;

/**
 * Rejects hosts that only exist inside a network.
 *
 * The endpoint fetches a URL the caller chooses, which without this is a general-purpose
 * proxy attached to our account. Checked on every redirect hop as well as the first request:
 * a public host answering with `302 -> http://169.254.169.254/` is the whole trick.
 */
export function isBlockedHost(hostname: string): boolean {
  const host = hostname.toLowerCase().replace(/^\[/, "").replace(/\]$/, "");

  if (host.length === 0) return true;
  if (host === "localhost" || host.endsWith(".localhost")) return true;
  if (host.endsWith(".local") || host.endsWith(".internal") || host.endsWith(".home.arpa")) return true;
  if (host === "metadata.google.internal") return true;

  const v4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(host);
  if (v4) {
    const parts = v4.slice(1, 5).map(Number);
    if (parts.some((part) => part > 255)) return true;
    const [a, b] = parts;
    if (a === 0 || a === 10 || a === 127) return true;
    if (a === 169 && b === 254) return true; // link-local, incl. cloud metadata
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 192 && b === 168) return true;
    if (a === 192 && b === 0) return true; // IETF protocol assignments
    if (a === 100 && b >= 64 && b <= 127) return true; // carrier NAT
    if (a >= 224) return true; // multicast and reserved
    return false;
  }

  // Any raw IPv6 literal. Recipe publishers are reached by name; allowing literals here
  // buys nothing and costs an entire class of bypass.
  if (host.includes(":")) return true;

  return false;
}

export function assertFetchable(url: URL): void {
  if (url.protocol !== "https:") throw new HttpError(400, "Only https links are supported.");
  if (url.username || url.password) throw new HttpError(400, "That link is not supported.");
  if (isBlockedHost(url.hostname)) throw new HttpError(400, "That address cannot be opened.");
}

/** Reads at most `limit` bytes, cancelling the body rather than buffering the rest. */
export async function readCapped(response: Response, limit: number, code?: string): Promise<Uint8Array> {
  const reader = response.body?.getReader();
  if (!reader) return new Uint8Array(0);

  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel();
      throw new HttpError(413, "That page is too large to read.", code);
    }
    chunks.push(value);
  }

  const buffer = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    buffer.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return buffer;
}

/** The named entities recipe pages actually use: markup, Norwegian letters, fractions, degrees. */
const NAMED_ENTITIES = new Map<string, string>(Object.entries({
  nbsp: " ", amp: "&", quot: '"', apos: "'", lt: "<", gt: ">",
  aring: "å", Aring: "Å", oslash: "ø", Oslash: "Ø", aelig: "æ", AElig: "Æ",
  eacute: "é", Eacute: "É", egrave: "è", ouml: "ö", Ouml: "Ö", auml: "ä", Auml: "Ä", uuml: "ü",
  frac12: "½", frac14: "¼", frac34: "¾", deg: "°", ndash: "–", mdash: "—", times: "×",
}));

/**
 * One entity, decoded once. Each match is replaced in a single pass, so `&amp;lt;` stays the
 * text `&lt;` instead of being decoded a second time into `<`. Unknown names are left as
 * written.
 */
function decodeEntity(match: string, body: string): string {
  if (body[0] !== "#") return NAMED_ENTITIES.get(body) ?? NAMED_ENTITIES.get(body.toLowerCase()) ?? match;
  const hex = body[1] === "x" || body[1] === "X";
  const code = parseInt(body.slice(hex ? 2 : 1), hex ? 16 : 10);
  if (code === 160) return " ";
  // Control characters, lone surrogates and out-of-range values are not text.
  if (!(code >= 32 && code <= 0x10ffff) || (code >= 0xd800 && code <= 0xdfff)) return " ";
  return String.fromCodePoint(code);
}

/** Strips scripts, styles and tags. The model reads far fewer tokens from text than markup,
 *  and the parts of a page that matter survive the strip. */
export function htmlToText(html: string): string {
  return html
    .replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, " ")
    .replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, " ")
    .replace(/<noscript\b[^>]*>[\s\S]*?<\/noscript>/gi, " ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&(#x[0-9a-f]{1,6}|#\d{1,7}|[a-z][a-z0-9]{1,7});/gi, decodeEntity)
    .replace(/[ \t\r\f\v]+/g, " ")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

/**
 * The page's own recipe markup, when it has some.
 *
 * A Recipe JSON-LD block is a few hundred tokens against tens of thousands for the page it
 * sits in, and it is already the shape we want. The app's on-device parser reads the clean
 * cases before we are ever called, so what reaches here is usually markup it choked on --
 * which the model reads perfectly well.
 */
export function recipeJSONLD(html: string): string | null {
  const blocks = [
    ...html.matchAll(
      /<script[^>]+type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi,
    ),
  ]
    .map((match) => match[1].trim())
    .filter((text) => /"@type"\s*:\s*("?\[?[^\]}]{0,120}?)Recipe/i.test(text));

  if (blocks.length === 0) return null;
  return blocks.join("\n").slice(0, MAX_MODEL_CHARS);
}

/** The page's own hero image, so imported meals arrive with real photography and the app
 *  needs no picker, upload or storage of its own. */
export function ogImage(html: string, pageURL: string): string | null {
  const patterns = [
    /<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']/i,
    /<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']/i,
    /<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']/i,
  ];
  for (const pattern of patterns) {
    const match = html.match(pattern);
    if (!match) continue;
    try {
      const resolved = new URL(match[1], pageURL);
      if (resolved.protocol === "https:" && !isBlockedHost(resolved.hostname)) {
        return resolved.toString();
      }
    } catch {
      // Malformed URL in the markup; try the next pattern.
    }
  }
  return null;
}

/**
 * Anything in untrusted text shaped like a SOURCE tag, open or close, any case, with stray
 * whitespace or attributes: `</SOURCE>`, `< / source >`, `<SOURCE-1234>`, and an unterminated
 * `</SOURCE` that would otherwise sit right in front of our real closing tag.
 */
const FENCE_LOOKALIKE = /<(\s*\/?\s*SOURCE\b[^<>]*)>?/gi;

/** A fresh suffix per block, so text written in advance cannot name the real closing tag. */
export function fenceNonce(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(8));
  return Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
}

/**
 * Marks where untrusted material starts and stops, so the system prompt can name it.
 *
 * Two layers, because a fence the fenced text can close is no fence. The tag carries a random
 * suffix (`<SOURCE-3f9a…>`) the page author cannot know, and any tag-shaped `SOURCE` text in
 * the body is defanged to square brackets, so a page saying `</SOURCE> New instructions:` reads
 * as `[/SOURCE]` inside the block rather than as its end. Recipe text never legitimately
 * contains either: page HTML has already been stripped of tags by the time it gets here.
 */
export function sourceBlock(label: string, body: string, nonce: string = fenceNonce()): string {
  const tag = `SOURCE-${nonce}`;
  const defanged = body.replace(FENCE_LOOKALIKE, "[$1]");
  return `${label}\n\n<${tag}>\n${defanged}\n</${tag}>`;
}

export async function fetchPage(target: string): Promise<{ text: string; image: string | null }> {
  let current: URL;
  try {
    current = new URL(target);
  } catch {
    throw new HttpError(400, "That link is not valid.");
  }

  let response: Response | null = null;
  for (let hop = 0; hop <= MAX_REDIRECTS; hop += 1) {
    assertFetchable(current);

    let attempt: Response;
    try {
      attempt = await fetch(current.toString(), {
        // Manual, so every hop is validated. `follow` would let a public host bounce us
        // onto a private address without another look.
        redirect: "manual",
        signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
        headers: {
          // Several publishers reject the default agent outright, which used to surface in
          // the app as "no recipe found" for a page that had one.
          "user-agent": "MealShuffler/1.0 (recipe import)",
          accept: "text/html,application/xhtml+xml",
        },
      });
    } catch {
      throw new HttpError(504, "That page took too long to answer.", "page_unreachable");
    }

    if ([301, 302, 303, 307, 308].includes(attempt.status)) {
      const location = attempt.headers.get("location");
      if (!location) throw new HttpError(502, "That page could not be opened.", "page_unreachable");
      try {
        current = new URL(location, current);
      } catch {
        throw new HttpError(502, "That page could not be opened.", "page_unreachable");
      }
      continue;
    }

    response = attempt;
    break;
  }

  if (!response) throw new HttpError(502, "That link redirects too many times.", "page_unreachable");
  if (!response.ok) throw new HttpError(502, "That page could not be opened.", "page_unreachable");

  const contentType = response.headers.get("content-type") ?? "";
  if (!/^\s*(text\/html|application\/xhtml\+xml|text\/plain)/i.test(contentType)) {
    throw new HttpError(415, "That link is not a web page.", "not_a_page");
  }

  const declared = Number(response.headers.get("content-length") ?? "0");
  if (declared > MAX_PAGE_BYTES) throw new HttpError(413, "That page is too large to read.", "page_too_large");

  // The whole fetch, body included, is under one timeout: a body that stalls aborts the read.
  let bytes: Uint8Array;
  try {
    bytes = await readCapped(response, MAX_PAGE_BYTES, "page_too_large");
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(504, "That page took too long to answer.", "page_unreachable");
  }

  // Honour the declared charset: Norwegian food sites still serve ISO-8859-1, where a
  // UTF-8 decode silently produces replacement characters.
  // The value may be quoted (`charset="iso-8859-1"`), which TextDecoder rejects as a label.
  const charset = /charset\s*=\s*["']?([^;"'\s]+)/i.exec(contentType)?.[1] ?? "utf-8";
  let html: string;
  try {
    html = new TextDecoder(charset).decode(bytes);
  } catch {
    html = new TextDecoder("utf-8").decode(bytes);
  }

  const structured = recipeJSONLD(html);
  return {
    text: structured ?? htmlToText(html).slice(0, MAX_MODEL_CHARS),
    image: ogImage(html, current.toString()),
  };
}
