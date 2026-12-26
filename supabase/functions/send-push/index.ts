// WARDEN send-push: delivers phone/desktop alerts.
// Called only by the database (supabase/migrations/004), which signs each
// call with push_keys.hook_secret. Deploy with "Verify JWT" turned OFF.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const SITE = "https://ljensen034.github.io/warden/";

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("POST only", { status: 405 });
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  const { data: keys, error: keyErr } = await sb.from("push_keys").select("*").eq("id", 1).single();
  if (keyErr || !keys) return new Response("not set up", { status: 503 });
  if (req.headers.get("x-warden-hook") !== keys.hook_secret) return new Response("forbidden", { status: 403 });
  if (!keys.public_key || !keys.private_key) return new Response("no keys", { status: 503 });

  const { agency_id, topic, title, body } = await req.json();
  webpush.setVapidDetails(SITE, keys.public_key, keys.private_key);

  let query = sb.from("push_subscriptions").select("*").contains("topics", [topic]);
  if (agency_id != null && agency_id !== "") query = query.eq("agency_id", String(agency_id));
  const { data: subs, error } = await query;
  if (error) return new Response(error.message, { status: 500 });

  const payload = JSON.stringify({ title, body, tag: `${topic}-${Date.now()}`, url: SITE });
  let sent = 0, removed = 0;
  await Promise.all((subs ?? []).map(async (s) => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 3600 });
      sent++;
    } catch (e) {
      // 404/410: the phone or browser dropped this subscription, so forget it.
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) { await sb.from("push_subscriptions").delete().eq("endpoint", s.endpoint); removed++; }
      else console.error("push failed", code, (e as Error).message);
    }
  }));
  return Response.json({ sent, removed });
});
