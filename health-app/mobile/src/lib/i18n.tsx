import { getLocales } from "expo-localization";
import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import type { Language } from "./api";
import { getItem, setItem } from "./storage";
import { strings, type StringKey } from "./strings";

const STORAGE_KEY = "language";

interface I18n {
  language: Language;
  setLanguage: (language: Language) => void;
  t: (key: StringKey, vars?: Record<string, string>) => string;
}

const I18nContext = createContext<I18n | null>(null);

function deviceLanguage(): Language {
  return getLocales()[0]?.languageCode === "km" ? "km" : "en";
}

export function I18nProvider({ children }: { children: ReactNode }) {
  const [language, setLanguageState] = useState<Language>(deviceLanguage);

  useEffect(() => {
    void getItem(STORAGE_KEY).then((stored) => {
      if (stored === "km" || stored === "en") setLanguageState(stored);
    });
  }, []);

  const setLanguage = useCallback((next: Language) => {
    setLanguageState(next);
    void setItem(STORAGE_KEY, next);
  }, []);

  const value = useMemo<I18n>(
    () => ({
      language,
      setLanguage,
      t: (key, vars) => {
        let text: string = strings[language][key];
        for (const [name, replacement] of Object.entries(vars ?? {})) text = text.replace(`{${name}}`, replacement);
        return text;
      },
    }),
    [language, setLanguage],
  );

  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
}

export function useI18n(): I18n {
  const ctx = useContext(I18nContext);
  if (!ctx) throw new Error("useI18n must be used inside I18nProvider");
  return ctx;
}
