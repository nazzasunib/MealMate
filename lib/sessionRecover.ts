import type { Session, SupabaseClient } from "@supabase/supabase-js";

/** Is there a saved login on this device (a refresh token)? */
export function hasStoredRefreshToken(): boolean {
  try {
    const raw = localStorage.getItem("mealmate-auth");
    const v = raw ? JSON.parse(raw) : null;
    return !!(v && (v.refresh_token || (v.currentSession && v.currentSession.refresh_token)));
  } catch {
    return false;
  }
}

/** A hiccup (no internet, server busy, request cut off) — NOT "this login is invalid".
 *  After a hiccup the saved login is still there and worth another try. */
export function isTransientAuthError(err: unknown): boolean {
  if (typeof navigator !== "undefined" && navigator.onLine === false) return true;
  if (!err) return false;
  const e = err as { name?: string; message?: string; status?: number };
  if (e.name === "AuthRetryableFetchError" || e.name === "TypeError") return true;
  if (typeof e.status === "number" && (e.status === 0 || e.status >= 500)) return true;
  return /Failed to fetch|NetworkError|Load failed|fetch failed|Network request failed|ERR_INTERNET|ERR_NETWORK|timeout|aborted/i.test(String(e.message || err));
}

/** Get the signed-in session. If the first try fails only because of a hiccup
 *  (phone just woke up, weak signal), wait and try again before giving up —
 *  so a slow network never looks like "you were logged out". */
export async function restoreSession(sb: SupabaseClient): Promise<{ session: Session | null; error: unknown }> {
  let error: unknown = null;
  for (let attempt = 0; attempt < 4; attempt++) {
    try {
      const res = await sb.auth.getSession();
      if (res.data.session) return { session: res.data.session, error: null };
      error = res.error;
    } catch (e) {
      error = e;
    }
    // no saved login left, or the server clearly said "this login is invalid": stop
    if (!hasStoredRefreshToken() || (error && !isTransientAuthError(error))) break;
    if (typeof navigator !== "undefined" && navigator.onLine === false) break; // offline mode handles this
    await new Promise((r) => setTimeout(r, 700 * (attempt + 1)));
  }
  return { session: null, error };
}
