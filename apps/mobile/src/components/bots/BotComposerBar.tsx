import { useEffect, useRef } from "react";
import { ActivityIndicator, Image, Pressable, ScrollView, Text, TextInput, View } from "react-native";
import { Icon } from "@/components/Icon";
import { VoiceButton } from "@/components/VoiceButton";
import { useMobileTheme } from "@/lib/theme";
import { appendVoiceTranscript } from "@/lib/voice-input";
import type { BotWorkbenchStyles } from "./styles";

/**
 * 助理的输入栏：左侧图片按钮、右侧胶囊输入框，框内空着时是语音键，有内容时变成发送键。
 * 纯展示组件，状态都在工作台里。
 */
export function BotComposerBar({
  styles,
  placeholder,
  draft,
  onChangeDraft,
  imageUris,
  onRemoveImage,
  onPickImage,
  sending,
  onSend,
  quickPhrases,
  bottomPadding,
}: {
  styles: BotWorkbenchStyles;
  placeholder: string;
  draft: string;
  onChangeDraft: (next: string) => void;
  imageUris: readonly string[];
  onRemoveImage: (index: number) => void;
  onPickImage: () => void;
  sending: boolean;
  onSend: () => void;
  /** 输入框为空时显示在上方的快捷短语，点一下填进输入框。 */
  quickPhrases?: readonly string[];
  bottomPadding: number;
}) {
  const { palette } = useMobileTheme();
  // 语音转写是异步回调，读取最新草稿而不是回调创建时的那一份。
  const draftRef = useRef(draft);
  useEffect(() => {
    draftRef.current = draft;
  }, [draft]);
  return (
    <View style={[styles.composerBox, { paddingBottom: bottomPadding }]}>
      {quickPhrases && !draft && imageUris.length === 0 && (
        <View style={styles.quickChipRow}>
          {quickPhrases.map((phrase) => (
            <Pressable
              key={phrase}
              accessibilityRole="button"
              accessibilityLabel={`填入「${phrase}」`}
              onPress={() => onChangeDraft(phrase)}
              style={({ pressed }) => [styles.quickChip, pressed && styles.pressed]}
            >
              <Text style={styles.quickChipText}>{phrase}</Text>
            </Pressable>
          ))}
        </View>
      )}
      {imageUris.length > 0 && (
        <ScrollView horizontal showsHorizontalScrollIndicator={false} style={styles.thumbStrip}>
          {imageUris.map((uri, idx) => (
            <View key={`${uri}-${String(idx)}`} style={styles.thumbWrap}>
              <Image source={{ uri }} style={styles.thumbImg} />
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={`移除第 ${idx + 1} 张图片`}
                hitSlop={10}
                onPress={() => onRemoveImage(idx)}
                style={styles.thumbRemove}
              >
                <Icon name="xmark" size={10} color="#fff" />
              </Pressable>
            </View>
          ))}
        </ScrollView>
      )}
      <View style={styles.composerRow}>
        <Pressable
          accessibilityRole="button"
          accessibilityLabel="添加图片"
          onPress={onPickImage}
          style={({ pressed }) => [styles.iconActionBtn, pressed && styles.pressed]}
        >
          <Icon name="photo" size={21} color={palette.textDim} weight="medium" />
        </Pressable>
        <View style={styles.composerField}>
          <TextInput
            style={styles.composerInput}
            value={draft}
            onChangeText={onChangeDraft}
            placeholder={placeholder}
            placeholderTextColor={palette.textFaint}
            multiline
            maxLength={8000}
          />
          {sending || draft.trim() || imageUris.length > 0 ? (
            <Pressable
              accessibilityRole="button"
              accessibilityLabel="发送"
              hitSlop={5}
              disabled={sending}
              onPress={onSend}
              style={({ pressed }) => [
                styles.sendBtn,
                sending && styles.sendBtnDisabled,
                pressed && styles.pressed,
              ]}
            >
              {sending ? (
                <ActivityIndicator size="small" color={palette.onAccent} />
              ) : (
                <Icon name="arrow.up" size={16} color={palette.onAccent} weight="bold" />
              )}
            </Pressable>
          ) : (
            <VoiceButton
              onTranscript={(transcript) =>
                onChangeDraft(appendVoiceTranscript(draftRef.current, transcript))
              }
            />
          )}
        </View>
      </View>
    </View>
  );
}
