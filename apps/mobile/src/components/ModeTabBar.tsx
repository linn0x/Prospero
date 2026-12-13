import { Platform, Pressable, StyleSheet, Text, View } from "react-native";
import { GlassView, isGlassEffectAPIAvailable, isLiquidGlassAvailable } from "expo-glass-effect";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { Icon, type IconName } from "@/components/Icon";
import { createThemedStyles, useMobileTheme } from "@/lib/theme";

export interface ModeTabItem<Key extends string> {
  key: Key;
  label: string;
  icon: IconName;
  /** 读屏标签；缺省用 label。 */
  accessibilityLabel?: string;
  /** 大于 0 时显示数字角标。 */
  badge?: number;
  /** 不带数字的状态点，例如"有终端在运行"。 */
  dot?: boolean;
}

/**
 * 模式内的底部导航。助理与编码各有一组入口，强调色跟随当前主题上下文，
 * 所以同一个组件在两个模式下自然呈现两种颜色。
 */
export function ModeTabBar<Key extends string>({
  items,
  activeKey,
  onSelect,
  testID,
}: {
  items: readonly ModeTabItem<Key>[];
  /** 没有常驻选中项的入口（例如"新建"）传 null 之外的其它 key 即可保持未选中。 */
  activeKey: Key | null;
  onSelect: (key: Key) => void;
  testID?: string;
}) {
  const styles = useStyles();
  const { palette, scheme } = useMobileTheme();
  const insets = useSafeAreaInsets();
  // iOS 26 起标签栏是悬浮的玻璃胶囊；更早的系统和 Android 用贴底的平面栏。
  const glass = Platform.OS === "ios" && isLiquidGlassAvailable() && isGlassEffectAPIAvailable();

  const renderItem = (item: ModeTabItem<Key>) => {
    const active = item.key === activeKey;
    const tint = active ? palette.accent : glass ? palette.text : palette.textFaint;
    return (
      <Pressable
        key={item.key}
        accessibilityRole="tab"
        accessibilityLabel={item.accessibilityLabel ?? item.label}
        accessibilityState={{ selected: active }}
        onPress={() => onSelect(item.key)}
        style={({ pressed }) => [
          glass ? styles.glassItem : styles.item,
          glass && active && styles.glassItemActive,
          pressed && styles.pressed,
        ]}
      >
        <View style={styles.iconWrap}>
          <Icon name={item.icon} size={glass ? 22 : 20} color={tint} weight={active ? "semibold" : "regular"} />
          {item.badge !== undefined && item.badge > 0 ? (
            <View style={styles.badge}>
              <Text style={styles.badgeText}>{item.badge > 99 ? "99+" : String(item.badge)}</Text>
            </View>
          ) : item.dot ? (
            <View style={styles.dot} />
          ) : null}
        </View>
        <Text style={[styles.label, { color: tint }, active && styles.labelActive]} numberOfLines={1}>
          {item.label}
        </Text>
      </Pressable>
    );
  };

  if (glass) {
    return (
      <View
        testID={testID}
        style={[styles.floatWrap, { paddingBottom: Math.max(insets.bottom - 8, 10) }]}
      >
        <GlassView
          accessibilityRole="tablist"
          glassEffectStyle="regular"
          colorScheme={scheme}
          isInteractive
          style={styles.glassBar}
        >
          {items.map(renderItem)}
        </GlassView>
      </View>
    );
  }

  return (
    <View
      testID={testID}
      accessibilityRole="tablist"
      style={[styles.bar, { paddingBottom: Math.max(insets.bottom, 8) }]}
    >
      {items.map(renderItem)}
    </View>
  );
}

const useStyles = createThemedStyles((palette) =>
  StyleSheet.create({
    bar: {
      flexDirection: "row",
      paddingTop: 7,
      paddingHorizontal: 6,
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: palette.border,
      backgroundColor: palette.bg,
    },
    item: { flex: 1, minHeight: 44, alignItems: "center", justifyContent: "center", gap: 3 },
    floatWrap: { paddingHorizontal: 20, paddingTop: 6, backgroundColor: palette.bg },
    glassBar: {
      flexDirection: "row",
      height: 62,
      padding: 4,
      borderRadius: 31,
      borderCurve: "continuous",
      overflow: "hidden",
    },
    glassItem: {
      flex: 1,
      alignItems: "center",
      justifyContent: "center",
      gap: 2,
      borderRadius: 27,
      borderCurve: "continuous",
    },
    glassItemActive: { backgroundColor: palette.pressed + "99" },
    pressed: { opacity: 0.6 },
    iconWrap: { width: 30, height: 22, alignItems: "center", justifyContent: "center" },
    label: { fontSize: 10.5, fontWeight: "600" },
    labelActive: { fontWeight: "700" },
    badge: {
      position: "absolute",
      top: -4,
      right: -6,
      minWidth: 16,
      height: 16,
      paddingHorizontal: 4,
      borderRadius: 8,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: palette.danger,
      borderWidth: 1.5,
      borderColor: palette.bg,
    },
    badgeText: { color: "#FFFFFF", fontSize: 9.5, fontWeight: "700", fontVariant: ["tabular-nums"] },
    dot: {
      position: "absolute",
      top: -1,
      right: 1,
      width: 7,
      height: 7,
      borderRadius: 3.5,
      backgroundColor: palette.success,
      borderWidth: 1.5,
      borderColor: palette.bg,
    },
  }),
);
