import MaterialIcons from "@expo/vector-icons/MaterialIcons";
import type { ComponentProps } from "react";
import { Platform, Text, type StyleProp, type TextStyle } from "react-native";
import Svg, { Path } from "react-native-svg";
import { SymbolView, type SymbolViewProps } from "expo-symbols";
import { useMobileTheme } from "@/lib/theme";

/**
 * 跨平台系统图标。
 *
 * iOS 上用系统符号 —— 和系统 App 同一套字形与光学重心,这是"看起来像原生"
 * 最省力也最有效的一步。Android 使用 Material Icons，避免 Emoji 的字形、颜色和
 * 对齐方式随 ROM 变化；Web（或符号不存在）才回落到文字，不影响功能。
 */
export type IconName =
  | "magnifyingglass"
  | "gearshape.fill"
  | "pencil"
  | "bell.fill"
  | "circle.lefthalf.filled"
  | "clock.fill"
  | "network"
  | "plus"
  | "arrow.up"
  | "mic.fill"
  | "xmark"
  | "stop.circle"
  | "trash"
  | "terminal"
  | "bubble.left.and.text.bubble.right"
  | "ellipsis.circle"
  | "doc.on.doc"
  | "paperclip"
  | "photo"
  | "arrow.clockwise"
  | "archivebox"
  | "chevron.down"
  | "chevron.left"
  | "qrcode.viewfinder"
  | "desktopcomputer"
  | "folder.fill"
  | "doc.fill"
  | "house.fill"
  | "chevron.right"
  | "checkmark.circle.fill"
  | "xmark.circle.fill"
  | "exclamationmark.triangle.fill"
  // shell / custom 用系统符号 —— 它们不是产品,没有标(见 AgentIcon)
  | "terminal.fill"
  | "command"
  | "point.3.connected.trianglepath.dotted"
  | "square.stack.3d.up"
  | "play.fill"
  | "speedometer"
  | "arrow.triangle.branch"
  | "arrow.up.left.and.arrow.down.right"
  | "arrow.down.right.and.arrow.up.left"
  | "pin"
  | "pin.fill"
  | "folder.badge.plus"
  | "tray.fill"
  | "arrow.up.arrow.down"
  | "sun.max.fill"
  | "checklist"
  | "brain.head.profile"
  | "circle"
  | "bubble.left.fill"
  | "sparkles"
  | "macbook"
  | "chevron.up.chevron.down";

const FALLBACK: Record<IconName, string> = {
  magnifyingglass: "🔍",
  "gearshape.fill": "⚙",
  pencil: "✎",
  "bell.fill": "●",
  "circle.lefthalf.filled": "◐",
  "clock.fill": "◷",
  network: "⌁",
  plus: "＋",
  "arrow.up": "↑",
  "mic.fill": "🎙",
  xmark: "×",
  "stop.circle": "■",
  trash: "🗑",
  terminal: ">_",
  "bubble.left.and.text.bubble.right": "💬",
  "ellipsis.circle": "⋯",
  "doc.on.doc": "复制",
  paperclip: "＋",
  photo: "▧",
  "arrow.clockwise": "↻",
  archivebox: "归档",
  "chevron.down": "▾",
  "chevron.left": "‹",
  "qrcode.viewfinder": "⊞",
  desktopcomputer: "🖥",
  "folder.fill": "▰",
  "doc.fill": "▤",
  "house.fill": "⌂",
  "chevron.right": "›",
  "checkmark.circle.fill": "✓",
  "xmark.circle.fill": "✕",
  "exclamationmark.triangle.fill": "⚠︎",
  "terminal.fill": ">_",
  command: "⌘",
  "point.3.connected.trianglepath.dotted": "⌘",
  "square.stack.3d.up": "▱",
  "play.fill": "▶︎",
  speedometer: "FPS",
  "arrow.triangle.branch": "⑂",
  "arrow.up.left.and.arrow.down.right": "⤢",
  "arrow.down.right.and.arrow.up.left": "⤡",
  pin: "📌",
  "pin.fill": "📌",
  "folder.badge.plus": "＋",
  "tray.fill": "📥",
  "arrow.up.arrow.down": "⇅",
  "sun.max.fill": "☀",
  "checklist": "☑",
  "brain.head.profile": "❖",
  "circle": "○",
  "bubble.left.fill": "💬",
  "sparkles": "✦",
  "macbook": "⌨",
  "chevron.up.chevron.down": "⇅",
};

