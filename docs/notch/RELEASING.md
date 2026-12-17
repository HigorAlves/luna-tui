# Releasing Luna

How a beta and a stable are cut, built, notarized and published, what the owner sets up by hand once, and what the pipeline makes public. The rules a change keeps are in `CLAUDE.md` → Releases; this is the guide behind them.

**In one line:** merging cuts nothing. When you want a release, run Release and pick its type: a **beta** (`gh workflow run release.yml -f type=beta`) is cut when main has a `feat`, `fix`, `perf`, `refactor` or `revert` commit since the last release, then builds, notarizes and reaches every installed beta by itself; a **stable** (`-f type=stable`) is a beta you choose made stable, or main itself. Versions come from the tags alone: there is no release branch.

## The flow

```
release.yml (by hand, from main) ──▶ Ubuntu
                    scripts/release/cut.mjs, from the tags: type=beta → v0.2.0-beta.N, a GitHub pre-release
                    type=stable → vX.Y.Z on a beta's commit (or main's), a GitHub release; grouped notes either way
                    │ workflow_call (a release made with GITHUB_TOKEN starts no workflow, so it is called)
                    ▼
                  build-release.yml (xcode-27)
                    scripts/notch/release.sh: archive → export Developer ID → notarize → staple → spctl
                                              → Luna-<v>.zip (Sparkle) + Luna-<v>.dmg (people, laid out by dmgbuild)
                    release.sh --sparkle-sign-only, a step of its own: the zip's EdDSA signature
                    gh release upload: the zip and the DMG on the GitHub release
                    scripts/release/publish-feed.mjs → Vercel Blob (public store), under updates/:
                      Luna-<v>.zip, Luna-<v>.dmg, Luna-beta.dmg, appcast.xml, releases.json, latest.json
                    ▼
                  the site (LUNA_UPDATES_URL)
                    /updates/appcast.xml  → the app's SUFeedURL, proxied from Blob
                    /changelog            → releases.json
                    /download/beta        → 307 to the versioned DMG in latest.json
                    "Download the beta"   → on home and Features, with the version
                    ▼
                  Sparkle in every installed direct build: daily check, offers the update, installs, relaunches

A stable goes through the same build → a stable item in the appcast, latest.json's stable slot.
```

A build that fails or is cancelled opens an issue titled "Release pipeline failed", or comments on the open one, with the run's link.

## Versions, channels and build numbers

- **Tags, no release branch.** Every version is a tag on main: `vX.Y.Z-beta.N` for a beta, `vX.Y.Z` for a stable. `scripts/release/cut.mjs` reads them and decides the next one (it runs semantic-release's commit-analyzer and notes plugins itself, with `release.config.mjs`'s settings). Never tag or create a GitHub release by hand: a hand-made tag forks the version series.
- **What a run of Release cuts**, from the highest of the squash commits' types since the last release:

  | Type | Release |
  |---|---|
  | `feat` | minor (0.2.0 → 0.3.0) |
  | `fix`, `perf`, `refactor`, `revert` | patch (0.2.0 → 0.2.1) |
  | `docs`, `chore`, `test`, `ci`, `build`, `style` | none |
  | a `BREAKING CHANGE:` footer in the squash commit's body | major: 0.x becomes `1.0.0-beta.1`. Only on purpose ([a major](#a-major-on-purpose)); don't write one until you mean 1.0 |

  A beta follows semantic-release's rule for a pre-release branch: after a beta, the next number of the same version, unless the last stable bumped by the commits since the last release is higher (that then starts at `beta.1`); after a stable, that stable bumped. So after `v0.1.1`, a run over a `feat` makes `0.2.0-beta.1`, and a later run over a `fix` or `feat` makes `0.2.0-beta.2`; a `BREAKING CHANGE:` footer would start `1.0.0-beta.1`. Merges in between are gathered into one beta, its notes listing each. A stable from main is the last stable bumped by the commits since it.

