type AuthMetadata = Record<string, unknown> | null | undefined;

export type AuthUserLike = {
  id?: string;
  app_metadata?: AuthMetadata;
  user_metadata?: AuthMetadata;
};

export const AUTH_USER_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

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

export function hasServiceRoleConfiguration(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0;
}

type BootstrapClient = {
  rpc: (name: string, args: Record<string, unknown>) => Promise<{ error: { message?: string } | null }>;
  auth: {
    admin: {
      getUserById: (userId: string) => Promise<{ data: { user: AuthUserLike | null }; error: { message?: string } | null }>;
      updateUserById: (userId: string, attributes: { app_metadata: Record<string, unknown> }) => Promise<{ data: { user: AuthUserLike | null }; error: { message?: string } | null }>;
    };
  };
};

export async function bootstrapFirstSuperAdmin(client: BootstrapClient, targetUserId: string): Promise<string> {
  if (!AUTH_USER_ID_RE.test(targetUserId)) throw new Error("The bootstrap target must be a valid Auth user ID.");

  const { error: reservationError } = await client.rpc("reserve_platform_admin_bootstrap", {
    p_target_user_id: targetUserId,
  });
  if (reservationError) throw new Error(reservationError.message || "The first-admin bootstrap reservation was rejected.");

  const { data: targetResult, error: targetError } = await client.auth.admin.getUserById(targetUserId);
  if (targetError || !targetResult.user) throw new Error("The bootstrap target Auth user was not found.");

  const appMetadata = { ...(targetResult.user.app_metadata ?? {}), platform_role: "super_admin" };
  const { data: updateResult, error: updateError } = await client.auth.admin.updateUserById(targetUserId, {
    app_metadata: appMetadata,
  });
  if (updateError || !updateResult.user || !isTrustedSuperAdmin(updateResult.user)) {
    throw new Error("Supabase Auth did not confirm the trusted platform role. Retry bootstrap for the same target.");
  }

  const { error: completionError } = await client.rpc("complete_platform_admin_bootstrap", {
    p_target_user_id: targetUserId,
  });
  if (completionError) throw new Error("The Auth role was set, but bootstrap completion needs a retry for the same target.");
  return targetUserId;
}
