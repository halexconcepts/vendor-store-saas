import { createClient } from "@supabase/supabase-js";
import { bootstrapFirstSuperAdmin, hasServiceRoleConfiguration } from "../src/lib/platformAdmin.ts";

const supabaseUrl = process.env.SUPABASE_URL?.trim() || process.env.PUBLIC_SUPABASE_URL?.trim();
const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;
const targetUserId = process.env.ZUTA_FIRST_SUPER_ADMIN_USER_ID?.trim() || "";

if (!supabaseUrl || !hasServiceRoleConfiguration(serviceRoleKey) || !targetUserId) {
  console.error("Bootstrap stopped: provide SUPABASE_URL (or PUBLIC_SUPABASE_URL), SUPABASE_SERVICE_ROLE_KEY, and ZUTA_FIRST_SUPER_ADMIN_USER_ID through the trusted operator environment.");
  process.exitCode = 1;
} else {
  try {
    const parsedUrl = new URL(supabaseUrl);
    if (parsedUrl.protocol !== "https:" && parsedUrl.hostname !== "localhost" && parsedUrl.hostname !== "127.0.0.1") {
      throw new Error("Use HTTPS for the Supabase Auth endpoint.");
    }
    const supabase = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    await bootstrapFirstSuperAdmin(supabase, targetUserId);
    console.log("First Super Admin bootstrap completed. Ask the target user to sign in again to receive the trusted claim.");
  } catch (error) {
    const message = error instanceof Error ? error.message : "The bootstrap operation failed.";
    console.error(`Bootstrap stopped: ${message}`);
    process.exitCode = 1;
  }
}
