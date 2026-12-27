# Boogawise

An offline-first expense-splitting app. Client **and** backend are written in
Godot 4.8 GDScript in one project. You sign in (Google, or email and password), pick a username,
create groups and add people by searching their username. The app works
offline and syncs when the connection returns.

It used to be called splitbooga. What was saved under that name carries over
by itself:
- on a PC, the data folder (`%APPDATA%\Godot\app_userdata\splitbooga` →
  `...\Boogawise`, moved the first time the new version starts);
- the database file (`splitbooga.db` → `boogawise.db`);
- sign-ins, so nobody has to sign in again;
- the backups folder (`OneDrive\splitbooga-backups` → `boogawise-backups`);
  old `splitbooga-*.sbk` backups are still restored and pruned;
- the web app's cached files;
- the firewall rule.

The Android app has a new package name (`com.boogawise.app`), so it installs
next to the old one. Remove the old one and sign in again: the data comes back
from the server.

## Features

- **Sign-in:** with Google, or with an email address and a password (needs the
  email setup below). Both can belong to the same account.
- **Profile:** a new account first picks a username (unique, 3-20 characters:
  letters, numbers, _ or .). You can change it later under Account.
- **Groups:** create a group, search people by username and add them. Everyone
  in a group is shown by their current username.
- **Inviting by email:** type a name and an address, in a group or while making
  one. The person is in the group
  right away, so you can split costs with them, and gets an email with a link to
  join. The link works once, for 14 days. They can make an account with Google
  or with a password, with that address or another one.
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
- **Who may change what:**
  - an expense, a payment or a repeating expense can be edited, deleted or
    restored only by whoever added it. Others see "Added by …", without the
    Edit and Delete buttons, and the server refuses the change anyway;
  - once that person has left the group, anyone in it may;
  - group settings (name, currency, simplify debts) stay open to everyone in
    the group;
  - anyone can comment.
- **Comments and activity:** comments on expenses, plus an activity feed per
  group that records every change and says what changed, e.g. "alice edited
  "Dinner out": amount from €90.00 to €120.00, date from Jan 5 to Jan 6" or
  "bob changed the default currency from EUR to USD". This covers expenses,
  payments, repeating expenses, comments, members and group settings.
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
- **Themes:** the same as the device (dark or light) by default; Account →
  Theme switches to dark, light, or a theme of your own. You can keep up to 5 themes,
  each with a name and a colour picked for each of the app's 21 colours, with a
  live preview. Themes are kept on the device. Switching recolours the screen
  you're on, without going back to the start.
  The built-in colours come from the mascot (her pink hoodie, teal skirt, dark hair).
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
- **Privacy policy, terms of use and security.txt** at
  `https://<your domain>/privacy.html`, `/terms.html` and
  `/.well-known/security.txt` (from `deploy/site/`, with DOMAIN and CONTACT_EMAIL from settings.env).

Screens are in `client/ui/screens/`: sign in, profile setup, groups (with the
People tab), person, new group, group, add/edit expense, expense details,
settle up, people, activity, group settings and account.

### Running it for real (`run host`)

- **Backups:** every day, encrypted with BACKUP_PASSWORD (created in
  settings.env on the first run: keep a copy in a password manager), to your
  OneDrive folder\boogawise-backups (or BACKUP_DIR). The newest 14 are kept.
  `run restore` (with host.bat closed) puts the newest back; the current data is
  kept next to it.