type MaterialIconName = ComponentProps<typeof MaterialIcons>["name"];

const ANDROID_ICON: Record<IconName, MaterialIconName> = {
  magnifyingglass: "search",
  "gearshape.fill": "settings",
  pencil: "edit",
  "bell.fill": "notifications",
  "circle.lefthalf.filled": "brightness-6",
  "clock.fill": "history",
  network: "router",
  plus: "add",
  "arrow.up": "arrow-upward",
  "mic.fill": "mic",
  xmark: "close",
  "stop.circle": "stop-circle",
  trash: "delete-outline",
  terminal: "terminal",
  "bubble.left.and.text.bubble.right": "forum",
  "ellipsis.circle": "more-horiz",
  "doc.on.doc": "content-copy",
  paperclip: "attach-file",
  photo: "photo",
  "arrow.clockwise": "refresh",
  archivebox: "archive",
  "chevron.down": "keyboard-arrow-down",
  "chevron.left": "keyboard-arrow-left",
  "qrcode.viewfinder": "qr-code-scanner",
  desktopcomputer: "computer",
  "folder.fill": "folder",
  "doc.fill": "description",
  "house.fill": "home",
  "chevron.right": "keyboard-arrow-right",
  "checkmark.circle.fill": "check-circle",
  "xmark.circle.fill": "cancel",
  "exclamationmark.triangle.fill": "warning",
  "terminal.fill": "terminal",
  command: "keyboard-command-key",
  "point.3.connected.trianglepath.dotted": "account-tree",
  "square.stack.3d.up": "layers",
  "play.fill": "play-arrow",
  speedometer: "speed",
  "arrow.triangle.branch": "call-split",
  "arrow.up.left.and.arrow.down.right": "open-in-full",
  "arrow.down.right.and.arrow.up.left": "close-fullscreen",
  pin: "push-pin",
  "pin.fill": "push-pin",
  "folder.badge.plus": "create-new-folder",
  "tray.fill": "inbox",
  "arrow.up.arrow.down": "swap-vert",
  "sun.max.fill": "wb-sunny",
  "checklist": "checklist",
  "brain.head.profile": "psychology",
  "circle": "radio-button-unchecked",
  "bubble.left.fill": "chat-bubble",
  "sparkles": "auto-awesome",
  "macbook": "laptop-mac",
  "chevron.up.chevron.down": "unfold-more",
};

export function Icon({
  name,
  size = 20,
  color: requestedColor,
  weight = "regular",
  style,
}: {
  name: IconName;
  size?: number;
  color?: string;
  weight?: SymbolViewProps["weight"];
  style?: StyleProp<TextStyle>;
}) {
  const { palette } = useMobileTheme();
  const color = requestedColor ?? palette.text;
  if (Platform.OS === "ios") {
    return (
      <SymbolView
        name={name}
        size={size}
        tintColor={color}
        weight={weight}
        resizeMode="scaleAspectFit"
        fallback={<Text style={[{ color, fontSize: size * 0.8 }, style]}>{FALLBACK[name]}</Text>}
      />
    );
  }

  if (Platform.OS === "android") {
    if (name === "terminal" || name === "terminal.fill") {
      const strokeWidth = name === "terminal.fill" ? 2.05 : 1.85;
      return (
        <Svg width={size} height={size} viewBox="0 0 24 24" fill="none">
          <Path
            d="M3.75 6.25A2.25 2.25 0 0 1 6 4h12a2.25 2.25 0 0 1 2.25 2.25v11.5A2.25 2.25 0 0 1 18 20H6a2.25 2.25 0 0 1-2.25-2.25V6.25Z"
            stroke={color}
            strokeWidth={strokeWidth}
          />
          <Path
            d="M7.75 9.5L10.75 12L7.75 14.5M12.5 14.75H16"
            stroke={color}
            strokeWidth={strokeWidth + 0.1}
            strokeLinecap="round"
            strokeLinejoin="round"
          />
        </Svg>
      );
    }
    return (
      <MaterialIcons
        name={ANDROID_ICON[name]}
        size={size}
        color={color}
        allowFontScaling={false}
        style={style}
      />
    );
  }

  return <Text style={[{ color, fontSize: size * 0.8 }, style]}>{FALLBACK[name]}</Text>;
}
