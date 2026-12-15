# Harmony POS

A point-of-sale app for one shop. This first step has three screens:

1. **Sign in** with your email and password. The very first time, you'll see **Create your store**.
2. **Who's working?** Staff tap their name and type their PIN. After 5 wrong PINs, that person is locked for 5 minutes.
3. **Staff**: a manager or owner PIN opens it. Here you add staff, change their names, roles and PINs, or turn them off.
   If you signed in with the **owner** account, you can also give another login access to the store.

The app only ever uses your Supabase **publishable** key. It refuses to start if you give it a secret key.
Staff are read with only these columns: `id, store_id, display_name, role, active`. PIN codes never leave Supabase.

---

## One-time setup on your Mac

1. Install **Node.js** (the LTS version) from https://nodejs.org. Use the macOS installer.
2. Open **Terminal** (press ⌘ Space, type "Terminal", press Return).
3. Go into the project folder, for example:
   ```bash
   cd ~/harmony-pos
   ```
4. Download the app's building blocks (this takes a minute):
   ```bash
   npm install
   ```
5. Make your key file:
   ```bash
   cp .env.example .env
   ```
   Open `.env` in TextEdit (`open -e .env`). After the `=` sign, paste your **publishable** key, which starts with `sb_publishable_`, then save.
   Git ignores `.env`, so the key is never committed.

## Create your login (once)

In the Supabase dashboard, go to **Authentication → Users → Add user → Create new user**. Enter your email and a password,
and tick **Auto Confirm User**. This is the login you'll use in the app.

## Test it in your web browser (quickest)

```bash
npm run dev
```
Open the address it prints (usually http://localhost:5173) in Safari or Chrome. To stop it, press Control C in Terminal.

**Things to try**
- Sign in with a wrong password: you should see "Email or password is not right."
- Sign in properly, then name your store. You become its owner.
- Click **Add your first staff member**. Add yourself as Owner with a PIN, plus a Cashier.
- Click **Back to the PIN screen**, tap the cashier, and enter their PIN. You'll see their name and role, with no "Manage staff" button.
- Enter a wrong PIN 5 times. You'll see the "locked … wait 5 minutes" message.
- Tap your own name and enter your PIN, then **Manage staff**. Edit someone and leave the PIN empty: their old PIN still works.
- Add an account by email: first create that login in Supabase (same as above), then add it here as Till or Manager.

## Run it as a Mac app (Apple Silicon Macs: M1 or newer)

You need **Xcode** from the Mac App Store, which is free.

```bash
npm run mac
```
This builds the app and opens it in Xcode. In Xcode:
1. Click **App** in the left sidebar. Under **Signing & Capabilities**, pick your Apple ID as the **Team**.
   If none is listed, add your Apple ID in Xcode → Settings → Accounts.
2. At the top of the window, choose the run destination **My Mac (Designed for iPad)**.
3. Press the ▶︎ button. Harmony POS opens as a window on your Mac.

Each time the app changes, run `npm run mac` again.

## For developers

- `npm test`: unit tests (key guard, PIN rules, staff columns)
- `src/api.ts` is the only file that talks to Supabase
- Design and plan: `docs/superpowers/`
