<#
splitbooga: one script for everything (Windows). Use run.bat, or:
  powershell -ExecutionPolicy Bypass -File run.ps1 <mode>

  run              Web app on this PC: server + web build + opens your browser   (default)
  run app [N]      N app windows (default 2: alice + bob) + server, to try syncing
  run server       Just the development server
  run test         Run all tests
  run export       Build Web + Linux server (+ Android when its SDK is set up) into build\
  run check        Pre-export checklist
  run reset        Delete local development data (server + app profiles)
  run google       Set up Google sign-in for testing on this PC (settings.env)
  run host         Go live: real server (Google sign-in) + Caddy HTTPS, settings in settings.env
  run restore [F]  Put back a backup (newest, or file F); close host.bat first

Dev modes always offer the developer sign-in (any email); Google too once set up. Ctrl+C stops.
#>
param(
	[string]$Mode = "web",
	[string]$Arg = "",
	[switch]$NoBrowser,      # web: don't open the browser
	[int]$StopAfter = 0      # stop after N seconds (scripting/testing)
)

$Root = $PSScriptRoot
Set-Location $Root
$UserData = Join-Path $env:APPDATA "Godot\app_userdata\splitbooga"
$script:Procs = @()


function Find-Godot {
	if ($env:GODOT -and (Test-Path $env:GODOT)) { return $env:GODOT }
	$meta = Join-Path $Root ".godot\editor\project_metadata.cfg"
	if (Test-Path $meta) {
		$m = Select-String -Path $meta -Pattern '^executable_path="(.+)"' | Select-Object -First 1
		if ($m) {
			$p = $m.Matches[0].Groups[1].Value
			if (Test-Path $p) { return $p }
		}
	}
	$cmd = Get-Command "godot*" -ErrorAction SilentlyContinue | Where-Object { $_.Source -like "*.exe" } | Select-Object -First 1
	if ($cmd) { return $cmd.Source }
	Write-Host "Godot not found. Set it once, e.g.:  setx GODOT C:\path\to\Godot_v4.8-stable_win64.exe" -ForegroundColor Red
	exit 1
}

$Godot = Find-Godot


function Say([string]$text, [string]$color = "Cyan") {
	Write-Host $text -ForegroundColor $color
}


