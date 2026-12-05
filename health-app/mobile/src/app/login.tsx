import { router } from "expo-router";
import { useState } from "react";
import { AuthScreen } from "@/components/AuthScreen";
import { Button, ErrorText, Field } from "@/components/ui";
import { api, ApiError } from "@/lib/api";
import { useAuth } from "@/lib/auth";
import { useI18n } from "@/lib/i18n";
import { errorKey, type StringKey } from "@/lib/strings";

export default function Login() {
  const { t, setLanguage } = useI18n();
  const { signIn } = useAuth();
  const [identifier, setIdentifier] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<StringKey | null>(null);
  const [busy, setBusy] = useState(false);

  async function submit() {
    if (!identifier.trim() || !password) return setError("err_invalid_credentials");
    setBusy(true);
    setError(null);
    try {
      const session = await api.login({ identifier, password });
      setLanguage(session.user.language);
      await signIn(session);
    } catch (err) {
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    } finally {
      setBusy(false);
    }
  }

  return (
    <AuthScreen title={t("login")}>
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
        value={password}
        onChangeText={setPassword}
        secureTextEntry
        textContentType="password"
        onSubmitEditing={() => void submit()}
      />
      <ErrorText>{error ? t(error) : null}</ErrorText>
      <Button label={t("login")} onPress={() => void submit()} loading={busy} />
      <Button kind="ghost" label={t("noAccount")} onPress={() => router.replace("/register")} />
    </AuthScreen>
  );
}
