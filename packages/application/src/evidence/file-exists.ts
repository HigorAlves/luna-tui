// Whether a local path exists on the disk: the default `exists` of the domain's `packComplete` and `repairPack`.
import { existsSync } from "node:fs";

export const pathExistsSync = (path: string): boolean => existsSync(path);