function Quote-Args([string[]]$a) {
	return ($a | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
}


## Runs Godot and waits; output goes to the console. Returns the exit code.
function Invoke-Godot([string[]]$GodotArgs, [switch]$Quiet) {
	if ($Quiet) {
		$log = Join-Path $env:TEMP "splitbooga_godot.log"
		$p = Start-Process -FilePath $Godot -ArgumentList (Quote-Args $GodotArgs) -NoNewWindow -Wait -PassThru `
			-RedirectStandardOutput $log -RedirectStandardError "$log.err"
		if ($p.ExitCode -ne 0) { Get-Content $log, "$log.err" -ErrorAction SilentlyContinue | Select-Object -Last 25 }
		return $p.ExitCode
	}
	$p = Start-Process -FilePath $Godot -ArgumentList (Quote-Args $GodotArgs) -NoNewWindow -Wait -PassThru
	return $p.ExitCode
}


## Starts Godot in the background (stopped automatically when this script ends).
function Start-Godot([string[]]$GodotArgs) {
	$p = Start-Process -FilePath $Godot -ArgumentList (Quote-Args $GodotArgs) -NoNewWindow -PassThru
	$script:Procs += $p
	return $p
}


function Stop-All {
	foreach ($p in $script:Procs) {
		if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
	}
}


function Test-PortBusy([int]$port) {
	return [bool](Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)
}


function Wait-Http([string]$url, [int]$seconds = 20) {
	$deadline = (Get-Date).AddSeconds($seconds)
	while ((Get-Date) -lt $deadline) {
		try { Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 2 | Out-Null; return $true } catch { Start-Sleep -Milliseconds 300 }
	}
	return $false
}


function Get-LanIp {
	$ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
		Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" -and $_.PrefixOrigin -ne "WellKnown" } |
		Sort-Object InterfaceMetric | Select-Object -First 1
	if ($ip) { return $ip.IPAddress }
	return ""
}


## Exports the Web build when it's missing or older than the app's sources.
## Godot's service worker keeps serving the old version of the web app until
## every tab (or the installed app) is fully closed, which phones rarely do.
## Patched so a new version takes over at once: it skips waiting, takes over
## open pages and reloads the ones showing an older version (only when an
## older version was cached, so a first visit doesn't reload).
function Patch-ServiceWorker {
	Add-PageReporter
	Add-SitePages
	$file = Join-Path $Root "build\web\index.service.worker.js"
	if (-not (Test-Path $file)) { return }
	$js = [IO.File]::ReadAllText($file)
	if ($js.Contains("splitbooga: updates apply at once")) { return }
	$install = "event.waitUntil(caches.open(CACHE_NAME).then((cache) => cache.addAll(CACHED_FILES)));"
	$cleanup = "return Promise.all(keys.filter((key) => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME).map((key) => caches.delete(key)));"
	if (-not $js.Contains($install) -or -not $js.Contains($cleanup)) {
		Say "Couldn't patch the web app's service worker (Godot changed it): phones may keep an old version until the app is fully closed." Yellow
		return
	}
	$js = $js.Replace($install, "event.waitUntil(caches.open(CACHE_NAME).then((cache) => cache.addAll(CACHED_FILES)).then(() => self.skipWaiting()));")
	$js = $js.Replace($cleanup, "const old = keys.filter((key) => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME); return Promise.all(old.map((key) => caches.delete(key))).then(() => self.clients.claim()).then(() => (old.length > 0 ? self.clients.matchAll({ type: 'window' }) : [])).then((all) => Promise.all(all.map((c) => c.navigate(c.url).catch(() => null))));")
	$js = "// splitbooga: updates apply at once (patched by run.ps1)`n" + $js
	# Notifications: a push arrives empty; fetch what's waiting from the server
	# (the subscription's secret proves which device this is) and show it,
	# unless the app is on screen right now (it shows changes itself).
	$js += "`n" + @'
// splitbooga: notifications (added by run.ps1)
self.addEventListener('push', (event) => {
	event.waitUntil((async () => {
		let items = [];
		try {
			const sub = await self.registration.pushManager.getSubscription();
			if (sub) {
				const s = sub.toJSON();
				const r = await fetch('/auth/push/pending?endpoint=' + encodeURIComponent(s.endpoint) + '&auth=' + encodeURIComponent(s.keys.auth), { cache: 'no-store' });
				if (r.ok) { items = await r.json(); }
			}
		} catch (e) {}
		const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
		if (windows.some((w) => w.focused || w.visibilityState === 'visible')) { return; }
		if (items.length === 0) { items = [{ title: 'splitbooga', body: 'There are changes in your groups.', tag: 'splitbooga' }]; }
		for (const it of items.slice(-4)) {
			await self.registration.showNotification(it.title, { body: it.body, tag: it.tag + ':' + it.body.length + ':' + Date.now(), icon: 'index.144x144.png', badge: 'index.144x144.png', data: { url: './' } });
		}
	})());
});
self.addEventListener('notificationclick', (event) => {
	event.notification.close();
	event.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((windows) => {
		for (const w of windows) { if ('focus' in w) { return w.focus(); } }
		return self.clients.openWindow('./');
	}));
});
'@
	[IO.File]::WriteAllText($file, $js, (New-Object Text.UTF8Encoding($false)))
}


## Pages next to the app: the privacy policy (Google sign-in and the app
## stores require one), filled in with DOMAIN and CONTACT_EMAIL from settings.env.
function Add-SitePages {
	$src = Join-Path $Root "deploy\site\privacy.html"
	$web = Join-Path $Root "build\web"
	if (-not (Test-Path $src) -or -not (Test-Path $web)) { return }
	$cfg = Read-Settings
	$domain = if (Test-Filled $cfg["DOMAIN"]) { $cfg["DOMAIN"] } else { "localhost" }
	$contact = $cfg["CONTACT_EMAIL"]
	if (-not (Test-Filled $contact)) {
		Say "settings.env: set CONTACT_EMAIL, the address shown on the privacy page (Google requires a contact)." Yellow
		$contact = "(contact address not set yet)"
	}
	$updated = (Get-Item $src).LastWriteTime.ToString("d MMMM yyyy", [Globalization.CultureInfo]::InvariantCulture)
	$html = [IO.File]::ReadAllText($src).Replace("{{DOMAIN}}", [Net.WebUtility]::HtmlEncode($domain)).Replace("{{CONTACT_EMAIL}}", [Net.WebUtility]::HtmlEncode($contact)).Replace("{{UPDATED}}", $updated)
	[IO.File]::WriteAllText((Join-Path $web "privacy.html"), $html, (New-Object Text.UTF8Encoding($false)))
}


## Phones have no browser console anyone can read: index.html gets a small
## script that sends the page's errors (engine crashes included) to the
## server's log, and reports when the app stops running while on screen
## (the app sets window.__sbTick every second and window.__sbStep per step).
function Add-PageReporter {
	$file = Join-Path $Root "build\web\index.html"
	if (-not (Test-Path $file)) { return }
	$html = [IO.File]::ReadAllText($file)
	if ($html.Contains("splitbooga: page reporter")) { return }
	$script = @'
<script>
// splitbooga: page reporter (added by run.ps1)
(function () {
	var sent = 0;
	function report(kind, text) {
		if (sent >= 40) { return; }
		sent += 1;
		try { fetch('/auth/report?k=' + encodeURIComponent(kind) + '&m=' + encodeURIComponent(String(text).slice(0, 1500)), { cache: 'no-store' }); } catch (e) {}
	}
	window.addEventListener('error', function (e) { report('error', (e.message || e) + ' @ ' + (e.filename || '') + ':' + (e.lineno || '')); });
	window.addEventListener('unhandledrejection', function (e) { var r = e.reason; report('rejection', r && (r.stack || r.message) || r); });
	var consoleError = console.error;
	var seen = {};
	var afterWarning = false;
	console.error = function () {
		try {
			// Errors only, each once. An "at:" line belongs to the line before
			// it, so it's skipped after a warning.
			var text = Array.prototype.join.call(arguments, ' ');
			if (/^WARNING/.test(text)) {
				afterWarning = true;
			} else if (/^\s*at:/.test(text)) {
				if (!afterWarning && !seen[text]) { seen[text] = true; report('console', text); }
			} else {
				afterWarning = false;
				if (!seen[text]) { seen[text] = true; report('console', text); }
			}
		} catch (x) {}
		return consoleError.apply(console, arguments);
	};
	var frozen = false;
	setInterval(function () {
		if (document.visibilityState !== 'visible' || !window.__sbTick) { return; }
		var age = Date.now() - window.__sbTick;
		if (age > 6000 && !frozen) {
			frozen = true;
			report('frozen', 'the app stopped running ' + Math.round(age / 1000) + 's ago; last step: ' + (window.__sbStep || '?'));
		} else if (age < 3000 && frozen) {
			frozen = false;
			report('frozen', 'the app is running again');
		}
	}, 2000);
})();
</script>
'@
	# Notifications: what the app calls through JavaScriptBridge (results come
	# back through a callback as text: "on:<subscription JSON>", "off", "denied",
	# "unsupported", "needs_install" (iPhone: add to Home Screen first), "error:…").
	$script += "`n" + @'
<script>
// splitbooga: notification helpers (added by run.ps1)
window.__sbPush = (function () {
	function supported() { return 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window; }
	function iosBrowserTab() {
		var ios = /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
		var installed = window.matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
		return ios && !installed;
	}
	function key(b64) {
		var s = (b64 + '===='.slice(b64.length % 4)).replace(/-/g, '+').replace(/_/g, '/');
		var raw = atob(s), out = new Uint8Array(raw.length);
		for (var i = 0; i < raw.length; i++) { out[i] = raw.charCodeAt(i); }
		return out;
	}
	function current() {
		return navigator.serviceWorker.ready.then(function (reg) { return reg.pushManager.getSubscription(); });
	}
	return {
		state: function (cb) {
			if (iosBrowserTab()) { cb('needs_install'); return; }
			if (!supported()) { cb('unsupported'); return; }
			if (Notification.permission === 'denied') { cb('denied'); return; }
			current().then(function (s) { cb(s && Notification.permission === 'granted' ? 'on:' + JSON.stringify(s.toJSON()) : 'off'); })
				.catch(function (e) { cb('error:' + (e && e.message || e)); });
		},
		enable: function (vapidKey, cb) {
			if (iosBrowserTab()) { cb('needs_install'); return; }
			if (!supported()) { cb('unsupported'); return; }
			Notification.requestPermission().then(function (p) {
				if (p !== 'granted') { cb(p === 'denied' ? 'denied' : 'off'); return; }
				return navigator.serviceWorker.ready.then(function (reg) {
					return reg.pushManager.getSubscription().then(function (s) {
						return s || reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key(vapidKey) });
					});
				}).then(function (s) { cb('on:' + JSON.stringify(s.toJSON())); });
			}).catch(function (e) { cb('error:' + (e && e.message || e)); });
		},
		disable: function (cb) {
			if (!supported()) { cb('off:'); return; }
			current().then(function (s) {
				if (!s) { cb('off:'); return; }
				var endpoint = s.endpoint;
				return s.unsubscribe().then(function () { cb('off:' + endpoint); });
			}).catch(function (e) { cb('error:' + (e && e.message || e)); });
		}
	};
})();
</script>
'@
	$i = $html.IndexOf("<head>")
	if ($i -lt 0) { Say "Couldn't add the error reporter to index.html." Yellow; return }
	$html = $html.Insert($i + 6, "`n" + $script)
	# Phones: shrink the page when the keyboard opens, so the field being typed
	# in stays visible (Godot can't read the keyboard's height in a browser).
	$html = $html.Replace('initial-scale=1.0">', 'initial-scale=1.0, interactive-widget=resizes-content">')
	[IO.File]::WriteAllText($file, $html, (New-Object Text.UTF8Encoding($false)))
}


