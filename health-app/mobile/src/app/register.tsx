import { Ionicons } from "@expo/vector-icons";
import { router } from "expo-router";
import { useState } from "react";
import { Pressable, StyleSheet, View } from "react-native";
import { AuthScreen } from "@/components/AuthScreen";
import { Button, ErrorText, Field, Txt } from "@/components/ui";
import { api, ApiError } from "@/lib/api";
import { useAuth } from "@/lib/auth";
import { useI18n } from "@/lib/i18n";
import { errorKey, type StringKey } from "@/lib/strings";
import { colors, radius, space } from "@/lib/theme";

export default function Register() {
  const { t, language } = useI18n();
  const { signIn } = useAuth();
  const [name, setName] = useState("");
  const [identifier, setIdentifier] = useState("");
  const [password, setPassword] = useState("");
  const [accepted, setAccepted] = useState(false);
  const [error, setError] = useState<StringKey | null>(null);
  const [busy, setBusy] = useState(false);

  async function submit() {
    if (!name.trim()) return setError("err_name_required");
    if (!identifier.trim()) return setError("err_invalid_identifier");
    if (password.length < 8) return setError("err_password_short");
    setBusy(true);
    setError(null);
    try {
      await signIn(await api.register({ name: name.trim(), identifier, password, language, acceptedTerms: true }));
    } catch (err) {
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    } finally {
      setBusy(false);
    }
  }

  return (
    <AuthScreen title={t("createAccount")}>
      <Field label={t("name")} value={name} onChangeText={setName} textContentType="name" />
      <Field
        label={t("identifier")}
        hint={t("identifierHint")}
        value={identifier}
        onChangeText={setIdentifier}
        autoCapitalize="none"
        autoCorrect={false}
        keyboardType="email-address"
        textContentType="username"
      />
      <Field
        label={t("password")}
        hint={t("passwordHint")}
        value={password}
        onChangeText={setPassword}
        secureTextEntry
        textContentType="newPassword"
      />

      <View style={styles.terms}>
        <Txt variant="title">{t("termsTitle")}</Txt>
        {(["terms1", "terms2", "terms3"] as const).map((key) => (
          <View key={key} style={styles.term}>
            <Ionicons name="information-circle" size={20} color={colors.primary} style={{ marginTop: 3 }} />
            <Txt style={{ flex: 1, fontSize: 15, lineHeight: 26 }}>
              {t(key)}
            </Txt>
          </View>
        ))}
        <Pressable
          accessibilityRole="checkbox"
          accessibilityState={{ checked: accepted }}
          onPress={() => setAccepted((v) => !v)}
          style={styles.checkRow}
        >
          <View style={[styles.checkbox, accepted && styles.checked]}>
            {accepted ? <Ionicons name="checkmark" size={18} color={colors.white} /> : null}
          </View>
          <Txt variant="label" style={{ flex: 1 }}>
            {t("acceptTerms")}
          </Txt>
        </Pressable>
      </View>

      <ErrorText>{error ? t(error) : null}</ErrorText>
      <Button label={t("createAccount")} onPress={() => void submit()} loading={busy} disabled={!accepted} />
      <Button kind="ghost" label={t("haveAccount")} onPress={() => router.replace("/login")} />
    </AuthScreen>
  );
}

const styles = StyleSheet.create({
  terms: {
    backgroundColor: colors.card,
    borderWidth: 1,
    borderColor: colors.border,
    borderRadius: radius.lg,
    padding: space.lg,
    gap: space.md,
  },
  term: { flexDirection: "row", gap: space.sm, alignItems: "flex-start" },
  checkRow: { flexDirection: "row", alignItems: "center", gap: space.md, minHeight: 44 },
  checkbox: {
    width: 26,
    height: 26,
    borderRadius: 7,
    borderWidth: 2,
    borderColor: colors.primary,
    alignItems: "center",
    justifyContent: "center",
  },
  checked: { backgroundColor: colors.primary },
});
