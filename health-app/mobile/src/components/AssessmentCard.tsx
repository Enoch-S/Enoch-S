import { Ionicons } from "@expo/vector-icons";
import { StyleSheet, View } from "react-native";
import type { Assessment } from "@/lib/api";
import { useI18n } from "@/lib/i18n";
import { colors, radius, space, urgencyColors } from "@/lib/theme";
import { Call119Button, Txt } from "./ui";

const URGENCY_ICON = {
  emergency: "warning",
  urgent: "medkit",
  soon: "calendar",
  self_care: "home",
} as const;

function List({ title, items }: { title: string; items: string[] }) {
  if (items.length === 0) return null;
  return (
    <View style={styles.section}>
      <Txt variant="label" style={styles.sectionTitle}>
        {title}
      </Txt>
      {items.map((item, index) => (
        <View key={index} style={styles.bullet}>
          <View style={styles.dot} />
          <Txt style={{ flex: 1 }}>{item}</Txt>
        </View>
      ))}
    </View>
  );
}

export function AssessmentCard({ assessment }: { assessment: Assessment }) {
  const { t } = useI18n();
  const c = urgencyColors[assessment.urgency];
  return (
    <View style={styles.card}>
      <Txt variant="small">{t("assessment")}</Txt>

      <View style={[styles.urgency, { backgroundColor: c.bg, borderColor: c.border }]}>
        <Ionicons name={URGENCY_ICON[assessment.urgency]} size={22} color={c.fg} />
        <Txt variant="title" style={{ color: c.fg, flex: 1 }}>
          {t(`urgency_${assessment.urgency}`)}
        </Txt>
      </View>
      {assessment.urgency === "emergency" ? <Call119Button /> : null}

      {assessment.summary ? <Txt>{assessment.summary}</Txt> : null}

      {assessment.possible_conditions.length > 0 ? (
        <View style={styles.section}>
          <Txt variant="label" style={styles.sectionTitle}>
            {t("possibleConditions")}
          </Txt>
          {assessment.possible_conditions.map((condition, index) => (
            <View key={index} style={styles.condition}>
              <View style={styles.conditionHead}>
                <Txt variant="label" style={{ flex: 1 }}>
                  {condition.name}
                </Txt>
                <Txt variant="small" style={styles.likelihood}>
                  {t(`likelihood_${condition.likelihood}`)}
                </Txt>
              </View>
              <Txt variant="small" style={{ color: colors.text }}>
                {condition.explanation}
              </Txt>
            </View>
          ))}
        </View>
      ) : null}

      <List title={t("selfCare")} items={assessment.self_care} />
      <List title={t("warningSigns")} items={assessment.warning_signs} />

      {assessment.where_to_go ? (
        <View style={styles.section}>
          <Txt variant="label" style={styles.sectionTitle}>
            {t("whereToGo")}
          </Txt>
          <Txt>{assessment.where_to_go}</Txt>
        </View>
      ) : null}

      <Txt variant="small">{t("disclaimerShort")}</Txt>
    </View>
  );
}

const styles = StyleSheet.create({
  card: {
    backgroundColor: colors.card,
    borderRadius: radius.lg,
    borderWidth: 1,
    borderColor: colors.border,
    padding: space.lg,
    gap: space.md,
  },
  urgency: {
    flexDirection: "row",
    alignItems: "center",
    gap: space.sm,
    borderWidth: 1,
    borderRadius: radius.md,
    padding: space.md,
  },
  section: { gap: space.xs },
  sectionTitle: { color: colors.primaryDark },
  bullet: { flexDirection: "row", gap: space.sm, alignItems: "flex-start" },
  dot: { width: 6, height: 6, borderRadius: 3, backgroundColor: colors.primary, marginTop: 11 },
  condition: { backgroundColor: colors.background, borderRadius: radius.sm, padding: space.md, gap: 2 },
  conditionHead: { flexDirection: "row", alignItems: "flex-start", gap: space.sm },
  likelihood: { color: colors.primaryDark },
});
