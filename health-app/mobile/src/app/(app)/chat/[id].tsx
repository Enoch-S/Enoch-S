import { Ionicons } from "@expo/vector-icons";
import { router, useLocalSearchParams } from "expo-router";
import { useCallback, useEffect, useRef, useState, type ComponentRef } from "react";
import {
  ActivityIndicator,
  Image,
  KeyboardAvoidingView,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { SafeAreaView, useSafeAreaInsets } from "react-native-safe-area-context";
import { AssessmentCard } from "@/components/AssessmentCard";
import { Button, Call119Button, ErrorText, Txt } from "@/components/ui";
import { api, ApiError, imageUrl, type ChatMessage, type Consultation } from "@/lib/api";
import { useI18n } from "@/lib/i18n";
import { CameraDeniedError, choosePhoto, takePhoto, type Photo } from "@/lib/photos";
import { errorKey, type StringKey } from "@/lib/strings";
import { colors, fonts, radius, space } from "@/lib/theme";

const MAX_PHOTOS = 3;

/** A message in the list. While a message is being sent it has local photo URIs instead of server URLs. */
type Row = ChatMessage & { localUris?: string[] };

export default function Chat() {
  const { id } = useLocalSearchParams<{ id: string }>();
  const { t } = useI18n();
  const insets = useSafeAreaInsets();
  const scrollRef = useRef<ComponentRef<typeof ScrollView>>(null);
  // Where the list should scroll next: the end, or a message to bring to the top.
  // After a reply we show the person's own message with the answer under it,
  // rather than jumping to the bottom of a long assessment.
  const scrollTarget = useRef<"end" | { rowId: string } | null>(null);

  const [consultation, setConsultation] = useState<Consultation | null>(null);
  const [rows, setRows] = useState<Row[] | null>(null);
  const [text, setText] = useState("");
  const [photos, setPhotos] = useState<Photo[]>([]);
  const [sending, setSending] = useState(false);
  const [error, setError] = useState<StringKey | null>(null);
  const [loadFailed, setLoadFailed] = useState(false);

  const load = useCallback(async () => {
    setLoadFailed(false);
    try {
      const data = await api.getConsultation(id);
      setConsultation(data.consultation);
      setRows(data.messages);
      const lastUser = data.messages.findLast((m) => m.role === "user");
      scrollTarget.current = lastUser ? { rowId: lastUser.id } : null;
    } catch (err) {
      setLoadFailed(true);
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    }
  }, [id]);

  useEffect(() => {
    void load();
  }, [load]);

  async function send(messageText: string, messagePhotos: Photo[]) {
    const trimmed = messageText.trim();
    if (sending || (!trimmed && messagePhotos.length === 0)) return;
    setSending(true);
    setError(null);
    setText("");
    setPhotos([]);
    const pending: Row = {
      id: "pending",
      role: "user",
      text: trimmed,
      reply: null,
      images: [],
      localUris: messagePhotos.map((p) => p.uri),
      createdAt: new Date().toISOString(),
    };
    scrollTarget.current = "end";
    setRows((current) => [...(current ?? []), pending]);
    try {
      const result = await api.sendMessage(id, { text: trimmed, images: messagePhotos.map((p) => p.base64) });
      setConsultation(result.consultation);
      scrollTarget.current = { rowId: result.userMessage.id };
      setRows((current) => [
        ...(current ?? []).filter((row) => row.id !== "pending"),
        // Keep showing the local copies of the photos rather than downloading them again.
        { ...result.userMessage, localUris: pending.localUris },
        result.assistantMessage,
      ]);
    } catch (err) {
      // Put the message back in the composer so nothing the person typed is lost.
      setRows((current) => (current ?? []).filter((row) => row.id !== "pending"));
      setText(trimmed);
      setPhotos(messagePhotos);
      setError(errorKey(err instanceof ApiError ? err.code : ""));
    } finally {
      setSending(false);
    }
  }

  async function addPhoto(pick: () => Promise<Photo | null>) {
    if (photos.length >= MAX_PHOTOS) return;
    setError(null);
    try {
      const photo = await pick();
      if (photo) setPhotos((current) => [...current, photo].slice(0, MAX_PHOTOS));
    } catch (err) {
      setError(err instanceof CameraDeniedError ? "err_camera_denied" : "err_image");
    }
  }

  const last = rows?.at(-1);
  const lastReply = !sending && last?.role === "assistant" ? last.reply : null;
  const canSend = !sending && (text.trim().length > 0 || photos.length > 0);
  const canAddPhoto = !sending && photos.length < MAX_PHOTOS;

  return (
    <SafeAreaView style={styles.screen} edges={["top"]}>
      <View style={styles.header}>
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={t("back")}
          hitSlop={12}
          onPress={() => (router.canGoBack() ? router.back() : router.replace("/"))}
          style={styles.iconButton}
        >
          <Ionicons name="chevron-back" size={26} color={colors.text} />
        </Pressable>
        <View style={{ flex: 1 }}>
          <Txt variant="title" numberOfLines={1}>
            {consultation?.title || t("consultation")}
          </Txt>
          <Txt variant="small" numberOfLines={1}>
            {t("disclaimerShort")}
          </Txt>
        </View>
      </View>

      <KeyboardAvoidingView style={{ flex: 1 }} behavior="padding">
        {rows === null ? (
          <View style={styles.center}>
            {loadFailed ? (
              <View style={{ gap: space.md, padding: space.xl, alignSelf: "stretch" }}>
                <ErrorText>{error ? t(error) : null}</ErrorText>
                <Button label={t("retry")} onPress={() => void load()} />
              </View>
            ) : (
              <ActivityIndicator size="large" color={colors.primary} />
            )}
          </View>
        ) : (
          <ScrollView
            ref={scrollRef}
            contentContainerStyle={styles.list}
            keyboardShouldPersistTaps="handled"
            onContentSizeChange={() => {
              if (scrollTarget.current === "end") scrollRef.current?.scrollToEnd({ animated: true });
            }}
          >
            <View style={[styles.bubble, styles.assistantBubble]}>
              <Txt>{t("chatIntro")}</Txt>
            </View>
            {rows.map((row) => (
              <View
                key={row.id}
                onLayout={(event) => {
                  const target = scrollTarget.current;
                  if (target && target !== "end" && target.rowId === row.id) {
                    scrollTarget.current = null;
                    scrollRef.current?.scrollTo({ y: event.nativeEvent.layout.y - space.sm, animated: true });
                  }
                }}
              >
                <MessageRow row={row} />
              </View>
            ))}
            {sending ? (
              <View style={[styles.bubble, styles.assistantBubble, styles.thinking]}>
                <ActivityIndicator color={colors.primary} />
                <Txt style={{ color: colors.muted }}>{t("thinking")}</Txt>
              </View>
            ) : null}
          </ScrollView>
        )}

        {rows !== null ? (
          <View style={[styles.composerArea, { paddingBottom: Math.max(insets.bottom, space.sm) }]}>
            {!loadFailed ? <ErrorText>{error ? t(error) : null}</ErrorText> : null}

            {lastReply?.request_photo && photos.length === 0 ? (
              <View style={styles.photoPrompt}>
                <Txt variant="label" style={{ color: colors.primaryDark }}>
                  {t("photoRequested")}
                </Txt>
                <View style={{ flexDirection: "row", gap: space.sm }}>
                  <Button icon="camera" label={t("takePhoto")} onPress={() => void addPhoto(takePhoto)} style={{ flex: 1 }} />
                  <Button
                    kind="secondary"
                    icon="images"
                    label={t("choosePhoto")}
                    onPress={() => void addPhoto(choosePhoto)}
                    style={{ flex: 1 }}
                  />
                </View>
              </View>
            ) : null}

            {lastReply && lastReply.quick_replies.length > 0 ? (
              <ScrollView
                horizontal
                showsHorizontalScrollIndicator={false}
                keyboardShouldPersistTaps="handled"
                contentContainerStyle={{ gap: space.sm }}
              >
                {lastReply.quick_replies.map((option) => (
                  <Pressable
                    key={option}
                    accessibilityRole="button"
                    onPress={() => void send(option, [])}
                    style={({ pressed }) => [styles.chip, pressed && { opacity: 0.7 }]}
                  >
                    <Text style={styles.chipLabel}>{option}</Text>
                  </Pressable>
                ))}
              </ScrollView>
            ) : null}

            {photos.length > 0 ? (
              <View style={styles.attachments}>
                {photos.map((photo, index) => (
                  <View key={photo.uri}>
                    <Image source={{ uri: photo.uri }} style={styles.attachment} />
                    <Pressable
                      accessibilityRole="button"
                      accessibilityLabel={t("removePhoto")}
                      hitSlop={8}
                      onPress={() => setPhotos((current) => current.filter((_, i) => i !== index))}
                      style={styles.removePhoto}
                    >
                      <Ionicons name="close" size={16} color={colors.white} />
                    </Pressable>
                  </View>
                ))}
              </View>
            ) : null}

            <View style={styles.composer}>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={t("takePhoto")}
                disabled={!canAddPhoto}
                onPress={() => void addPhoto(takePhoto)}
                style={[styles.iconButton, !canAddPhoto && { opacity: 0.4 }]}
              >
                <Ionicons name="camera" size={26} color={colors.primary} />
              </Pressable>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={t("choosePhoto")}
                disabled={!canAddPhoto}
                onPress={() => void addPhoto(choosePhoto)}
                style={[styles.iconButton, !canAddPhoto && { opacity: 0.4 }]}
              >
                <Ionicons name="images" size={24} color={colors.primary} />
              </Pressable>
              <TextInput
                accessibilityLabel={t("chatPlaceholder")}
                placeholder={t("chatPlaceholder")}
                placeholderTextColor="#94A3A0"
                value={text}
                onChangeText={setText}
                multiline
                editable={!sending}
                style={styles.input}
              />
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={t("send")}
                disabled={!canSend}
                onPress={() => void send(text, photos)}
                style={[styles.sendButton, !canSend && { opacity: 0.4 }]}
              >
                <Ionicons name="arrow-up" size={24} color={colors.white} />
              </Pressable>
            </View>
          </View>
        ) : null}
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

function MessageRow({ row }: { row: Row }) {
  const isUser = row.role === "user";
  const uris = row.localUris?.length ? row.localUris : row.images.map((image) => imageUrl(image.url));
  const emergency = row.reply?.kind === "emergency";

  return (
    <View style={{ gap: space.sm }}>
      {uris.length > 0 ? (
        <View style={[styles.photoRow, isUser && { justifyContent: "flex-end" }]}>
          {uris.map((uri) => (
            <Image key={uri} source={{ uri }} style={styles.photo} accessibilityIgnoresInvertColors />
          ))}
        </View>
      ) : null}
      {row.text ? (
        <View
          style={[
            styles.bubble,
            isUser ? styles.userBubble : styles.assistantBubble,
            emergency && styles.emergencyBubble,
          ]}
        >
          <Txt selectable style={isUser ? { color: colors.white } : emergency ? styles.emergencyText : undefined}>
            {row.text}
          </Txt>
        </View>
      ) : null}
      {emergency && !row.reply?.assessment ? <Call119Button /> : null}
      {row.reply?.assessment ? <AssessmentCard assessment={row.reply.assessment} /> : null}
    </View>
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
  iconButton: { width: 44, height: 44, alignItems: "center", justifyContent: "center" },
  center: { flex: 1, alignItems: "center", justifyContent: "center" },
  list: { padding: space.lg, gap: space.md },
  bubble: { maxWidth: "86%", borderRadius: radius.lg, paddingHorizontal: space.lg, paddingVertical: space.md },
  assistantBubble: {
    alignSelf: "flex-start",
    backgroundColor: colors.card,
    borderWidth: 1,
    borderColor: colors.border,
    borderBottomLeftRadius: 4,
  },
  userBubble: { alignSelf: "flex-end", backgroundColor: colors.primary, borderBottomRightRadius: 4 },
  emergencyBubble: { backgroundColor: colors.dangerSoft, borderColor: "#F3B4B4" },
  emergencyText: { color: "#8E1B1B", fontFamily: fonts.semibold },
  thinking: { flexDirection: "row", alignItems: "center", gap: space.sm },
  photoRow: { flexDirection: "row", flexWrap: "wrap", gap: space.sm },
  photo: { width: 150, height: 150, borderRadius: radius.md, backgroundColor: colors.border },
  composerArea: {
    backgroundColor: colors.card,
    borderTopWidth: 1,
    borderTopColor: colors.border,
    paddingHorizontal: space.md,
    paddingTop: space.sm,
    gap: space.sm,
  },
  photoPrompt: { backgroundColor: colors.primarySoft, borderRadius: radius.md, padding: space.md, gap: space.sm },
  chip: {
    minHeight: 44,
    justifyContent: "center",
    paddingHorizontal: space.lg,
    borderRadius: radius.pill,
    borderWidth: 1,
    borderColor: colors.primary,
    backgroundColor: colors.primarySoft,
  },
  chipLabel: { fontFamily: fonts.medium, fontSize: 15, lineHeight: 26, color: colors.primaryDark },
  attachments: { flexDirection: "row", gap: space.md, paddingTop: space.xs },
  attachment: { width: 72, height: 72, borderRadius: radius.sm, backgroundColor: colors.border },
  removePhoto: {
    position: "absolute",
    top: -8,
    right: -8,
    width: 26,
    height: 26,
    borderRadius: 13,
    backgroundColor: colors.text,
    alignItems: "center",
    justifyContent: "center",
  },
  composer: { flexDirection: "row", alignItems: "flex-end", gap: space.xs },
  input: {
    flex: 1,
    minHeight: 44,
    maxHeight: 130,
    borderWidth: 1,
    borderColor: colors.border,
    borderRadius: 22,
    backgroundColor: colors.background,
    paddingHorizontal: space.lg,
    paddingTop: 10,
    paddingBottom: 10,
    fontFamily: fonts.regular,
    fontSize: 16,
    color: colors.text,
  },
  sendButton: {
    width: 44,
    height: 44,
    borderRadius: 22,
    backgroundColor: colors.primary,
    alignItems: "center",
    justifyContent: "center",
  },
});
