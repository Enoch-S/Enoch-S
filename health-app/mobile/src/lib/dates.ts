import type { Language } from "./api";

const MONTHS: Record<Language, string[]> = {
  en: ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
  km: ["មករា", "កុម្ភៈ", "មីនា", "មេសា", "ឧសភា", "មិថុនា", "កក្កដា", "សីហា", "កញ្ញា", "តុលា", "វិច្ឆិកា", "ធ្នូ"],
};

const KHMER_DIGITS = "០១២៣៤៥៦៧៨៩";

/**
 * "5 Dec 2026" / "៥ ធ្នូ ២០២៦". Written out by hand because built-in date
 * formatting for Khmer is missing on some phones and falls back to English.
 */
export function formatDate(iso: string, language: Language): string {
  const date = new Date(iso);
  const text = `${date.getDate()} ${MONTHS[language][date.getMonth()]} ${date.getFullYear()}`;
  return language === "km" ? text.replace(/[0-9]/g, (d) => KHMER_DIGITS[Number(d)]!) : text;
}
