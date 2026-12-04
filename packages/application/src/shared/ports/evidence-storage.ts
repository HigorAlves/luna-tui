// The port to where a pack's media go: `EvidenceStorage` (in `evidence/evidence-storage.ts`) is the interface; the adapters are its targets.
import type { EvidenceStorage } from "@application/evidence/evidence-storage.ts";
import type { GitHub } from "../github.ts";

export interface EvidenceStoragePort {
  /** The `release_asset` target: files become assets of the draft pre-release of the repository, through the GitHub port. */
  releaseAssetStorage(github: GitHub): EvidenceStorage;
  /** The `local` target: nothing is uploaded and every media entry stays a copy under the machine's own store. */
  localEvidenceStorage(): EvidenceStorage;
}
