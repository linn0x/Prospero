import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createRequire } from "node:module";
import { describe, expect, it } from "vitest";

const require = createRequire(import.meta.url);
const runtimeCheck = require("../scripts/check-runtime-architecture.cjs") as {
  default?: unknown;
  (context: unknown): void;
  windowsExecutableArchitecture(file: string): string | undefined;
  machoArchitecture(file: string): string | undefined;
};

function pe(machine: number): Buffer {
  const bytes = Buffer.alloc(128);
  bytes.write("MZ", 0, "ascii");
  bytes.writeUInt32LE(64, 60);
  bytes.writeUInt32LE(0x4550, 64);
  bytes.writeUInt16LE(machine, 68);
  return bytes;
}

function macho(cpu: number): Buffer {
  const bytes = Buffer.alloc(32);
  bytes.writeUInt32LE(0xfeedfacf, 0);
  bytes.writeUInt32LE(cpu, 4);
  return bytes;
}

function context(projectDir: string, platform: "darwin" | "win32", arch: number): unknown {
  return { electronPlatformName: platform, arch, packager: { projectDir } };
}

describe("runtime packaging guard", () => {
  it("ships the entitlement files referenced by the macOS signing configuration", () => {
    const root = join(import.meta.dirname, "..");
    const { build } = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
    for (const file of [build.mac.entitlements, build.mac.entitlementsInherit]) {
      const source = readFileSync(join(root, file), "utf8");
      expect(source).toContain("<plist");
      expect(source).toContain("com.apple.security.cs.allow-jit");
      expect(source).toContain("com.apple.security.cs.disable-library-validation");
      expect(source).toContain("com.apple.security.automation.apple-events");
    }
    expect(build.mac.extendInfo.NSAppleEventsUsageDescription).toBeTruthy();
    expect(build.mac.extendInfo.NSDownloadsFolderUsageDescription).toBeTruthy();
  });

  it("configures stable identifiers for nested runtime binaries and AssociatedBundleIdentifiers in LaunchAgents", () => {
    const root = join(import.meta.dirname, "..");
    const afterSign = readFileSync(join(root, "scripts", "after-sign-mac.cjs"), "utf8");
    expect(afterSign).toContain("ai.prospero.daemon.rust");

    const shPlist = execFileSync("sh", [join(root, "scripts", "install-rust-daemon-launchagent.sh"), "print-plist"], { encoding: "utf8" });
    expect(shPlist).toContain("<key>AssociatedBundleIdentifiers</key>");
    expect(shPlist).toContain("<string>ai.prospero.desktop</string>");

    const mjsPlist = execFileSync(process.execPath, [join(root, "scripts", "install-rust-daemon-launchagent.mjs"), "print-plist"], { encoding: "utf8" });
    expect(mjsPlist).toContain("<key>AssociatedBundleIdentifiers</key>");
    expect(mjsPlist).toContain("<string>ai.prospero.desktop</string>");
  });

  it("configures afterSign manifest finalization and DMG signing", () => {
    const root = join(import.meta.dirname, "..");
    const { build } = JSON.parse(readFileSync(join(root, "package.json"), "utf8"));
    expect(build.afterSign).toBe("scripts/after-sign-mac.cjs");
    expect(existsSync(join(root, build.afterSign))).toBe(true);
    expect(build.dmg?.sign).toBe(true);
  });

  it("rejects packaged Rust backend when the Rust binary is missing", () => {
    const root = mkdtempSync(join(tmpdir(), "prospero-runtime-"));
    mkdirSync(join(root, ".runtime", "node"), { recursive: true });
    writeFileSync(join(root, ".runtime", "package.json"), JSON.stringify({ prosperoRuntime: { architecture: "x64" } }));
    writeFileSync(join(root, ".runtime", "node", "node.exe"), pe(0x8664));
    expect(() => runtimeCheck(context(root, "win32", 1))).toThrow(/Rust daemon binary is missing/);
  });

  it("checks Windows and macOS Rust binary architectures", () => {
    const root = mkdtempSync(join(tmpdir(), "prospero-runtime-"));
    mkdirSync(join(root, ".runtime", "node"), { recursive: true });
    writeFileSync(join(root, ".runtime", "package.json"), JSON.stringify({ prosperoRuntime: { architecture: "x64" } }));
    writeFileSync(join(root, ".runtime", "node", "node.exe"), pe(0x8664));
    writeFileSync(join(root, ".runtime", "prosperod-rs.exe"), pe(0x8664));
    writeFileSync(join(root, ".runtime", "prospero.exe"), pe(0x8664));
    expect(() => runtimeCheck(context(root, "win32", 1))).not.toThrow();
    writeFileSync(join(root, ".runtime", "prosperod-rs.exe"), pe(0xaa64));
    expect(() => runtimeCheck(context(root, "win32", 1))).toThrow(/matching prosperod-rs.exe/);
    writeFileSync(join(root, ".runtime", "prosperod-rs.exe"), pe(0x8664));
    writeFileSync(join(root, ".runtime", "prospero.exe"), pe(0xaa64));
    expect(() => runtimeCheck(context(root, "win32", 1))).toThrow(/matching prospero.exe/);

    writeFileSync(join(root, ".runtime", "prosperod-rs"), macho(0x0100000c));
    writeFileSync(join(root, ".runtime", "prospero"), macho(0x0100000c));
    writeFileSync(join(root, ".runtime", "install-rust-daemon-launchagent.sh"), "");
    expect(runtimeCheck.machoArchitecture(join(root, ".runtime", "prosperod-rs"))).toBe("arm64");
    expect(() => runtimeCheck(context(root, "darwin", 3))).toThrow(/Native Ghostty is missing/);
    mkdirSync(join(root, ".native", "ghostty"), { recursive: true });
    writeFileSync(join(root, ".native", "ghostty", "ghostty.node"), macho(0x0100000c));
    writeFileSync(join(root, ".native", "ghostty", "prospero-terminal-relay"), macho(0x0100000c));
    expect(() => runtimeCheck(context(root, "darwin", 3))).not.toThrow();
    expect(() => runtimeCheck(context(root, "darwin", 1))).toThrow(/matching prosperod-rs/);
    writeFileSync(join(root, ".native", "ghostty", "ghostty.node"), macho(0x01000007));
    expect(() => runtimeCheck(context(root, "darwin", 3))).toThrow(/matching native Ghostty/);
  });
});
