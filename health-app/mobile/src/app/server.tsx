import { Redirect } from "expo-router";
import { useState } from "react";
import { View } from "react-native";
import { AuthScreen } from "@/components/AuthScreen";
import { Button, ErrorText, Field, Txt } from "@/components/ui";
import { CAN_CHANGE_SERVER, checkServer, getApiUrl, saveApiUrl } from "@/lib/api";
import { useI18n } from "@/lib/i18n";
import { colors, radius, space } from "@/lib/theme";

/** Trial builds only: lets a tester point the app at the backend they are running. */
export default function ServerSettings() {
  const { t } = useI18n();
  const [current, setCurrent] = useState(getApiUrl);
  const [address, setAddress] = useState(getApiUrl);
  const [status, setStatus] = useState<"idle" | "checking" | "ok" | "failed">("idle");

  if (!CAN_CHANGE_SERVER) return <Redirect href="/" />;

  async function test() {
    if (!address.trim()) return;
    setStatus("checking");
    if (await checkServer(address)) {
      setCurrent(await saveApiUrl(address));
      setStatus("ok");
    } else {
      setStatus("failed");
    }
  }

  return (
    <AuthScreen title={t("serverSettings")}>
      <Txt style={{ color: colors.muted }}>{t("serverHelp")}</Txt>
      <Field
        label={t("serverAddress")}
        hint={t("serverHint")}
        value={address}
        onChangeText={(value) => {
          setAddress(value);
          setStatus("idle");
        }}
        autoCapitalize="none"
        autoCorrect={false}
        keyboardType="url"
        onSubmitEditing={() => void test()}
      />
      <Txt variant="small">{t("serverCurrent", { url: current })}</Txt>
      {status === "failed" ? <ErrorText>{t("serverFailed")}</ErrorText> : null}
      {status === "ok" ? (
        <View
          accessibilityRole="alert"
          style={{ backgroundColor: colors.primarySoft, borderRadius: radius.sm, padding: space.md }}
        >
          <Txt variant="label" style={{ color: colors.primaryDark }}>
            {t("serverOk")}
          </Txt>
        </View>
      ) : null}
      <Button label={t("serverTest")} onPress={() => void test()} loading={status === "checking"} />
    </AuthScreen>
  );
}
