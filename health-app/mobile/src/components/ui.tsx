import { Ionicons } from "@expo/vector-icons";
import type { ReactNode } from "react";
import {
  ActivityIndicator,
  Alert,
  Linking,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  View,
  type StyleProp,
  type TextInputProps,
  type TextProps,
  type ViewStyle,
} from "react-native";
import type { Language, Urgency } from "@/lib/api";
import { useI18n } from "@/lib/i18n";
import { colors, fonts, radius, space, urgencyColors } from "@/lib/theme";

type Variant = "body" | "small" | "label" | "title" | "heading";

const textStyles = StyleSheet.create({
  // Khmer stacks marks above and below the line, so it needs more line height than Latin text.
  body: { fontFamily: fonts.regular, fontSize: 16, lineHeight: 27, color: colors.text },
  small: { fontFamily: fonts.regular, fontSize: 13, lineHeight: 22, color: colors.muted },
  label: { fontFamily: fonts.medium, fontSize: 14, lineHeight: 24, color: colors.text },
  title: { fontFamily: fonts.semibold, fontSize: 18, lineHeight: 31, color: colors.text },
  heading: { fontFamily: fonts.bold, fontSize: 26, lineHeight: 44, color: colors.text },
});

export function Txt({ variant = "body", style, ...props }: TextProps & { variant?: Variant }) {
  return <Text {...props} style={[textStyles[variant], style]} />;
}

interface ButtonProps {
  label: string;
  onPress: () => void;
  kind?: "primary" | "secondary" | "danger" | "ghost";
  icon?: keyof typeof Ionicons.glyphMap;
  loading?: boolean;
  disabled?: boolean;
  style?: StyleProp<ViewStyle>;
}

export function Button({ label, onPress, kind = "primary", icon, loading, disabled, style }: ButtonProps) {
  const inactive = disabled || loading;
  const fg = kind === "primary" || kind === "danger" ? colors.white : kind === "ghost" ? colors.primary : colors.text;
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityState={{ disabled: !!inactive, busy: !!loading }}
      disabled={inactive}
      onPress={onPress}
      style={({ pressed }) => [
        buttonStyles.base,
        buttonStyles[kind],
        pressed && { opacity: 0.85 },
        inactive && { opacity: 0.5 },
        style,
      ]}
    >
      {loading ? (
        <ActivityIndicator color={fg} />
      ) : (
        <>
          {icon ? <Ionicons name={icon} size={20} color={fg} /> : null}
          <Text style={[buttonStyles.label, { color: fg }]}>{label}</Text>
        </>
      )}
    </Pressable>
  );
}

const buttonStyles = StyleSheet.create({
  base: {
    minHeight: 52,
    borderRadius: radius.md,
    paddingHorizontal: space.lg,
    paddingVertical: space.sm,
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "center",
    gap: space.sm,
  },
  primary: { backgroundColor: colors.primary },
  secondary: { backgroundColor: colors.card, borderWidth: 1, borderColor: colors.border },
  danger: { backgroundColor: colors.danger },
  ghost: { backgroundColor: "transparent" },
  label: { fontFamily: fonts.semibold, fontSize: 16, lineHeight: 27, textAlign: "center" },
});

export function Field({ label, hint, style, ...props }: TextInputProps & { label: string; hint?: string }) {
  return (
    <View style={{ gap: space.xs }}>
      <Txt variant="label">{label}</Txt>
      <TextInput
        accessibilityLabel={label}
        placeholder={hint}
        placeholderTextColor="#94A3A0"
        {...props}
        style={[fieldStyles.input, style]}
      />
    </View>
  );
}

const fieldStyles = StyleSheet.create({
  input: {
    minHeight: 52,
    borderWidth: 1,
    borderColor: colors.border,
    borderRadius: radius.md,
    backgroundColor: colors.card,
    paddingHorizontal: space.md,
    paddingVertical: space.sm,
    fontFamily: fonts.regular,
    fontSize: 16,
    color: colors.text,
  },
});

export function ErrorText({ children }: { children: ReactNode }) {
  if (!children) return null;
  return (
    <View accessibilityRole="alert" style={errorStyles.box}>
      <Ionicons name="alert-circle" size={18} color={colors.danger} />
      <Txt variant="label" style={{ color: colors.danger, flex: 1 }}>
        {children}
      </Txt>
    </View>
  );
}

const errorStyles = StyleSheet.create({
  box: {
    flexDirection: "row",
    gap: space.sm,
    alignItems: "flex-start",
    backgroundColor: colors.dangerSoft,
    borderRadius: radius.sm,
    padding: space.md,
  },
});

export function LanguageSwitch({ onChange }: { onChange?: (language: Language) => void }) {
  const { language, setLanguage } = useI18n();
  const options: { value: Language; label: string }[] = [
    { value: "km", label: "ខ្មែរ" },
    { value: "en", label: "English" },
  ];
  return (
    <View accessibilityRole="radiogroup" style={langStyles.row}>
      {options.map((option) => {
        const selected = option.value === language;
        return (
          <Pressable
            key={option.value}
            accessibilityRole="radio"
            accessibilityState={{ selected }}
            onPress={() => {
              setLanguage(option.value);
              onChange?.(option.value);
            }}
            style={[langStyles.option, selected && langStyles.selected]}
          >
            <Text style={[langStyles.label, selected && { color: colors.white }]}>{option.label}</Text>
          </Pressable>
        );
      })}
    </View>
  );
}

const langStyles = StyleSheet.create({
  row: { flexDirection: "row", backgroundColor: colors.primarySoft, borderRadius: radius.md, padding: 4, gap: 4 },
  option: { flex: 1, minHeight: 44, borderRadius: radius.sm, alignItems: "center", justifyContent: "center" },
  selected: { backgroundColor: colors.primary },
  label: { fontFamily: fonts.semibold, fontSize: 16, lineHeight: 27, color: colors.primaryDark },
});

export function UrgencyBadge({ urgency }: { urgency: Urgency }) {
  const { t } = useI18n();
  const c = urgencyColors[urgency];
  return (
    <View style={[badgeStyles.badge, { backgroundColor: c.bg, borderColor: c.border }]}>
      <Text style={[badgeStyles.label, { color: c.fg }]}>{t(`badge_${urgency}`)}</Text>
    </View>
  );
}

const badgeStyles = StyleSheet.create({
  badge: { borderWidth: 1, borderRadius: radius.pill, paddingHorizontal: space.sm, paddingVertical: 1 },
  label: { fontFamily: fonts.semibold, fontSize: 12, lineHeight: 21 },
});

export function Call119Button({ style }: { style?: StyleProp<ViewStyle> }) {
  const { t } = useI18n();
  return <Button kind="danger" icon="call" label={t("call119")} onPress={() => void Linking.openURL("tel:119")} style={style} />;
}

/** A yes/no confirmation that also works in the browser build, where Alert has no buttons. */
export function confirm(message: string, confirmLabel: string, cancelLabel: string): Promise<boolean> {
  if (Platform.OS === "web") return Promise.resolve(globalThis.confirm(message));
  return new Promise((resolve) => {
    Alert.alert(message, undefined, [
      { text: cancelLabel, style: "cancel", onPress: () => resolve(false) },
      { text: confirmLabel, style: "destructive", onPress: () => resolve(true) },
    ]);
  });
}
