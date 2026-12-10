# Luna dashboard

A Next.js client for the machine's headless backend (RFC 0015). For now it is UI only, on mock data.
Run it with `pnpm dashboard:dev` (http://localhost:3210).

## Structure (the workbench dashboard's ADR-0008 layout)

- `src/app/` is routing only. `page.tsx` and `layout.tsx` read params, then render a feature screen.
  Keep each `page.tsx` to 80 lines or fewer.
- `src/features/<name>/` is a flat list of features. Inside a feature, use only `components/`, `hooks/`,
  `services/`, `lib/`, `types/` and `server/` (server actions and RSC loaders).
- A feature's `index.ts` is its only public entry, with explicit named exports. Never import
  `@/features/<other>/<deep path>`.
- `src/shared/` holds app-wide code that is not design system: `api/`, `lib/`, `providers/`, `shell/`,
  `testing/`. There is no global `components/` folder. Shared UI belongs in `@hardness/ui` (`packages/ui`).
- Tests go in a sibling `__tests__/unit/` folder.

## UI components: shadcn.io, UI SDK base

Components come from the shadcn.io registry, built on the UI SDK (`@ui-sdk/react`). They are installed into
`packages/ui`, never into this app:

```sh
cd packages/ui
cp .env.example .env.local   # then set SHADCNIO_TOKEN
pnpm dlx shadcn@latest add @shadcnio/ui-sdk/<component>
```

Import them as `@hardness/ui/components/<name>`. The Luna tokens (as luna-notch ships them; Components →
Foundations) are in `packages/ui/src/styles/globals.css`. `ui-sdk.css` beside it is generated from the
preset, so don't edit it by hand. Use the semantic classes (`bg-primary`, `text-muted-foreground`,
`bg-state-working/15 text-state-working-text`), never raw hex values.
