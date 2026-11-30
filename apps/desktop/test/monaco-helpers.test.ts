import { execFileSync } from "node:child_process";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { ProjectTools } from "../src/main/project-tools";
import { monacoLanguage } from "../src/renderer/src/project-tools/tool-state";

const roots: string[] = [];
afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

describe("monaco editor helpers and project tools diff/quick-open", () => {
  it("maps common file extensions to Monaco language IDs", () => {
    expect(monacoLanguage("src/App.tsx")).toBe("typescript");
    expect(monacoLanguage("apps/daemon-rs/src/main.rs")).toBe("rust");
    expect(monacoLanguage("package.json")).toBe("json");
    expect(monacoLanguage("Dockerfile")).toBe("dockerfile");
    expect(monacoLanguage("styles.css")).toBe("css");
    expect(monacoLanguage("README.md")).toBe("markdown");
  });

  it("lists all project files and extracts original vs modified diff contents", async () => {
    const repo = mkdtempSync(join(tmpdir(), "prospero-monaco-git-"));
    roots.push(repo);
    execFileSync("git", ["init"], { cwd: repo });
    execFileSync("git", ["config", "user.email", "test@example.com"], { cwd: repo });
    execFileSync("git", ["config", "user.name", "Tester"], { cwd: repo });

    mkdirSync(join(repo, "src"), { recursive: true });
    writeFileSync(join(repo, "src/index.ts"), "export const v = 1;\n");
    execFileSync("git", ["add", "."], { cwd: repo });
    execFileSync("git", ["commit", "-m", "init"], { cwd: repo });

    writeFileSync(join(repo, "src/index.ts"), "export const v = 2;\n");
    writeFileSync(join(repo, "src/extra.ts"), "export const extra = true;\n");

    const tools = new ProjectTools(() => [repo], async () => undefined);
    const allFiles = await tools.listAllFiles(repo);
    expect(allFiles).toEqual(["src/extra.ts", "src/index.ts"]);

    const filtered = await tools.listAllFiles(repo, "extra");
    expect(filtered).toEqual(["src/extra.ts"]);

    const unstaged = await tools.diffContents(repo, "src/index.ts", false);
    expect(unstaged.original).toBe("export const v = 1;\n");
    expect(unstaged.modified).toBe("export const v = 2;\n");
    expect(unstaged.binary).toBe(false);
  }, 15_000);
});
