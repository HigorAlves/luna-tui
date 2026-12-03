import { app } from "@hardness/tsdown-config";

// The machine as one file: the layer packages (@hardness/*) are bundled from their source (the `development`
// export condition), so building the machine never waits on theirs; npm dependencies stay external.
export default app({
  inputOptions: { resolve: { conditionNames: ["development", "import", "default"] } },
  // The helper git runs as its credential helper is a file of its own: packages/adapters/src/git/credential-helper.mjs
  // next to the bundle, and copied by the Dockerfile to /opt/luna/credential-helper.mjs.
  copy: [{ from: "../../packages/adapters/src/git/credential-helper.mjs", to: "dist" }],
});
