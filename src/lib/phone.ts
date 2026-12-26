
export function normalizeNigerianPhone(raw: string): string | null {
  const cleaned = raw.replace(/[\s\-().]/g, "");

  if (/^0[789][01]\d{8}$/.test(cleaned)) {
    return `+234${cleaned.slice(1)}`;
  }

  if (/^\+234[789][01]\d{8}$/.test(cleaned)) {
    return cleaned;
  }

  if (/^234[789][01]\d{8}$/.test(cleaned)) {
    return `+${cleaned}`;
  }

  return null;
}
