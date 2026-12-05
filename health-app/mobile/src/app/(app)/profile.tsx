import { Ionicons } from "@expo/vector-icons";
import { router } from "expo-router";
import { useState } from "react";
import { KeyboardAvoidingView, Pressable, ScrollView, StyleSheet, Text, View } from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";
import { Button, ErrorText, Field, LanguageSwitch, Txt } from "@/components/ui";
import { api, ApiError, type User } from "@/lib/api";
import { useAuth } from "@/lib/auth";
import { useI18n } from "@/lib/i18n";
import { errorKey, type StringKey } from "@/lib/strings";
import { colors, fonts, radius, space } from "@/lib/theme";

export default function Profile() {
  const { t } = useI18n();
  const { user, setUser, signOut } = useAuth();
  const [name, setName] = useState(user?.name ?? "");
  const [birthYear, setBirthYear] = useState(user?.birthYear ? String(user.birthYear) : "");
  const [sex, setSex] = useState<User["sex"]>(user?.sex ?? null);
  const [chronic, setChronic] = useState(user?.chronicConditions ?? "");
  const [allergies, setAllergies] = useState(user?.allergies ?? "");
  const [medications, setMedications] = useState(user?.medications ?? "");
  const [error, setError] = useState<StringKey | null>(null);
  const [saved, setSaved] = useState(false);
  const [busy, setBusy] = useState(false);
  const [deleting, setDeleting] = useState(false);
  const [deletePassword, setDeletePassword] = useState("");
  const [deleteError, setDeleteError] = useState<StringKey | null>(null);

  if (!user) return null;

  async function save() {
    setSaved(false);
    if (!name.trim()) return setError("err_name_required");
    const year = birthYear.trim() ? Number(birthYear) : null;
    if (year !== null && (!Number.isInteger(year) || year < 1900 || year > new Date().getFullYear())) {
      return setError("err_birth_year");
    }
    setBusy(true);
    setError(null);
    try {
      const updated = await api.updateMe({
        name: name.trim(),
        birthYear: year,
        sex,
        chronicConditions: chronic,
        allergies,
        medications,
      });
      setUser(updated.user);
      setSaved(true);
    } catch (err) {
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    } finally {
      setBusy(false);
    }
  }

  async function deleteAccount() {
    setDeleteError(null);
    try {
      await api.deleteMe(deletePassword);
      await signOut();
    } catch (err) {
      setDeleteError(errorKey(err instanceof ApiError ? err.code : ""));
    }
  }

  return (
    <SafeAreaView style={styles.screen} edges={["top"]}>
      <View style={styles.header}>
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={t("back")}
          hitSlop={12}
          onPress={() => (router.canGoBack() ? router.back() : router.replace("/"))}
          style={styles.back}
        >
          <Ionicons name="chevron-back" size={26} color={colors.text} />
        </Pressable>
        <Txt variant="title">{t("profile")}</Txt>
      </View>

      <KeyboardAvoidingView style={{ flex: 1 }} behavior="padding">
        <ScrollView contentContainerStyle={styles.content} keyboardShouldPersistTaps="handled">
          <Txt variant="small">
            {user.identifier} · {t("profileHint")}
          </Txt>

          <Field label={t("name")} value={name} onChangeText={setName} />
          <Field
            label={t("birthYear")}
            hint="1990"
            value={birthYear}
            onChangeText={(v) => setBirthYear(v.replace(/[^0-9]/g, "").slice(0, 4))}
            keyboardType="number-pad"
          />

          <View style={{ gap: space.xs }}>
            <Txt variant="label">{t("sex")}</Txt>
            <View accessibilityRole="radiogroup" style={styles.sexRow}>
              {(["female", "male"] as const).map((value) => {
                const selected = sex === value;
                return (
                  <Pressable
                    key={value}
                    accessibilityRole="radio"
                    accessibilityState={{ selected }}
                    onPress={() => setSex(selected ? null : value)}
                    style={[styles.sexOption, selected && styles.sexSelected]}
                  >
                    <Text style={[styles.sexLabel, selected && { color: colors.white }]}>{t(value)}</Text>
                  </Pressable>
                );
              })}
            </View>
          </View>

          <Field label={t("chronic")} hint={t("chronicHint")} value={chronic} onChangeText={setChronic} multiline />
          <Field label={t("allergies")} hint={t("allergiesHint")} value={allergies} onChangeText={setAllergies} multiline />
          <Field label={t("medications")} value={medications} onChangeText={setMedications} multiline />

          <View style={{ gap: space.xs }}>
            <Txt variant="label">{t("language")}</Txt>
            <LanguageSwitch
              onChange={(language) => {
                // Stored on the account too, so the assistant knows which language to prefer.
                void api.updateMe({ language }).then((res) => setUser(res.user), () => undefined);
              }}
            />
          </View>

          <ErrorText>{error ? t(error) : null}</ErrorText>
          <Button
            label={saved ? t("saved") : t("save")}
            icon={saved ? "checkmark-circle" : undefined}
            onPress={() => void save()}
            loading={busy}
          />

          <View style={styles.divider} />
          <Button kind="secondary" icon="log-out-outline" label={t("logout")} onPress={() => void signOut()} />

          {deleting ? (
            <View style={styles.deleteBox}>
              <Txt variant="label" style={{ color: colors.danger }}>
                {t("deleteAccountWarn")}
              </Txt>
              <Field
                label={t("confirmPassword")}
                value={deletePassword}
                onChangeText={setDeletePassword}
                secureTextEntry
              />
              <ErrorText>{deleteError ? t(deleteError) : null}</ErrorText>
              <View style={{ flexDirection: "row", gap: space.sm }}>
                <Button kind="secondary" label={t("cancel")} onPress={() => setDeleting(false)} style={{ flex: 1 }} />
                <Button
                  kind="danger"
                  label={t("delete")}
                  onPress={() => void deleteAccount()}
                  disabled={!deletePassword}
                  style={{ flex: 1 }}
                />
              </View>
            </View>
          ) : (
            <Button kind="ghost" label={t("deleteAccount")} onPress={() => setDeleting(true)} />
          )}
        </ScrollView>
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: colors.background },
  header: {
    flexDirection: "row",
    alignItems: "center",
    gap: space.xs,
    paddingHorizontal: space.md,
    paddingVertical: space.sm,
    borderBottomWidth: 1,
    borderBottomColor: colors.border,
    backgroundColor: colors.card,
  },
  back: { width: 44, height: 44, alignItems: "center", justifyContent: "center" },
  content: { padding: space.lg, gap: space.lg, paddingBottom: space.xxl },
  sexRow: { flexDirection: "row", gap: space.sm },
  sexOption: {
    flex: 1,
    minHeight: 48,
    borderRadius: radius.md,
    borderWidth: 1,
    borderColor: colors.border,
    backgroundColor: colors.card,
    alignItems: "center",
    justifyContent: "center",
  },
  sexSelected: { backgroundColor: colors.primary, borderColor: colors.primary },
  sexLabel: { fontFamily: fonts.medium, fontSize: 16, lineHeight: 27, color: colors.text },
  divider: { height: 1, backgroundColor: colors.border, marginVertical: space.sm },
  deleteBox: {
    gap: space.md,
    backgroundColor: colors.dangerSoft,
    borderRadius: radius.md,
    padding: space.lg,
  },
});