## Smaller, cheaper downloads: pre-compressed copies of the big files that
## Caddy serves as-is (`precompressed br gzip`): brotli with Node.js, else
## gzip. A file whose content didn't change keeps its old timestamp, so its
## ETag stays the same and browsers keep their cached copy: an app update
## doesn't make phones download the 30 MB engine again.
function Compress-WebBuild {
	$web = Join-Path $Root "build\web"
	$cacheFile = Join-Path $Root "build\web-compress.json"   # outside the served folder
	$cache = @{}
	if (Test-Path $cacheFile) {
		(Get-Content $cacheFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value }
	}
	$node = [bool](Get-Command node -ErrorAction SilentlyContinue)
	$seen = @{}
	foreach ($name in "index.wasm", "index.pck", "index.js", "index.html", "index.service.worker.js") {
		$file = Join-Path $web $name
		if (-not (Test-Path $file)) { continue }
		$hash = (Get-FileHash $file -Algorithm SHA256).Hash
		$prev = $cache[$name]
		if ($prev -and $prev.hash -eq $hash -and (Test-Path "$file.gz") -and (-not $node -or (Test-Path "$file.br"))) {
			# The engine (wasm + its loader) only changes with Godot itself. (Not the
			# .pck: its time is how "is the web build up to date?" is decided.)
			if ($name -eq "index.wasm" -or $name -eq "index.js") {
				(Get-Item $file).LastWriteTimeUtc = [DateTime]::FromFileTimeUtc([long]$prev.time)
			}
			$seen[$name] = $prev
			continue
		}
		if ($name -eq "index.wasm") { Say "Compressing the engine for faster downloads (once per Godot version, ~40 s)..." }
		Remove-Item "$file.gz", "$file.br" -ErrorAction SilentlyContinue
		if ($node) {
			& node (Join-Path $Root "tools\compress.js") $file
		} else {
			$in = [IO.File]::OpenRead($file)
			$out = [IO.File]::Create("$file.gz")
			$gz = New-Object IO.Compression.GZipStream($out, [IO.Compression.CompressionLevel]::Optimal)
			$in.CopyTo($gz)
			$gz.Dispose(); $out.Dispose(); $in.Dispose()
		}
		$seen[$name] = @{ hash = $hash; time = (Get-Item $file).LastWriteTimeUtc.ToFileTimeUtc() }
	}
	$seen | ConvertTo-Json | Set-Content $cacheFile -Encoding ascii
}


