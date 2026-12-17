import { useState } from "react";
import { Pressable, StyleSheet, Text, View } from "react-native";
import Svg, { Circle, Path, Rect } from "react-native-svg";
import { Icon } from "@/components/Icon";
import { createThemedStyles, MONOSPACE_FONT, useMobileTheme } from "@/lib/theme";

export function PairWelcome({ onScan, onManual }: { onScan: () => void; onManual: () => void }) {
  const { palette: p } = useMobileTheme();
  const styles = useStyles();
  const [expanded, setExpanded] = useState(false);
  return (
    <View style={styles.content}>
      <View accessible={false} importantForAccessibility="no-hide-descendants">
        <Svg width={228} height={164} viewBox="0 0 228 164" fill="none">
          <Circle cx={112} cy={81} r={79} fill={p.accentBg} />
          <Path d="M20 55h-10m5-5v10m162-42h12m-6-6v12" stroke={p.accent} strokeWidth={2} strokeLinecap="round" />
          <Circle cx={210} cy={69} r={3} fill={p.accent} />
          <Rect x={28} y={33} width={140} height={94} rx={11} fill={p.surface} stroke={p.text} strokeWidth={3} />
          <Path d="M29 109h136M98 127v12m-22 0h44" stroke={p.text} strokeWidth={3} strokeLinecap="round" />
          <Path
            d="m52 58 13 12-13 12m24 0h22"
            stroke={p.accent}
            strokeWidth={5}
            strokeLinecap="round"
            strokeLinejoin="round"
          />
          <Rect x={141} y={60} width={52} height={86} rx={11} fill={p.accent} stroke={p.bg} strokeWidth={5} />
          <Path d="M160 68h14m-14 69h14" stroke={p.onAccent} strokeWidth={3} strokeLinecap="round" />
          <Path
            d="m157 103 7 7 14-15"
            stroke={p.onAccent}
            strokeWidth={4}
            strokeLinecap="round"
            strokeLinejoin="round"
          />
        </Svg>
      </View>
      <Text accessibilityRole="header" style={styles.title}>
        连接你的电脑
      </Text>
      <Text style={styles.subtitle}>在电脑上打开 Prospero 的配对页面，{"\n"}用手机扫描二维码。</Text>
      <Pressable
        accessibilityRole="button"
        accessibilityLabel="扫码配对"
        accessibilityHint="打开相机扫描电脑上的配对二维码"
        onPress={onScan}
        style={({ pressed }) => [styles.scan, pressed && styles.pressed]}
      >
        <Icon name="qrcode.viewfinder" color={p.bg} size={21} />
        <Text style={styles.scanText}>扫码配对</Text>
      </Pressable>
      <Pressable
        accessibilityRole="button"
        onPress={onManual}
        style={({ pressed }) => [styles.link, pressed && styles.pressed]}
      >
        <Text style={styles.manual}>手动输入配对码</Text>
      </Pressable>
      <Pressable
        accessibilityRole="button"
        accessibilityState={{ expanded }}
        onPress={() => setExpanded(!expanded)}
        style={({ pressed }) => [styles.link, pressed && styles.pressed]}
      >
        <Text style={styles.hint}>使用命令行配对</Text>
        <Icon name={expanded ? "chevron.down" : "chevron.right"} color={p.textDim} size={12} />
      </Pressable>
      {expanded && (
        <Text selectable style={styles.code}>
          prosperod start{"\n"}prosperod pair
        </Text>
      )}
    </View>
  );
}

const useStyles = createThemedStyles((p) =>
  StyleSheet.create({
    content: { width: "100%", maxWidth: 360, alignItems: "center" },
    title: { marginTop: 24, color: p.text, fontSize: 28, fontWeight: "700", textAlign: "center" },
    subtitle: { marginTop: 12, color: p.textDim, fontSize: 16, lineHeight: 25, textAlign: "center" },
    scan: {
      minHeight: 54,
      marginTop: 36,
      marginBottom: 6,
      width: "100%",
      padding: 12,
      borderRadius: 18,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: 10,
      backgroundColor: p.text,
    },
    scanText: { color: p.bg, fontSize: 17, fontWeight: "600", flexShrink: 1 },
    link: {
      minHeight: 48,
      paddingHorizontal: 10,
      flexDirection: "row",
      gap: 6,
      alignItems: "center",
      justifyContent: "center",
    },
    manual: { color: p.accent, fontSize: 16, fontWeight: "600", textAlign: "center" },
    hint: { color: p.textDim, fontSize: 14, flexShrink: 1 },
    code: {
      fontFamily: MONOSPACE_FONT,
      padding: 14,
      borderRadius: 12,
      backgroundColor: p.surface,
      color: p.text,
    },
    pressed: { opacity: 0.64 },
  }),
);
