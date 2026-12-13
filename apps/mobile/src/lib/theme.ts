import { createContext, useContext } from "react";
import {
  Appearance,
  DynamicColorIOS,
  Platform,
  PlatformColor,
  type ColorSchemeName,
} from "react-native";

/** Menlo 不随 Android 分发；monospace 会映射到设备自带的等宽字体。 */
export const MONOSPACE_FONT = Platform?.OS === "ios" ? "Menlo" : "monospace";

/**
 * 明暗两套视觉令牌。页面通过 useMobileTheme / createThemedStyles 读取应用主题，
 * 确保同一次 React 提交内完成换色。`color` 仅供尚未迁移的原生动态颜色调用使用。
 */
export const darkColor = {
  bg: "#0B0D12",
  surface: "#14171F",
  surfaceRaised: "#1D212B",
  pressed: "#262B38",
  border: "#232834",
  text: "#F5F7FA",
  textDim: "#B8C0CC",
  textFaint: "#8E97A6",
  accent: "#7EA7FF",
  accentDim: "#26457A",
  onAccent: "#071224",
  success: "#52D18E",
  warn: "#F2AC42",
  danger: "#F56B6B",
  successBg: "#122B1D",
  warnBg: "#2E220D",
  dangerBg: "#351719",
  accentBg: "#162038",
} as const;

export const lightColor: { [Key in keyof typeof darkColor]: string } = {
  bg: "#F2F4F7",
  surface: "#FFFFFF",
  surfaceRaised: "#EEF0F5",
  pressed: "#E4E7EE",
  border: "#E2E5EC",
  text: "#0F141C",
  textDim: "#475262",
  textFaint: "#5E6978",
  accent: "#2454CC",
  accentDim: "#DAE5FF",
  onAccent: "#FFFFFF",
  success: "#147247",
  warn: "#945200",
  danger: "#B42323",
  successBg: "#E3F6EC",
  warnBg: "#FEF2DE",
  dangerBg: "#FDECEC",
  accentBg: "#EDF2FF",
};

export type ThemePalette = { [Key in keyof typeof darkColor]: string };

/**
 * iOS 调色板贴近系统分组界面：纯黑 / 浅灰底、系统灰阶层级和系统蓝。
 * Android 继续使用上面那套带蓝调的品牌色（原生资源由 with-theme-colors 插件同步）。
 */
export const iosDarkColor: ThemePalette = {
  bg: "#000000",
  surface: "#1C1C1E",
  surfaceRaised: "#2C2C2E",
  pressed: "#3A3A3C",
  border: "#38383A",
  text: "#FFFFFF",
  textDim: "#AEAEB2",
  textFaint: "#8E8E93",
  accent: "#0A84FF",
  accentDim: "#0B3A70",
  onAccent: "#FFFFFF",
  success: "#30D158",
  warn: "#FF9F0A",
  danger: "#FF453A",
  successBg: "#0F2E18",
  warnBg: "#33230A",
  dangerBg: "#3A1512",
  accentBg: "#0B2440",
};

export const iosLightColor: ThemePalette = {
  bg: "#F2F2F7",
  surface: "#FFFFFF",
  surfaceRaised: "#EDEDF2",
  pressed: "#D9D9DE",
  border: "#D8D8DC",
  text: "#000000",
  textDim: "#55555A",
  textFaint: "#6E6E73",
  accent: "#007AFF",
  accentDim: "#CFE4FF",
  onAccent: "#FFFFFF",
  success: "#248A3D",
  warn: "#B25000",
  danger: "#D70015",
  successBg: "#E4F6E8",
  warnBg: "#FFF1DE",
  dangerBg: "#FFE9E7",
  accentBg: "#EAF3FF",
};

const isIOS = Platform?.OS === "ios";
export type ThemeScheme = "light" | "dark";
export type ThemeMode = ThemeScheme | "system";
export type MobileTheme = { scheme: ThemeScheme; palette: ThemePalette };
export const MobileThemeContext = createContext<MobileTheme>({
  scheme: "dark",
  palette: darkColor,
});
let lastAppliedNativeThemeMode: ThemeMode | undefined;

/** 显式主题上下文用于需要在同一 React 提交内完成换色的页面。 */
export function useMobileTheme(): MobileTheme {
  return useContext(MobileThemeContext);
}

/** Cache each palette's stylesheet once; every consumer still subscribes to theme changes. */
export function createThemedStyles<T>(factory: (palette: ThemePalette) => T): () => T {
  const cache = new WeakMap<ThemePalette, T>();
  return function useThemedStyles(): T {
    const { palette } = useMobileTheme();
    if (!cache.has(palette)) cache.set(palette, factory(palette));
    return cache.get(palette)!;
  };
}

/** 应用主题使用用户偏好作为即时状态；系统模式才读取设备外观。 */
export function resolveThemeScheme(
  mode: ThemeMode,
  systemScheme: ColorSchemeName,
): ThemeScheme {
  return mode === "system" ? (systemScheme === "light" ? "light" : "dark") : mode;
}

