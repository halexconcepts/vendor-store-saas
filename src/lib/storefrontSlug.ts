export type StorefrontSlugState = {
  slug: string;
  manuallyEdited: boolean;
};

export function slugifyStorefrontName(name: string): string {
  return name
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[\s_./\\|]+/g, "-")
    .replace(/[^a-z0-9-]/g, "")
    .replace(/-+/g, "-")
    .replace(/^-|-$/g, "");
}

export function initialStorefrontSlugState(name: string, savedSlug?: string | null): StorefrontSlugState {
  if (savedSlug !== undefined && savedSlug !== null) return { slug: savedSlug, manuallyEdited: true };
  return { slug: slugifyStorefrontName(name), manuallyEdited: false };
}

export function storefrontSlugAfterNameChange(state: StorefrontSlugState, name: string): StorefrontSlugState {
  return state.manuallyEdited ? state : { slug: slugifyStorefrontName(name), manuallyEdited: false };
}

export function storefrontSlugAfterInput(value: string, name: string): StorefrontSlugState {
  if (value === "") return { slug: slugifyStorefrontName(name), manuallyEdited: false };
  return { slug: value, manuallyEdited: true };
}
