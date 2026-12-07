// Profiles (M1: one public profile). Anon has column-level grants only, so the
// columns are always named; M4 appends the verification columns to the list.
import { rest } from './http.js';

export const PROFILE_COLUMNS = 'id,display_name,role,avatar_color,bio,skills,location,private_profile,experience,created_at';

/** getProfile(id) -> Profile | null (signed out, a private or missing profile gives null). */
export async function getProfile(id, { signal } = {}) {
  const { data } = await rest('GET', 'profiles', { query: { select: PROFILE_COLUMNS, id: `eq.${id}` }, signal });
  return Array.isArray(data) && data[0] ? data[0] : null;
}
