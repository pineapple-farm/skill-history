// Rasterizes chart SVGs to PNG inside the Worker with resvg (WASM), instead of
// launching a Browser Run session per image. Browser Run bills per browser hour
// AND per concurrent browser, and crawlers walking hundreds of distinct
// /og/:handle/:slug.png URLs a day made it the entire Cloudflare bill.
import { initWasm, Resvg } from "@resvg/resvg-wasm";
import resvgWasm from "@resvg/resvg-wasm/index_bg.wasm";
import { XKCD_FONT_WOFF_BASE64 } from "./xkcd-font.js";

// Memoized once per isolate. Kept separate so a failure in one can be retried
// without re-running the other (initWasm throws if called a second time).
let wasmReady: Promise<void> | null = null;
let fontReady: Promise<Uint8Array> | null = null;

function retryable<T>(make: () => Promise<T>, reset: () => void): Promise<T> {
  const p = make();
  p.catch(reset); // don't memoize a rejection; the next request tries again
  return p;
}

function init(): Promise<[void, Uint8Array]> {
  wasmReady ??= retryable(() => initWasm(resvgWasm), () => (wasmReady = null));
  fontReady ??= retryable(
    () => woffToSfnt(base64ToBytes(XKCD_FONT_WOFF_BASE64)),
    () => (fontReady = null),
  );
  return Promise.all([wasmReady, fontReady]);
}

export async function svgToPng(svg: string): Promise<Uint8Array> {
  const [, font] = await init();
  const resvg = new Resvg(prepareSvg(svg), {
    font: {
      fontBuffers: [font],
      loadSystemFonts: false,
      // The SVG asks for "xkcd, system-ui"; neither name is in resvg's font db
      // (the @font-face rule is ignored), so everything falls back to this.
      defaultFontFamily: "xkcd Script",
    },
    background: "#ffffff",
  });
  // WASM-side memory isn't garbage collected; free it even if render throws.
  try {
    const rendered = resvg.render();
    try {
      return rendered.asPng();
    } finally {
      rendered.free();
    }
  } finally {
    resvg.free();
  }
}

/**
 * Adapt the browser-oriented chart SVG for resvg:
 * - resvg has no emoji font and ignores @font-face / @media, so drop the inlined
 *   WOFF data URI (dead weight to parse) and the 🍍 (would render as tofu).
 *   The @media dark block is ignored, which is what we want: OG images are light.
 * - The xkcdify filter region is the whole canvas, and resvg recomputes the
 *   turbulence per filtered element: ~150 dots took ~8s of CPU. Each element
 *   gets a copy of the filter sized to just itself (~80ms total, same output):
 *   - dots and the curve: a bbox-relative region;
 *   - <line>s: a user-space band around the line. A horizontal/vertical line
 *     has a zero-height/width bbox, so a bbox-relative region would hide it.
 */
export function prepareSvg(svg: string): string {
  svg = svg.replace(/@font-face\{[^}]*\}/, "").replace(/&#160;🍍/g, "");

  const filter = svg.match(/<filter id="xkcdify"[^>]*>(.*?)<\/filter>/);
  if (!filter) return svg; // markup changed; render as-is (slow but correct)
  const primitives = filter[1];

  let lineFilters = "";
  let n = 0;
  svg = svg.replace(/<line([^>]*) filter="url\(#xkcdify\)"/g, (whole, attrs: string) => {
    const num = (k: string) => parseFloat(attrs.match(new RegExp(` ${k}="([-\\d.]+)"`))?.[1] ?? "NaN");
    const [x1, y1, x2, y2] = [num("x1"), num("y1"), num("x2"), num("y2")];
    if (![x1, y1, x2, y2].every(Number.isFinite)) return whole;
    const id = `xkcdify-l${n++}`;
    const x = Math.min(x1, x2) - 10;
    const y = Math.min(y1, y2) - 10;
    const w = Math.abs(x2 - x1) + 20;
    const h = Math.abs(y2 - y1) + 20;
    lineFilters += `<filter id="${id}" filterUnits="userSpaceOnUse" x="${x}" y="${y}" width="${w}" height="${h}">${primitives}</filter>`;
    return `<line${attrs} filter="url(#${id})"`;
  });

  return svg
    .replace(
      filter[0],
      () => `${filter[0]}${lineFilters}<filter id="xkcdify-bb" x="-20%" y="-20%" width="140%" height="140%">${primitives}</filter>`,
    )
    .replace(/<(circle|path)([^>]*) filter="url\(#xkcdify\)"/g, '<$1$2 filter="url(#xkcdify-bb)"');
}

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function inflate(data: Uint8Array): Promise<Uint8Array> {
  const stream = new Blob([data]).stream().pipeThrough(new DecompressionStream("deflate"));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}

/** Unwrap a WOFF 1.0 file into the plain sfnt (OTF/TTF) bytes resvg can load. */
export async function woffToSfnt(woff: Uint8Array): Promise<Uint8Array> {
  const v = new DataView(woff.buffer, woff.byteOffset, woff.byteLength);
  if (v.getUint32(0) !== 0x774f4646) throw new Error("not a WOFF file");
  const flavor = v.getUint32(4);
  const numTables = v.getUint16(12);
  const totalSfntSize = v.getUint32(16);

  const tables: { tag: number; checksum: number; data: Uint8Array }[] = [];
  for (let i = 0; i < numTables; i++) {
    const e = 44 + i * 20;
    const offset = v.getUint32(e + 4);
    const compLength = v.getUint32(e + 8);
    const origLength = v.getUint32(e + 12);
    const raw = woff.subarray(offset, offset + compLength);
    tables.push({
      tag: v.getUint32(e),
      checksum: v.getUint32(e + 16),
      data: compLength < origLength ? await inflate(raw) : raw,
    });
  }

  const out = new Uint8Array(totalSfntSize);
  const o = new DataView(out.buffer);
  let entrySelector = 0;
  while (1 << (entrySelector + 1) <= numTables) entrySelector++;
  const searchRange = (1 << entrySelector) * 16;
  o.setUint32(0, flavor);
  o.setUint16(4, numTables);
  o.setUint16(6, searchRange);
  o.setUint16(8, entrySelector);
  o.setUint16(10, numTables * 16 - searchRange);

  let pos = 12 + numTables * 16;
  tables.forEach((t, i) => {
    const r = 12 + i * 16;
    o.setUint32(r, t.tag);
    o.setUint32(r + 4, t.checksum);
    o.setUint32(r + 8, pos);
    o.setUint32(r + 12, t.data.length);
    out.set(t.data, pos);
    pos += (t.data.length + 3) & ~3;
  });
  return out;
}
