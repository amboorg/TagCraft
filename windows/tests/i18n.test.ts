import { afterEach, describe, it } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import {
  hasText,
  installTexts,
  LANGUAGES,
  matchLanguage,
  parseLanguageSetting,
  setLanguage,
  tr,
  trError,
} from "../src/i18n/i18n.ts";

const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8");
const mac = JSON.parse(read("../../Resources/Localizable.xcstrings"));
const windows = JSON.parse(read("../src/i18n/windows.json"));
installTexts(mac, windows);

const sources = ["../src/", "../src/components/"]
  .flatMap((dir) => readdirSync(new URL(dir, import.meta.url)).map((name) => dir + name))
  .filter((path) => /\.tsx?$/.test(path))
  .map(read)
  .join("\n");
const placeholders = (text: string) => (text.match(/%(\d+\$)?(lld|@)/g) ?? []).length;

describe("translations", () => {
  afterEach(() => setLanguage("en"));

  it("has every text of the interface in every language", () => {
    const keys = [...sources.matchAll(/\btr\(\s*("(?:[^"\\]|\\.)*")/g)].map((m) => JSON.parse(m[1]) as string);
    assert.ok(keys.length > 200, `only ${keys.length} texts found`);
    // Labels that reach tr() through a variable
    const labels = [...sources.matchAll(/(?:label|name): ("(?:[^"\\]|\\.)+")/g)].map((m) => JSON.parse(m[1]) as string);
    const missing = [...new Set([...keys, ...labels])].flatMap((key) =>
      LANGUAGES.filter((l) => l.code !== "en" && l.name !== key && !LANGUAGES.some((x) => x.name === key))
        .filter((l) => !hasText(key, l.code))
        .map((l) => `${l.code}: ${key}`)
    );
    assert.deepEqual(missing, []);
  });

  it("keeps all placeholders in the Windows texts and has no unused ones", () => {
    const rust = ["batch_tools", "tag_writer", "providers", "lyrics", "bandcamp", "lib"].map((f) => read(`../src-tauri/src/${f}.rs`)).join("\n");
    for (const [key, texts] of Object.entries<Record<string, string>>(windows)) {
      assert.equal(Object.keys(texts).length, LANGUAGES.length - 1, key);
      for (const text of Object.values(texts)) assert.equal(placeholders(text), placeholders(key), text);
      assert.equal(mac.strings[key], undefined, `also in the macOS catalog: ${key}`);
      assert.ok(sources.includes(JSON.stringify(key).slice(1, -1)) || rust.includes(key), `unused: ${key}`);
    }
  });

  it("uses plural forms, numbered placeholders and Windows key names", () => {
    setLanguage("ru");
    assert.equal(tr("Added %lld tracks", 1), "Добавлен 1 трек");
    assert.equal(tr("Added %lld tracks", 3), "Добавлено 3 трека");
    assert.equal(tr("Added %lld tracks", 11), "Добавлено 11 треков");
    assert.equal(tr("Added: %lld, could not read: %lld", 5, 2), "Добавлено: 5, не удалось прочитать: 2");
    assert.match(tr("Add audio files or folders (⌘O)"), /\(Ctrl\+O\)$/);
    assert.match(tr("Click a track to edit or select multiple with ⌘ / ⇧"), /Ctrl \/ Shift/);
    assert.equal(tr("Not a known text"), "Not a known text");
    setLanguage("en");
    assert.equal(tr("Added %lld tracks", 1), "Added 1 track");
  });

  it("translates known errors and keeps the details of the system", () => {
    setLanguage("ru");
    assert.equal(trError("File is read-only"), "Файл доступен только для чтения");
    assert.equal(trError("Failed to open file: os error 5: x"), "Не удалось открыть файл: os error 5: x");
    assert.equal(trError("something: else"), "something: else");
  });

  it("follows the system language", () => {
    assert.equal(matchLanguage(["ru-RU", "en-US"]), "ru");
    assert.equal(matchLanguage(["pt-PT"]), "pt-BR");
    assert.equal(matchLanguage(["zh-CN"]), "zh-Hans");
    assert.equal(matchLanguage(["zh-TW", "ja-JP"]), "ja");
    assert.equal(matchLanguage(["fi-FI", "sv"]), "en");
    assert.equal(parseLanguageSetting("de"), "de");
    assert.equal(parseLanguageSetting("xx"), "system");
    assert.equal(parseLanguageSetting(null), "system");
  });
});