function Ensure-WebBuild([switch]$Force) {
	$pck = Join-Path $Root "build\web\index.pck"
	$sources = @("client", "shared", "main.gd", "main.tscn", "project.godot", "export_presets.cfg", "icon.svg") | ForEach-Object { Join-Path $Root $_ }
	$newest = Get-ChildItem -Path $sources -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
	if (-not $Force -and (Test-Path $pck) -and (Get-Item $pck).LastWriteTime -ge $newest.LastWriteTime) {
		Say "Web build is up to date."
		Patch-ServiceWorker  # (also covers a build exported from the editor)
		Compress-WebBuild
		return
	}
	Say "Building the web app (takes ~30 s)..."
	New-Item -ItemType Directory -Force (Join-Path $Root "build\web") | Out-Null
	if ((Invoke-Godot @("--headless", "--path", $Root, "--export-release", "Web", "build/web/index.html") -Quiet) -ne 0) {
		Say "Web export failed (see above)." Red
		exit 1
	}
	Patch-ServiceWorker
	Compress-WebBuild
}


## settings.env as a hashtable (empty if the file doesn't exist).
function Read-Settings {
	$cfg = @{}
	$file = Join-Path $Root "settings.env"
	if (Test-Path $file) {
		foreach ($line in Get-Content $file) {
			if ($line -match '^\s*([A-Z_]+)\s*=\s*(.*?)\s*$') { $cfg[$Matches[1]] = $Matches[2] }
		}
	}
	return $cfg
}


function Test-Filled([string]$v) {
	return [bool]$v -and $v -notlike "*xxxx*" -and $v -notlike "yourname*"
}