- **The version comes from the tag.** `release.sh` passes it to `xcodebuild` as `MARKETING_VERSION`; `project.yml`'s `0.1.1` is the local default only.
- **The build number is `git rev-list --count` of the tag's commit.** It rises with every squash merge, it is the same in CI and on the Mac, and a stable made from a beta keeps its beta's number (the same bits, so Sparkle offers a beta user nothing). It is why **main's history is never rewritten**: a lower count is an older build to Sparkle, and installed copies would stop updating.
- **Channels.** A beta's appcast item carries `<sparkle:channel>beta</sparkle:channel>`; a stable's carries none. A beta build (its version has `-beta.`) follows both; a stable build follows stables only. There is no switch: Settings → General → Updates shows the channel the running version implies.
- **Notes.** `cut.mjs` writes Foundry-style grouped notes (semantic-release's notes generator, run by it) on the GitHub release (Features, Bug Fixes, Performance Improvements, Reverts, Code Refactoring, Documentation). The feed and `/changelog` show the same sections with plain titles, and links into this private repo stripped.

## PR titles

The PR title becomes the squash commit, which decides the release and how it reads in the notes. `pr-title.yml` checks every PR with `scripts/release/pr-title.mjs`:

```
<type>(<scope>): <subject>
```

- `type` is one of `feat`, `fix`, `perf`, `refactor`, `revert`, `docs`, `chore`, `test`, `ci`, `build`, `style`.
- `scope` is optional, lowercase kebab: `feat(snapping): …`, `fix(agents-window): …`.
- No `!`: `feat(x)!: y` fails. The squash body is blank, so a bang in the title would be the only sign of a major, and a silent one; `release.config.mjs` ignores it anyway (a `feat(x)!:` commit is a minor).
- `Settings: fold Sound` fails; `feat(Snapping): x` fails (scope case); `feat:x` fails (space).

### A major, on purpose

A major is made only one way: a squash merge whose commit body you edit to carry the footer. On the PR, choose **Squash and merge**; GitHub then shows the commit message, title and (blank) body, and lets you edit both before you confirm. Leave the title as it is and type in the body:

```
BREAKING CHANGE: what breaks, and what a user does about it.
```

The footer's text becomes the notes' "Breaking Changes" section. Nothing else makes a major: not a `!`, not the word "BREAKING" alone, not a footer in a commit of the PR's branch (the squash body is blank by default, so they never reach main).

## Before the first release

The owner does these by hand, once, before the first run of Release, which then cuts `v0.2.0-beta.1`.

1. **Repo merge settings.** Squash merges only, with the PR title as the commit title and no commit-list body, so the linted title is what `cut.mjs` reads:

   ```bash
   gh api -X PATCH repos/HigorAlves/luna-tui \
     -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=BLANK \
     -F allow_merge_commit=false -F allow_rebase_merge=false
   ```

   The default, `COMMIT_OR_PR_TITLE`, takes a one-commit PR's commit title instead of the PR's.

2. **Seed tag**, on main's HEAD right before merging:

   ```bash
   git fetch origin
   git tag -a v0.1.1 origin/main -m "Luna 0.1.1 (hand-built)"
   git push origin v0.1.1
   ```

   Without it, `release.yml` only writes "No release yet" to its summary. There is no release branch to make: versions come from the tags.

   The app moved here from the luna-notch repo, whose tags do not come with it. In this repo, put `v0.1.1` on the commit before the app came in, and the last beta luna-notch cut on the commit that brought the app in. The next beta then counts only the app's commits after it (`cut.mjs` `APP_PATHS`).

3. **The `release` Environment, and a tag ruleset.** The signing and feed secrets live in an Environment named `release`, not in the repo: only a run from `main` or a `v*` tag may deploy to it, and `build-release.yml`'s package job is the only job that names it. Then a ruleset lets only GitHub Actions create, move or delete a `v*` tag, so no one can hand the build a tag Release didn't make. (`build-release.yml` also refuses a tag whose commit isn't on `origin/main`.) Both need GitHub Pro or Team on a private repo. Do it after step 2, or the seed tag can't be pushed:

   ```bash
   repo=repos/HigorAlves/luna-tui

   # The Environment, deployable only from the branches and tags its policies name.
   gh api -X PUT "$repo/environments/release" --input - <<'JSON'
   { "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true } }
   JSON
   gh api -X POST "$repo/environments/release/deployment-branch-policies" -f name=main -f type=branch
   gh api -X POST "$repo/environments/release/deployment-branch-policies" -f name='v*' -f type=tag
   gh api "$repo/environments/release/deployment-branch-policies" --jq '.branch_policies[] | "\(.type) \(.name)"'
   #   branch main / tag v*

   # v* tags: only GitHub Actions (app 15368, which GITHUB_TOKEN pushes as) may create, move or delete one.
   gh api -X POST "$repo/rulesets" --input - <<'JSON'
   {
     "name": "Release tags: GitHub Actions only",
     "target": "tag",
     "enforcement": "active",
     "conditions": { "ref_name": { "include": ["refs/tags/v*"], "exclude": [] } },
     "rules": [{ "type": "creation" }, { "type": "update" }, { "type": "deletion" }],
     "bypass_actors": [{ "actor_id": 15368, "actor_type": "Integration", "bypass_mode": "always" }]
   }
   JSON
   gh api "$repo/rulesets" --jq '.[] | "\(.id) \(.name) \(.enforcement)"'   # note the id, for Recovery
   ```

   If GitHub refuses the GitHub Actions app as a bypass actor, don't drop the ruleset's rules to make it pass: a release tag then needs another pusher (a GitHub App or deploy key in `release.yml`), which is a change to the pipeline.

   **On this repo it is refused** (checked 2026-10-18: "Actor GitHub Actions integration must be part of the ruleset source or owner organization"; a personal account's repo has no owner organization). So there is no tag ruleset today. What still stands between a hand-made tag and a signed build: the `release` Environment's rules (only `main` and `v*` refs deploy), and `build-release.yml` refusing a tag whose commit isn't on `origin/main`. Anyone with write access can still push a `v*` tag on a commit of main; moving the repo to an organization, or a GitHub App that pushes the tags, would let the ruleset go back on.

   Every secret below goes into the Environment (`gh secret set … --env release`). **Set one as a repo secret already?** Move it: GitHub never shows a secret's value, so set it again from your password manager or its file with `--env release`, then delete the repo copy with `gh secret delete <NAME>`. A repo secret is readable by every workflow on every branch; an Environment's only by runs its rules allow.

4. **Developer ID certificate.** In Keychain Access, export "Developer ID Application: … (7XT3263AUJ)" with its private key as `cert.p12`, with a strong password. Then:

   ```bash
   base64 -i cert.p12 | gh secret set DEVELOPER_ID_P12_BASE64 --env release
   gh secret set DEVELOPER_ID_P12_PASSWORD --env release   # paste the password at the prompt
   rm cert.p12
   ```

5. **App Store Connect API key, for notarizing.** App Store Connect → Users and Access → Integrations → Team Keys → create a key with the Developer role. It downloads once, as `AuthKey_<KEYID>.p8`: keep it in your password manager.

   ```bash
   gh secret set NOTARY_KEY_ID --env release --body <KEYID>
   gh secret set NOTARY_ISSUER_ID --env release --body <issuer-id>   # the Issuer ID above the keys; skip it for an Individual key
   base64 -i AuthKey_<KEYID>.p8 | gh secret set NOTARY_KEY_P8_BASE64 --env release
   ```

6. **Sparkle's EdDSA keys.** Resolve the Sparkle package where `release.sh` keeps it, then make the key pair. `generate_keys` saves the private key in your login Keychain and prints the public key:

   ```bash
   cd apple && xcodegen
   xcodebuild -resolvePackageDependencies -project Luna.xcodeproj -scheme Luna -clonedSourcePackagesDirPath .build/spm
   .build/spm/artifacts/sparkle/Sparkle/bin/generate_keys        # prints the public key (again later: generate_keys -p)
   ```

   - Put the public key in `apple/project.yml` as `SUPublicEDKey`, replacing `SET-BEFORE-FIRST-RELEASE`, on the PR's branch. `release.sh` refuses to ship the placeholder, and the updater doesn't start without the real key.
   - Export the private key for CI, keep a copy in your password manager, and delete the file:

     ```bash
     .build/spm/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle_private.txt
     gh secret set SPARKLE_ED_PRIVATE_KEY --env release < sparkle_private.txt
     rm sparkle_private.txt
     ```

   **Losing this key, or changing the public key once shipped, means installed copies can never update again** (see [Keys: loss and rotation](#keys-loss-and-rotation)).

7. **Vercel Blob.**
   - In Vercel → Storage, create a Blob store with access **Public** (it can't be changed later), in a region near you.
   - Its read-write token goes to GitHub: `gh secret set BLOB_READ_WRITE_TOKEN --env release` (paste at the prompt).
   - In the site's Vercel project, set where the feed lives, for Production and Preview, then redeploy:

     ```bash
     cd site
     vercel env add LUNA_UPDATES_URL production   # https://<store-id>.public.blob.vercel-storage.com/updates
     vercel env add LUNA_UPDATES_URL preview
     ```

   - Confirm the project's Root Directory is `site/`, so the root `package.json` (release tooling) is never what Vercel builds. The site still deploys from the luna-notch repo, until a new one replaces it.

8. **Runner and cost.** Confirm the `xcode-27` runner is available to this private repo (Settings → Actions → Runners) and that macOS minutes are budgeted: a release is roughly 20–30 macOS minutes (an archive and two notarizations).

9. **The local dry run** (below): install dmgbuild ([The disk image](#the-disk-image)), then `pnpm install && pnpm release:dry-run -- --build-only 0.2.0-beta.1`. Open the zip and the DMG, and check that the app's `Info.plist` reads `0.2.0-beta.1 (N)`.

10. **Secrets checklist.** `gh secret list --env release` shows all seven, and `gh secret list` (the repo's) shows none of them: `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` (Team keys only), `NOTARY_KEY_P8_BASE64`, `SPARKLE_ED_PRIVATE_KEY`, `BLOB_READ_WRITE_TOKEN`. None of them goes in a file in the repo.

## Secrets

All seven are secrets of the `release` Environment (step 3), never of the repo.

| Secret | What it is | Made by | Without it |
|---|---|---|---|
| `DEVELOPER_ID_P12_BASE64` | the Developer ID Application certificate and key, base64 | step 4 | no build: the run writes "No builds for vX: signing secrets are not set" and stays green |
| `DEVELOPER_ID_P12_PASSWORD` | the .p12's password | step 4 | same |
| `NOTARY_KEY_ID` | the App Store Connect API key's ID | step 5 | same |
| `NOTARY_ISSUER_ID` | its issuer ID (Team keys only) | step 5 | notarytool runs without `--issuer`, as an Individual key needs |
| `NOTARY_KEY_P8_BASE64` | the .p8, base64 | step 5 | no build |
| `SPARKLE_ED_PRIVATE_KEY` | Sparkle's EdDSA private key | step 6 | the release gets its zip and DMG, the feed is not updated (summary note) |
| `BLOB_READ_WRITE_TOKEN` | the Blob store's read-write token | step 7 | same |

CI writes the .p12 and the .p8 to `$RUNNER_TEMP` only, imports the certificate into a temporary keychain with a random password, and deletes the keychain and every key file in the step right after the build, before any npm package runs ("Drop the signing keys"), and again in an `always()` step for a run that failed. The site needs no secret: the store is public, and `LUNA_UPDATES_URL` is only its address.

**The Sparkle key reaches one step only**, "Sign the zip for Sparkle" (`release.sh --sparkle-sign-only`), which builds nothing and hands the key to `sign_update` on stdin. It is never in the build step's environment: Xcode's script phases print their whole environment to the log unless told not to, and the escaping they log (`…\=`) defeats GitHub's masking. Every script phase in `apple/project.yml` has `showEnvVars: false` as well. `workflows.test.mjs` and `xcode-project.test.mjs` fail if either slips.

> **If a run had the Sparkle key before this was fixed:** a `build-release.yml` run whose "Build, sign, notarize, package" step had `SPARKLE_ED_PRIVATE_KEY` in its env (any run before the commit that split out the signing step) may have printed it. Open each such run's log, search the "Bundle the luna Claude Code plugin" phase for `SPARKLE_ED_PRIVATE_KEY`, and if it is there, or the log is gone and you can't tell, treat the key as leaked: delete the run's logs (`gh run delete <id>`), and rotate it as [Keys: loss and rotation](#keys-loss-and-rotation) says, before any copy ships with the old public key, if you still can.

## The dry run

From the repo root, on the Mac. Nothing is notarized, stapled, signed for Sparkle, tagged or uploaded:

```bash
pnpm install                                        # and dmgbuild, once: see The disk image
pnpm release:dry-run                                # which beta would this checkout cut? then build that version
pnpm release:dry-run -- --build-only 0.2.0-beta.1   # skip cut.mjs, build this version (add --plan to print its steps)
pnpm release:dry-run -- --plan                      # print release.sh's steps for a stand-in version: asks cut.mjs nothing, builds nothing
node scripts/release/cut.mjs stable --dry-run       # which stable would Release cut (add --from v0.2.0-beta.3 or --from main)
```

- The first form asks `cut.mjs beta --dry-run`, which reads the local tags and commits only (run `git fetch --tags origin` first, on main) and asks GitHub nothing; it prints "No release due on main" when nothing is.
- `release.sh` prints where the zip, the DMG and `release.env` went (`Ready: …`, a temporary folder unless `--out DIR`). With no Developer ID certificate in the keychain, the app is built unsigned.
- In CI, the same workflows skip cleanly without secrets: a fork or a fresh repo has green runs that say what is missing.

A full local build (signed, notarized with a notarytool profile, Sparkle-signed from the login Keychain) is `bash scripts/notch/release.sh 0.2.0-beta.1 --sparkle-keychain`, after `xcrun notarytool store-credentials luna-notary --apple-id <you> --team-id 7XT3263AUJ`. It publishes nothing, and nothing it makes is uploaded by hand: releases come only from CI.

## The disk image

The DMG opens on **Eclipse night**: a Finder window of 660 × 400 points on Luna's navy, a few stars, the crescent's rim at the top right, "Drag Luna into Applications", a cream arc from Luna to the Applications link, and Eclipse as the volume's icon. Three files make it, and none is edited by the build:

| File | What |
|---|---|
| `docs/design/dmg/dmg-background.html` | draws the picture behind the icons: everything but the icons and their names, which Finder draws. Its `#layout` block holds the window size, the icon size and slots, and the slate ledges under the names (where Finder's black and white label text both read) |
| `apple/dmg/background.tiff` | that page exported at 1× and 2× into one Retina TIFF. Generated, never hand-edited |
| `apple/dmg/dmg-settings.py` | dmgbuild's settings: the window (no toolbar, sidebar or status bar), icon view at 128 with 12 pt names, Luna.app and the Applications link in their slots, the background, the volume icon, the name "Luna", ULFO on APFS |

`release.sh` makes the volume icon from `apple/Luna/Assets.xcassets/AppIcon.appiconset` (Eclipse) with `iconutil` at build time, then runs dmgbuild, which writes Finder's `.DS_Store` itself: no Finder, no AppleScript, so the runner lays it out as the Mac does. The DMG is then signed, notarized and stapled as before.

**Changing the look.** Edit the page; serve the repository root (`python3 -m http.server`) and open `/docs/design/dmg/dmg-background.html` to see it in a Finder window, Light and Dark. Then export it and commit the TIFF with the page:

```bash
python3 scripts/notch/export-dmg-background.py   # headless Chrome; writes apple/dmg/background.tiff
```

Moving an icon or resizing the window is a change to the page's `#layout` **and** `dmg-settings.py`: `scripts/release/dmg.test.mjs` fails until they agree. Finder's window bounds include its title bar (32 points, measured on macOS 27), so `dmg-settings.py` adds it to the picture's height. Check the result with a dry run: mount the DMG and look at the window.

**Installing dmgbuild.** It is pinned, with the hash of every wheel, in `apple/dmg/requirements.txt`, and lives in a venv under `apple/.build/` (git-ignored), where `release.sh` finds it (`DMGBUILD` names another; else the PATH's). From the repository root, once:

```bash
python3 -m venv apple/.build/dmgbuild
apple/.build/dmgbuild/bin/pip install --require-hashes --only-binary :all: --no-deps -r apple/dmg/requirements.txt
```

Not `pip3 install --user dmgbuild`: Homebrew's Python refuses it (PEP 668), and macOS's own `/usr/bin/python3` is older than dmgbuild needs. `release.sh` stops before building anything when dmgbuild is missing, and says this; `--plan` needs none. CI's "Install dmgbuild" step runs the same two lines, before the signing keychain exists and with no secret in its env; `release.sh` also strips the notary and Sparkle variables from dmgbuild's env. To bump it, download the new wheels (`pip download --only-binary :all: --no-deps dmgbuild==X ds_store==Y mac_alias==Z`), `pip hash` each, and update the file.

## Cut a release

Merging to main cuts nothing; a release is cut when you ask for one, a beta or a stable. In Actions → Release → Run workflow, pick **type** (beta | stable), optionally **from** (stable only) and **dry_run**; or from the terminal:

```bash
gh workflow run release.yml -f type=beta                                    # the next beta
gh workflow run release.yml -f type=stable -f dry_run=true                  # which stable would it be? nothing made
gh workflow run release.yml -f type=stable                                  # the latest beta made stable
gh workflow run release.yml -f type=stable -f from=v0.2.0-beta.12           # that beta made stable
gh workflow run release.yml -f type=stable -f from=main                     # main itself, skipping beta
gh run watch "$(gh run list -w release.yml -L1 --json databaseId -q '.[0].databaseId')"
```

The job runs only from main (any other branch is skipped); `cut.mjs` decides the version, makes the tag and the GitHub release with `gh`, and `build-release.yml` builds it. The run's summary says what it cut, from what (`v0.2.0-beta.3 → v0.2.0 at <sha>`).

- **Beta:** every commit on main since the last release, in one beta (or nothing, if none has a releasing type). To see which version first, run `pnpm release:dry-run` on an up-to-date main ([The dry run](#the-dry-run)); it then builds that version locally, publishing nothing.
- **Stable from a beta** (the default, or `from=<beta tag>`): `vX.Y.Z` on that beta's own commit, so what ships stable is exactly what beta users ran. It gets the beta's build number: stable installs see it, the beta install isn't offered it (same build) and keeps getting betas.
- **Stable from main** (`from=main`): `vX.Y.Z` on main's HEAD, the last stable bumped by the commits since it. Faster for an urgent fix, but no beta user has run it: try it with `dry_run` first.
- Refused before anything is made, with the reason in the summary: a `from` that isn't a beta tag or `main`, a beta that doesn't exist or isn't on main, a stable that already exists or would be older than the last stable, a stable from main with nothing releasable since the last stable.
- After a stable, `latest.json`'s `stable` slot moves; `beta`, and so `/download/beta`, stays on the newest beta. The next beta after `v0.2.0`, over a `fix`, is `v0.2.1-beta.1`.

## Recovery

- **The build failed** (notarization, a runner, a flaky step): fix the cause, then build the tag again. Every GitHub upload uses `--clobber` and every feed write is an upsert, so a re-run of one tag repairs it, including a half-published feed. On Blob, the versioned zip and DMG are written once: a re-run builds new bytes (and a new signature), but those URLs are cached for a month, so a zip the feed already lists is kept with its item's signature and length, and a DMG already there is kept with its size; the summary says so. A zip no feed item names yet is replaced:

  ```bash
  gh workflow run build-release.yml -f tag=v0.2.0-beta.3
  ```

  Run it from `main` (the default): the `release` Environment refuses any other branch, and the run refuses a tag whose commit isn't on `origin/main`.

  Close the "Release pipeline failed" issue once it is green.
- **Notarization said Invalid**: the log names the binary. The failing step prints `xcrun notarytool log <id>` with the flags to use; run it with the API key's values.
- **No release was cut** by a run of Release: no commit since the last release has a releasing type (`docs:`, `chore:`… only), or there is no `v*` tag yet (the run's summary says "No release yet"), or a stable was refused (the summary says why), or the run was started from a branch other than main (the job is skipped).
- **The `Release` job failed.** Read its log. `gh release create` makes the tag and the release in one call, so a job that failed before it made nothing: re-run it. If the release exists but the build never started, don't run Release again (a beta would cut the next number): build that tag by hand with `build-release.yml`, as above. If a tag exists with no GitHub release, delete that one unbuilt tag, the only time a tag is touched by hand, then re-run the job, and `cut.mjs` cuts it again whole. The tag ruleset (step 3) refuses the delete, so turn it off for that moment only:

  ```bash
  gh api -X PUT repos/HigorAlves/luna-tui/rulesets/<id> -f enforcement=disabled
  git push origin :refs/tags/v0.2.0-beta.3
  gh api -X PUT repos/HigorAlves/luna-tui/rulesets/<id> -f enforcement=active
  ```
- **The feed looks stale**: Blob's CDN keeps `appcast.xml`, `releases.json`, `latest.json` and `Luna-beta.dmg` for at most 60 s; the site re-reads the feed every minute and the changelog and buttons every five. `/download/beta` redirects to the versioned DMG, never the latest-beta copy, so it can't hand out a stale one.
- **A bad beta shipped**: never delete or rewrite it. Fix forward: merge a `fix:` (or `revert:`), then run Release; the next beta is offered to every install.

## Keys: loss and rotation

- **Sparkle EdDSA key.** Installed copies trust only the `SUPublicEDKey` they shipped with. Keep the private key in your login Keychain and your password manager, and never change `SUPublicEDKey` casually. If the key is lost or leaked, make a new pair (step 6), ship the next release with the new public key, and tell users to download that one by hand from `/download/beta`; updates work again from it. Sparkle documents a key-rotation path for apps signed with Developer ID; read its "Signing updates" documentation and try it on an installed beta before relying on it.
- **Developer ID certificate.** It lasts five years. Renew it in Xcode → Settings → Accounts (same team, 7XT3263AUJ, so Sparkle still accepts the next update), export a new .p12 and redo step 4.
- **Notary API key.** Revoke it in App Store Connect if it leaks, make a new one and redo step 5.
- **Blob token.** Roll it in Vercel and redo `gh secret set BLOB_READ_WRITE_TOKEN --env release`. The public URLs don't change.

## What is public

The repo is private; the feed is not. Plainly:

- **Anyone with the link can download** every update zip (`updates/Luna-<version>.zip`), every DMG (`updates/Luna-<version>.dmg`, and the latest beta's copy at `updates/Luna-beta.dmg`), `appcast.xml`, `releases.json` and `latest.json`. They sit on a Public Vercel Blob store, and the store's URLs need no credentials.
- **`/download/beta` hands the latest beta's DMG to anyone** who opens it, and the site's home and Features pages link to it.
- **The release notes** on the feed and `/changelog` are public, with links into the repo stripped. Write commit subjects you are happy to publish.
- **Only the GitHub releases** (their notes and assets) stay private to the repo's collaborators.

What the app sends: the direct build checks `https://luna-sigma-nine.vercel.app/updates/appcast.xml` once a day, after Sparkle asks the user the first time, with Luna's version in the User-Agent and no system profile (`SUEnableSystemProfiling` is `NO`). It can be turned off in Settings → General → Updates. A Debug build, the test host and the App Store build never check. The site's privacy page says the same.

## Where things live

| Path | What |
|---|---|
| `release.config.mjs`, `package.json` | the commit rules and notes for semantic-release's two plugins, which `cut.mjs` runs; pinned, dev-only, never shipped |
| `scripts/release/` | `notes`, `appcast`, `feed` (releases.json), `latest` (latest.json), `cut` (the version, the tag, the release), `pr-title`, `dry-run.sh`, and `publish-feed`, the one that writes; `pnpm test:release` runs their `node:test` suites |
| `scripts/release/fixtures/` | a real notes body, `releases.json` and `latest.json`: the site's tests read them too |
| `scripts/notch/release.sh` | the one build, CI's and the Mac's |
| `docs/design/dmg/`, `apple/dmg/`, `scripts/notch/export-dmg-background.py` | the DMG's look ([The disk image](#the-disk-image)) |
| `.github/workflows/` | `release.yml` (beta or stable), `build-release.yml`, `pr-title.yml` |
| `apple/project.yml` | `SUFeedURL`, `SUPublicEDKey`, the Sparkle package (`exactVersion`), the version settings |
| `apple/Luna/App/Updates/Updater.swift` | Sparkle in the direct build; `AppVersion`, `UpdatesSection`, `UpdateMenu` beside it |
| luna-notch's `site/src/lib/releases.ts`, `download.ts` | the site's reading of the feed; `site/src/app/updates/appcast.xml`, `changelog`, `download/beta` |
