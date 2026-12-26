export type StorefrontSelectionRow = {
  id: string;
  vendorId: string;
  vendorName: string;
  displayName: string | null;
  slug: string;
};

export type StorefrontSelectionVendor = {
  id: string;
  ownerUserId: string | null;
  businessName: string;
  storefronts: StorefrontSelectionRow[];
};

export type StorefrontSelectionMembership = {
  vendorId: string;
  role: string;
  status: string;
};

export type StorefrontSelectionAssignment = {
  vendorId: string;
  storefrontId: string;
  status: string;
};

export type PreferredStorefrontSelection = {
  vendorId: string | null;
  storefrontId: string | null;
};

export function readPreferredStorefrontSelection(value: unknown): PreferredStorefrontSelection {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return { vendorId: null, storefrontId: null };
  }
  const record = value as Record<string, unknown>;
  return {
    vendorId: typeof record.vendor_id === "string" ? record.vendor_id : null,
    storefrontId: typeof record.storefront_id === "string" ? record.storefront_id : null,
  };
}

export function accessibleStorefrontsForVendor(
  vendor: StorefrontSelectionVendor,
  userId: string,
  memberships: StorefrontSelectionMembership[],
  assignments: StorefrontSelectionAssignment[],
): StorefrontSelectionRow[] {
  if (vendor.ownerUserId === userId) return vendor.storefronts;

  const membership = memberships.find(
    (row) => row.vendorId === vendor.id && row.status === "active",
  );
  if (membership?.role === "admin") return vendor.storefronts;

  const assigned = new Set(
    assignments
      .filter((row) => row.vendorId === vendor.id && row.status === "active")
      .map((row) => row.storefrontId),
  );
  return vendor.storefronts.filter((storefront) => assigned.has(storefront.id));
}

export function resolveStorefrontSelection(
  vendors: StorefrontSelectionVendor[],
  preferred: PreferredStorefrontSelection,
): { vendorId: string; storefrontId: string } | null {
  const preferredVendor = vendors.find((vendor) => vendor.id === preferred.vendorId);
  const preferredStorefront = preferredVendor?.storefronts.find(
    (storefront) => storefront.id === preferred.storefrontId,
  );
  if (preferredVendor && preferredStorefront) {
    return { vendorId: preferredVendor.id, storefrontId: preferredStorefront.id };
  }

  for (const vendor of vendors) {
    const storefront = vendor.storefronts[0];
    if (storefront) return { vendorId: vendor.id, storefrontId: storefront.id };
  }
  return null;
}

export function storefrontSelectionOptions(
  vendors: StorefrontSelectionVendor[],
): Array<StorefrontSelectionRow & { label: string }> {
  return vendors.flatMap((vendor) =>
    vendor.storefronts.map((storefront) => ({
      ...storefront,
      label: `${storefront.displayName || storefront.slug} — ${vendor.businessName}`,
    })),
  );
}
