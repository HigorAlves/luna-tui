export interface WikiPage {
  /** Relative to the wiki root, ends in `.md`, `/` separated. */
  path: string;
  text: string;
}
