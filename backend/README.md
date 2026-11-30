# NightPulse manual deposit approval

The app no longer confirms deposits automatically. A customer submits a
pending request; staff checks the Techcombank transaction and approves or
rejects it in the protected staff page. Never put the staff token in Flutter,
`--dart-define`, or an APK.

## Run locally

1. Use Node.js 20 or newer.
2. Copy `.env.example` to `.env` and set a private `MANUAL_APPROVAL_TOKEN`.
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

1. Push the project and create/update the Render Blueprint from `render.yaml`.
2. In the service's **Environment**, set `MANUAL_APPROVAL_TOKEN` to a new,
   random secret. Generate one locally with:

   ```powershell
   node -e "console.log(require('node:crypto').randomBytes(32).toString('hex'))"
   ```

   Paste it only into Render. Do not send it in chat or commit it.
3. Deploy the service and check `https://YOUR-SERVICE.onrender.com/health`.
4. Staff opens `https://YOUR-SERVICE.onrender.com/admin`, enters the token,
   and loads pending requests.
5. Run the app over USB with the public HTTPS backend:

   ```powershell
   flutter run -d N1AIGF003749JPV "--dart-define=PAYMENT_API_BASE_URL=https://YOUR-SERVICE.onrender.com"
   ```

The customer taps **Đã chuyển khoản • Gửi nhân viên**. Staff compares the
displayed order code and required amount with the incoming transaction in the
bank app, then approves it. The app creates the local ticket after it receives
the approval.

## Demo limitations

Pending requests and decisions are held in server memory. A Render restart,
redeploy, or sleep that restarts the process clears the queue. Keep the app
open while staff approves the request. This is a demo workflow, not durable
production payment infrastructure; production use needs persistent storage,
staff identity/access management, and booking synchronization.

The booking store remains local Hive and does not synchronize reservations
between devices. `ClubTable.demoDiscountPercent` is currently `90`; change it
back to `0` after testing.

Run backend tests with `node --test` from `backend`.
