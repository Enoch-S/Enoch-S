import { Ionicons } from "@expo/vector-icons";
import { router } from "expo-router";
import { StyleSheet, View } from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";
import { Button, LanguageSwitch, Txt } from "@/components/ui";
import { CAN_CHANGE_SERVER } from "@/lib/api";
import { useI18n } from "@/lib/i18n";
import { colors, space } from "@/lib/theme";

/** First screen for someone who is not signed in: pick a language, then register or log in. */
export default function Welcome() {
  const { t } = useI18n();
  return (
    <SafeAreaView style={styles.screen}>
      <View style={styles.hero}>
        <View style={styles.logo}>
          <Ionicons name="medkit" size={44} color={colors.white} />
        </View>
        <Txt variant="heading" style={{ textAlign: "center" }}>
          {t("appName")}
        </Txt>
        <Txt style={{ textAlign: "center", color: colors.muted }}>{t("tagline")}</Txt>
      </View>

      <View style={{ gap: space.sm }}>
        <Txt variant="label" style={{ textAlign: "center" }}>
          ជ្រើសរើសភាសា · Choose your language
        </Txt>
        <LanguageSwitch />
      </View>

      <View style={{ gap: space.sm }}>
        <Button label={t("createAccount")} onPress={() => router.push("/register")} />
        <Button kind="ghost" label={t("haveAccount")} onPress={() => router.push("/login")} />
        {CAN_CHANGE_SERVER ? (
          <Button kind="ghost" icon="settings-outline" label={t("serverSettings")} onPress={() => router.push("/server")} />
        ) : null}
      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: colors.background, padding: space.xl, gap: space.xl },
  hero: { flex: 1, alignItems: "center", justifyContent: "center", gap: space.md },
  logo: {
    width: 88,
    height: 88,
    borderRadius: 28,
    backgroundColor: colors.primary,
    alignItems: "center",
    justifyContent: "center",
    marginBottom: space.sm,
  },
});
