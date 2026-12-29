// The ids channels go by in a guide (app/lib/data/epg.dart). Nothing else in here, so the parsing
// worker (src/workers/catalog.ts) can use it.

/**
 * M3U's tvg-shift (app/lib/data/epg.dart parseTvgShift): hours, maybe with a fraction ("-5",
 * "+1.5", "5,5"), as minutes; 0 when it is not one.
 */
export function parseTvgShift(raw?: string): number {
  const s = (raw || '').trim().replace(',', '.').replace(/^\+/, '');
  if (!/^[-+]?(\d+\.?\d*|\.\d+)(e[-+]?\d+)?$/i.test(s)) return 0;
  const hours = parseFloat(s);
  if (Math.abs(hours) > 24) return 0;
  // Halves away from zero, as Dart rounds; never a -0
  return Math.round(Math.abs(hours) * 60) * (hours < 0 ? -1 : 1) || 0;
}

/**
 * The guide id of a channel whose times are moved by [shift] minutes while another's of the same
 * [id] are not, or by as much ("ITV1" and "ITV1 +1" both say itv1.uk): "itv1.uk~+60".
 */
export const shiftedEpgId = (id: string, shift: number) => `${id.trim()}~${shift < 0 ? '' : '+'}${shift}`;

/** [id] as the guide has it, without the shift shiftedEpgId put in it, if any. */
export function plainEpgId(id: string): string {
  const m = /^(.+)~[+-]\d{1,4}$/.exec(id);
  return m ? m[1] : id;
}

/**
 * A channel's guide id in a combined list's provider [part]: one that is only a number (with its
 * shift or without) is that provider's own, and is told apart from another's ("1~101"); one in
 * words is shared (app/lib/data/epg.dart, partEpgId).
 */
export function partEpgId(part: number, id: string | undefined): string | undefined {
  return id === undefined || !/^\s*\d+(~[+-]\d+)?\s*$/.test(id) ? id : `${part}~${id.trim()}`;
}
