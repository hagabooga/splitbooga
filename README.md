# splitbooga

An offline-first expense-splitting app. Client **and** backend are written in
Godot 4.8 GDScript in one project. You sign in with Google, pick a username,
create groups and add people by searching their username. The app works
offline and syncs when the connection returns.

## Features

- **Sign-in:** Google sign-in only, with no passwords.
- **Profile:** a new account first picks a username (unique, 3-20 characters:
  letters, numbers, _ or .). You can change it later under Account.
- **Groups:** create a group, search people by username and add them. Everyone
  in a group is shown by their current username.
- **Expenses:**
  - split equally, by exact amounts, by percentages or by shares;
  - one payer or several;
  - any currency, with balances kept per currency. Totals over several
    currencies are also shown converted to your default currency ("In total:
    about …"), using daily European Central Bank rates the server fetches;
  - date, category, notes and an optional receipt photo;
  - **repeating** (every week, month or year): the server adds each one when
    it's due. Its id comes from the rule and the date, so none is ever added twice.
    Tap one in the group to change its amount/split for the ones still to come,
    or stop it.
- **Balances:**
  - your overall position and your position in each group;
  - **People** tab: what's between you and each person across all your
    groups, with a settle-up button per group;
  - "who owes whom", or simplified payments when **Simplify debts** is on;
  - record payments ("settle up"), also when the money was paid in another
    currency (converted at the day's rate; the note keeps what was paid);
  - **Remind** someone who owes you: a notification and a line in the group's
    activity, with the amount worked out by the server (once a day).
- **Search and filter** a group's expenses and payments by text, person,
  category (or payments only) and month.
- **Export** a group as a spreadsheet (CSV, opens in Excel/Sheets/Numbers).
- **Comments and activity:** comments on expenses, plus an activity feed per
  group.
- **Notifications** (web app): when someone adds an expense, a payment or a
  comment, or adds you to a group. Turn them on under Account. On iPhone/iPad
  the site must be added to the Home Screen first (Apple's rule).
- **Deleting:** a group (its creator, after two confirmations; it's also
  deleted when the last person leaves) and your account (Account → Delete my
  account: personal data goes, the group expenses stay as "Deleted user").
- **Offline:** everything except signing in, searching people and turning on
  notifications works offline, with nothing to switch: the top bar shows
  "Offline · N changes not synced yet" and syncing resumes by itself when the
  connection is back. The web app opens without a connection after one
  visit (its service worker keeps the files). On iPhone,
  Safari clears a website's data after 7 days without a visit unless it's on
  the Home Screen.
- **Dark mode** by default; Account → Appearance switches to light or to the
  device's setting.
  The colours come from the mascot (her pink hoodie, teal skirt, dark hair).
- **Mascot:** a little 3D girl, in the bottom corner at first (`client/ui/mascot.gd`).
  Drag her anywhere below the top bar and pinch her bigger or smaller (the
  mouse wheel over her on a computer); each device remembers both. Tap her
  for one of 16 cute poses (cat paws, a blown kiss, a salute, a twirl...; tap
  too often and she gets dizzy), hold your finger on her for a head pat. She
  points at any button you press, cheers for a new expense, is happy about a
  payment and sad about a delete, says the app's messages, follows your
  finger (or the mouse) with her head, hops along with every character you
  type (staying above the keyboard), fidgets now and then and dozes off when nobody's around.
  She only renders while she moves. Account → Appearance turns her off.
- **Fast loading:** the 30 MB engine is served Brotli-compressed (6.5 MB),
  compressed once at build time; an app update doesn't re-download it.
- **Tests on GitHub:** `.github/workflows/tests.yml` runs the whole suite on
  every push and pull request.
- **Privacy page** at `https://<your domain>/privacy.html` (from
  `deploy/site/privacy.html`, with DOMAIN and CONTACT_EMAIL from settings.env).

Screens are in `client/ui/screens/`: sign in, profile setup, groups (with the
People tab), person, new group, group, add/edit expense, expense details,
settle up, people, activity, group settings and account.

### Running it for real (`run host`)

- **Backups:** every day, encrypted with BACKUP_PASSWORD (created in
  settings.env on the first run: keep a copy in a password manager), to your
  OneDrive folder\splitbooga-backups (or BACKUP_DIR). The newest 14 are kept.
  `run restore` (with host.bat closed) puts the newest back; the current data is
  kept next to it.
- **Notifications** need PUSH_KEY in settings.env, which `run host` creates
  with Node.js (or Git's openssl) the first time.
- `server.log` next to the database records sign-ins, errors reported by the
  apps, backups and push problems.

## Quick start (Windows)

Double-click **`run.bat`**. It builds the web app if needed, starts the
server, and opens the app in your browser. Sign in with **Developer sign-in**
and any email. Other modes, from a terminal in this folder:

| Command | What it does |
|---|---|
| `run` | Web app on this PC (and on phones on your Wi-Fi). This is the default. |
| `run app` | Two app windows (alice and bob) plus the server, to watch them sync. `run app 3` opens three. |
| `run server` | Only the development server. |
| `run test` | All tests. |
| `run check` | Pre-export checklist. |
| `run export` | Builds Web and the Linux server (and Android once its SDK is installed) into `build\`. |
| `run reset` | Deletes local development data (dev server database and app profiles). |
| `run google` | Sets up Google sign-in for testing on this PC: shows the steps and opens `settings.env`. |
| `run host` | Goes live from this PC: the real server with Google sign-in, plus Caddy HTTPS on your domain. It reads `settings.env` and downloads Caddy if needed. Forward router ports 80 and 443 to this PC. |

The script finds Godot from the editor's project settings. Set the `GODOT`
environment variable to the Godot `.exe` to override it. Development data
lives apart from hosted data (`user://dev_server` vs `user://server`).

## Architecture

```
 Android / Web app                                    Linux server
 ┌──────────────────────────────┐                ┌──────────────────────────────┐
 │ client/ui/app_ui.gd  (UI)    │                │ Caddy (TLS)                  │
 │ client/client_app.gd         │   WebSocket    │   wss  -> :8080  /auth -> :8081
 │  ├ Ledger      (actions)     │◄──────────────►│ Godot --headless             │
 │  ├ LocalStore  (offline data)│  JSON-RPC +    │  server/server_root.gd       │
 │  ├ SyncEngine  (push / pull) │  "changed"     │   ├ SyncService (merge, seq) │
 │  └ Session     (tokens)      │  events        │   ├ AuthService + GoogleAuth │
 └──────────────┬───────────────┘                │   ├ BlobStore (receipts)     │
                │                                │   └ ServerDB (SQLite)        │
                └──── shared/ (same code on both sides) ──┘
         schema · merge · hlc · uuid7 · split_calc · balances · simplify · money
```

- **One project, two roles.** `main.gd` starts the server when run with
  `-- --server` (or as a dedicated-server export). Otherwise it starts the app.
- **Offline replication.** Every change is an *op*: an entity id, field
  values and a hybrid-logical-clock stamp.
  - Ops are saved locally and shown right away.
  - Later they are pushed to the server. The server validates each op with the
    same `shared/` code, merges it last-writer-wins per field, and gives it a
    sequence number.
  - Clients pull "everything in my groups since seq N".
  - Balances are always computed from expenses, never stored, so concurrent
    offline edits can't corrupt totals.
  - An expense's money (amount, payers, split) is one atomic field, so it
    always adds up.
- **Local storage** is pure GDScript: a snapshot plus an append-only journal in
  `user://`. It works the same on Android, iOS and Web (IndexedDB).
  SQLite (godot-sqlite) is used **only on the server**.
- **Google sign-in** works without native plugins:
  1. The app asks the server to start a login and opens Google in the system
     browser.
  2. Google redirects to the server's `/auth/google/callback`.
  3. The server exchanges the code (with PKCE) and verifies the ID-token claims.
  4. The app polls for its session.
- **Membership is by username.** Searching (`users.search`) and picking or
  changing a username (`profile.set_username`) need a connection, because only
  the server knows which names are taken. Once you have found someone, adding
  them works offline too. The server keeps every member's name equal to
  their current username.

## Run it locally

Use the Godot 4.8 binary, for example
`C:\Users\hagab\OneDrive\Desktop\Godot_v4.8-rc1_win64.exe`.

```sh
# 1. Server (dev mode: --dev-auth adds an email-only sign-in for testing)
godot --headless --path . -- --server --dev-auth

# 2. App: run the project from the editor (F5), or two separate clients:
godot --path . -- --profile=alice
godot --path . -- --profile=bob
```

With `--dev-auth`, debug builds show a "Developer sign-in" form. Sign in as
two different emails, pick a username in each, create a group in one, and
add the other by searching their username. Then stop the server, make
changes in both windows, and start it again: both clients converge.

## Google sign-in setup

Run **`run google`**. It prints these steps and opens `settings.env` for you.

1. Go to [Google Cloud Console](https://console.cloud.google.com) and create a
   project.
2. Open **Google Auth Platform** (older name: APIs & Services → OAuth consent
   screen):
   - **Branding:** app name and support email.
   - **Audience:** External. While the app is in **Testing**, only the **test
     users** you add (up to 100 Google accounts) can sign in, so add yourself.
   - **Scopes:** the app only asks for `openid`, `email` and `profile`. These
     need no Google review.
3. Go to **Clients → Create client**. The application type must be **Web
   application**. Add these authorized redirect URIs:
   - `http://localhost:8081/auth/google/callback` for testing on this PC
   - `https://YOUR-DOMAIN/auth/google/callback` for hosting (add it later)
4. Paste the **Client ID** and **Client secret** into `settings.env`. It's
   private and git ignores it.
5. Close any running splitbooga server, then `run` (browser) or `run app`
   (windows). The **Sign in with Google** button is now enabled.

**On this PC only.** Google redirects the browser to
`http://localhost:8081`, which only works when the browser runs on the same PC
as the server. A phone would be sent to its own "localhost". For phones, use
`run host` on your public domain (or a tunnel).

How the flow works:
1. The app asks the server to start a sign-in and opens Google (a new tab on
   the web, or the same tab if pop-ups are blocked).
2. Google sends the browser back to the server, which verifies it.
3. The app picks up its session.

A sign-in in progress survives an app restart or a page reload for 10
minutes. When the app is a web page, the result page has a "Back to
splitbooga" link.

Without `run`, set `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` in the
server's environment. For hosting, also set `PUBLIC_URL=https://YOUR-DOMAIN`.

## Which server the app connects to

The app picks the first of these that applies:

1. **`--server-url=`** on the command line.
2. **Debug builds only:** the address typed into "Server" on the sign-in
   screen. Use it to point a test phone at a LAN machine
   (`ws://192.168.x.x:8080/ws`) or a tunnel.
3. **Web builds served over HTTPS:** the same site, `wss://<that host>/ws`.
4. **The `splitbooga/server_url` project setting:**
   - `server_url` (`ws://127.0.0.1:8080`) when running from the editor;
   - `server_url.template` (`wss://YOUR-DOMAIN/ws`) in exported builds.

## Tests

```sh
godot --headless --path . --import                 # once after adding new scripts (class cache)
godot --headless --path . -s res://tests/run_tests.gd [-- --only=test_sync]
```

- **Unit tests** cover the money and split math, HLC, merge convergence, the
  schema, and store persistence (including a torn journal write).
- **End-to-end tests** run a real server and real clients over WebSockets:
  - usernames (rules, taken names, renames reaching other devices and groups);
  - finding people by username, adding, removing and re-adding them;
  - offline edits on two devices converging;
  - duplicate pushes;
  - rejected ops rolling back on the client;
  - the Google flow (with a fake Google token endpoint);
  - receipt upload and download permissions;
  - a receipt photo attached offline, uploaded after reconnecting, and
    downloaded by another member;
  - the server's abuse limits.

## Exporting

First run the pre-export check. It prints OK or TODO for everything still
missing:

```sh
godot --headless --path . -s res://tools/preflight.gd
```

| Preset | Output | Needs |
|---|---|---|
| Android | `build/android/splitbooga.apk` | export templates, JDK 17, Android SDK (set both paths in Editor Settings → Export → Android) |
| Web | `build/web/` (installable web app: works offline after the first visit) | export templates |
| Linux Server | `build/server/` (binary, `.pck` and the SQLite `.so`) | export templates |
| Windows (test client) | `build/windows/` | export templates (for testing the exported app locally) |

From the command line:
`godot --headless --path . --export-debug "Android" build/android/splitbooga.apk`.
Targets are **Android and Web**. iOS is not set up: it needs a Mac with Xcode.

### Testing the web build on your PC

```sh
godot --headless --path . -- --server --dev-auth                       # the backend
godot --headless --path . --export-release "Web" build/web/index.html  # build
godot --headless --path . -s res://tools/serve_web.gd                  # serve on :8060
```

Open `http://localhost:8060`. A page served over plain http connects to
`ws://<same host>:8080/ws` by itself. Phones on your Wi-Fi can open
`http://<PC LAN IP>:8060`, as long as Windows Firewall allows ports 8060 and
8080. Real hosting uses Caddy and HTTPS on your domain.

The `build/` folder has a `.gdignore`, so Godot never imports its own output.

### Web app updates

The web app keeps itself in the browser's cache so it works offline. As
exported by Godot, a phone keeps showing the old version until the app is
fully closed. Build the web app with `run export` or `run host` (not the
editor's Export button alone): they patch `index.service.worker.js` so that:

- a new version takes over immediately and open pages reload into it (this
  also fixes phones still on an older build: they reload once when opened);
- the app asks for updates whenever it comes back to the foreground;
- first visits never reload.

Caddy sends `Cache-Control: no-cache`, so a new version never picks up stale
files from the browser's HTTP cache.

App builds leave out `server/`, `tests/`, `tools/` and the SQLite addon. The
server build leaves out `client/`. This was checked by inspecting the exported
packs, and an exported Windows client was started against a local server
without errors.

## Deploy (one domain)

Everything runs on one domain behind Caddy:

| Address | What it serves |
|---|---|
| `https://YOUR-DOMAIN/` | the web app |
| `wss://YOUR-DOMAIN/ws` | the app's WebSocket |
| `https://YOUR-DOMAIN/auth/google/callback` | Google's redirect |

1. Point the domain's DNS at a Linux VPS and install Caddy.
2. Copy `build/server/*` to `/opt/splitbooga`. Install
   `deploy/splitbooga.service` (systemd) and `/etc/splitbooga.env` (Google
   client ID and secret, `PUBLIC_URL=https://YOUR-DOMAIN`).
3. Put your domain in `deploy/Caddyfile`, install it, and copy `build/web/*`
   to `/srv/splitbooga/web`.
4. Set `server_url.template="wss://YOUR-DOMAIN/ws"` in `project.godot`, then
   export the apps.
5. Back up `/var/lib/splitbooga/splitbooga.db` with `sqlite3 ... ".backup"`
   (safe while running, WAL mode), plus the `blobs/` folder.

### Server limits

These are configurable in `ServerRoot.config`:

| Limit | Value |
|---|---|
| Connections | 5000 |
| Requests per connection | 30/s (burst 120) |
| Connections that never sign in | closed after 15 min |
| Pending Google sign-ins | 3 per connection, 5000 in total |
| Receipt photos | 200 MB per user, 20 unfinished uploads |
| Group size | 200 members |

Unfinished uploads are dropped after 24 h. Photos that no expense uses are
deleted after 7 days.

## Receipt photos

Photos are shrunk to a 1600 px longest side and saved as JPEG. They're stored
by their SHA-256 hash, and uploads are queued, persist across restarts and can
resume after interruptions. Only members of a group with an expense that uses
the photo can download it.

How you choose a photo depends on the platform:

| Platform | Picker |
|---|---|
| Web | the browser's file input (phones offer the camera there) |
| Android 10+ | the system file picker (`DisplayServer.file_dialog_show`) |
| Desktop | native dialog |
| iOS | Godot has no native picker, so attaching is hidden there. Viewing receipts works. |

## Not verified yet

- **On a real phone or browser:**
  - the Web build in a browser;
  - the Android build (needs JDK 17 and the Android SDK);
  - the on-screen keyboard handling;
  - the Android photo picker with `content://` files;
  - the Linux server binary (WSL isn't installed here).
- **Google sign-in on your public domain** (`run host`). It works locally with
  the real Google (checked 2026-11-29), but hosting needs its own redirect URI
  `https://YOUR-DOMAIN/auth/google/callback` added to the same client.
- **Required before store release:** account deletion (Play and App Store) and
  Sign in with Apple, if iOS is ever added (App Store rule, because Google is
  the only sign-in).

## The mascot model

`client/mascot/mascot.glb` is based on ["Chibi catgirl"](https://sketchfab.com/3d-models/chibi-catgirl-539a6c09c45048949ec5b70e51198c00)
by [DarienToad](https://sketchfab.com/DarienToad), licensed under
[CC BY 4.0](http://creativecommons.org/licenses/by/4.0/) (made smaller, rig
simplified; see `client/mascot/CREDITS.txt`; the app shows the credit under
Account → Appearance). It is a humanoid avatar, slimmed from a download and
loaded at runtime (its `.import` says "keep", so Godot ships the file as is).
`MascotRig` poses any humanoid rig: it finds which way the model faces and
its bone axes, and undoes an A-pose, so the poses in `Mascot._make_clips()`
(angles per humanoid bone) work on any of them. To use another model:

1. Download it (VRM, GLB or glTF) into `mascot_source/` (ignored by git and Godot).
2. Make the small version (textures to 1024 px, unused data dropped, bones
   and expressions found by name and listed):
   ```
   node tools/slim_avatar.js mascot_source/<file> client/mascot/mascot.glb [--unlit]
   ```
   `--info` only lists what it finds; `--map leftUpperArm=NodeName` fixes a
   bone it missed. Blender Rigify exports (most Sketchfab characters) work:
   only the DEF- bones are kept, re-attached into one humanoid hierarchy.
   Without blink shapes she blinks by squashing her eye bones.
3. Update `Mascot.CREDIT`, `Mascot.CREDIT_URL` and `client/mascot/CREDITS.txt`
   (CC BY needs the credit).
4. Remake the icons from her face: `godot --path . -s res://tools/make_icon.gd`.
5. `run test`: `tests/unit/test_mascot.gd` checks the bones, expressions and
   credit, and that the poses point the right way.

## Layout

```
run.bat, run.ps1        one script for running, testing, exporting and hosting
settings.env(.example)  Google client + domain for run / run host (settings.env stays private)
main.gd                 boot switch (server vs app)
shared/                 code used by both sides (no Nodes, no SQLite)
server/                 ServerRoot, SyncService, auth (Google), DB, blobs, ws/http
client/                 ClientApp, Ledger, LocalStore+Journal, SyncEngine, Session,
                        BlobQueue + Receipts (photos), ImagePicker, ui/ (shell, UiKit, screens/)
tests/                  headless test runner, unit + end-to-end tests
tools/                  preflight.gd (pre-export checklist), serve_web.gd (local web server),
                        slim_avatar.js + make_icon.gd (mascot model and app icons, see below)
deploy/                 Caddyfile.windows (run host), Caddyfile + systemd unit (Linux VPS)
build/                  export output (ignored by Godot and git)
addons/godot-sqlite/    SQLite GDExtension (server only; desktop/Linux binaries)
```
