<#
Boogawise: one script for everything (Windows). Use run.bat, or:
  powershell -ExecutionPolicy Bypass -File run.ps1 <mode>

  run              Web app on this PC: server + web build + opens your browser   (default)
  run app [N]      N app windows (default 2: alice + bob) + server, to try syncing
  run server       Just the development server
  run test         Run all tests
  run export       Build Web + Linux server (+ Android when its SDK is set up) into build\
  run check        Pre-export checklist
  run reset        Delete local development data (server + app profiles)
  run google       Set up Google sign-in for testing on this PC (settings.env)
  run host         Go live on this PC: real server (Google sign-in) + Caddy HTTPS, settings in settings.env
  run deploy [U@H] Go live on a Linux server (e.g. a free cloud VM): build, upload, set up; again to update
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
$UserData = Join-Path $env:APPDATA "Godot\app_userdata\Boogawise"
# The app was called splitbooga before: Godot moves that folder's data into
# the one above the next time it starts (main.gd move_old_data).
$OldUserData = Join-Path $env:APPDATA "Godot\app_userdata\splitbooga"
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
		$log = Join-Path $env:TEMP "boogawise_godot.log"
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
## The installed app's name under its icon (a phone shows short_name, which
## Godot's manifest leaves out).
function Set-AppTitle {
	$manifest = Join-Path $Root "build\web\index.manifest.json"
	if (Test-Path $manifest) {
		$t = [IO.File]::ReadAllText($manifest)
		if ($t.Contains('"short_name"')) { return }
		$n = $t.Replace('"name":"Boogawise"', '"name":"Boogawise","short_name":"Boogawise"')
		if ($n -cne $t) { [IO.File]::WriteAllText($manifest, $n) }
	}
}


