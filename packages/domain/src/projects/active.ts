/** Whether the machine may start new work for a project. A project with no `active` (one made before the switch) is on; a repository with no project is on. */
export const isProjectActive = (project: object | null | undefined): boolean => (project as { active?: unknown } | null | undefined)?.active !== false;
