export type SupabaseEnv = {
  url: string;
  anonKey: string;
};

export function getSupabaseEnv(): SupabaseEnv {
  const url = import.meta.env.PUBLIC_SUPABASE_URL?.trim();
  const anonKey = import.meta.env.PUBLIC_SUPABASE_ANON_KEY?.trim();

  if (!url) {
    throw new Error(
      "PUBLIC_SUPABASE_URL is missing. Add it to your .env file.",
    );
  }

  if (!anonKey) {
    throw new Error(
      "PUBLIC_SUPABASE_ANON_KEY is missing. Add it to your .env file.",
    );
  }

  try {
    const parsedUrl = new URL(url);

    if (parsedUrl.protocol !== "http:" && parsedUrl.protocol !== "https:") {
      throw new Error("Unsupported protocol");
    }
  } catch {
    throw new Error(
      "PUBLIC_SUPABASE_URL must be a valid http(s) URL.",
    );
  }

  return { url, anonKey };
}
