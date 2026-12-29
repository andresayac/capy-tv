// Where a series' opening titles start and end, as marked once on one of its episodes: its other
// episodes then offer to skip them (app/lib/data/intro_marks.dart). Kept on this TV under the same
// keys, by the series' title, so another provider's copy of the series has them too.
import { looseTitle } from './titles';

export interface Intro {
  start: number | null; // ms
  end: number | null;
}

/**
 * By the title in any script: one in Korean or Russian, of no Latin letters, has its own. A title in
 * Latin letters alone has the key it always had; one of nothing but symbols has none.
 */
function key(seriesTitle: string): string | null {
  const title = looseTitle(seriesTitle, true);
  return title ? `intro/${title}` : null;
}

/** As marks were kept before, by the Latin letters alone: every title without them shared one. */
function oldKey(seriesTitle: string): string | null {
  const latin = looseTitle(seriesTitle);
  return !latin || latin === looseTitle(seriesTitle, true) ? null : `intro/${latin}`;
}

export const introMarks = {
  of(seriesTitle: string): Intro | null {
    const k = key(seriesTitle);
    if (!k) return null;
    try {
      const old = oldKey(seriesTitle);
      const raw = localStorage.getItem(k) || (old && localStorage.getItem(old));
      if (!raw) return null;
      const j = JSON.parse(raw);
      const at = (v: unknown) => (typeof v === 'number' ? v : null);
      const intro = { start: at(j.start), end: at(j.end) };
      return intro.start === null && intro.end === null ? null : intro;
    } catch {
      return null;
    }
  },

  save(seriesTitle: string, intro: Intro): void {
    const k = key(seriesTitle);
    if (!k) return;
    try {
      // Taken off. Where an old key could still answer (shared with a title in Latin letters, so not
      // removed), an empty mark says it is gone
      if (intro.start === null && intro.end === null && !oldKey(seriesTitle)) return localStorage.removeItem(k);
      const j: Record<string, number> = {};
      if (intro.start !== null) j.start = intro.start;
      if (intro.end !== null) j.end = intro.end;
      localStorage.setItem(k, JSON.stringify(j));
    } catch {
      // No storage: it is not kept
    }
  },

  /** Whether [intro] is marked whole: a start, and an end after it. */
  complete(intro: Intro | null): boolean {
    return !!intro && intro.start !== null && intro.end !== null && intro.end > intro.start;
  },
};
