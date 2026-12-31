import macCatalog from "../../../Resources/Localizable.xcstrings?raw";
import windowsTexts from "./windows.json";
import {
  installTexts,
  type LanguageSetting,
  matchLanguage,
  parseLanguageSetting,
  setLanguage,
} from "./i18n";

const LANGUAGE_KEY = "tagcraft.ui.language";

function apply(setting: LanguageSetting) {
  const language = setting === "system" ? matchLanguage(navigator.languages) : setting;
  setLanguage(language);
  // Chinese, Japanese and Korean share characters that look different in each language
  document.documentElement.lang = language;
}

export function savedLanguageSetting(): LanguageSetting {
  try {
    return parseLanguageSetting(localStorage.getItem(LANGUAGE_KEY));
  } catch {
    return "system";
  }
}

export function chooseLanguage(setting: LanguageSetting) {
  apply(setting);
  try {
    localStorage.setItem(LANGUAGE_KEY, setting);
  } catch {
    // The choice still holds until the app is closed
  }
}

installTexts(JSON.parse(macCatalog), windowsTexts);
apply(savedLanguageSetting());
