import { createServerClient, parseCookieHeader } from "@supabase/ssr";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { AstroCookies } from "astro";
import { getSupabaseEnv } from "./env";

type SupabaseServerClientOptions = {
  request: Request;
  cookies: AstroCookies;
  responseHeaders: Headers;
};

export function createSupabaseServerClient({
  request,
  cookies,
  responseHeaders,
}: SupabaseServerClientOptions): SupabaseClient {
  const { url, anonKey } = getSupabaseEnv();

  return createServerClient(url, anonKey, {
    cookies: {
      getAll() {
        return parseCookieHeader(request.headers.get("Cookie") ?? "").map(
          ({ name, value }) => ({
            name,
            value: value ?? "",
          }),
        );
      },
      setAll(cookiesToSet, headers) {
        cookiesToSet.forEach(({ name, value, options }) => {
          cookies.set(name, value, options);
        });

        Object.entries(headers).forEach(([key, value]) => {
          responseHeaders.set(key, value);
        });
      },
    },
  });
}