## The server's web push key (settings.env PUSH_KEY: a P-256 private key,
## PEM, base64). Created on first use with Node.js (or Git's openssl): Godot
## can sign with such a key but can't make one. "" = notifications off.
function Get-PushKey($cfg) {
	$key = $cfg["PUSH_KEY"]
	if (Test-Filled $key) { return $key }
	$pem = $null
	if (Get-Command node -ErrorAction SilentlyContinue) {
		$pem = (& node -e "const c=require('crypto');const k=c.generateKeyPairSync('ec',{namedCurve:'prime256v1'}).privateKey;process.stdout.write(k.export({type:'pkcs8',format:'pem'}))") -join "`n"
	} else {
		$openssl = @("C:\Program Files\Git\usr\bin\openssl.exe", "C:\Program Files\Git\mingw64\bin\openssl.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
		if ($openssl) { $pem = (& $openssl ecparam -name prime256v1 -genkey -noout) -join "`n" }
	}
	if (-not $pem -or -not $pem.Contains("PRIVATE KEY")) {
		Say "Notifications are off: install Node.js once (nodejs.org), then run host again to create their key." Yellow
		return ""
	}
	$b64 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($pem + "`n"))
	Add-Content -Path (Join-Path $Root "settings.env") -Value "`n# Notifications: this server's signing key. Keep it private, and keep it:`n# a new key switches everyone's notifications off until they turn them on again.`nPUSH_KEY=$b64" -Encoding ascii
	Say "Created the notification key in settings.env (PUSH_KEY)."
	return $b64
}


