import { Platform } from "react-native";
import type { ThemePalette, ThemeScheme } from "./theme";

/** 首页的两个模式。存储值沿用旧版，升级后保留用户上次停留的模式。 */
export type HomeMode = "work" | "bot";

/**
 * 助理模式的强调色。编码模式沿用主题自带的蓝色；助理模式只替换强调色族，
 * 其余中性色不变，这样两种模式一眼可分，又不会像两个应用。
 */
const ASSISTANT_ACCENT: Record<ThemeScheme, Pick<ThemePalette, "accent" | "accentDim" | "onAccent" | "accentBg">> =
  Platform?.OS === "ios"
    ? {
        // 系统橙。
        dark: { accent: "#FF9F0A", accentDim: "#5C3A08", onAccent: "#1F1300", accentBg: "#2B1D08" },
        light: { accent: "#C25E00", accentDim: "#FFE2BD", onAccent: "#FFFFFF", accentBg: "#FFF4E5" },
      }
    : {
        dark: { accent: "#F0B072", accentDim: "#6B4A22", onAccent: "#1F1407", accentBg: "#2C2114" },
        light: { accent: "#A4570C", accentDim: "#F6E0C4", onAccent: "#FFFFFF", accentBg: "#FBF1E3" },
      };

const cache = new WeakMap<ThemePalette, ThemePalette>();

/** 结果按基础调色板缓存，保证 createThemedStyles 的样式缓存能命中。 */
export function assistantPalette(base: ThemePalette, scheme: ThemeScheme): ThemePalette {
  const cached = cache.get(base);
  if (cached) return cached;
  const next = { ...base, ...ASSISTANT_ACCENT[scheme] };
  cache.set(base, next);
  return next;
}
