import { useMemo } from "react";
import { Platform, Pressable, StyleSheet, Text, View } from "react-native";
import { GlassView, isGlassEffectAPIAvailable, isLiquidGlassAvailable } from "expo-glass-effect";
import { assistantPalette, type HomeMode } from "@/lib/mode-theme";
import { createThemedStyles, paletteForScheme, radius, useMobileTheme } from "@/lib/theme";

/**
 * 首页左上角的「助理 / 编码」开关。iOS 26 起是一块玻璃胶囊里的分段控件，
 * 其余平台是平面分段条；选中项用所属模式的强调色写字。
 */
export function ModeSwitch({
  mode,
  assistantUnread,
  onChange,
}: {
  mode: HomeMode;
  /** 不在助理模式时，助理侧有未读就亮红点。 */
  assistantUnread: boolean;
  onChange: (mode: HomeMode) => void;
}) {
  const styles = useStyles();
  const { scheme } = useMobileTheme();
  // 开关自身可能渲染在助理主题里，颜色始终从基础调色板推导，保证两段各用各的色。
  const base = paletteForScheme(scheme);
  const assistantAccent = useMemo(() => assistantPalette(base, scheme).accent, [base, scheme]);
  const glass = Platform.OS === "ios" && isLiquidGlassAvailable() && isGlassEffectAPIAvailable();

  const segments = (
    <>
      <Pressable
        accessibilityRole="tab"
        accessibilityState={{ selected: mode === "bot" }}
        accessibilityLabel="助理模式"
        accessibilityHint="切换到个人助理：提醒、任务与记忆"
        onPress={() => onChange("bot")}
        style={({ pressed }) => [styles.tab, mode === "bot" && styles.tabActive, pressed && styles.pressed]}
      >
        <Text maxFontSizeMultiplier={1.35} style={[styles.text, mode === "bot" && { color: assistantAccent }]}>助理</Text>
        {mode !== "bot" && assistantUnread && <View style={styles.unreadDot} />}
      </Pressable>
      <Pressable
        accessibilityRole="tab"
        accessibilityState={{ selected: mode === "work" }}
        accessibilityLabel="编码模式"
        accessibilityHint="切换到编码：会话、终端与任务编排"
        onPress={() => onChange("work")}
        style={({ pressed }) => [styles.tab, mode === "work" && styles.tabActive, pressed && styles.pressed]}
      >
        <Text maxFontSizeMultiplier={1.35} style={[styles.text, mode === "work" && { color: base.accent }]}>编码</Text>
      </Pressable>
    </>
  );

  if (glass) {
    return (
      <GlassView accessibilityRole="tablist" glassEffectStyle="regular" colorScheme={scheme} style={styles.track}>
        {segments}
      </GlassView>
    );
  }
  return (
    <View accessibilityRole="tablist" style={[styles.track, styles.trackFlat]}>
      {segments}
    </View>
  );
}

const useStyles = createThemedStyles((palette) =>
  StyleSheet.create({
    track: { flexDirection: "row", padding: 3, borderRadius: radius.pill, overflow: "hidden" },
    trackFlat: {
      backgroundColor: palette.surface,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: palette.border,
    },
    tab: {
      minWidth: 58,
      minHeight: 38,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 5,
      paddingHorizontal: 11,
      borderRadius: radius.pill,
    },
    tabActive: { backgroundColor: palette.pressed },
    pressed: { opacity: 0.6 },
    text: { color: palette.textDim, fontSize: 15, fontWeight: "600" },
    unreadDot: { width: 6, height: 6, borderRadius: 3, backgroundColor: palette.danger },
  }),
);
