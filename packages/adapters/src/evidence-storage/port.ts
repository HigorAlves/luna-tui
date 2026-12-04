import type { EvidenceStoragePort } from "@hardness/application/shared";

import { localEvidenceStorage } from "./local.ts";
import { releaseAssetStorage } from "./release-asset.ts";

export const evidenceStoragePort: EvidenceStoragePort = { releaseAssetStorage, localEvidenceStorage };