/**
 * 在 React 提交后同步 Android uiMode。Appearance.setColorScheme 本身不会主动派发
 * change 事件，因此固定明/暗模式的界面状态不能依赖 useColorScheme 回传。
 */
export function applyNativeThemeMode(mode: ThemeMode): void {
  if (lastAppliedNativeThemeMode === mode) return;
  lastAppliedNativeThemeMode = mode;
  Appearance.setColorScheme(mode === "system" ? "unspecified" : mode);
}

const androidResource: Record<keyof ThemePalette, string> = {
  bg: "prospero_bg",
  surface: "prospero_surface",
  surfaceRaised: "prospero_surface_raised",
  pressed: "prospero_pressed",
  border: "prospero_border",
  text: "prospero_text",
  textDim: "prospero_text_dim",
  textFaint: "prospero_text_faint",
  accent: "prospero_accent",
  accentDim: "prospero_accent_dim",
  onAccent: "prospero_on_accent",
  success: "prospero_success",
  warn: "prospero_warn",
  danger: "prospero_danger",
  successBg: "prospero_success_bg",
  warnBg: "prospero_warn_bg",
  dangerBg: "prospero_danger_bg",
  accentBg: "prospero_accent_bg",
};

function adaptiveColor(name: keyof ThemePalette): string {
  if (Platform?.OS === "ios") {
    return DynamicColorIOS({ light: iosLightColor[name], dark: iosDarkColor[name] }) as unknown as string;
  }
  if (Platform?.OS === "android") {
    return PlatformColor(`@color/${androidResource[name]}`) as unknown as string;
  }
  // Web 仍有完整的深色基线；移动端的 iOS / Android 使用真正的原生动态颜色。
  return darkColor[name];
}

export const color: ThemePalette = {
  bg: adaptiveColor("bg"),
  surface: adaptiveColor("surface"),
  surfaceRaised: adaptiveColor("surfaceRaised"),
  pressed: adaptiveColor("pressed"),
  border: adaptiveColor("border"),
  text: adaptiveColor("text"),
  textDim: adaptiveColor("textDim"),
  textFaint: adaptiveColor("textFaint"),
  accent: adaptiveColor("accent"),
  accentDim: adaptiveColor("accentDim"),
  onAccent: adaptiveColor("onAccent"),
  success: adaptiveColor("success"),
  warn: adaptiveColor("warn"),
  danger: adaptiveColor("danger"),
  successBg: adaptiveColor("successBg"),
  warnBg: adaptiveColor("warnBg"),
  dangerBg: adaptiveColor("dangerBg"),
  accentBg: adaptiveColor("accentBg"),
};

export function paletteForScheme(scheme: ThemeScheme): ThemePalette {
  if (isIOS) return scheme === "light" ? iosLightColor : iosDarkColor;
  return scheme === "light" ? lightColor : darkColor;
}

export const space = {
  xs: 4,
  sm: 8,
  md: 12,
  lg: 16,
  xl: 24,
} as const;

export const radius = {
  sm: 10,
  md: 14,
  lg: 22,
  pill: 999,
} as const;

export const font = {
  title: { fontSize: 19, fontWeight: "700" as const, letterSpacing: -0.3, color: color.text },
  body: { fontSize: 15, fontWeight: "500" as const, color: color.text },
  sub: { fontSize: 13, lineHeight: 18, color: color.textDim },
  meta: { fontSize: 11.5, color: color.textFaint },
  mono: { fontFamily: MONOSPACE_FONT, fontSize: 12, color: color.text },
} as const;

export function fontForPalette(palette: ThemePalette) {
  return {
    title: { ...font.title, color: palette.text },
    body: { ...font.body, color: palette.text },
    sub: { ...font.sub, color: palette.textDim },
    meta: { ...font.meta, color: palette.textFaint },
    mono: { ...font.mono, color: palette.text },
  };
}

/** 会话/连接状态到颜色 —— 全 App 一套。 */
export function statusColors(palette: ThemePalette): Record<string, string> {
  return {
    running: palette.success,
    starting: palette.success,
    waiting_approval: palette.warn,
    waiting_input: palette.accent,
    idle: palette.textFaint,
    completed: palette.success,
    done: palette.textFaint,
    died: palette.danger,
    connected: palette.success,
    connecting: palette.warn,
    reconnecting: palette.warn,
    failed: palette.danger,
  };
}
export const statusColor = statusColors(color);

/** 利用率 → 颜色。80% 起变暖,95% 起告警 */
export function utilizationColor(pct: number): string {
  if (pct >= 95) return color.danger;
  if (pct >= 80) return color.warn;
  return color.accent;
}

/** 订阅余额颜色：余额越少越紧急，低于 15% 明确标红。 */
export function quotaRemainingColor(remaining: number, palette: ThemePalette = color): string {
  if (remaining < 15) return palette.danger;
  if (remaining < 35) return palette.warn;
  return palette.accent;
}

/** 服务端上报已用比例；进度条统一表达为 100% → 0% 的剩余额度。 */
export function quotaRemainingPct(utilization: number): number {
  return Math.max(0, Math.min(100, Math.round(100 - utilization)));
}
