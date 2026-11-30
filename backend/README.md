# NightPulse payment verifier

This Node.js service keeps the SePay API token on the server. Never add the
token to Flutter source, a `--dart-define`, or an APK. The token previously
pasted into chat should be revoked and replaced before configuring this service.

## Run locally

1. Use Node.js 20 or newer.
2. Copy `.env.example` to `.env`.
3. Set `SEPAY_API_TOKEN` in `.env` to a newly generated SePay API token.
4. Start the service with `node --env-file=.env server.js`.
5. Run `node --test` to execute the backend tests.

On Windows PowerShell, the local phone demo can be started in two terminals.
After replacing the token in `.env`, start the backend:

```powershell
if (!(Test-Path backend\.env)) {
  Copy-Item backend\.env.example backend\.env
}
Set-Location backend
node --env-file=.env server.js
```

In a second terminal at the project root, forward the backend port over USB and
run the debug app on the phone:

```powershell
$adb = "$env:LOCALAPPDATA\Android\sdk\platform-tools\adb.exe"
& $adb reverse tcp:8787 tcp:8787
flutter run -d N1AIGF003749JPV --dart-define=PAYMENT_API_BASE_URL=http://127.0.0.1:8787
```

Edit `backend\.env` locally with a newly generated token; never paste the token
into Flutter code or send it in chat. Cleartext HTTP is enabled only in the
Android debug manifest for this USB demo; release builds continue to use HTTPS.

For the payment demo, `ClubTable.demoDiscountPercent` is currently `90`, so a
400,000đ table minimum spend becomes 40,000đ and its 30% deposit becomes 12,000đ.
Set the value back to `0` after testing.

The service exposes `GET /api/payments/status?orderCode=...&amount=...`. It
returns only `{ "paid": true|false }` and never returns transaction data or the
SePay token. It reads incoming transactions from the configured SePay account,
matches the transfer reference and required amount, and caches the upstream
transaction list briefly to reduce API requests.

## Connect the Flutter app

Deploy this service behind HTTPS, configure `SEPAY_API_TOKEN` and
`SEPAY_ACCOUNT_NUMBER` as server environment variables, and set `CORS_ORIGINS`
to the web app origin (or `*` when only the non-cookie status endpoint is used).
Build or run Flutter with the deployed URL:

```powershell
flutter run --dart-define=PAYMENT_API_BASE_URL=https://your-backend.example
```

For production, also provide that define when building the APK. Do not use
`localhost` for a physical phone; it refers to the phone itself.

The existing booking store is local Hive data. This verifier confirms deposits
but does not synchronize bookings between different devices.

## Deploy on Render

1. Push the project to a Git provider and create a Render Blueprint from the
   repository; Render uses the root `render.yaml`.
2. When prompted, enter a newly rotated SePay token as the
   `SEPAY_API_TOKEN` secret. Do not put it in `render.yaml`.
3. After the service is healthy, copy its HTTPS URL and build Flutter with
   `--dart-define=PAYMENT_API_BASE_URL=https://your-service.onrender.com`.

The free Render plan may sleep while idle, so the first verification request
after inactivity can take longer than usual.
