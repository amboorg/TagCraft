/**
 * Texts of the Windows app. The macOS catalog (`Resources/Localizable.xcstrings`) is the main source,
 * `windows.json` holds texts that only exist here. Keys are the English texts with `%lld` / `%@`.
 */
export const LANGUAGES = [
  { code: "en", name: "English" },
  { code: "ru", name: "Русский" },
  { code: "uk", name: "Українська" },
  { code: "be", name: "Беларуская" },
  { code: "de", name: "Deutsch" },
  { code: "fr", name: "Français" },
  { code: "es", name: "Español" },
  { code: "it", name: "Italiano" },
  { code: "pl", name: "Polski" },
  { code: "pt-BR", name: "Português (Brasil)" },
  { code: "ja", name: "日本語" },
  { code: "ko", name: "한국어" },
  { code: "zh-Hans", name: "简体中文" },
  { code: "th", name: "ไทย" },
] as const;

export type Language = (typeof LANGUAGES)[number]["code"];
export type LanguageSetting = Language | "system";

interface Unit {
  stringUnit?: { value: string };
  variations?: { plural?: Record<string, { stringUnit: { value: string } }> };
}
interface MacCatalog {
  strings: Record<string, { localizations?: Record<string, Unit> }>;
}
export type WindowsTexts = Record<string, Partial<Record<Language, string>>>;

let macTexts: MacCatalog["strings"] = {};
let windowsTexts: WindowsTexts = {};
let language: Language = "en";
let plural = new Intl.PluralRules("en");
const listeners = new Set<() => void>();

export function installTexts(mac: MacCatalog, windows: WindowsTexts) {
  macTexts = mac.strings;
  windowsTexts = windows;
}

/** First language of the system that the app has; Traditional Chinese is not Simplified Chinese */
export function matchLanguage(preferred: readonly string[]): Language {
  for (const tag of preferred) {
    const parts = tag.toLowerCase().split("-");
    if (parts[0] === "zh") {
      if (parts.some((p) => p === "hant" || p === "tw" || p === "hk" || p === "mo")) continue;
      return "zh-Hans";
    }
    if (parts[0] === "pt") return "pt-BR";
    const found = LANGUAGES.find((l) => l.code === parts[0]);
    if (found) return found.code;
  }
  return "en";
}

export function parseLanguageSetting(saved: string | null): LanguageSetting {
  return LANGUAGES.find((l) => l.code === saved)?.code ?? "system";
}

export function getLanguage(): Language {
  return language;
}

export function setLanguage(next: Language) {
  if (next === language) return;
  language = next;
  plural = new Intl.PluralRules(next);
  listeners.forEach((notify) => notify());
}

export function onLanguageChange(listener: () => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

function lookUp(key: string, code: Language, count: number | undefined): string | undefined {
  const unit = macTexts[key]?.localizations?.[code];
  const forms = unit?.variations?.plural;
  if (forms) return (forms[plural.select(count ?? 0)] ?? forms.other)?.stringUnit.value;
  return unit?.stringUnit?.value ?? windowsTexts[key]?.[code];
}

export function hasText(key: string, code: Language): boolean {
  return key in windowsTexts && code === "en" ? true : lookUp(key, code, 1) !== undefined;
}

/** Text in the current language. `args` replace `%lld` and `%@`, also in the numbered form `%2$lld`. */
export function tr(key: string, ...args: (string | number)[]): string {
  const count = args.find((a): a is number => typeof a === "number");
  let next = 0;
  return (lookUp(key, language, count) ?? key)
    .replace(/⌘(?=[A-Z])/g, "Ctrl+")
    .replace(/⌘/g, "Ctrl")
    .replace(/⇧/g, "Shift")
    .replace(/%(?:(\d+)\$)?(?:lld|@)/g, (_, position) =>
      String(args[position ? Number(position) - 1 : next++] ?? "")
    );
}

/** Error from the Rust side: "Known text" or "Known text: details of the system" */
export function trError(error: unknown): string {
  const text = String(error);
  const cut = text.indexOf(": ");
  if (cut < 0 || lookUp(text, language, undefined) !== undefined) return tr(text);
  return `${tr(text.slice(0, cut))}: ${text.slice(cut + 2)}`;
}
