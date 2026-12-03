// The port to image comparison: a render and a capture paired side by side, with the pixels that differ. The adapter is `adapters/image`.

export interface PairResult {
  /** The frame | build (| diff) composite, or null when an input could not be read. */
  pair: string | null;
  diff: string | null;
  /** Changed pixels over all pixels; null when the sizes differ or there is no pair. */
  diffRatio: number | null;
  note?: string;
}

export interface ImagePort {
  pairImages(input: { render: string; capture: string; outDir: string; name: string }): Promise<PairResult>;
}