## Backup folder (settings.env BACKUP_DIR, else OneDrive\splitbooga-backups,
## else .\backups) and password (BACKUP_PASSWORD; created on first use).
function Get-BackupSettings($cfg) {
	$dir = $cfg["BACKUP_DIR"]
	if (-not (Test-Filled $dir)) {
		$dir = if ($env:OneDrive) { Join-Path $env:OneDrive "splitbooga-backups" } else { Join-Path $Root "backups" }
	}
	$password = $cfg["BACKUP_PASSWORD"]
	if (-not (Test-Filled $password)) {
		$bytes = New-Object byte[] 18
		[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
		$password = [Convert]::ToBase64String($bytes).Replace("+", "x").Replace("/", "y")
		Add-Content -Path (Join-Path $Root "settings.env") -Value "`n# Backups: the password that unlocks them. Save a copy in a password manager:`n# without it, no backup can be restored.`nBACKUP_PASSWORD=$password" -Encoding ascii
		Say "Created a backup password in settings.env (BACKUP_PASSWORD). Save a copy in a password manager now:" Yellow
		Say "without it, no backup can ever be restored, and if this PC dies, settings.env dies with it." Yellow
	}
	return @{ Dir = $dir; Password = $password }
}


## Puts the Google client into the environment the server is started with.
## Returns $true when Google sign-in will be on.
function Set-GoogleEnv($cfg) {
	if ((Test-Filled $cfg["GOOGLE_CLIENT_ID"]) -and (Test-Filled $cfg["GOOGLE_CLIENT_SECRET"])) {
		$env:GOOGLE_CLIENT_ID = $cfg["GOOGLE_CLIENT_ID"]
		$env:GOOGLE_CLIENT_SECRET = $cfg["GOOGLE_CLIENT_SECRET"]
		return $true
	}
	Remove-Item Env:GOOGLE_CLIENT_ID, Env:GOOGLE_CLIENT_SECRET -ErrorAction SilentlyContinue
	return $false
}


function Start-DevServer {
	$google = Set-GoogleEnv (Read-Settings)
	if (Test-PortBusy 8080) {
		Say "Port 8080 is already in use: a splitbooga server is probably still running. Using it." Yellow
		Say "(If you just changed settings.env, close that server first so it picks them up.)" Yellow
		return
	}
	if ($google) {
		Say "Starting the development server (ws://localhost:8080; Google sign-in ON, developer sign-in on)..."
	} else {
		Say "Starting the development server (ws://localhost:8080; developer sign-in on; Google off: run 'run google' to set it up)..."
	}
	Remove-Item Env:PUBLIC_URL -ErrorAction SilentlyContinue  # redirect = http://localhost:8081/auth/google/callback
	Start-Godot @("--headless", "--path", $Root, "--", "--server", "--dev-auth", "--data=user://dev_server") | Out-Null
	if (-not (Wait-Http "http://127.0.0.1:8081/healthz" 30)) {
		Say "The server didn't start (see messages above)." Red
		Stop-All
		exit 1
	}
}


## DuckDNS: point yourname.duckdns.org at this connection's public IP.
## Returns the IP DuckDNS now has, or "" (not a DuckDNS name / no token / failed).
function Update-DuckDns($cfg) {
	$domain = [string]$cfg["DOMAIN"]
	$token = [string]$cfg["DUCKDNS_TOKEN"]
	if (-not $domain.EndsWith(".duckdns.org") -or -not (Test-Filled $token)) { return "" }
	$sub = $domain.Substring(0, $domain.Length - ".duckdns.org".Length)
	try {
		$r = Invoke-RestMethod "https://www.duckdns.org/update?domains=$sub&token=$token&verbose=true" -TimeoutSec 15
		$lines = "$r" -split "`n"
		if ($lines[0].Trim() -eq "OK") { return $lines[1].Trim() }
		Say "DuckDNS refused the update (check DOMAIN and DUCKDNS_TOKEN in settings.env)." Red
	} catch {
		Say "Couldn't reach DuckDNS: $($_.Exception.Message)" Yellow
	}
	return ""
}


## Exported apps connect to wss://<domain>/ws: keep project.godot in step with settings.env.
function Set-ServerUrlTemplate([string]$domain) {
	if (-not (Test-Filled $domain)) { return }
	$file = Join-Path $Root "project.godot"
	$text = [System.IO.File]::ReadAllText($file)
	$want = 'server_url.template="wss://' + $domain + '/ws"'
	if ($text.Contains($want)) { return }
	$new = [regex]::Replace($text, 'server_url\.template="[^"]*"', $want)
	if ($new -eq $text) { return }
	[System.IO.File]::WriteAllText($file, $new, (New-Object System.Text.UTF8Encoding $false))
	Say "Exported apps will connect to wss://$domain/ws (project.godot updated)."
}


## Keeps the script alive until Ctrl+C (or -StopAfter), then stops everything it started.
## $OnTick (optional) runs once a second.
function Wait-Forever([scriptblock]$OnTick = $null) {
	$t0 = Get-Date
	try {
		while ($true) {
			Start-Sleep -Seconds 1
			if ($OnTick) { & $OnTick }
			if ($StopAfter -gt 0 -and ((Get-Date) - $t0).TotalSeconds -ge $StopAfter) { break }
			foreach ($p in $script:Procs) {
				if ($p.HasExited -and $p.ExitCode -ne 0) { Say "A process exited with code $($p.ExitCode)." Yellow }
			}
			$script:Procs = @($script:Procs | Where-Object { -not $_.HasExited })
		}
	} finally {
		Stop-All
		Say "Stopped."
	}
}


switch ($Mode.ToLower()) {

	"web" {
		Ensure-WebBuild
		Start-DevServer
		if (Test-PortBusy 8060) {
			Say "Port 8060 is busy: the web app is probably already being served." Yellow
		} else {
			Start-Godot @("--headless", "--path", $Root, "-s", "res://tools/serve_web.gd") | Out-Null
			if (-not (Wait-Http "http://127.0.0.1:8060/" 20)) { Say "Web server didn't start." Red; Stop-All; exit 1 }
		}
		$lan = Get-LanIp
		Say ""
		Say "  splitbooga is running" Green
		Say "  On this PC:          http://localhost:8060" Green
		if ($lan) { Say "  Phone on your Wi-Fi: http://${lan}:8060   (allow ports 8060 + 8080 in Windows Firewall)" Green }
		Say "  Sign in with 'Developer sign-in' using any email. Ctrl+C to stop." Green
		Say "  This is the LOCAL TEST version. To go live on your domain, close this window and double-click host.bat." Yellow
		Say ""
		if (-not $NoBrowser) { Start-Process "http://localhost:8060" }
		Wait-Forever
	}

	"app" {
		$n = 2
		if ($Arg -match '^\d+$') { $n = [int]$Arg }
		$names = @("alice", "bob", "carol", "dan", "erin", "frank")
		Start-DevServer
		for ($i = 0; $i -lt [Math]::Min($n, $names.Count); $i++) {
			$x = 60 + $i * 460
			Start-Godot @("--path", $Root, "--position", "$x,60", "--", "--profile=$($names[$i])", "--server-url=ws://127.0.0.1:8080/ws") | Out-Null
		}
		Say ""
		Say "  $n app window(s) open (profiles: $(($names | Select-Object -First $n) -join ', '))." Green
		Say "  Use 'Developer sign-in' with a different email in each. Ctrl+C here closes everything." Green
		Say "  Tip: Account > 'Work offline' in one window, make changes, switch it back: they sync." Green
		Say ""
		Wait-Forever
	}

	"server" {
		Start-DevServer
		Say "Server running on ws://localhost:8080 (developer sign-in on). Ctrl+C to stop." Green
		Wait-Forever
	}

	"test" {
		Say "Running tests..."
		Invoke-Godot @("--headless", "--path", $Root, "--import") -Quiet | Out-Null
		$code = Invoke-Godot @("--headless", "--path", $Root, "-s", "res://tests/run_tests.gd")
		exit $code
	}

	"check" {
		exit (Invoke-Godot @("--headless", "--path", $Root, "-s", "res://tools/preflight.gd"))
	}

	"export" {
		Set-ServerUrlTemplate ([string](Read-Settings)["DOMAIN"])
		Ensure-WebBuild -Force
		Say "Building the Linux server..."
		New-Item -ItemType Directory -Force (Join-Path $Root "build\server") | Out-Null
		if ((Invoke-Godot @("--headless", "--path", $Root, "--export-release", "Linux Server", "build/server/splitbooga_server.x86_64") -Quiet) -ne 0) { Say "Server export failed." Red }
		$settings = Get-ChildItem (Join-Path $env:APPDATA "Godot") -Filter "editor_settings-4*.tres" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
		$sdk = ""
		if ($settings) {
			$m = Select-String -Path $settings.FullName -Pattern 'export/android/android_sdk_path = "(.*)"' | Select-Object -First 1
			if ($m) { $sdk = $m.Matches[0].Groups[1].Value -replace '\\\\', '\' }
		}
		if ($sdk -and (Test-Path (Join-Path $sdk "platform-tools"))) {
			Say "Building Android (debug APK)..."
			New-Item -ItemType Directory -Force (Join-Path $Root "build\android") | Out-Null
			if ((Invoke-Godot @("--headless", "--path", $Root, "--export-debug", "Android", "build/android/splitbooga.apk") -Quiet) -ne 0) { Say "Android export failed (run 'run check')." Red }
		} else {
			Say "Skipping Android: Android SDK not set up yet (run 'run check' for what's missing)." Yellow
		}
		Say "Done. Output in build\" Green
		Get-ChildItem (Join-Path $Root "build") -Directory | ForEach-Object { "  build\" + $_.Name }
	}

	"reset" {
		Say "This deletes local development data: the dev server database and the app profiles (alice, bob, ...)." Yellow
		$ok = Read-Host "Type yes to continue"
		if ($ok -ne "yes") { Say "Cancelled."; exit 0 }
		Remove-Item -Recurse -Force (Join-Path $UserData "dev_server"), (Join-Path $UserData "profiles") -ErrorAction SilentlyContinue
		Say "Done. (Browser data for http://localhost:8060 resets itself on the next visit.)" Green
	}

	"google" {
		$file = Join-Path $Root "settings.env"
		if (-not (Test-Path $file)) { Copy-Item (Join-Path $Root "settings.env.example") $file }
		Say ""
		Say "Google sign-in on this PC, one-time setup (about 5 minutes):" Green
		Say "  1. https://console.cloud.google.com : create a project (e.g. 'splitbooga')."
		Say "  2. Google Auth Platform (APIs & Services > OAuth consent screen):"
		Say "       Branding: app name 'splitbooga' + your email.   Audience: External."
		Say "       Audience > Test users: add the Google accounts that may sign in (yours first)."
		Say "  3. Clients > Create client > Application type: Web application."
		Say "       Authorized redirect URIs: http://localhost:8081/auth/google/callback"
		Say "  4. Copy the Client ID and Client secret into settings.env (opening it now), save."
		Say "  5. Close any running splitbooga server, then: run   (or run app)"
		Say ""
		Say "Works for apps on this PC. Phones need your public domain (run host): Google can't redirect a phone to 'localhost'." Yellow
		notepad $file
	}

	"restore" {
		$cfg = Read-Settings
		$backup = Get-BackupSettings $cfg
		foreach ($port in 8080, 8081) {
			if (Test-PortBusy $port) { Say "Close the server window (host.bat) first: port $port is busy." Red; exit 1 }
		}
		$file = $Arg
		if (-not $file) {
			$latest = Get-ChildItem $backup.Dir -Filter "splitbooga-*.sbk" -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
			if (-not $latest) { Say "No backups in $($backup.Dir)." Red; exit 1 }
			$file = $latest.FullName
		}
		Say "Restore $file ?" Yellow
		Say "The live data is kept next to it as 'server.before-restore-<time>'; every device downloads its data again." Yellow
		if ((Read-Host "Type restore to continue") -ne "restore") { Say "Cancelled."; exit 0 }
		$env:BACKUP_PASSWORD = $backup.Password
		exit (Invoke-Godot @("--headless", "--path", $Root, "-s", "res://tools/restore_backup.gd", "--", "--file=$file", "--data=user://server"))
	}

	"host" {
		$envFile = Join-Path $Root "settings.env"
		if (-not (Test-Path $envFile)) {
			Copy-Item (Join-Path $Root "settings.env.example") $envFile
			Say "Created settings.env. Fill in your domain and Google credentials, then run 'run host' again." Yellow
			notepad $envFile
			exit 1
		}
		$cfg = Read-Settings
		foreach ($k in @("DOMAIN", "GOOGLE_CLIENT_ID", "GOOGLE_CLIENT_SECRET")) {
			if (-not (Test-Filled $cfg[$k])) { Say "settings.env: set $k" Red; exit 1 }
		}
		$domain = $cfg["DOMAIN"]
		$caddy = Join-Path $Root "tools\caddy\caddy.exe"
		if (-not (Test-Path $caddy)) {
			$found = Get-Command caddy.exe -ErrorAction SilentlyContinue
			if ($found) { $caddy = $found.Source } else {
				Say "Downloading Caddy (HTTPS web server)..."
				$rel = Invoke-RestMethod "https://api.github.com/repos/caddyserver/caddy/releases/latest"
				$asset = $rel.assets | Where-Object { $_.name -like "caddy_*_windows_amd64.zip" } | Select-Object -First 1
				$zip = Join-Path $env:TEMP $asset.name
				Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing
				New-Item -ItemType Directory -Force (Join-Path $Root "tools\caddy") | Out-Null
				New-Item -ItemType File -Force (Join-Path $Root "tools\caddy\.gdignore") | Out-Null
				Expand-Archive $zip -DestinationPath (Join-Path $Root "tools\caddy") -Force
				Remove-Item $zip
			}
		}
		Set-ServerUrlTemplate $domain
		if ($domain.EndsWith(".duckdns.org")) {
			if (-not (Test-Filled $cfg["DUCKDNS_TOKEN"])) {
				Say "settings.env: set DUCKDNS_TOKEN (top of duckdns.org) so your name keeps following your home IP." Yellow
			} else {
				$ip = Update-DuckDns $cfg
				if ($ip) { Say "DuckDNS: $domain -> $ip" }
			}
		}
		$fwArgs = 'advfirewall firewall add rule name="splitbooga web" dir=in action=allow protocol=TCP localport=80,443'
		if (-not (Get-NetFirewallRule -DisplayName "splitbooga web*" -ErrorAction SilentlyContinue)) {
			Say "Windows Firewall: allowing ports 80 + 443 (click Yes on the Windows prompt)..." Yellow
			try { Start-Process netsh -ArgumentList $fwArgs -Verb RunAs -Wait -WindowStyle Hidden } catch { }
			if (Get-NetFirewallRule -DisplayName "splitbooga web*" -ErrorAction SilentlyContinue) {
				Say "Windows Firewall: ports 80 + 443 allowed." Green
			} else {
				Say "Firewall rule not added. In an *Administrator* terminal run:" Red
				Say "  netsh $fwArgs" Red
			}
		}
		Ensure-WebBuild
		foreach ($port in 8080, 8081) {
			if (Test-PortBusy $port) { Say "Port $port is busy: close the other splitbooga window (the dev server) first, then try again." Red; exit 1 }
		}
		$env:GOOGLE_CLIENT_ID = $cfg["GOOGLE_CLIENT_ID"]
		$env:GOOGLE_CLIENT_SECRET = $cfg["GOOGLE_CLIENT_SECRET"]
		$env:PUBLIC_URL = "https://$domain"
		$env:SPLITBOOGA_DOMAIN = $domain
		$env:SPLITBOOGA_WEB_ROOT = (Join-Path $Root "build\web") -replace '\\', '/'
		$backup = Get-BackupSettings $cfg
		$env:BACKUP_DIR = $backup.Dir
		$env:BACKUP_PASSWORD = $backup.Password
		Say "Daily encrypted backups go to $($backup.Dir)"
		$env:PUSH_KEY = Get-PushKey $cfg
		Say "Starting the server (Google sign-in, data in %APPDATA%\Godot\app_userdata\splitbooga\server)..."
		Start-Godot @("--headless", "--path", $Root, "--", "--server", "--bind=127.0.0.1", "--data=user://server") | Out-Null
		if (-not (Wait-Http "http://127.0.0.1:8081/healthz" 30)) { Say "Server didn't start." Red; Stop-All; exit 1 }
		Say "Starting Caddy for https://$domain (first start fetches the certificate; allow it in Windows Firewall if asked)..."
		$p = Start-Process -FilePath $caddy -ArgumentList "run --config `"$Root\deploy\Caddyfile.windows`" --adapter caddyfile" -NoNewWindow -PassThru
		$script:Procs += $p
		$lan = Get-LanIp
		Say ""
		Say "  Live at https://$domain" Green
		Say "  Checklist:" Green
		Say "   - router forwards TCP 80 and 443 to this PC ($lan)" Green
		Say "   - Google client has redirect URI https://$domain/auth/google/callback" Green
		Say "   - test from a phone with Wi-Fi OFF (mobile data): https://$domain" Green
		Say "   - keep this PC awake (Settings > Power: Sleep = Never)" Green
		Say "  Ctrl+C to stop." Green
		Say ""
		$script:NextDuck = (Get-Date).AddMinutes(5)
		Wait-Forever {
			if ((Get-Date) -ge $script:NextDuck) {
				$script:NextDuck = (Get-Date).AddMinutes(5)
				Update-DuckDns $cfg | Out-Null
			}
		}
	}

	default {
		Get-Content $PSCommandPath | Select-Object -Skip 1 -First 14
	}
}
