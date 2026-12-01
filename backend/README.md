# NightPulse SePay payment verification

The Flutter app creates a VietQR payment for the selected deposit and polls
this Node.js service. The service checks incoming SePay transactions for the
order reference and expected amount. Keep `SEPAY_API_TOKEN` on the server;
never put it in Flutter source, `--dart-define`, or an APK.

The configured receiving account is MB, `0905278153`, beneficiary
`NGO TUAN KIET`.

## Run locally

1. Use Node.js 20 or newer.
2. Copy `.env.example` to `.env` only if you do not already have a local
   `.env`; keep the token private and set `SEPAY_API_TOKEN` to a newly rotated
   SePay API token.
3. Start the server from `backend`:

   ```powershell
   node --env-file=.env server.js
   ```

4. Run Flutter on the connected phone, from the project root:

   ```powershell
   $adb = "$env:LOCALAPPDATA\Android\sdk\platform-tools\adb.exe"
   & $adb reverse tcp:8787 tcp:8787
   flutter run -d N1AIGF003749JPV --dart-define=PAYMENT_API_BASE_URL=http://127.0.0.1:8787
   ```

## Deploy on Render

1. Push the updated project and deploy the Blueprint from `render.yaml`.
2. In Render **Environment**, set `SEPAY_API_TOKEN` to a new SePay API token.
   The account number is configured as `0905278153`. Keep the token out of
   source control and the Flutter build.
3. Confirm the MB account is linked and transaction history is available to
   the SePay API. Redeploy after changing environment variables.
4. Check `https://YOUR-SERVICE.onrender.com/health`, then run Flutter on the
   phone with the public HTTPS backend:

   ```powershell
   flutter run -d N1AIGF003749JPV "--dart-define=PAYMENT_API_BASE_URL=https://YOUR-SERVICE.onrender.com"
   ```

The app's order reference is shown as the transfer content. The backend returns
only `{ "paid": true|false }`; it does not expose transaction details or the
SePay token. It reads the latest 15 transactions for the configured account
and requires a matching reference and incoming amount at least equal to the
deposit. It supports `/api/payments/status` for current apps and `/api/payments/verify`
for older app builds. If it returns `paid: false`, verify the account connection,
API permissions, transfer content, and amount in SePay.

The free Render plan may sleep while idle, so the first verification after
inactivity can take longer. Customer tickets continue to be stored in Hive;
new, verified bookings are also synchronized to Supabase when the staff-billing
configuration below has been completed.

The app currently defaults `DEMO_PRICE_DISCOUNT_PERCENT` to `95`; set it to `0`
in both Render and the Flutter `--dart-define`, then rebuild, before accepting
real payments. The backend applies that same configured demo discount to staff
menu prices. Run backend tests with `node --test` from `backend`.

## Staff orders and customer bills

The shared bill API requires the Supabase schema and server-only credentials:

1. In Supabase SQL Editor, run
   `supabase/migrations/20261201000000_staff_billing.sql` from the repository.
2. Create the first manager in Supabase **Authentication → Users**. Then add
   the manager profile in SQL Editor, replacing the email and display name:

   ```sql
   insert into public.staff_profiles (user_id, full_name, role)
   select id, 'Manager Las Vegas 101', 'manager'
   from auth.users
   where email = 'manager@example.com'
   on conflict (user_id) do update
   set full_name = excluded.full_name, role = excluded.role, is_active = true;
   ```

3. In Render **Environment**, set `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and
   `SUPABASE_SERVICE_ROLE_KEY`. The service-role key must remain only on
   Render; never add it to Flutter, `--dart-define`, or an APK. Redeploy the
   service after setting them. Keep `DEMO_PRICE_DISCOUNT_PERCENT` aligned with
   the Flutter build; it currently defaults to `95`.
4. Sign in to the app's staff area with the manager account. The manager can
   add and edit menu items and create staff/manager accounts. Menu edits apply
   to future orders; items already recorded on a bill keep their original price.
   Staff can look up a booking by entering its `LV101...` reference or scanning
   the QR code on the customer's ticket, copy the reference from the ticket or
   bill, then record served items and cash settlement. Customers can open
   **Xem bill & thanh toán còn lại** on a newly created ticket; MB/SePay
   payments are verified by the backend. Table swaps and cancellations for
   new cloud-synced tickets are also synchronized.

Only bookings created after this schema and backend are configured are synced
to the shared bill. Existing Hive-only tickets are not migrated automatically.
If the deposit exceeds the final bill, the app displays the surplus for manual
settlement and does not issue an automatic refund. The customer's bill access
token is stored with that ticket in Hive, so protect access to the customer's
unlocked device.
