/** Board columns: the diagram's seven stages, then Done. Same order as the Rust board, which reads the column of each task from `COLUMN_OF` through the API. */
export const COLUMNS = [
  "Intake",
  "Triage",
  "Plan",
  "Build",
  "Verify",
  "Evidence",
  "Ship",
  "Done",
] as const;
export type Column = (typeof COLUMNS)[number];
