type AuthMetadata = Record<string, unknown> | null | undefined;

export type AuthUserLike = {
  app_metadata?: AuthMetadata;
  user_metadata?: AuthMetadata;
};

export function isTrustedSuperAdmin(user: AuthUserLike | null | undefined): boolean {
  return Boolean(
    user
    && user.app_metadata
    && typeof user.app_metadata === "object"
    && user.app_metadata.platform_role === "super_admin",
  );
}

export function canRevokePlatformRole(actorId: string, targetId: string, enabled: boolean): boolean {
  return Boolean(actorId && targetId && (enabled || actorId !== targetId));
}
