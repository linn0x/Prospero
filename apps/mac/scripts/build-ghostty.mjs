#!/usr/bin/env node
// Builds libghostty with Prospero's external IO backend into apps/mac/.ghostty.
// Works on its own copy of the pinned source; the original checkout is untouched.
import { spawnSync } from "node:child_process";
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { delimiter, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const cache = resolve(homedir(), "Library/Caches/Prospero-native");
const upstream = process.env.PROSPERO_GHOSTTY_SOURCE || join(cache, "ghostty-v1.3.1");
const source = join(cache, "ghostty-v1.3.1-mac");
const zig = process.env.PROSPERO_ZIG || join(cache, "zig-aarch64-macos-0.15.2/zig");
const revision = "332b2aefc6e72d363aa93ab6ecfc86eeeeb5ed28";
const run = (command, args, options = {}) => {
  const result = spawnSync(command, args, { stdio: "inherit", ...options });
  if (result.status !== 0) throw new Error(`${command} failed (${result.status}): ${result.error || ""}`);
};
// The Metal compiler only ships with full Xcode (plus its separately downloaded Metal
// Toolchain), never with the Command Line Tools that xcode-select often points at.
function metalDeveloper() {
  if (process.env.PROSPERO_GHOSTTY_METAL_DEVELOPER_DIR) return process.env.PROSPERO_GHOSTTY_METAL_DEVELOPER_DIR;
  const selected = spawnSync("xcode-select", ["-p"], { encoding: "utf8" }).stdout.trim();
  const xcodes = readdirSync("/Applications").filter((name) => /^Xcode.*\.app$/.test(name)).sort()
    .map((name) => `/Applications/${name}/Contents/Developer`);
  const found = [selected, ...xcodes].find((dir) =>
    spawnSync("xcrun", ["-sdk", "macosx", "metal", "--version"], { stdio: "ignore", env: { ...process.env, DEVELOPER_DIR: dir } }).status === 0);
  if (!found) throw new Error("No Xcode with a working Metal compiler; install Xcode, run `xcodebuild -downloadComponent MetalToolchain`, or set PROSPERO_GHOSTTY_METAL_DEVELOPER_DIR.");
  return found;
}
const metalDeveloperDir = metalDeveloper();
if (!existsSync(source)) {
  if (!existsSync(upstream)) throw new Error(`Clone ghostty-org/ghostty at ${revision} into ${upstream} first.`);
  run("cp", ["-Rc", upstream, source]);
}
const head = spawnSync("git", ["rev-parse", "HEAD"], { cwd: source, encoding: "utf8" }).stdout.trim();
if (head !== revision) throw new Error(`Ghostty revision mismatch: expected ${revision}, got ${head}`);
run("git", ["checkout", "--force", "--", "."], { cwd: source });
rmSync(join(source, "src/termio/External.zig"), { force: true });
for (const patch of ["standalone-library.patch", "external-io.patch", "hidden-frames.patch"]) run("git", ["apply", join(root, "Ghostty", patch)], { cwd: source });
const developerDir = process.env.PROSPERO_GHOSTTY_DEVELOPER_DIR || "/Library/Developer/CommandLineTools";
// Only libSystem's own (first) `targets:` list matters; later re-exported documents in
// the same .tbd may still mention arm64 when libSystem itself is arm64e-only.
const hasArm64Stubs = (sdk) => {
  try {
    const tbd = readFileSync(join(sdk, "usr/lib/libSystem.tbd"), "utf8");
    const start = tbd.indexOf("targets:");
    return start >= 0 && /\barm64-macos\b/.test(tbd.slice(start, tbd.indexOf("]", start)));
  } catch { return false; }
};

// Zig 0.15's Mach-O linker cannot read arm64e-only libSystem stubs (Xcode 26.4+,
// macOS 27 SDKs). Zig asks `xcrun --show-sdk-path` for the native SDK, so when the
// default one is arm64e-only, answer with the newest installed SDK that still ships
// arm64 stubs.
function linkableSdk() {
  if (process.env.PROSPERO_GHOSTTY_SDK) return process.env.PROSPERO_GHOSTTY_SDK;
  const current = spawnSync("xcrun", ["--sdk", "macosx", "--show-sdk-path"], { encoding: "utf8", env: { ...process.env, DEVELOPER_DIR: developerDir } }).stdout.trim();
  if (hasArm64Stubs(current)) return null;
  const sdks = join(developerDir, "SDKs");
  const candidate = (existsSync(sdks) ? readdirSync(sdks) : [])
    .filter((name) => /^MacOSX\d+(\.\d+)*\.sdk$/.test(name))
    .sort((a, b) => b.localeCompare(a, undefined, { numeric: true }))
    .map((name) => join(sdks, name))
    .find(hasArm64Stubs);
  if (!candidate) throw new Error(`${current} only has arm64e stubs, which Zig 0.15 cannot link; install an SDK with arm64 stubs (e.g. MacOSX15.4.sdk) under ${sdks} or set PROSPERO_GHOSTTY_SDK.`);
  return candidate;
}

// Command shims that sit first on PATH for the duration of `zig build`.
function toolShims() {
  const dir = mkdtempSync(join(tmpdir(), "prospero-ghostty-shims-"));
  // Zig writes archive members that are not 8-byte aligned and have mode 0. Apple's
  // libtool silently drops them while building libghostty-fat.a (including
  // libghostty_zcu.o, i.e. all of Ghostty's API) and ld refuses them outright.
  // Unpack each input archive and give the real libtool plain object files.
  writeFileSync(join(dir, "libtool"), `#!/bin/sh
set -e
if [ "$1" != "-static" ] || [ "$2" != "-o" ]; then exec /usr/bin/libtool "$@"; fi
out=$3; shift 3
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
i=0
for input in "$@"; do
  i=$((i + 1)); mkdir "$work/$i"
  case "$input" in
    /*) path=$input ;;
    *) path=$PWD/$input ;;
  esac
  case "$input" in
    *.a) (cd "$work/$i" && /usr/bin/ar -x "$path" && rm -f __.SYMDEF* && chmod 644 ./*) ;;
    *) cp "$path" "$work/$i/" ;;
  esac
done
exec /usr/bin/libtool -static -o "$out" "$work"/*/*
`);
  chmodSync(join(dir, "libtool"), 0o755);
  const sdk = linkableSdk();
  if (sdk) {
    writeFileSync(join(dir, "xcrun"), `#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = "--show-sdk-path" ]; then echo '${sdk}'; exit 0; fi
done
exec /usr/bin/xcrun "$@"
`);
    chmodSync(join(dir, "xcrun"), 0o755);
    console.log(`Using ${sdk} for Zig's native SDK`);
  }
  return dir;
}

{
  const shims = toolShims();
  const env = {
    ...process.env,
    PATH: `${shims}${delimiter}${process.env.PATH}`,
    DEVELOPER_DIR: developerDir,
    PROSPERO_GHOSTTY_METAL_DEVELOPER_DIR: metalDeveloperDir,
  };
  const args = ["build", "-Doptimize=ReleaseFast", "-Dapp-runtime=none", "-Demit-xcframework=false", "-Demit-macos-app=false", "-Demit-docs=false", "-Demit-themes=false"];
  try {
    const first = spawnSync(zig, args, { cwd: source, stdio: "inherit", env });
    const proxies = ["http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"].filter((key) => env[key]);
    if (first.status !== 0 && proxies.length > 0) {
      // Zig 0.15's package fetcher gets "400 Bad Request" through some local HTTP proxies.
      console.log(`zig build failed with ${proxies.join("/")} set; retrying without the proxy`);
      for (const key of proxies) delete env[key];
      run(zig, args, { cwd: source, env });
    } else if (first.status !== 0) {
      throw new Error(`${zig} failed (${first.status}): ${first.error || ""}`);
    }
  } finally {
    rmSync(shims, { recursive: true, force: true });
  }
}
const out = join(root, ".ghostty");
rmSync(out, { recursive: true, force: true });
mkdirSync(join(out, "include"), { recursive: true });
cpSync(join(source, "zig-out/lib/libghostty.a"), join(out, "libghostty.a"));
cpSync(join(source, "include/ghostty.h"), join(out, "include/ghostty.h"));
cpSync(join(source, "zig-out/share/ghostty"), join(out, "resources"), { recursive: true });
cpSync(join(source, "LICENSE"), join(out, "GHOSTTY-LICENSE"));
const symbols = spawnSync("nm", ["-gU", join(out, "libghostty.a")], { encoding: "utf8", maxBuffer: 1 << 28 }).stdout;
if (!symbols.includes("_ghostty_surface_feed")) throw new Error("libghostty.a is incomplete");
console.log(`Ghostty staged at ${out}`);
