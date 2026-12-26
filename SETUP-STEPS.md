# Setup steps for the 20 improvements

Everything in the app works after merging. Some parts also need a one-time
change in Supabase. Until you do these steps, those parts stay hidden or
fall back to how they worked before, so nothing breaks in the meantime.

Do the steps in order. Each one takes a few minutes.

## 1. Turn on two Supabase extensions

Supabase → **Database** → **Extensions**. Search for each of these and switch it on:

- `pg_cron` (runs the reservation timer and the overdue check every few minutes)
- `pg_net` (lets the database send phone alerts)

## 2. Run the four database files

Supabase → **SQL Editor** → **New query**. For each file below, open it on
GitHub, copy all of it, paste it into the editor and press **Run**. Go in
number order. Each file is safe to run again if you're unsure whether it ran.

| File | What it turns on |
| --- | --- |
| `supabase/migrations/001_radio_tracking.sql` | Due-back time on radio sign-outs, next-service and warranty dates |
| `supabase/migrations/002_server_reservation_timer.sql` | Reservations start and expire even when nobody has WARDEN open |
| `supabase/migrations/003_viewer_access.sql` | "Continue as Viewer" works on every device; viewer accounts can't change anything |
| `supabase/migrations/004_push_and_calendar.sql` | Phone/desktop alerts and the calendar link |

When file 003 finishes, it shows a short list titled **tables without
row-level security**. Copy that list into the WARDEN project chat. Those
tables are open to anyone who has the app's public key, so they're worth a
look.

## 3. Add the two server functions

Supabase → **Edge Functions** → **Deploy a new function** → **Via Editor**.
Do this twice:

| Function name (type exactly) | Code to paste |
| --- | --- |
| `send-push` | `supabase/functions/send-push/index.ts` |
| `calendar` | `supabase/functions/calendar/index.ts` |

For both: after deploying, open the function's **Details** (or settings)
and turn **off** "Enforce JWT verification" (it might be called "Verify
JWT"). The database signs its calls to `send-push` with its own secret, and
calendar apps can't sign in, so the link itself acts as the key.

## 4. Check two-step sign-in is allowed

Supabase → **Authentication** → **Multi-Factor** (sometimes under
**Sign In / Providers**). Make sure **TOTP (authenticator app)** is enabled.
It usually is by default.

## 5. In WARDEN, as an admin

1. **Admin → System → View-Only Access**: type the viewer account's email and
   password again and press **Save Viewer Config**. It should say "Saved for
   every device". The viewer account's role in Supabase must be `viewer`.
2. **Admin → System → Phone & Desktop Alerts**: press **Set up alert keys**
   (once).
3. **Admin → System → Two-Step Sign-In**: press **Set up two-step sign-in**
   and scan the code with an authenticator app on your phone.

## 6. Turn new features on for TEST AGENCY first

New features start switched **off** for every agency. Once the release
switches are merged (pull request #4), go to **Super Admin → Releases** and
switch features on for TEST AGENCY, try them, then switch them on for
LACoFD and others.

| Switch | What it shows |
| --- | --- |
| Radio due-back dates and overdue alerts | Due Back on sign-out, Overdue badge/filter/alerts |
| Radio service and warranty dates | Next Service and Warranty fields, Service Due badge |
| Phone and desktop alerts | Alerts section in Notification Settings and Admin |
| Reservations calendar feed | "Add to Calendar" on the Schedule page |
| Radio QR labels and scanning | QR Label, Print QR Labels, and Scan in Radio Inventory |
| ICS 217A worksheet | ICS 217A in Reports |
| Two-step sign-in | The setup card in Admin → System (anyone who already set it up is always asked for a code) |
| Automatic day/night theme | "Auto" in the theme menu |

## 7. Check GitHub publishes main

GitHub → the warden repository → **Settings** → **Pages**. It should say
**Deploy from a branch**, branch **main**, folder **/ (root)**. Then every
merged pull request goes live on its own within a minute or two, and you
won't need to upload index.html by hand.

After each pull request, the **Checks** tab on GitHub shows whether the
page-load check passed (a green tick).
