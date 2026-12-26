export type StorefrontRequestScope = {
  vendorId: string;
  storefrontId: string;
};

export function isCurrentStorefrontRequest(
  requestScope: StorefrontRequestScope,
  currentScope: StorefrontRequestScope,
  requestVersion: number,
  currentVersion: number,
): boolean {
  return requestVersion === currentVersion
    && requestScope.vendorId === currentScope.vendorId
    && requestScope.storefrontId === currentScope.storefrontId;
}
