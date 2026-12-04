/** One comment on an issue, oldest first in `JiraIssue.comments`. */
export interface JiraComment {
  /** Jira's id of the comment; absent when the adapter did not read it. */
  id?: string;
  author: string;
  /** The author's account id; null when Jira left it out. */
  authorId: string | null;
  /** Set by the machine when the comment was posted with its own site token (`markMine`): its earlier answer, not a person's. */
  mine?: boolean;
  /** The body as markdown. */
  text: string;
  created: string;
}

/** An issue as the machine reads it; `description` and the comments are markdown. */
export interface JiraIssue {
  key: string;
  url: string;
  summary: string;
  description: string;
  status: string | null;
  /** Jira's status category key: `new`, `indeterminate` or `done`. */
  statusCategory: string | null;
  issueType: string | null;
  priority: string | null;
  /** `YYYY-MM-DD` as Jira stores it; the machine reads it as a date. */
  dueAt: string | null;
  labels: string[];
  /** Jira's `updated` stamp, so intake can tell an issue that moved since it last asked. */
  updated: string | null;
  /** Who filed it; absent when the adapter did not read it. */
  reporter?: { id: string; name?: string } | null;
  /** Who it is assigned to; absent when the adapter did not read it, null when nobody. */
  assignee?: { id: string; name?: string } | null;
  /** Its components' names. */
  components?: string[];
  comments: JiraComment[];
}

/** A field of a transition's screen, of an issue type's create form, or of the site. */
export interface JiraField {
  id: string;
  name: string;
  required: boolean;
  /** Jira fills it in when it is left out. */
  hasDefault: boolean;
  /** Jira's schema type (`string`, `option`, `array`, `user`, …) and, for an array, its items' type. */
  type: string;
  items: string | null;
  /** The custom type's key (`…:textarea`); null for a system field. */
  custom: string | null;
  /** The values it may take; null for a free one. */
  allowed: Array<{ id: string; name: string }> | null;
}
