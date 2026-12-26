// WARDEN calendar: a read-only iCalendar (.ics) feed of reservations,
// for subscribing in Outlook, Google Calendar or Apple Calendar.
// URL: .../functions/v1/calendar?token=<secret from Schedule → Subscribe>
// Deploy with "Verify JWT" turned OFF (calendar apps can't sign in; the token is the key).
import { createClient } from "npm:@supabase/supabase-js@2";

const esc = (s: unknown) => String(s ?? "").replace(/\\/g, "\\\\").replace(/;/g, "\\;").replace(/,/g, "\\,").replace(/\r?\n/g, "\\n");
const stamp = (d: string | Date) => new Date(d).toISOString().replace(/[-:]/g, "").replace(/\.\d{3}/, "");
// iCalendar lines longer than 75 bytes must be folded.
const fold = (line: string) => line.length <= 74 ? line : line.match(/.{1,73}/g)!.join("\r\n ");

Deno.serve(async (req) => {
  const token = new URL(req.url).searchParams.get("token") ?? "";
  if (!/^[0-9a-f]{20,}$/.test(token)) return new Response("missing or bad token", { status: 400 });
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  const { data: feed } = await sb.from("calendar_feeds").select("agency_id").eq("token", token).maybeSingle();
  if (!feed) return new Response("unknown token", { status: 404 });

  const from = new Date(Date.now() - 30 * 86400e3).toISOString();
  const to = new Date(Date.now() + 365 * 86400e3).toISOString();
  let q = sb.from("reservations").select("*").gte("end_time", from).lte("start", to).order("start");
  if (feed.agency_id) q = q.eq("agency_id", feed.agency_id);
  const { data: rows, error } = await q;
  if (error) return new Response(error.message, { status: 500 });

  const now = stamp(new Date());
  const lines = [
    "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//WARDEN//Reservations//EN", "CALSCALE:GREGORIAN",
    "METHOD:PUBLISH", "X-WR-CALNAME:WARDEN Reservations", "X-PUBLISHED-TTL:PT15M", "REFRESH-INTERVAL;VALUE=DURATION:PT15M",
  ];
  for (const r of rows ?? []) {
    const desc = [
      r.channel_designator && `Channels: ${r.channel_designator}`,
      r.requestor && `Requestor: ${r.requestor}`, r.agency && `Agency: ${r.agency}`,
      r.coml && `COML: ${r.coml}`, r.priority && `Priority: ${r.priority}`, r.notes,
    ].filter(Boolean).join("\n");
    lines.push("BEGIN:VEVENT", `UID:warden-res-${r.id}@warden`, `DTSTAMP:${now}`,
      `DTSTART:${stamp(r.start)}`, `DTEND:${stamp(r.end_time)}`,
      fold(`SUMMARY:${esc(r.title || "Reservation")}`), fold(`DESCRIPTION:${esc(desc)}`));
    const where = [r.street, r.city].filter(Boolean).join(", ");
    if (where) lines.push(fold(`LOCATION:${esc(where)}`));
    lines.push("END:VEVENT");
  }
  lines.push("END:VCALENDAR");
  return new Response(lines.join("\r\n") + "\r\n", {
    headers: { "Content-Type": "text/calendar; charset=utf-8", "Cache-Control": "max-age=300" },
  });
});
