# The repo's sandbox image: `.devcontainer/`

The machine runs every stage and check in its runner image unless the repo names its own base. Write a `.devcontainer/` when the runner
image cannot run the repo's checks: a toolchain version it does not have (Python 3.11, an old Node), a system tool the tests call (`psql`,
`jq`, `ffmpeg`), or dependencies that take long to install on every clone.

## What the machine does with it

From `docs/configuration.md`, "Devcontainer support" and the `sandbox` row (in the Luna repository):

- The machine reads `.devcontainer/devcontainer.json` (or `.devcontainer.json`) **from the person's checkout**, never from a card's
  folder, only when `luna.yaml` names no `sandbox.image.base`. JSONC is fine.
- `image` is a base the person approves. `build.dockerfile` (with `context` and `args`) is used when there is no `image`.
- **Nothing builds until the person approves the Dockerfile.** The approval is the exact sha-256 of the file, the sorted `build.args`
  and the context path. A `Dockerfile.dockerignore` beside the Dockerfile is read and covered by the same approval. Any edit asks again.
- The build runs with BuildKit, with open network access and no secrets. The machine then adds its own layer on top.
- `containerEnv` (plain strings) reaches the repo's install, checks and app, **not the agent stages**. A Dockerfile `ENV` is in the image,
  so every container gets it, the agents' own test runs too.
- `features`, lifecycle commands (`postCreateCommand`, …), `mounts`, `runArgs` and `remoteUser` are not applied: `GET /repos` lists each
  under `notes`.

## What to write

`.devcontainer/devcontainer.json`:

```jsonc
{
  "name": "<repo> (Luna sandbox)",
  // The context is the repo root, so the Dockerfile can copy the lockfiles.
  "build": { "dockerfile": "Dockerfile", "context": ".." }
}
```

`.devcontainer/Dockerfile`:

1. **Pin the toolchain** to the version CI and production use (`FROM python:3.11.15-bookworm`, `FROM node:22.12-bookworm`). The base
   must be Linux, glibc, the host's architecture, with a shell and git.
2. **Add the system tools the tests call**, at the version their service needs (`postgresql-client-18` for a `postgres:18` service; the
   PGDG apt repository when Debian's is older).
3. **Put CI's test env as `ENV`**: the values CI's workflow sets for the test job, so an agent that runs one test file sees what CI sees.
   **Only values CI itself commits** (dummy keys, `ENV=testing`). Never a real secret: the file is committed and the build has no secrets.
   A value that a service gives (a database URL) goes in the service's `exports`, not here.
4. **Install the dependencies from the lockfiles alone**, copied in before anything else, so the layer is cached until a lockfile changes:

   ```dockerfile
   COPY requirements.txt requirements-dev.txt /tmp/requirements/
   RUN pip install -r /tmp/requirements/requirements-dev.txt
   ```

   The card's own install still runs in its clone; this layer makes it fast.

`.devcontainer/Dockerfile.dockerignore`, **when the repo's root `.dockerignore` hides a file the image needs** (often the lockfiles or
`requirements*.txt`). It replaces the root file for this build. Allow only what the Dockerfile copies:

```
*
!requirements.txt
!requirements-dev.txt
```

## Approval and the build

The skill never approves the image. After the file is in the person's checkout:

1. Read the repo's row in `GET /repos`. `image.pendingDockerfile` is `{ path, key, changed }`; `notes[]` says what waits.
2. Tell the person to approve it in Luna Notch (Harness → Repos) or with `POST /repos/base/approve` `{ repo, base: "<key>" }` themselves.
3. Poll `GET /repos` until `image.inUse` is the repo's own image (`hardness-runner-<slug>:<hash>`), or `image.lastFailure` names why the
   build failed. Fix a failure and ask for the approval again (the key changed).

Then prove (SKILL.md step 9): the proof runs in the new image.