function Patch-ServiceWorker {
	Set-AppTitle
	Add-PageReporter
	Add-SitePages
	$file = Join-Path $Root "build\web\index.service.worker.js"
	if (-not (Test-Path $file)) { return }
	$js = [IO.File]::ReadAllText($file)
	if ($js.Contains("boogawise: updates apply at once")) { return }
	$install = "event.waitUntil(caches.open(CACHE_NAME).then((cache) => cache.addAll(CACHED_FILES)));"
	$cleanup = "return Promise.all(keys.filter((key) => key.startsWith(CACHE_PREFIX) && key !== CACHE_NAME).map((key) => caches.delete(key)));"
	if (-not $js.Contains($install) -or -not $js.Contains($cleanup)) {
		Say "Couldn't patch the web app's service worker (Godot changed it): phones may keep an old version until the app is fully closed." Yellow
		return
	}
	$js = $js.Replace($install, "event.waitUntil(caches.open(CACHE_NAME).then((cache) => cache.addAll(CACHED_FILES)).then(() => self.skipWaiting()));")
	# (Caches are named after the app: those from before it was renamed count as old too.)
	# The reloads must NOT be waited for: they go through this same service worker,
	# which answers nothing until it's done here. Each would wait for the other,
	# and the app would hang on its splash (for the 5 minutes browsers allow).
	$js = $js.Replace($cleanup, "const old = keys.filter((key) => (key.startsWith(CACHE_PREFIX) || key.startsWith('splitbooga-sw-cache-')) && key !== CACHE_NAME); return Promise.all(old.map((key) => caches.delete(key))).then(() => self.clients.claim()).then(() => (old.length > 0 ? self.clients.matchAll({ type: 'window' }) : [])).then((all) => { all.forEach(reloadWhenFree); });")
	# What the app keeps to start without a connection:
	# - Godot recognises its files by the page's referrer, which a site's
	#   Referrer-Policy can hide: then nothing is kept. By address instead.
	# - An error page (the server restarting) must not be kept as a file.
	# - Opened at "/" with no connection: the kept app, not an error.
	$fixes = @(
		,@("const referrer = event.request.referrer || '';", "const base = self.registration.scope;")
		,@("const base = referrer.slice(0, referrer.lastIndexOf('/') + 1);", "const local = url.startsWith(base) ? url.slice(base.length) : '';")
		,@("const local = url.startsWith(base) ? url.replace(base, '') : '';", "const isCacheable = FULL_CACHE.some((v) => v === local);")
		,@("const isCacheable = FULL_CACHE.some((v) => v === local) || (base === referrer && base.endsWith(CACHED_FILES[0]));", "")
		,@("	if (isCacheable) {`n		// And update the cache`n		cache.put(event.request, response.clone());", "	if (isCacheable && response.ok) {`n		// And update the cache`n		event.waitUntil(cache.put(event.request, response.clone()).catch(() => null));")
		,@("				const response = await fetchAndCache(event, cache, isCacheable);`n				return response;`n			})());", "				try {`n					return await fetchAndCache(event, cache, isCacheable);`n				} catch (e) {`n					if (!isNavigate) { throw e; }`n					return (url === base && await cache.match(CACHED_FILES[0])) || caches.match(OFFLINE_URL);`n				}`n			})());")
	)
	foreach ($fix in $fixes) {
		if ($fix.Count -ne 2 -or -not $js.Contains($fix[0])) {
			Say "Couldn't patch how the web app keeps its files (Godot changed it): it may not start without a connection." Yellow
			continue
		}
		$js = $js.Replace($fix[0], $fix[1])
	}
	$js = "// boogawise: updates apply at once (patched by run.ps1)`n" + $js
	# Reloading a page under someone's hands would empty the form they're filling
	# in. So the page is asked: it answers, and reloads itself once nothing is
	# being typed ("sb-update" in Add-PageReporter). No answer (a page from before
	# this existed, or one that hangs): reloaded from here.
	$js += "`n" + @'
// boogawise: updates wait for open forms (added by run.ps1)
function reloadWhenFree(client) {
	const channel = new MessageChannel();
	let answered = false;
	channel.port1.onmessage = () => { answered = true; };
	client.postMessage('sb-update', [channel.port2]);
	setTimeout(() => { if (!answered) { client.navigate(client.url).catch(() => null); } }, 2000);
}
'@
	# Notifications: a push arrives empty; fetch what's waiting from the server
	# (the subscription's secret proves which device this is) and show it,
	# unless the app is on screen right now (it shows changes itself).
	$js += "`n" + @'
// boogawise: notifications (added by run.ps1)
self.addEventListener('push', (event) => {
	event.waitUntil((async () => {
		let items = [];
		try {
			const sub = await self.registration.pushManager.getSubscription();
			if (sub) {
				const s = sub.toJSON();
				const r = await fetch('/auth/push/pending', { cache: 'no-store', headers: { 'X-Push-Endpoint': s.endpoint, 'X-Push-Auth': s.keys.auth } });
				if (r.ok) { items = await r.json(); }
			}
		} catch (e) {}
		const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
		if (windows.some((w) => w.focused || w.visibilityState === 'visible')) { return; }
		if (items.length === 0) { items = [{ title: 'Boogawise', body: 'There are changes in your groups.', tag: 'boogawise' }]; }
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
## stores require one), the terms of use and security.txt (RFC 9116: where to
## report a security problem), filled in with DOMAIN and CONTACT_EMAIL from settings.env.
function Add-SitePages {
	$site = Join-Path $Root "deploy\site"
	$web = Join-Path $Root "build\web"
	if (-not (Test-Path $site) -or -not (Test-Path $web)) { return }
	$cfg = Read-Settings
	$domain = if (Test-Filled $cfg["DOMAIN"]) { $cfg["DOMAIN"] } else { "localhost" }
	$contact = $cfg["CONTACT_EMAIL"]
	if (-not (Test-Filled $contact)) {
		Say "settings.env: set CONTACT_EMAIL, the address shown on the privacy page (Google requires a contact)." Yellow
		$contact = "(contact address not set yet)"
	} else {
		New-Item -ItemType Directory -Force (Join-Path $web ".well-known") | Out-Null
		$expires = (Get-Date).ToUniversalTime().AddDays(300).ToString("yyyy-MM-ddTHH:mm:ssZ", [Globalization.CultureInfo]::InvariantCulture)
		[IO.File]::WriteAllText((Join-Path $web ".well-known\security.txt"), "Contact: mailto:$contact`nExpires: $expires`nPreferred-Languages: en`nCanonical: https://$domain/.well-known/security.txt`nPolicy: https://$domain/terms.html`n")
	}
	foreach ($src in Get-ChildItem $site -Filter *.html) {
	$updated = $src.LastWriteTime.ToString("d MMMM yyyy", [Globalization.CultureInfo]::InvariantCulture)
	$html = [IO.File]::ReadAllText($src.FullName).Replace("{{DOMAIN}}", [Net.WebUtility]::HtmlEncode($domain)).Replace("{{CONTACT_EMAIL}}", [Net.WebUtility]::HtmlEncode($contact)).Replace("{{UPDATED}}", $updated)
	[IO.File]::WriteAllText((Join-Path $web $src.Name), $html, (New-Object Text.UTF8Encoding($false)))
	}
}


## Phones have no browser console anyone can read: index.html gets a small
## script that sends the page's errors (engine crashes included) to the
## server's log, and reports when the app stops running while on screen
## (the app sets window.__sbTick every second and window.__sbStep per step).
function Add-PageReporter {
	$file = Join-Path $Root "build\web\index.html"
	if (-not (Test-Path $file)) { return }
	$html = [IO.File]::ReadAllText($file)
	if ($html.Contains("boogawise: page reporter")) { return }
	$script = @'
<script>
// boogawise: page reporter (added by run.ps1)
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

	// Downloads every file of the app again and puts it in place of what this
	// device kept. Everything first: if one fails, nothing was changed. Your
	// data isn't touched (it isn't kept with the app's files).
	var FILES = ['index.html', 'index.js', 'index.wasm', 'index.pck', 'index.offline.html', 'index.icon.png',
		'index.apple-touch-icon.png', 'index.audio.worklet.js', 'index.audio.position.worklet.js'];
	window.__sbRepair = function (failed) {
		var fresh = '?fresh=' + Date.now();
		return Promise.all(FILES.map(function (f) {
			return fetch(f + fresh, { cache: 'no-store' }).then(function (r) {
				if (!r.ok) { throw new Error(f + ': ' + r.status); }
				return r.blob().then(function (b) { return [f, r.headers, b]; });
			});
		})).then(function (got) {
			if (!window.caches) { return; }
			return caches.keys().then(function (names) {
				return Promise.all(names.filter(function (n) { return n.indexOf('-sw-cache-') > 0; }).map(function (n) {
					return caches.open(n).then(function (c) {
						return Promise.all(got.map(function (g) { return c.put(g[0], new Response(g[2], { headers: g[1] })); }));
					});
				}));
			});
		}).then(function () {
			report('repair', 'done' + info());
			try { sessionStorage.setItem('sbRepaired', '1'); } catch (e) {}  // (so the app can say so)
			location.replace('index.html');
		}).catch(function (e) {
			report('repair', 'failed: ' + (e && e.message || e) + info());
			if (failed) { failed('failed'); }
		});
	};

	// The service worker only keeps files that load while it's in charge, which
	// it isn't yet the first time: without this, a freshly installed app
	// couldn't start offline until it had been opened twice.
	function keepFiles() {
		if (!window.caches || !navigator.serviceWorker) { return; }
		navigator.serviceWorker.ready.then(function () { return caches.keys(); }).then(function (names) {
			return Promise.all(names.filter(function (n) { return n.indexOf('-sw-cache-') > 0; }).map(function (n) {
				return caches.open(n).then(function (c) {
					return Promise.all(FILES.map(function (f) {
						return c.match(f).then(function (have) { return have ? null : c.add(f); });
					}));
				});
			}));
		}).catch(function () {});  // (offline, or no room: tried again next time)
	}

	// A new version of the app is ready (the service worker says so). Reload into
	// it, but not while the app says something is being typed or saved. Until
	// then its files are fetched already, so it also starts without a connection.
	var updating = false;
	if (navigator.serviceWorker) {
		navigator.serviceWorker.addEventListener('message', function (e) {
			if (e.data !== 'sb-update') { return; }
			if (e.ports[0]) { e.ports[0].postMessage('ok'); }
			if (updating) { return; }
			updating = true;
			if (window.__sbBusy === undefined && !window.__sbTick) { location.reload(); return; }  // (still starting)
			var free = 0;
			if (window.__sbBusy) { report('update', 'waiting for an open form'); keepFiles(); }
			setInterval(function () {
				free = window.__sbBusy ? 0 : free + 1;
				if (free === 4) { location.reload(); }
			}, 500);
		});
		navigator.serviceWorker.startMessages();
	}

	// Watches that the engine starts and keeps drawing. It counts checks, not
	// clock time: a phone that slept isn't a frozen app.
	var lastTick, ticks = 0, lastBar = null, still = 0, hidden = 0, told = false, panel = null, broken = false;
	function info() {
		var app = window.matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
		return '; last step: ' + (window.__sbStep || 'none') + ' (' + (app ? 'installed app' : 'browser') + ', ' + ticks + ' ticks)';
	}
	function hide() {
		if (panel && !broken) { panel.remove(); panel = null; }
	}
	function show(text) {
		if (panel || !document.body) { return; }
		panel = document.createElement('div');
		panel.id = 'sb-stuck';
		panel.setAttribute('role', 'alert');
		panel.style.cssText = 'position:fixed;left:16px;right:16px;bottom:32px;z-index:10;max-width:26rem;margin:0 auto;padding:16px;border-radius:16px;background:#2f2838;color:#fff;font:16px/1.4 system-ui,sans-serif;text-align:center';
		var p = document.createElement('div');
		p.textContent = text;
		panel.appendChild(p);
		function button(label, color, fn) {
			var b = document.createElement('button');
			b.textContent = label;
			b.style.cssText = 'margin:12px 6px 0;padding:12px 20px;border:0;border-radius:12px;color:#fff;font:inherit;background:' + color;
			b.onclick = fn;
			panel.appendChild(b);
			return b;
		}
		button('Open again', '#c4456a', function () { location.reload(); });
		var re = button('Repair', '#5b4f66', function () {
			re.disabled = true;
			p.textContent = 'Downloading the app again...';
			window.__sbRepair(function () {
				re.disabled = false;
				p.textContent = 'That didn\'t work. Check your connection and try again. Nothing was changed.';
			});
		});
		document.body.appendChild(panel);
	}
	// Godot's own pop-ups ("Couldn't load project data...") say nothing useful here.
	window.alert = function (text) {
		report('alert', text);
		broken = true;  // (also when the engine still runs, but can't draw)
		if (/context lost/i.test(text) && firstTime()) { location.reload(); return; }
		show(ticks > 0 ? 'Boogawise stopped responding.' : 'Boogawise couldn\'t start.');
	};
	function firstTime() {
		try {
			if (sessionStorage.getItem('sbRestarted')) { return false; }
			sessionStorage.setItem('sbRestarted', '1');
			return true;
		} catch (e) { return false; }
	}
	setInterval(function () {
		var bar = document.getElementById('status-progress');
		var at = bar ? bar.value : null;
		var notice = document.getElementById('status-notice');
		if (window.__sbTick !== lastTick || at !== lastBar) {
			if (window.__sbTick !== lastTick) { ticks += 1; }
			lastTick = window.__sbTick;
			lastBar = at;
			still = 0;
			hide();
			if (told) { told = false; report('frozen', 'the app is running again' + info()); }
			if (ticks === 3) { keepFiles(); }
			if (ticks === 20) { try { sessionStorage.removeItem('sbRestarted'); } catch (e) {} }
			return;
		}
		if (document.visibilityState !== 'visible') {
			still = 0;
			hidden += 1;
			if (hidden === 15 && ticks < 3) { report('frozen', 'opened, but not on screen yet' + info()); }
			return;
		}
		if (notice && notice.style.display === 'block') { show('Boogawise couldn\'t start.'); return; }
		still += 1;
		if (still !== (ticks > 0 ? 8 : 25)) { return; }
		told = true;
		report('frozen', (ticks > 0 ? 'the app stopped drawing' : 'the app didn\'t start') + info());
		// Stopped right at the start: opening it again fixes that (once, by itself).
		if (ticks > 0 && ticks < 4 && firstTime()) { location.reload(); return; }
		show(ticks > 0 ? 'Boogawise stopped responding.' : 'Boogawise is taking long to start.');
	}, 1000);

	// If the page itself hangs, only another thread can still say so.
	try {
		var src = 'var n=0,on=false,step="";onmessage=function(e){n=0;on=e.data[0];step=e.data[1]};setInterval(function(){if(on&&++n===12){fetch('
			+ JSON.stringify(location.origin + '/auth/report?k=hung&m=') + '+encodeURIComponent("the page hangs"+step),{cache:"no-store"}).catch(function(){})}},1000)';
		var dog = new Worker(URL.createObjectURL(new Blob([src], { type: 'text/javascript' })));
		setInterval(function () { dog.postMessage([document.visibilityState === 'visible', info()]); }, 1000);
	} catch (e) {}
})();
</script>
'@
	# Notifications: what the app calls through JavaScriptBridge (results come
	# back through a callback as text: "on:<subscription JSON>", "off", "denied",
	# "unsupported", "needs_install" (iPhone: add to Home Screen first), "error:…").
	$script += "`n" + @'
<script>
// boogawise: notification helpers (added by run.ps1)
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
	# Installing: browsers that can ask (Chrome, Edge, Samsung...) say so with
	# "beforeinstallprompt", which has to be caught before the app has loaded.
	# They don't send it when the app is installed already.
	$script += "`n" + @'
<script>
// boogawise: install helper (added by run.ps1)
window.__sbInstall = (function () {
	var ask = null, done = false;
	window.addEventListener('beforeinstallprompt', function (e) { e.preventDefault(); ask = e; });
	window.addEventListener('appinstalled', function () { ask = null; done = true; });
	function standalone() {
		return window.matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
	}
	function system() {
		var ua = navigator.userAgent;
		if (/iPad|iPhone|iPod/.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) { return 'ios'; }
		return /Android/.test(ua) ? 'android' : 'desktop';
	}
	return {
		where: function () {
			return (standalone() ? 'app:' : (done ? 'done:' : 'tab:')) + system();
		},
		state: function () {
			if (done || standalone()) { return ''; }
			if (ask) { return 'prompt'; }
			if (system() === 'ios') { return 'ios'; }
			if (system() === 'android' && /Firefox/.test(navigator.userAgent)) { return 'menu'; }
			return '';
		},
		prompt: function () {
			if (!ask) { return; }
			var e = ask;
			ask = null;  // a prompt works once; the browser sends a new event if the person said no
			var shown = e.prompt();
			if (shown && shown.catch) { shown.catch(function () { ask = e; }); }  // (the browser didn't show it: can be tried again)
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
	$sources = @("client", "shared", "main.gd", "main.tscn", "project.godot", "export_presets.cfg", "icon.png") | ForEach-Object { Join-Path $Root $_ }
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


## Backup folder (settings.env BACKUP_DIR, else OneDrive\boogawise-backups,
## else .\backups) and password (BACKUP_PASSWORD; created on first use).
function Get-BackupSettings($cfg) {
	$dir = $cfg["BACKUP_DIR"]
	if (-not (Test-Filled $dir)) {
		$dir = if ($env:OneDrive) { Join-Path $env:OneDrive "boogawise-backups" } else { Join-Path $Root "backups" }
		# The folder from before the app was renamed takes the new name (its
		# backups keep theirs; they are restored and pruned like the new ones).
		$old = if ($env:OneDrive) { Join-Path $env:OneDrive "splitbooga-backups" } else { "" }
		if ($old -and (Test-Path $old) -and -not (Test-Path $dir)) {
			try { Rename-Item $old (Split-Path $dir -Leaf) -ErrorAction Stop; Say "Backups: renamed $old to $dir" }
			catch { Say "Couldn't rename $old to $dir ($($_.Exception.Message)); new backups go to the new folder." Yellow }
		}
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


## Inviting people by email: puts the Resend key and the sender (both optional)
## into the environment the server is started with.
function Set-EmailEnv($cfg) {
	Remove-Item Env:RESEND_API_KEY, Env:EMAIL_FROM -ErrorAction SilentlyContinue
	if (-not (Test-Filled $cfg["RESEND_API_KEY"])) { return }
	$env:RESEND_API_KEY = $cfg["RESEND_API_KEY"]
	if (Test-Filled $cfg["EMAIL_FROM"]) { $env:EMAIL_FROM = $cfg["EMAIL_FROM"] }
}


function Start-DevServer {
	$google = Set-GoogleEnv (Read-Settings)
	Set-EmailEnv @{}  # (tests on this PC never email anyone)
	if (Test-PortBusy 8080) {
		Say "Port 8080 is already in use: a boogawise server is probably still running. Using it." Yellow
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


## The names the site answers to: DOMAIN first, then OLD_DOMAINS (names it
## had before, still served so old bookmarks and home-screen apps keep working).
function Get-Sites($cfg) {
	$sites = @([string]$cfg["DOMAIN"])
	foreach ($d in ([string]$cfg["OLD_DOMAINS"] -split '[,\s]+')) {
		$d = $d.Trim().ToLower()
		if ((Test-Filled $d) -and $sites -notcontains $d) { $sites += $d }
	}
	return $sites  # (unrolled: use @(Get-Sites $cfg) for an array)
}


## The names that are served: all of them, or only DOMAIN with OLD_DOMAINS_OFF=1.
function Get-Served($cfg) {
	if (Test-Filled $cfg["OLD_DOMAINS_OFF"]) { return @([string]$cfg["DOMAIN"]) }
	return Get-Sites $cfg
}


## Cloudflare's address ranges (deploy\cloudflare-ips.txt).
function Get-CloudflareRanges {
	Get-Content (Join-Path $Root "deploy\cloudflare-ips.txt") | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith("#") }
}


## Whether an IPv4 address is in a range like 104.16.0.0/13.
function Test-InRange([string]$ip, [string]$range) {
	$net, $bits = $range -split "/"
	if ($ip.Contains(":") -or $net.Contains(":")) { return $false }
	$n = { param($a) $b = ([Net.IPAddress]::Parse($a)).GetAddressBytes(); ([long]$b[0] * 16777216) + ([long]$b[1] * 65536) + ([long]$b[2] * 256) + [long]$b[3] }
	$size = [long][Math]::Pow(2, 32 - [int]$bits)
	return [Math]::Floor((& $n $ip) / $size) -eq [Math]::Floor((& $n $net) / $size)
}


## Whether a name goes through Cloudflare's proxy (the orange cloud): it then
## leads to Cloudflare instead of here. $null when that can't be looked up.
function Test-Proxied([string]$domain) {
	try {
		$ips = @(Resolve-DnsName $domain -Type A -Server 1.1.1.1 -DnsOnly -ErrorAction Stop | Where-Object { $_.IPAddress } | ForEach-Object { $_.IPAddress })
	} catch { return $null }
	if ($ips.Count -eq 0) { return $null }
	$ranges = @(Get-CloudflareRanges)
	foreach ($ip in $ips) {
		if (-not ($ranges | Where-Object { Test-InRange $ip $_ })) { return $false }
	}
	return $true
}


## DuckDNS: point every .duckdns.org name in DOMAIN and OLD_DOMAINS at this
## connection's public IP, or at `$ip` (a server elsewhere). A domain of your own
## follows along through a CNAME to one of them (see README).
## Returns the IP DuckDNS now has, or "" (not a DuckDNS name / no token / failed).
function Update-DuckDns($cfg, [string]$ip = "") {
	$token = [string]$cfg["DUCKDNS_TOKEN"]
	$subs = @(Get-Sites $cfg | Where-Object { $_.EndsWith(".duckdns.org") } | ForEach-Object { $_.Substring(0, $_.Length - ".duckdns.org".Length) })
	if ($subs.Count -eq 0 -or -not (Test-Filled $token)) { return "" }
	try {
		$r = Invoke-RestMethod "https://www.duckdns.org/update?domains=$($subs -join ',')&token=$token&ip=$ip&verbose=true" -TimeoutSec 15
		$lines = "$r" -split "`n"
		if ($lines[0].Trim() -eq "OK") { return $lines[1].Trim() }
		Say "DuckDNS refused the update (check DOMAIN, OLD_DOMAINS and DUCKDNS_TOKEN in settings.env)." Red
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
		Say "  Boogawise is running" Green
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
		if ((Invoke-Godot @("--headless", "--path", $Root, "--export-release", "Linux Server", "build/server/boogawise_server.x86_64") -Quiet) -ne 0) { Say "Server export failed." Red }
		$settings = Get-ChildItem (Join-Path $env:APPDATA "Godot") -Filter "editor_settings-4*.tres" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
		$sdk = ""
		if ($settings) {
			$m = Select-String -Path $settings.FullName -Pattern 'export/android/android_sdk_path = "(.*)"' | Select-Object -First 1
			if ($m) { $sdk = $m.Matches[0].Groups[1].Value -replace '\\\\', '\' }
		}
		if ($sdk -and (Test-Path (Join-Path $sdk "platform-tools"))) {
			Say "Building Android (debug APK)..."
			New-Item -ItemType Directory -Force (Join-Path $Root "build\android") | Out-Null
			if ((Invoke-Godot @("--headless", "--path", $Root, "--export-debug", "Android", "build/android/boogawise.apk") -Quiet) -ne 0) { Say "Android export failed (run 'run check')." Red }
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
		Say "  1. https://console.cloud.google.com : create a project (e.g. 'boogawise')."
		Say "  2. Google Auth Platform (APIs & Services > OAuth consent screen):"
		Say "       Branding: app name 'Boogawise' + your email.   Audience: External."
		Say "       Audience > Test users: add the Google accounts that may sign in (yours first)."
		Say "  3. Clients > Create client > Application type: Web application."
		Say "       Authorized redirect URIs: http://localhost:8081/auth/google/callback"
		Say "  4. Copy the Client ID and Client secret into settings.env (opening it now), save."
		Say "  5. Close any running boogawise server, then: run   (or run app)"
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
			# Newest by the time in the name (backups from before the rename are splitbooga-*.sbk).
			$latest = Get-ChildItem $backup.Dir -File -ErrorAction SilentlyContinue |
				Where-Object { $_.Name -match '^(boogawise-.+\.bwb|splitbooga-.+\.sbk)$' } |
				Sort-Object { $_.BaseName -replace '^[a-z]+-', '' } -Descending | Select-Object -First 1
			if (-not $latest) { Say "No backups in $($backup.Dir)." Red; exit 1 }
			$file = $latest.FullName
		}
		Say "Restore $file ?" Yellow
		Say "The live data is kept next to it as 'server.before-restore-<time>'; every device downloads its data again." Yellow
		if ((Read-Host "Type restore to continue") -ne "restore") { Say "Cancelled."; exit 0 }
		$env:BACKUP_PASSWORD = $backup.Password
		exit (Invoke-Godot @("--headless", "--path", $Root, "-s", "res://tools/restore_backup.gd", "--", "--file=$file", "--data=user://server"))
	}

	"deploy" {
		# run deploy <user@address>: build, upload to a Linux server (Ubuntu or
		# Debian, x86_64) and set it up there (deploy/setup.sh). Again later to
		# update it; the server keeps its data.
		$cfg = Read-Settings
		foreach ($k in @("DOMAIN", "GOOGLE_CLIENT_ID", "GOOGLE_CLIENT_SECRET")) {
			if (-not (Test-Filled $cfg[$k])) { Say "settings.env: set $k" Red; exit 1 }
		}
		$domain = $cfg["DOMAIN"]
		$key = Join-Path $env:USERPROFILE ".ssh\boogawise"
		if (-not (Test-Path $key)) {
			New-Item -ItemType Directory -Force (Split-Path $key) | Out-Null
			Start-Process ssh-keygen -ArgumentList "-t ed25519 -q -f `"$key`" -N `"`" -C boogawise-deploy" -NoNewWindow -Wait
		}
		$target = $Arg
		if (-not $target) {
			Say "Put Boogawise on a Linux server (Ubuntu, x86_64; e.g. a cloud VM)." Green
			Say "When the server asks for an SSH public key, paste this one (this PC's deploy key):"
			Say ""
			Get-Content "$key.pub"
			Say ""
			Say "Then: run deploy ubuntu@<the server's public IP address>"
			exit 0
		}
		$address = ($target -split "@")[-1]
		# The data comes along the first time, so it has to be complete: the
		# local server must be stopped (it would also keep pointing the name here).
		foreach ($port in 8080, 8081) {
			if (Test-PortBusy $port) { Say "Close host.bat (and any other boogawise server) first: port $port is busy." Red; exit 1 }
		}
		$ssh = @("-i", $key, "-o", "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=15")
		Say "Checking the connection to $target..."
		ssh @ssh $target "uname -m" | Tee-Object -Variable arch | Out-Null
		if ($LASTEXITCODE -ne 0) { Say "Can't log in to $target with the deploy key (see 'run deploy' for the key to add)." Red; exit 1 }
		if ("$arch".Trim() -ne "x86_64") { Say "The server is $arch; Boogawise needs x86_64 (its SQLite add-on has no other Linux build)." Red; exit 1 }

		Set-ServerUrlTemplate $domain
		Ensure-WebBuild -Force
		Say "Building the Linux server..."
		New-Item -ItemType Directory -Force (Join-Path $Root "build\server") | Out-Null
		if ((Invoke-Godot @("--headless", "--path", $Root, "--export-release", "Linux Server", "build/server/boogawise_server.x86_64") -Quiet) -ne 0) { Say "Server export failed." Red; exit 1 }

		Say "Packing..."
		$b = Join-Path $Root "build\deploy"
		Remove-Item -Recurse -Force $b -ErrorAction SilentlyContinue
		New-Item -ItemType Directory -Force (Join-Path $b "server") | Out-Null
		Copy-Item (Join-Path $Root "build\server\*") (Join-Path $b "server") -Recurse
		Copy-Item (Join-Path $Root "build\web") (Join-Path $b "web") -Recurse
		$lf = { param($from, $to, $text) [IO.File]::WriteAllText($to, ($(if ($text) { $text } else { [IO.File]::ReadAllText($from) }) -replace "`r`n", "`n")) }
		& $lf (Join-Path $Root "deploy\setup.sh") (Join-Path $b "setup.sh") $null
		& $lf (Join-Path $Root "deploy\boogawise.service") (Join-Path $b "boogawise.service") $null
		# (Old names in OLD_DOMAINS are served the same way.)
		$sites = @(Get-Served $cfg)
		$oldUrls = (@($sites | Select-Object -Skip 1) | ForEach-Object { "https://$_" }) -join ","
		& $lf $null (Join-Path $b "Caddyfile") ([IO.File]::ReadAllText((Join-Path $Root "deploy\Caddyfile")).Replace("boogawise.example.com {", "$($sites -join ', ') {").Replace("boogawise.example.com", $domain))
		$backup = Get-BackupSettings $cfg
		$pushKey = Get-PushKey $cfg
		$envText = "GOOGLE_CLIENT_ID=$($cfg["GOOGLE_CLIENT_ID"])`nGOOGLE_CLIENT_SECRET=$($cfg["GOOGLE_CLIENT_SECRET"])`nPUBLIC_URL=https://$domain`nOLD_PUBLIC_URLS=$oldUrls`nPUSH_KEY=$pushKey`nRESEND_API_KEY=$($cfg["RESEND_API_KEY"])`nEMAIL_FROM=$($cfg["EMAIL_FROM"])`nBACKUP_DIR=/var/lib/boogawise-backups`nBACKUP_PASSWORD=$($backup.Password)`n"
		& $lf $null (Join-Path $b "boogawise.env") $envText
		$data = Join-Path $UserData "server"
		if (-not (Test-Path $data)) { $data = Join-Path $OldUserData "server" }  # not moved yet (see main.gd)
		if ((Test-Path (Join-Path $data "boogawise.db")) -or (Test-Path (Join-Path $data "splitbooga.db"))) {
			Copy-Item $data (Join-Path $b "data") -Recurse
			Remove-Item (Join-Path $b "data\server.log*"), (Join-Path $b "data\security.log*") -ErrorAction SilentlyContinue
		}

		$tgz = Join-Path $Root "build\deploy.tgz"
		& (Join-Path $env:WINDIR "System32\tar.exe") -czf $tgz -C (Join-Path $Root "build") deploy
		Remove-Item -Recurse -Force $b -ErrorAction SilentlyContinue  # it held the secrets and a copy of the data
		Say "Uploading ($([math]::Round((Get-Item $tgz).Length / 1MB)) MB)..."
		scp @ssh -q $tgz "${target}:boogawise-deploy.tgz"
		$up = $LASTEXITCODE
		Remove-Item $tgz -ErrorAction SilentlyContinue
		if ($up -ne 0) { Say "Upload failed." Red; exit 1 }
		Say "Setting up the server..."
		ssh @ssh $target "rm -rf ~/boogawise-deploy ~/deploy && tar -xzf ~/boogawise-deploy.tgz && rm ~/boogawise-deploy.tgz && mv ~/deploy ~/boogawise-deploy && sudo bash ~/boogawise-deploy/setup.sh; s=`$?; rm -rf ~/boogawise-deploy ~/boogawise-deploy.tgz; exit `$s"
		$ok = $LASTEXITCODE -eq 0
		if (-not $ok) { Say "Setup on the server failed (see above)." Red; exit 1 }

		# From now on the site lives there: remember it (host.bat checks), and
		# point the name at it.
		$file = Join-Path $Root "settings.env"
		$lines = @(Get-Content $file | Where-Object { $_ -notmatch '^\s*HOSTED_ON\s*=' })
		$lines += "HOSTED_ON=$target"
		Set-Content -Path $file -Value $lines -Encoding ascii
		$ducks = @(Get-Sites $cfg | Where-Object { $_.EndsWith(".duckdns.org") })
		if ($ducks.Count -gt 0) {
			$ip = Update-DuckDns $cfg $address
			if ($ip) { Say "DuckDNS: $($ducks -join ', ') -> $ip" }
		}
		Say ""
		Say "  Live at https://$domain (on $address)" Green
		Say "  - The cloud's own firewall must let TCP 80 and 443 in." Green
		Say "  - The first visit can take a minute: the server gets its HTTPS certificate." Green
		Say "  - Your data moved there; this PC's copy stays as it was. Don't run host.bat any more." Green
		Say "  - Update later: run deploy $target" Green
		Say ""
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
		if (Test-Filled $cfg["HOSTED_ON"]) {
			Say "Boogawise runs on $($cfg['HOSTED_ON']) now (run deploy). Hosting here as well would point the name back to this PC and split the data." Red
			Say "To host on this PC again, delete the HOSTED_ON line from settings.env (and copy the data back first)." Red
			exit 1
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
		$ducks = @(Get-Sites $cfg | Where-Object { $_.EndsWith(".duckdns.org") })
		if ($ducks.Count -gt 0) {
			if (-not (Test-Filled $cfg["DUCKDNS_TOKEN"])) {
				Say "settings.env: set DUCKDNS_TOKEN (top of duckdns.org) so your name keeps following your home IP." Yellow
			} else {
				$ip = Update-DuckDns $cfg
				if ($ip) { Say "DuckDNS: $($ducks -join ', ') -> $ip" }
			}
		}
		$fwArgs = 'advfirewall firewall add rule name="boogawise web" dir=in action=allow protocol=TCP localport=80,443'
		# (A rule made before the app was renamed is called "splitbooga web": it does the same.)
		$fwRule = { Get-NetFirewallRule -DisplayName "boogawise web*", "splitbooga web*" -ErrorAction SilentlyContinue }
		if (-not (& $fwRule)) {
			Say "Windows Firewall: allowing ports 80 + 443 (click Yes on the Windows prompt)..." Yellow
			try { Start-Process netsh -ArgumentList $fwArgs -Verb RunAs -Wait -WindowStyle Hidden } catch { }
			if (& $fwRule) {
				Say "Windows Firewall: ports 80 + 443 allowed." Green
			} else {
				Say "Firewall rule not added. In an *Administrator* terminal run:" Red
				Say "  netsh $fwArgs" Red
			}
		}
		Ensure-WebBuild
		foreach ($port in 8080, 8081) {
			if (Test-PortBusy $port) { Say "Port $port is busy: close the other boogawise window (the dev server) first, then try again." Red; exit 1 }
		}
		$env:GOOGLE_CLIENT_ID = $cfg["GOOGLE_CLIENT_ID"]
		$env:GOOGLE_CLIENT_SECRET = $cfg["GOOGLE_CLIENT_SECRET"]
		$env:PUBLIC_URL = "https://$domain"
		$sites = @(Get-Served $cfg)
		$env:OLD_PUBLIC_URLS = (@($sites | Select-Object -Skip 1) | ForEach-Object { "https://$_" }) -join ","
		$env:BOOGAWISE_DOMAIN = $domain
		Remove-Item Env:BOOGAWISE_OLD_SITES, Env:BOOGAWISE_ONLY_FROM, Env:BOOGAWISE_PROXIES -ErrorAction SilentlyContinue
		if ($sites.Count -gt 1) { $env:BOOGAWISE_OLD_SITES = @($sites | Select-Object -Skip 1) -join ", " }
		$proxied = Test-Proxied $domain
		if ($proxied) {
			$env:BOOGAWISE_PROXIES = @(Get-CloudflareRanges) -join " "
			$env:BOOGAWISE_ONLY_FROM = "127.0.0.1/32 ::1/128 " + $env:BOOGAWISE_PROXIES
		}
		$env:BOOGAWISE_WEB_ROOT = (Join-Path $Root "build\web") -replace '\\', '/'
		$backup = Get-BackupSettings $cfg
		$env:BACKUP_DIR = $backup.Dir
		$env:BACKUP_PASSWORD = $backup.Password
		Say "Daily encrypted backups go to $($backup.Dir)"
		$env:PUSH_KEY = Get-PushKey $cfg
		Set-EmailEnv $cfg
		Say "Starting the server (Google sign-in, data in %APPDATA%\Godot\app_userdata\Boogawise\server)..."
		Start-Godot @("--headless", "--path", $Root, "--", "--server", "--bind=127.0.0.1", "--data=user://server") | Out-Null
		if (-not (Wait-Http "http://127.0.0.1:8081/healthz" 30)) { Say "Server didn't start." Red; Stop-All; exit 1 }
		# (Caddy has no business with the server's secrets.)
		Remove-Item Env:GOOGLE_CLIENT_SECRET, Env:BACKUP_PASSWORD, Env:PUSH_KEY, Env:RESEND_API_KEY -ErrorAction SilentlyContinue
		Say "Starting Caddy for https://$domain (first start fetches the certificate; allow it in Windows Firewall if asked)..."
		$p = Start-Process -FilePath $caddy -ArgumentList "run --config `"$Root\deploy\Caddyfile.windows`" --adapter caddyfile" -NoNewWindow -PassThru
		$script:Procs += $p
		$lan = Get-LanIp
		Say ""
		Say "  Live at https://$domain" Green
		foreach ($old in @($sites | Select-Object -Skip 1)) { Say "  (and still at https://$old, its old address)" Green }
		if ($proxied) {
			Say "  Cloudflare's proxy is ON: $domain only lets Cloudflare in (in Cloudflare, SSL/TLS must be Full (strict))" Green
		} elseif ($null -eq $proxied) {
			Say "  Couldn't look up whether Cloudflare's proxy is on: $domain is open to everyone until host.bat is started again" Yellow
		}
		Say "  Checklist:" Green
		Say "   - router forwards TCP 80 and 443 to this PC ($lan)" Green
		Say "   - Google client has redirect URI https://$domain/auth/google/callback" Green
		Say "   - test from a phone with Wi-Fi OFF (mobile data): https://$domain" Green
		Say "   - keep this PC awake (Settings > Power: Sleep = Never)" Green
		Say "  Sign-ins and refused requests: %APPDATA%\Godot\app_userdata\Boogawise\server\security.log" Green
		Say "  Ctrl+C to stop." Green
		Say ""
		$script:Proxied = [bool]$proxied
		$script:NextDuck = (Get-Date).AddMinutes(5)
		Wait-Forever {
			if ((Get-Date) -ge $script:NextDuck) {
				$script:NextDuck = (Get-Date).AddMinutes(5)
				Update-DuckDns $cfg | Out-Null
				$now = Test-Proxied $domain
				if ($null -ne $now -and $now -ne [bool]$script:Proxied) {
					$script:Proxied = $now
					if ($now) { Say "Cloudflare's proxy is on now. Start host.bat again, so only Cloudflare can reach $domain." Yellow }
					else { Say "Cloudflare's proxy is off now. Start host.bat again, or nobody can reach $domain." Red }
				}
			}
		}
	}

	default {
		Get-Content $PSCommandPath | Select-Object -Skip 1 -First 15
	}
}
