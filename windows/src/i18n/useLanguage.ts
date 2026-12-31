import { useSyncExternalStore } from "react";
import { getLanguage, onLanguageChange } from "./i18n";

/** Renders the component again when the language changes. Memoised components need it to show new texts. */
export function useLanguage() {
  return useSyncExternalStore(onLanguageChange, getLanguage);
}