- **Notifications** need PUSH_KEY in settings.env, which `run host` creates
  with Node.js (or Git's openssl) the first time.
- `server.log` next to the database records sign-ins, errors reported by the
  apps, backups and push problems.
- `security.log` next to it is the one to read after "did somebody try to get
  in?": sign-ins, wrong passwords, refused requests and pages that don't exist
  (robots looking for `/wp-login.php`), each with the internet address it came
  from. The first 5 of a kind from one address are listed, the rest counted.
  Caddy hands the web part to the server (`tell_server` in the Caddyfile),
  also requests that reach this PC without going through Cloudflare. Those must
  name the domain: plain scans of the IP address fail at HTTPS and aren't seen.
- **Moving to a new domain** (this one moved from splitbooga.duckdns.org to
  boogawise.duckdns.org, then to boogawise.app): set DOMAIN to the new name and list the old one in
  OLD_DOMAINS. Then add `https://NEW-NAME/auth/google/callback` to the Google
  client's redirect URIs **first**, and start host.bat again (sign-in on every
  address goes through the new name's redirect URI).
  - A domain of your own (boogawise.app, on Cloudflare) needs one DNS record:
    `CNAME`, name `@`, target the DuckDNS name, proxy status **DNS only** (grey
    cloud). DuckDNS keeps following the home IP and the domain follows DuckDNS,
    so keep the DuckDNS name in OLD_DOMAINS.
  - Cloudflare's proxy (orange cloud) works too, and is safer. First set SSL/TLS
    to **Full (strict)**, then switch the record to Proxied and start host.bat
    again: it notices, and from then on only Cloudflare can reach that domain on
    this PC. Turn the proxy off again and host.bat needs another restart.
  - Old names go straight to this PC, around the proxy. When nobody uses them any
    more, OLD_DOMAINS_OFF=1 stops serving them (DuckDNS is still updated).
  - Both names keep working: Caddy serves both, DuckDNS keeps both pointed at
    this PC, and sign-in on the old one still returns to it.
  - A browser keeps a separate copy of the app's data for each address. On a
    new address, someone signs in once and their groups come back from the
    server.

### Hosting on a free cloud server (`run deploy`)

Any Ubuntu/Debian **x86_64** server works (the SQLite add-on has no ARM Linux
build). Oracle Cloud's Always Free VM is a good fit (1 GB RAM, public IP
included):

1. `run deploy` (no address): creates this PC's deploy key and prints its
   public half.
2. [cloud.oracle.com](https://cloud.oracle.com): sign up (a card is asked for
   verification). Compute > Instances > Create: image **Ubuntu 24.04**, shape
   **VM.Standard.E2.1.Micro** (Always Free), a public IPv4 address, and paste
   the deploy key under SSH keys. Copy the instance's public IP.
3. Networking > Virtual cloud networks > your VCN > its subnet > Default
   security list > Add ingress rules: source `0.0.0.0/0`, TCP, destination
   ports `80,443`.
4. Close host.bat, then `run deploy ubuntu@<public IP>`. It builds the app and
   server, uploads them, installs Caddy and a systemd service, opens the
   server's own firewall, moves your data over (first time only), and points
   the DuckDNS name at the server. Google sign-in keeps working (same domain).
5. Updates: `run deploy ubuntu@<public IP>` again. The data stays on the server
   (`/var/lib/boogawise`), backups in `/var/lib/boogawise-backups`.

After a deploy, settings.env has `HOSTED_ON=...` and `run host` refuses to
start, so the name isn't pointed back at this PC by accident. Oracle may stop
an Always Free VM it considers idle for a week; upgrading the account to Pay
As You Go (Always Free resources stay free; set a budget alert) is the usual
way to avoid that.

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
- **Email and password** (`PasswordAuth`, `PasswordKey`): the app turns the
  password into a key on the device (PBKDF2-HMAC-SHA256, 600,000 rounds), adds a
  one-time challenge from the server and seals both with the server's public key.
  An 8-digit code by email proves the address, for a new account and for a
  forgotten password alike.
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

## Email setup (invites and passwords)

Optional. Without it there are no email invites, and Google is the only sign-in.

