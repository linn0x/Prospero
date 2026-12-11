// Finalize an ad-hoc signed local bundle after codesign changes runtime hashes.
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { runtimeManifest, verifyRuntimeManifest } from "./runtime-manifest.mjs";

if (process.platform !== "darwin") throw new Error("Local macOS packaging requires macOS");
const desktop = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const output = path.resolve(desktop, "../../dist/desktop");
const app = process.argv[2] ? path.resolve(process.argv[2])
  : [path.join(output, `mac-${process.arch}`, "Prospero.app"), path.join(output, "mac", "Prospero.app")]
    .find(candidate => existsSync(candidate));
if (!app) throw new Error("No packaged Prospero app found");
// This helper must never replace a distribution certificate with ad-hoc signing.
// codesign writes its signature description to stderr.
const details = spawnSync("codesign", ["-dv", app], { encoding: "utf8" });
if (details.status !== 0 || !details.stderr.includes("Signature=adhoc")) {
  throw new Error("Only ad-hoc signed local bundles may be finalized");
}
const RUNTIME_BINARY_IDENTIFIERS = {
  "prosperod-rs": "ai.prospero.daemon.rust",
  "prospero": "ai.prospero.cli",
  "prospero-execution-host": "ai.prospero.execution-host",
  "prospero-budget-host": "ai.prospero.budget-host",
};

const runtime = path.join(app, "Contents/Resources/runtime");
const entitlementsPath = path.join(desktop, "assets/entitlements.mac.plist");
for (const [binaryName, stableIdentifier] of Object.entries(RUNTIME_BINARY_IDENTIFIERS)) {
  const binaryPath = path.join(runtime, binaryName);
  if (!existsSync(binaryPath)) continue;
  execFileSync("codesign", [
    "--force", "--sign", "-", "--identifier", stableIdentifier,
    "--options", "runtime", "--entitlements", entitlementsPath, binaryPath,
  ], { stdio: "inherit" });
}
const manifestPath = path.join(runtime, "runtime-manifest.json");
const previous = JSON.parse(readFileSync(manifestPath, "utf8"));
const manifest = runtimeManifest(runtime, previous.platform, previous.architecture);
writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`);
// Re-sign only the outer bundle; nested runtime signatures and identifiers must remain intact.
execFileSync("codesign", ["--force", "--sign", "-", "--options", "runtime",
  "--entitlements", entitlementsPath, app], { stdio: "inherit" });
execFileSync("codesign", ["--verify", "--deep", "--strict", app], { stdio: "inherit" });
verifyRuntimeManifest(runtime);
console.log(JSON.stringify({ ok: true, app, runtimeManifestVerified: true }));
