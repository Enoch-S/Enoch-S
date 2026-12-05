import { Ionicons } from "@expo/vector-icons";
import { router, useFocusEffect } from "expo-router";
import { useCallback, useState } from "react";
import { FlatList, Pressable, RefreshControl, StyleSheet, View } from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";
import { Call119Button, confirm, ErrorText, Txt, UrgencyBadge } from "@/components/ui";
import { api, ApiError, type Consultation } from "@/lib/api";
import { useAuth } from "@/lib/auth";
import { formatDate } from "@/lib/dates";
import { useI18n } from "@/lib/i18n";
import { errorKey, type StringKey } from "@/lib/strings";
import { colors, radius, space } from "@/lib/theme";

export default function Home() {
  const { t, language } = useI18n();
  const { user } = useAuth();
  const [consultations, setConsultations] = useState<Consultation[] | null>(null);
  const [error, setError] = useState<StringKey | null>(null);
  const [refreshing, setRefreshing] = useState(false);
  const [starting, setStarting] = useState(false);

  const load = useCallback(async () => {
    try {
      setConsultations((await api.listConsultations()).consultations);
      setError(null);
    } catch (err) {
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    }
  }, []);

  // Reload whenever the screen comes back into view, e.g. after finishing a chat.
  useFocusEffect(
    useCallback(() => {
      void load();
    }, [load]),
  );

  async function start() {
    setStarting(true);
    try {
      const { consultation } = await api.createConsultation();
      router.push({ pathname: "/chat/[id]", params: { id: consultation.id } });
    } catch (err) {
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    } finally {
      setStarting(false);
    }
  }

  async function remove(consultation: Consultation) {
    if (!(await confirm(t("deleteConsultation"), t("delete"), t("cancel")))) return;
    try {
      await api.deleteConsultation(consultation.id);
      setConsultations((list) => list?.filter((c) => c.id !== consultation.id) ?? null);
    } catch (err) {
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    }
  }

  return (
    <SafeAreaView style={styles.screen} edges={["top"]}>
      <FlatList
        data={consultations ?? []}
        keyExtractor={(item) => item.id}
        contentContainerStyle={styles.content}
        refreshControl={
          <RefreshControl
            refreshing={refreshing}
            tintColor={colors.primary}
            onRefresh={() => {
              setRefreshing(true);
              void load().finally(() => setRefreshing(false));
            }}
          />
        }
        ListHeaderComponent={
          <View style={{ gap: space.lg }}>
            <View style={styles.topRow}>
              <View style={{ flex: 1 }}>
                <Txt variant="small">{t("hello", { name: user?.name ?? "" })}</Txt>
                <Txt variant="heading" style={{ fontSize: 22, lineHeight: 38 }}>
                  {t("howFeeling")}
                </Txt>
              </View>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={t("profile")}
                onPress={() => router.push("/profile")}
                style={styles.profileButton}
              >
                <Ionicons name="person" size={22} color={colors.primaryDark} />
              </Pressable>
            </View>

            <Pressable
              accessibilityRole="button"
              disabled={starting}
              onPress={() => void start()}
              style={({ pressed }) => [styles.startCard, (pressed || starting) && { opacity: 0.85 }]}
            >
              <View style={styles.startIcon}>
                <Ionicons name="chatbubbles" size={28} color={colors.primary} />
              </View>
              <View style={{ flex: 1 }}>
                <Txt variant="title" style={{ color: colors.white }}>
                  {t("newConsultation")}
                </Txt>
                <Txt variant="small" style={{ color: "#D5EDE9" }}>
                  {t("newConsultationSub")}
                </Txt>
              </View>
              <Ionicons name="chevron-forward" size={24} color={colors.white} />
            </Pressable>

            <View style={styles.emergency}>
              <Txt variant="label" style={{ flex: 1, color: colors.danger }}>
                {t("emergencyStrip")}
              </Txt>
              <Call119Button style={{ minHeight: 44 }} />
            </View>

            <ErrorText>{error ? t(error) : null}</ErrorText>
            <Txt variant="title">{t("history")}</Txt>
          </View>
        }
        ListEmptyComponent={
          consultations ? (
            <Txt variant="small" style={{ textAlign: "center", paddingVertical: space.xl }}>
              {t("noHistory")}
            </Txt>
          ) : undefined
        }
        renderItem={({ item }) => (
          <Pressable
            accessibilityRole="button"
            onPress={() => router.push({ pathname: "/chat/[id]", params: { id: item.id } })}
            style={({ pressed }) => [styles.item, pressed && { opacity: 0.8 }]}
          >
            <View style={{ flex: 1, gap: 2 }}>
              <Txt variant="label" numberOfLines={1}>
                {item.title || t("consultation")}
              </Txt>
              <View style={styles.itemMeta}>
                <Txt variant="small">{formatDate(item.updatedAt, language)}</Txt>
                {item.urgency ? <UrgencyBadge urgency={item.urgency} /> : null}
              </View>
            </View>
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={t("delete")}
              hitSlop={10}
              onPress={() => void remove(item)}
              style={styles.trash}
            >
              <Ionicons name="trash-outline" size={20} color={colors.muted} />
            </Pressable>
          </Pressable>
        )}
      />
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: colors.background },
  content: { padding: space.lg, gap: space.md, paddingBottom: space.xxl },
  topRow: { flexDirection: "row", alignItems: "center", gap: space.md },
  profileButton: {
    width: 48,
    height: 48,
    borderRadius: 24,
    backgroundColor: colors.primarySoft,
    alignItems: "center",
    justifyContent: "center",
  },
  startCard: {
    flexDirection: "row",
    alignItems: "center",
    gap: space.md,
    backgroundColor: colors.primary,
    borderRadius: radius.lg,
    padding: space.lg,
  },
  startIcon: {
    width: 52,
    height: 52,
    borderRadius: 26,
    backgroundColor: colors.white,
    alignItems: "center",
    justifyContent: "center",
  },
  emergency: {
    flexDirection: "row",
    alignItems: "center",
    gap: space.md,
    backgroundColor: colors.dangerSoft,
    borderRadius: radius.md,
    padding: space.md,
  },
  item: {
    flexDirection: "row",
    alignItems: "center",
    gap: space.md,
    backgroundColor: colors.card,
    borderWidth: 1,
    borderColor: colors.border,
    borderRadius: radius.md,
    padding: space.md,
  },
  itemMeta: { flexDirection: "row", alignItems: "center", gap: space.sm, flexWrap: "wrap" },
  trash: { width: 40, height: 40, alignItems: "center", justifyContent: "center" },
});
