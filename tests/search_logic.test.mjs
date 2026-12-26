import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const pluginDir = path.resolve(__dirname, "..");

function loadLogic() {
  const src = fs.readFileSync(path.join(pluginDir, "SearchLogic.js"), "utf8").replace(".pragma library", "");
  return new Function(
    src +
      `; return {
        MAX_QUERY_LEN, isSafeAbsPath, parseUserConfig, fileUriFromPath,
        stripAnsiAndControls, unwrapPathToken, sanitizePaste, normalizeTerm,
        splitTerms, wantsHidden, resolvePathProbe, parseProbeOutput, isInsideDir,
        escapePlocatePattern, matchesAll, splitPath, shortenHome, isHiddenPath,
        parseLines, mergeAndRank, drillInText
      };`
  )();
}

const L = loadLogic();
const HOME = "/home/alice";

test("isSafeAbsPath validates absolute paths and rejects null bytes/relative/schemes", () => {
  assert.equal(L.isSafeAbsPath("/home/alice/a.txt"), true);
  assert.equal(L.isSafeAbsPath("/"), true);
  assert.equal(L.isSafeAbsPath("relative/path"), false);
  assert.equal(L.isSafeAbsPath("-rf"), false);
  assert.equal(L.isSafeAbsPath("https://example.invalid/x"), false);
  assert.equal(L.isSafeAbsPath("/tmp/bad\0path"), false);
  assert.equal(L.isSafeAbsPath(""), false);
});

test("parseUserConfig validates fileManager allowlist and bounds/sanitizes extraExcludes", () => {
  assert.deepEqual(L.parseUserConfig(""), { fileManager: "auto", extraExcludes: [] });
  assert.deepEqual(L.parseUserConfig("{invalid"), { fileManager: "auto", extraExcludes: [] });
  assert.deepEqual(
    L.parseUserConfig(JSON.stringify({ fileManager: "rm -rf /", extraExcludes: ["Backups", "Backups", "bad\nline", 42, "  Archive  "] })),
    { fileManager: "auto", extraExcludes: ["Backups", "Archive"] }
  );
  assert.deepEqual(
    L.parseUserConfig(JSON.stringify({ fileManager: "Dolphin", extraExcludes: ["a"] })),
    { fileManager: "dolphin", extraExcludes: ["a"] }
  );
});

test("fileUriFromPath percent-encodes spaces, quotes, and URI metacharacters safely", () => {
  assert.equal(
    L.fileUriFromPath("/home/alice/it's 100% #1?a&b.txt"),
    "file:///home/alice/it%27s%20100%25%20%231%3Fa%26b.txt"
  );
  assert.equal(L.fileUriFromPath("relative.txt"), "");
});

test("sanitizePaste joins terminal-wrapped paths, strips ANSI, preserves blank-line splits, caps length", () => {
  assert.equal(
    L.sanitizePaste(".config/my-app/assets/preview-button\n-variants.png\n"),
    ".config/my-app/assets/preview-button-variants.png"
  );
  assert.equal(L.sanitizePaste("a/b\n\nc"), "a/b c");
  assert.equal(L.sanitizePaste("/a/b\n/c/d"), "/a/b /c/d");
  assert.equal(L.sanitizePaste("\x1b[32m/home/alice/notes.md\x1b[0m\n"), "/home/alice/notes.md");
  assert.equal(L.sanitizePaste("file:///home/alice/My%20File.txt\n"), "/home/alice/My File.txt");
  assert.equal(L.sanitizePaste("'/home/alice/My File.txt'\n"), "/home/alice/My File.txt");
  assert.equal(L.sanitizePaste("x".repeat(800)).length, L.MAX_QUERY_LEN);
});

test("splitTerms expands ~/ to homeDir, keeps quoted spaces intact, strips trailing slashes", () => {
  assert.deepEqual(L.splitTerms("~/Documents/", HOME), ["/home/alice/Documents"]);
  assert.deepEqual(L.splitTerms("~", HOME), ["/home/alice"]);
  assert.deepEqual(L.splitTerms("/", HOME), ["/"]);
  assert.deepEqual(L.splitTerms('"/home/alice/My File.txt"', HOME), ["/home/alice/My File.txt"]);
  assert.deepEqual(L.splitTerms("file:///home/alice/My%20File.txt", HOME), ["/home/alice/My File.txt"]);
  assert.deepEqual(L.splitTerms("README.md notes", HOME), ["README.md", "notes"]);
});

test("wantsHidden triggers on hidden path segments but not ordinary file extensions", () => {
  assert.equal(L.wantsHidden([".config/hypr/hyprland.lua"]), true);
  assert.equal(L.wantsHidden(["/home/alice/.config/hypr"]), true);
  assert.equal(L.wantsHidden([".png"]), false);
  assert.equal(L.wantsHidden(["README.md", "notes"]), false);
});

