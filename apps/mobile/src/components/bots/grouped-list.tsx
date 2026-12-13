import { Pressable, StyleSheet, Text, View } from "react-native";
import { createThemedStyles } from "@/lib/theme";

/** iOS 分组列表的通用部件：分组标题、圆角分组容器和带分隔线的行。 */
export type GroupedStyles = ReturnType<typeof useGroupedStyles>;

export function GroupedSection({
  title,
  footer,
  styles,
  children,
}: {
  title?: string;
  footer?: string;
  styles: GroupedStyles;
  children: React.ReactNode;
}) {
  return (
    <View style={styles.section}>
      {title ? <Text style={styles.sectionTitle}>{title}</Text> : null}
      <View style={styles.group}>{children}</View>
      {footer ? <Text style={styles.sectionFooter}>{footer}</Text> : null}
    </View>
  );
}

export function GroupedRow({
  first,
  styles,
  onPress,
  accessibilityLabel,
  children,
}: {
  first: boolean;
  styles: GroupedStyles;
  onPress?: () => void;
  accessibilityLabel?: string;
  children: React.ReactNode;
}) {
  return (
    <Pressable
      accessibilityRole={onPress ? "button" : undefined}
      accessibilityLabel={accessibilityLabel}
      disabled={!onPress}
      onPress={onPress}
      style={({ pressed }) => [styles.row, pressed && styles.rowPressed]}
    >
      {!first && <View style={styles.separator} />}
      {children}
    </Pressable>
  );
}

export const useGroupedStyles = createThemedStyles((palette) =>
  StyleSheet.create({
    scroll: { paddingHorizontal: 16, paddingTop: 8, paddingBottom: 20, gap: 22 },
    header: { gap: 2, paddingHorizontal: 4 },
    date: { color: palette.textFaint, fontSize: 13, fontWeight: "600" },
    largeTitle: { color: palette.text, fontSize: 34, fontWeight: "700", letterSpacing: 0.4 },
    section: { gap: 7 },
    sectionTitle: {
      color: palette.textFaint,
      fontSize: 13,
      fontWeight: "600",
      paddingHorizontal: 16,
    },
    sectionFooter: { color: palette.textFaint, fontSize: 13, lineHeight: 18, paddingHorizontal: 16 },
    group: {
      borderRadius: 22,
      borderCurve: "continuous",
      backgroundColor: palette.surface,
      overflow: "hidden",
    },
    row: {
      minHeight: 52,
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      paddingHorizontal: 16,
      paddingVertical: 11,
    },
    rowPressed: { backgroundColor: palette.pressed },
    separator: {
      position: "absolute",
      top: 0,
      left: 52,
      right: 0,
      height: StyleSheet.hairlineWidth,
      backgroundColor: palette.border,
    },
    rowBody: { flex: 1, minWidth: 0, gap: 2 },
    rowHead: { flexDirection: "row", alignItems: "baseline", justifyContent: "space-between", gap: 8 },
    rowTitle: { color: palette.text, fontSize: 17, lineHeight: 22, flexShrink: 1 },
    rowSub: { color: palette.textDim, fontSize: 15, lineHeight: 20 },
    rowMeta: { fontSize: 15, lineHeight: 20, fontVariant: ["tabular-nums"] },
    rowValue: { color: palette.textFaint, fontSize: 17, flexShrink: 1, textAlign: "right" },
    rowTime: { color: palette.textFaint, fontSize: 15, fontVariant: ["tabular-nums"] },
    textButton: { color: palette.accent, fontSize: 17 },
    pressed: { opacity: 0.5 },
    unreadDot: { width: 10, height: 10, borderRadius: 5, marginHorizontal: 7, backgroundColor: palette.accent },
    unreadDotHidden: { opacity: 0 },
    iconTile: {
      width: 30,
      height: 30,
      borderRadius: 8,
      borderCurve: "continuous",
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: palette.accentBg,
    },
  }),
);
