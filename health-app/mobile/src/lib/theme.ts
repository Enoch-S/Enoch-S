export const colors = {
  primary: "#0F766E",
  primaryDark: "#115E59",
  primarySoft: "#E6F4F1",
  background: "#F5F7F6",
  card: "#FFFFFF",
  text: "#0F1F1C",
  muted: "#5F6F6B",
  border: "#DDE5E2",
  danger: "#C62828",
  dangerSoft: "#FDECEC",
  white: "#FFFFFF",
} as const;

export const urgencyColors = {
  emergency: { fg: "#B71C1C", bg: "#FDECEC", border: "#F3B4B4" },
  urgent: { fg: "#B45309", bg: "#FFF3E0", border: "#F5CC94" },
  soon: { fg: "#8A6D00", bg: "#FFF8DB", border: "#EBD98A" },
  self_care: { fg: "#1B6E3C", bg: "#E8F5EC", border: "#A9D6B8" },
} as const;

// Noto Sans Khmer covers Khmer and Latin, so one family serves both languages
// and Khmer renders the same on every phone.
export const fonts = {
  regular: "NotoSansKhmer_400Regular",
  medium: "NotoSansKhmer_500Medium",
  semibold: "NotoSansKhmer_600SemiBold",
  bold: "NotoSansKhmer_700Bold",
} as const;

export const space = { xs: 4, sm: 8, md: 12, lg: 16, xl: 24, xxl: 32 } as const;
export const radius = { sm: 8, md: 12, lg: 18, pill: 999 } as const;
