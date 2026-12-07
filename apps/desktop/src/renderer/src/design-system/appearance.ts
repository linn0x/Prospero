import { useCallback, useEffect, useState } from "react";

export type DesktopTint = "crystal" | "mist" | "quartz";
export type DesktopMaterial = "glass" | "solid";

const TINT_STORAGE_KEY = "prospero.appearance.tint";
const MATERIAL_STORAGE_KEY = "prospero.appearance.material";
const APPEARANCE_EVENT = "prospero:appearance";

function isDesktopTint(value: string | null): value is DesktopTint {
  return value === "crystal" || value === "mist" || value === "quartz";
}

function isDesktopMaterial(value: string | null): value is DesktopMaterial {
  return value === "glass" || value === "solid";
}

export function readStoredTint(): DesktopTint {
  if (typeof window === "undefined") return "crystal";
  try {
    const stored = window.localStorage?.getItem(TINT_STORAGE_KEY) ?? null;
    return isDesktopTint(stored) ? stored : "crystal";
  } catch {
    return "crystal";
  }
}

export function readStoredMaterial(): DesktopMaterial {
  if (typeof window === "undefined") return "glass";
  try {
    const stored = window.localStorage?.getItem(MATERIAL_STORAGE_KEY) ?? null;
    return isDesktopMaterial(stored) ? stored : "glass";
  } catch {
    return "glass";
  }
}

export function applyDesktopAppearance(
  tint: DesktopTint,
  material: DesktopMaterial,
): void {
  if (typeof document !== "undefined") {
    document.documentElement.dataset.tint = tint;
    document.documentElement.dataset.material = material;
  }
  if (typeof window !== "undefined" && typeof window.dispatchEvent === "function" && typeof CustomEvent === "function") {
    window.dispatchEvent(
      new CustomEvent(APPEARANCE_EVENT, { detail: { tint, material } }),
    );
  }
}

export function setStoredTint(tint: DesktopTint): void {
  if (typeof window !== "undefined") {
    try {
      window.localStorage?.setItem(TINT_STORAGE_KEY, tint);
    } catch {
      /* Ignore storage failure. */
    }
  }
  applyDesktopAppearance(tint, readStoredMaterial());
}

export function setStoredMaterial(material: DesktopMaterial): void {
  if (typeof window !== "undefined") {
    try {
      window.localStorage?.setItem(MATERIAL_STORAGE_KEY, material);
    } catch {
      /* Ignore storage failure. */
    }
  }
  applyDesktopAppearance(readStoredTint(), material);
}

export function useDesktopAppearance(): {
  tint: DesktopTint;
  material: DesktopMaterial;
  setTint: (tint: DesktopTint) => void;
  setMaterial: (material: DesktopMaterial) => void;
} {
  const [tint, setTintState] = useState<DesktopTint>(() => readStoredTint());
  const [material, setMaterialState] = useState<DesktopMaterial>(() =>
    readStoredMaterial(),
  );

  useEffect(() => {
    if (typeof window === "undefined" || typeof window.addEventListener !== "function") return;
    const sync = () => {
      setTintState(readStoredTint());
      setMaterialState(readStoredMaterial());
    };
    window.addEventListener(APPEARANCE_EVENT, sync);
    window.addEventListener("storage", sync);
    return () => {
      window.removeEventListener(APPEARANCE_EVENT, sync);
      window.removeEventListener("storage", sync);
    };
  }, []);

  const setTint = useCallback((nextTint: DesktopTint) => {
    setTintState(nextTint);
    setStoredTint(nextTint);
  }, []);

  const setMaterial = useCallback((nextMaterial: DesktopMaterial) => {
    setMaterialState(nextMaterial);
    setStoredMaterial(nextMaterial);
  }, []);

  return { tint, material, setTint, setMaterial };
}
