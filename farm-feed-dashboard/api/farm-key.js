// GET /api/farm-key - the key to type into the installer on a new farm PC (dashboard password required).
import { json, dashboardAuthorized } from '../lib/http.js';

export async function GET(request) {
  if (!dashboardAuthorized(request)) return json({ error: 'wrong password' }, 401);
  return json({ farmKey: process.env.FARM_KEY || '' });
}