test("resolvePathProbe distinguishes anchored paths from unanchored path fragments", () => {
  assert.deepEqual(L.resolvePathProbe("~/.config/hypr/bind", ["/home/alice/.config/hypr/bind"], HOME), {
    absPath: "/home/alice/.config/hypr/bind",
    anchored: true,
  });
  assert.deepEqual(L.resolvePathProbe(".config/foo", [".config/foo"], HOME), {
    absPath: "/home/alice/.config/foo",
    anchored: true,
  });
  assert.deepEqual(L.resolvePathProbe("/etc/hosts", ["/etc/hosts"], HOME), {
    absPath: "/etc/hosts",
    anchored: true,
  });
  assert.deepEqual(L.resolvePathProbe("hypr/bindings", ["hypr/bindings"], HOME), {
    absPath: "/home/alice/hypr/bindings",
    anchored: false,
  });
  assert.equal(L.resolvePathProbe("readme", ["readme"], HOME), null);
});

test("escapePlocatePattern escapes glob metacharacters literally", () => {
  assert.equal(L.escapePlocatePattern("[slug]"), "\\[slug\\]");
  assert.equal(L.escapePlocatePattern("a*b?c\\d"), "a\\*b\\?c\\\\d");
  assert.equal(L.escapePlocatePattern("-leading-dash"), "-leading-dash");
});

test("directory dedup canonicalizes trailing slashes from fd and merges with plocate", () => {
  const lower = ["projects"];
  const fd = L.parseLines("/home/alice/Projects/\n", lower, "projects", "live", HOME, 80, false);
  const idx = L.parseLines("/home/alice/Projects\n", lower, "projects", "index", HOME, 60, false);
  const merged = L.mergeAndRank([], fd, idx, 80);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].path, "/home/alice/Projects");
  assert.equal(merged[0].isDir, true);
  assert.equal(merged[0].source, "live");
});

test("Hidden: off filters hidden plocate results; Hidden: on allows them", () => {
  const raw = "/home/alice/.cache/foo/bar.txt\n/home/alice/Documents/bar.txt\n";
  const hiddenOff = L.parseLines(raw, ["bar.txt"], "bar.txt", "index", HOME, 60, false);
  const hiddenOn = L.parseLines(raw, ["bar.txt"], "bar.txt", "index", HOME, 60, true);
  assert.deepEqual(hiddenOff.map((x) => x.path), ["/home/alice/Documents/bar.txt"]);
  assert.equal(hiddenOn.length, 2);
});

test("exact full-path index/direct match beats deeply nested live Wine match", () => {
  const query = "/etc/hosts";
  const direct = L.parseLines("/etc/hosts\n", [query], query, "direct", HOME, 1, true);
  const idx = L.parseLines("/etc/hosts\n", [query], query, "index", HOME, 60, false);
  const live = L.parseLines(
    "/home/alice/Games/prefix/drive_c/windows/system32/drivers/etc/hosts\n",
    [query],
    query,
    "live",
    HOME,
    80,
    false
  );
  const withoutDirect = L.mergeAndRank([], live, idx, 80);
  assert.equal(withoutDirect[0].path, "/etc/hosts");
  const withDirect = L.mergeAndRank(direct, live, idx, 80);
  assert.equal(withDirect[0].path, "/etc/hosts");
  assert.equal(withDirect[0].source, "direct");
});

test("drillInText navigates into directories and parent dirs of files", () => {
  assert.equal(L.drillInText({ path: "/home/alice/Projects", isDir: true }), "/home/alice/Projects/");
  assert.equal(L.drillInText({ path: "/home/alice/Projects/app.js", isDir: false }), "/home/alice/Projects/");
  assert.equal(L.drillInText({ path: "/", isDir: true }), "/");
});

test("markup-shaped filenames stay raw plain strings and QML has no bare Text elements", () => {
  const nasty = '/home/alice/<img src="tracker"><b>note.txt';
  const parsed = L.parseLines(nasty + "\n", ["tracker"], "tracker", "live", HOME, 80, false);
  assert.equal(parsed.length, 1);
  assert.equal(parsed[0].name, '<img src="tracker"><b>note.txt');

  const qml = fs.readFileSync(path.join(pluginDir, "FileSearch.qml"), "utf8");
  const withoutDef = qml.replace(/component\s+PlainText\s*:\s*Text\s*\{/, "");
  const bareTexts = withoutDef.match(/(^|\s)Text\s*\{/g) || [];
  assert.equal(bareTexts.length, 0, "Found bare Text {} instead of PlainText {} in FileSearch.qml");
  assert.match(qml, /component PlainText:\s*Text\s*\{\s*textFormat:\s*Text\.PlainText/);
});

test("i18n catalog has no unused keys and all keys referenced in QML exist", () => {
  const catalog = JSON.parse(fs.readFileSync(path.join(pluginDir, "i18n/en.json"), "utf8"));
  const qml = fs.readFileSync(path.join(pluginDir, "FileSearch.qml"), "utf8");
  const referenced = new Set();
  for (const m of qml.matchAll(/strings\.tn?\(\s*"([^"]+)"/g)) referenced.add(m[1]);
  for (const m of qml.matchAll(/feedbackKey\s*=\s*"([^"]+)"/g)) referenced.add(m[1]);
  for (const key of referenced) {
    assert.ok(Object.prototype.hasOwnProperty.call(catalog, key), `Missing i18n key: ${key}`);
  }
  for (const key of Object.keys(catalog)) {
    assert.ok(referenced.has(key), `Unused i18n key: ${key}`);
  }
});