1. Make an account at [resend.com](https://resend.com) and add a domain, such as
   `mail.YOUR-DOMAIN`, with the DNS records it shows.
2. Create an API key with **Sending access** for that domain only.
3. Put it in `settings.env` as `RESEND_API_KEY=` and restart `run host`. Set
   `EMAIL_FROM` too if the sender isn't `invites@mail.YOUR-DOMAIN`.

It needs a public https address (`DOMAIN`), because the emails link to it.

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
5. Close any running Boogawise server, then `run` (browser) or `run app`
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
Boogawise" link.

Without `run`, set `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` in the
server's environment. For hosting, also set `PUBLIC_URL=https://YOUR-DOMAIN`.

## Which server the app connects to

The app picks the first of these that applies:

1. **`--server-url=`** on the command line.
2. **Debug builds only:** the address typed into "Server" on the sign-in
   screen. Use it to point a test phone at a LAN machine
   (`ws://192.168.x.x:8080/ws`) or a tunnel.
3. **Web builds served over HTTPS:** the same site, `wss://<that host>/ws`.
4. **The `boogawise/server_url` project setting:**
   - `server_url` (`ws://127.0.0.1:8080`) when running from the editor;
   - `server_url.template` (`wss://YOUR-DOMAIN/ws`) in exported builds.

## Tests

```sh
godot --headless --path . --import                 # once after adding new scripts (class cache)
godot --headless --path . -s res://tests/run_tests.gd [-- --only=test_sync] [--part=1/4]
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
| Android | `build/android/boogawise.apk` | export templates, JDK 17, Android SDK (set both paths in Editor Settings → Export → Android) |
| Web | `build/web/` (installable web app: works offline after the first visit) | export templates |
| Linux Server | `build/server/` (binary, `.pck` and the SQLite `.so`) | export templates |
| Windows (test client) | `build/windows/` | export templates (for testing the exported app locally) |

From the command line:
`godot --headless --path . --export-debug "Android" build/android/boogawise.apk`.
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
  also fixes phones still on an older build: they reload once when opened).
  Not while a form is open, something is typed or a change is being sent:
  then the page waits until that's done (`AppUi.is_busy()`);
- the app asks for updates whenever it comes back to the foreground;
- first visits never reload.

Caddy sends `Cache-Control: no-cache`, so a new version never picks up stale
files from the browser's HTTP cache.

App builds leave out `server/`, `tests/`, `tools/` and the SQLite addon. The
server build leaves out `client/`. This was checked by inspecting the exported
packs, and an exported Windows client was started against a local server
without errors.

### When the app doesn't start

`run.ps1` adds a watchdog to the page: if the app stops drawing right after it
opens, it's opened again once by itself; after that (or if it can't start at
all) a panel offers **Open again** and **Repair**. Repair downloads every file of
the app again and keeps your data. It's also under Account → Problems, along with
installing: that opens the browser's install prompt, or says how to remove the
installed app and install it again (a web app can't do that to itself).
What the watchdog saw is in the server's log ("web page frozen/hung/alert/repair").

## Deploy (one domain)

Everything runs on one domain behind Caddy:

| Address | What it serves |
|---|---|
| `https://YOUR-DOMAIN/` | the web app |
| `wss://YOUR-DOMAIN/ws` | the app's WebSocket |
| `https://YOUR-DOMAIN/auth/google/callback` | Google's redirect |

1. Point the domain's DNS at a Linux VPS and install Caddy.
2. Copy `build/server/*` to `/opt/boogawise`. Install
   `deploy/boogawise.service` (systemd) and `/etc/boogawise.env` (Google
   client ID and secret, `PUBLIC_URL=https://YOUR-DOMAIN`).
3. Put your domain in `deploy/Caddyfile`, install it, and copy `build/web/*`
   to `/srv/boogawise/web`.
4. Set `server_url.template="wss://YOUR-DOMAIN/ws"` in `project.godot`, then
   export the apps.
5. Back up `/var/lib/boogawise/boogawise.db` with `sqlite3 ... ".backup"`
   (safe while running, WAL mode), plus the `blobs/` folder.

### Server limits

These are configurable in `ServerRoot.config`:

| Limit | Value |
|---|---|
| Connections | 5000 |
| Requests per connection | 30/s (burst 120) |
| Connections that never sign in | closed after 15 min |
| Pending Google sign-ins | 3 per connection, 5000 in total |
| Emails | 90 a day in total (Resend's free plan allows 100), of which 60 invites |
| Invites | 10 a day per account, 3 a day per address |
| Sign-in codes | 5 a day per address, 10 an hour per internet address; 5 tries, 10 minutes |
| Wrong passwords | 10 per 15 min and 60 a day per account, 40 per 15 min per internet address |
| Receipt photos | 200 MB per user, 20 unfinished uploads |
| Group size | 200 members |

Unfinished uploads are dropped after 24 h. Photos that no expense uses are
deleted after 7 days.

## Security

What protects people's data, and where it is tested (`tests/unit/test_security.gd`,
`tests/integration/test_security_server.gd`, `test_passwords.gd`, `test_invites.gd`):

- **Sign-in:** Google with PKCE, state and nonce. The browser that comes back
  from Google must also prove it belongs to the app that started the sign-in: by
  itself in the web app, otherwise with a 4-digit code the app shows. So a
  sign-in link sent to someone else can't get into their account. Tokens are
  stored hashed; signing out closes the session everywhere it is open.
- **Passwords:** the password never leaves the device, not even inside HTTPS.
  What is sent works once, on that connection, and only the server can open it,
  so whoever carries the traffic (Cloudflare, say) gets nothing to guess with.
  The key that opens it is only in memory and replaced daily. The database has a
  salted hash. Answers are the same whether or not an address has an account.
  Somebody guessing can't lock out a device the owner used before. A new password
  signs out every other device and is announced by email. Google joins a password
  account only if Google hosts that mailbox.
  - *What this can't stop:* somebody able to change the web app's files on their
    way (Cloudflare can, technically) or to read the person's mailbox. And like
    any proxy, Cloudflare sees the rest of the traffic: the groups, not the password.
- **Email invites:** nobody is added without saying yes, and the inviter isn't
  told whether an address has an account. The address isn't shown to the group.
  Group names that look like links or phone numbers are left out of the email.
  Everyone can say "don't email me again".
- **Access:** every read, change and photo is checked against the group's
  members. Email addresses and Google names never go to other people.
- **Input:** SQL is always parameterised, text in web pages is escaped, exported
  spreadsheets can't contain formulas, uploads must really be photos of a sane
  size, messages can't be nested absurdly deep, and log lines can't be forged.
- **Outgoing calls:** push messages only go to the known push services.
- **Limits** per account: connections, changes per hour, searches, uploads.
- **Browser:** HTTPS only (HSTS), a content security policy, no framing.
- **Noticing attacks:** `security.log` (see "Running it for real"). Internet
  addresses are kept there only, without email addresses, passwords or tokens.
- **Privacy:** photos lose their hidden details before upload, logs go after
  about a month, and deleting an account also clears the name from history.
- The email-only developer sign-in refuses to run on a public https address.

This follows common guidance (OWASP, RFC 9700 for sign-in, RFC 9116 for
security.txt). It is not an outside audit.

## Receipt photos

Photos are shrunk to a 1600 px longest side and saved as JPEG. They're stored
by their SHA-256 hash, and uploads are queued, persist across restarts and can
resume after interruptions. Only members of a group with an expense that uses
the photo can download it.

Which way up:
- Phone cameras often store a photo sideways, with a note (EXIF orientation)
  saying how to turn it. Godot ignores that note, so `Receipts.prepare` turns
  the pixels upright itself before saving.
- Tap a receipt to see it full screen: pinch, double-tap, the mouse wheel or −/+
  to zoom, drag to move, and the arrow button to turn it a quarter turn.
- Turning is saved as the receipt's `turns` (quarter turns clockwise); the
  photo itself isn't changed or uploaded again. On the edit screen, "Turn photo"
  turns it before you save. In the viewer, the turn is saved when you close it,
  if you added the expense. Anyone else turns it just to look.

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
  Sign in with Apple, if iOS is ever added (App Store rule for apps that offer
  Google sign-in).

## The font

[Inter](https://github.com/rsms/inter) (`client/fonts/`, SIL Open Font License,
see `OFL.txt`), with Godot's built-in font behind it. It has every currency sign
the app offers; browsers can't borrow missing ones from the device. Emoji and
scripts like Japanese, Arabic or Hindi still show as boxes in the web app.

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
settings.env(.example)  Google client, domain, email key for run / run host (settings.env stays private)
main.gd                 boot switch (server vs app)
shared/                 code used by both sides (no Nodes, no SQLite)
server/                 ServerRoot, SyncService, auth (Google, passwords), Mailer + Invites, DB, blobs, ws/http
client/                 ClientApp, Ledger, LocalStore+Journal, SyncEngine, Session,
                        BlobQueue + Receipts (photos), ImagePicker, ui/ (shell, UiKit, screens/)
tests/                  headless test runner, unit + end-to-end tests
tools/                  preflight.gd (pre-export checklist), serve_web.gd (local web server),
                        slim_avatar.js + make_icon.gd (mascot model and app icons, see below)
deploy/                 Caddyfile.windows (run host), Caddyfile + systemd unit (Linux VPS)
build/                  export output (ignored by Godot and git)
addons/godot-sqlite/    SQLite GDExtension (server only; desktop/Linux binaries)
```
