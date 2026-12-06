@if (@CodeSection == @Batch) @then
@echo off
rem pdm.bat - resumable downloader that fetches a file in parallel chunks.
rem
rem Usage: pdm.bat [options] [URL] [CHUNKS]
rem   /n N       parallel connections (default 8, max 32)
rem   /o NAME    save as NAME (default: name from the server or the URL)
rem   /d DIR     save into DIR (default: current folder)
rem   /s SHA256  verify the finished file (needs Windows 7 or newer)
rem   /y         don't ask anything; use the defaults
rem   /c         delete the block folder after a successful download
rem   /h         show this help (also /?)
rem Options can also be written as -n 8 or /n:8. Put the URL in quotes when it
rem contains an ampersand or percent sign. Without a URL a small window opens.
rem Run it again with the same URL and name to resume: finished blocks are kept.
rem
rem Exit codes: 0 done, 1 failed, 2 bad usage.
rem Needs nothing extra: it uses Windows' built-in WinHttp, so it runs on XP.
rem XP's WinHttp only speaks TLS 1.0; for HTTPS sites that refuse it, pdm
rem offers to retry over plain http://.
cscript //nologo //E:JScript "%~f0" %*
exit /b %errorlevel%
@end

var sh = new ActiveXObject("WScript.Shell");
var fso = new ActiveXObject("Scripting.FileSystemObject");
var out = WScript.StdOut;
var args = WScript.Arguments;

function trim(s) { return String(s).replace(/^\s+|\s+$/g, ""); }
// Console output; characters the console code page can't show become "?".
function say(s) {
    try { out.Write(s); } catch (e) { out.Write(String(s).replace(/[^\x20-\x7e\r\n]/g, "?")); }
}
function sayln(s) { say((s === undefined ? "" : s) + "\r\n"); }
function q(s) { return '"' + s + '"'; }
function fsize(p) { return fso.FileExists(p) ? fso.GetFile(p).Size : 0; }
function pad(n, w) { var s = String(n); while (s.length < w) s = "0" + s; return s; }
function errText(e) { return trim(e.message || e.description || String(e)); }
function human(b) {
    var u = ["B", "KB", "MB", "GB", "TB"], i = 0;
    while (b >= 1024 && i < 4) { b /= 1024; i++; }
    return i == 0 ? b + " B" : b.toFixed(1) + " " + u[i];
}
function bar(p) {
    var n = Math.floor(p * 20 / 100), s = "";
    for (var i = 0; i < 20; i++) s += i < n ? "#" : "-";
    return s;
}
// Rewrites the current console line; kept under 79 columns so XP's 80-column
// console does not wrap it onto a new line.
function line(s) {
    s = s.substr(0, 78);
    while (s.length < 78) s += " ";
    say("\r" + s);
}

function newReq(url) {
    var r = new ActiveXObject("WinHttp.WinHttpRequest.5.1");
    r.SetTimeouts(30000, 30000, 30000, 120000);
    // Enable TLS 1.0-1.2 where Windows has them (7 and newer); XP ignores this.
    try { r.Option(9) = 0x80 | 0x200 | 0x800; } catch (e) {}
    r.Open("GET", url, false);
    r.SetRequestHeader("User-Agent", "pdm/1.0");
    return r;
}
function header(r, name) { try { return r.GetResponseHeader(name); } catch (e) { return ""; } }
// Appends a response body to a file and returns how many bytes it added.
function appendBody(body, path) {
    var st = new ActiveXObject("ADODB.Stream");
    st.Type = 1; st.Open();
    if (fso.FileExists(path)) st.LoadFromFile(path);
    st.Position = st.Size;
    var before = st.Size;
    try { if (body != null) st.Write(body); } catch (e) {}
    var n = st.Size - before;
    st.SaveToFile(path, 2); st.Close();
    return n;
}
function saveBody(body, path) {
    var st = new ActiveXObject("ADODB.Stream");
    st.Type = 1; st.Open();
    if (body != null) st.Write(body);
    var n = st.Size;
    st.SaveToFile(path, 2); st.Close();
    return n;
}
function blockName(b) { return "b" + pad(b, 6); }
function logError(dir, msg) {
    try {
        var lg = fso.OpenTextFile(fso.BuildPath(dir, "errors.log"), 8, true);
        lg.WriteLine(new Date() + "  " + msg);
        lg.Close();
    } catch (e) {}
}

// Worker mode: started by the main script, one process per connection.
// Worker k downloads blocks k, k+n, k+2n, ... and skips blocks already on disk.
// A block grows in a .tmp file until complete, then is renamed, so a block cut
// short (dropped connection, Ctrl+C) continues from where it stopped.
// Exit 2 means retrying is pointless.
if (args.length > 0 && args(0) == "/worker") {
    var wDir = args(1), wUrl = args(2), wTotal = parseFloat(args(3)), wBlock = parseFloat(args(4));
    var wK = parseInt(args(5), 10), wN = parseInt(args(6), 10);
    var wCount = Math.ceil(wTotal / wBlock);
    for (var b = wK; b < wCount; b += wN) {
        var f = fso.BuildPath(wDir, blockName(b)), tmp = f + ".tmp";
        if (fso.FileExists(f)) continue;
        var from = b * wBlock, to = Math.min(from + wBlock, wTotal) - 1, want = to - from + 1;
        var fails = 0;
        while (true) {
            var have = fsize(tmp);
            if (have > want) { fso.DeleteFile(tmp); have = 0; }
            if (have == want) { fso.MoveFile(tmp, f); break; }
            if (fails >= 5) WScript.Quit(1);
            try {
                var r = newReq(wUrl);
                r.SetRequestHeader("Range", "bytes=" + (from + have) + "-" + to);
                r.Send();
                var whole = r.Status == 200 && from + have == 0 && to == wTotal - 1;
                if (r.Status == 200 && !whole) {
                    logError(wDir, "block " + b + ": the server ignored the range request (HTTP 200)");
                    WScript.Quit(2);
                }
                if (r.Status == 401 || r.Status == 403 || r.Status == 404 || r.Status == 410) {
                    logError(wDir, "block " + b + ": the server refused it (HTTP " + r.Status + ")");
                    WScript.Quit(2);
                }
                if (r.Status != 206 && !whole) throw new Error("HTTP " + r.Status);
                var n = appendBody(r.ResponseBody, tmp);
                if (n == 0) throw new Error("no data received");
                // Progress was made, so a cut-short reply is not a failure.
                fails = 0;
                if (have + n < want) logError(wDir, "block " + b + ": connection ended after " + n + " bytes; continuing");
            } catch (e) {
                fails++;
                logError(wDir, "block " + b + ": " + errText(e));
                WScript.Sleep(2000 * fails);
            }
        }
    }
    WScript.Quit(0);
}

// ---- Options ----
var URL = "", CHUNKS = "", NAME = "", DEST = "", WANT_SUM = "", YES = false, CLEAN = false, pos = [];
function usage() {
    var lines = fso.OpenTextFile(WScript.ScriptFullName, 1).ReadAll().split("\n");
    for (var i = 2; i < lines.length && !/^cscript/.test(lines[i]); i++)
        sayln(lines[i].replace(/\r$/, "").replace(/^rem ?/, ""));
}
function finish(code) {
    // Keep a double-clicked window open long enough to read the result.
    if (!YES) { say("\r\nPress Enter to close."); try { WScript.StdIn.ReadLine(); } catch (e) {} }
    WScript.Quit(code);
}
function fail(msg) { sayln(""); sayln(msg); finish(1); }
function badUsage(msg) { sayln(msg); WScript.Quit(2); }

for (var i = 0; i < args.length; i++) {
    var a = args(i), m = /^[\/-]([a-z?])(?::(.*))?$/i.exec(a);
    if (!m || /^[a-z]+:\/\//i.test(a)) { pos.push(a); continue; }
    var opt = m[1].toLowerCase(), val = m[2];
    if (opt == "?" || opt == "h") { usage(); WScript.Quit(0); }
    if (opt == "y") { YES = true; continue; }
    if (opt == "c") { CLEAN = true; continue; }
    if ("nods".indexOf(opt) < 0) badUsage("Unknown option " + a + " (see /?).");
    if (val === undefined || val === "") {
        if (i + 1 >= args.length) badUsage("Option " + a + " needs a value.");
        val = args(++i);
    }
    if (opt == "n") CHUNKS = val;
    if (opt == "o") NAME = val;
    if (opt == "d") DEST = val;
    if (opt == "s") WANT_SUM = val;
}
if (pos.length > 0) URL = pos[0];
if (pos.length > 1 && CHUNKS == "") CHUNKS = pos[1];

function ask(prompt, def) {
    if (YES) return def;
    say(prompt);
    var a = trim(WScript.StdIn.ReadLine());
    return a == "" ? def : a;
}

// Shows a small window with a URL text box and a connections box, using the
// built-in mshta. Returns [url, chunks], [] if cancelled, or null if it could not be shown.
function urlDialog(url, chunks) {
    var tmpDir = fso.GetSpecialFolder(2).Path;
    var hta = fso.BuildPath(tmpDir, "pdm-dialog.hta");
    var res = fso.BuildPath(tmpDir, "pdm-dialog.txt");
    function js(s) { return String(s).replace(/\\/g, "\\\\").replace(/"/g, '\\"'); }
    var html =
        '<html><head><title>pdm - download a file</title>\n' +
        '<hta:application applicationname="pdm" border="dialog" maximizebutton="no" minimizebutton="no" scroll="no" singleinstance="yes"/>\n' +
        '<script language="javascript">\n' +
        'var W = 640, H = 220;\n' +
        'window.resizeTo(W, H); window.moveTo((screen.availWidth - W) / 2, (screen.availHeight - H) / 2);\n' +
        'function done(ok) {\n' +
        '  var f = new ActiveXObject("Scripting.FileSystemObject").CreateTextFile("' + js(res) + '", true, true);\n' +
        '  if (ok) f.Write(document.getElementById("u").value + "\\n" + document.getElementById("n").value);\n' +
        '  f.Close(); window.close();\n' +
        '}\n' +
        'window.onload = function () {\n' +
        '  var u = document.getElementById("u");\n' +
        '  if (u.value == "") { try { var c = window.clipboardData.getData("Text");\n' +
        '    if (c && /^(https?|ftp):\\/\\//i.test(c)) u.value = c; } catch (e) {} }\n' +
        '  u.focus(); u.select();\n' +
        '};\n' +
        'document.onkeydown = function () { if (event.keyCode == 13) done(true); if (event.keyCode == 27) done(false); };\n' +
        '</script></head>\n' +
        '<body style="font: 9pt Tahoma; background: buttonface; margin: 12px">\n' +
        'URL to download:<br><input id="u" style="width: 100%" value="' + url.replace(/&/g, "&amp;").replace(/"/g, "&quot;") + '"><br><br>\n' +
        'Parallel connections: <input id="n" size="4" value="' + chunks + '">\n' +
        '<div style="text-align: right; margin-top: 12px">\n' +
        '<button onclick="done(true)" style="width: 90px">Download</button>&nbsp;\n' +
        '<button onclick="done(false)" style="width: 90px">Cancel</button></div>\n' +
        '</body></html>\n';
    try {
        var f = fso.CreateTextFile(hta, true);
        f.Write(html); f.Close();
        if (fso.FileExists(res)) fso.DeleteFile(res);
        sh.Run("mshta.exe " + q(hta), 1, true);
    } catch (e) { return null; }
    if (!fso.FileExists(res)) return null;
    var r = fso.OpenTextFile(res, 1, false, -1);
    var txt = r.AtEndOfStream ? "" : r.ReadAll();
    r.Close();
    try { fso.DeleteFile(res); fso.DeleteFile(hta); } catch (e) {}
    if (txt == "") return [];
    var parts = txt.split("\n");
    return [trim(parts[0]), trim(parts[1] || "")];
}

if (URL == "") {
    if (YES) badUsage("A URL is required with /y.");
    var d = urlDialog(URL, CHUNKS || "8");
    if (d != null && d.length == 0) fail("Cancelled.");
    if (d != null) { URL = d[0]; if (d[1] != "") CHUNKS = d[1]; }
    // Console fallback if the window could not be shown or the URL was left empty.
    while (URL == "") URL = ask("URL to download: ", "");
}
if (CHUNKS == "") CHUNKS = "8";
if (!/^\d+$/.test(CHUNKS)) badUsage("The number of connections must be a number.");
CHUNKS = Math.max(1, Math.min(32, parseInt(CHUNKS, 10)));
DEST = DEST == "" ? sh.CurrentDirectory : fso.GetAbsolutePathName(DEST);
if (!fso.FolderExists(DEST)) badUsage("Folder " + DEST + " does not exist.");

// ---- Probe: ask for the first byte to learn the size, range support and name ----
var pr = null, probeTries = 0;
while (pr == null) {
    sayln("Checking " + URL + " ...");
    try {
        pr = newReq(URL);
        pr.SetRequestHeader("Range", "bytes=0-0");
        pr.Send();
        if (pr.Status >= 500 && probeTries < 3) {
            probeTries++;
            sayln("Server busy (HTTP " + pr.Status + "), retrying in " + (5 * probeTries) + "s ...");
            WScript.Sleep(5000 * probeTries);
            pr = null;
        }
    } catch (e) {
        pr = null;
        sayln("Could not reach the URL: " + errText(e));
        if (!/^https:/i.test(URL) || YES) fail("Giving up.");
        sayln("This Windows may not support the site's HTTPS security.");
        if (!/^y/i.test(ask("Retry over plain http:// (not encrypted)? [y/N]: ", "n"))) fail("Giving up.");
        URL = "http://" + URL.substr(8);
    }
}

var total = "", m;
var cr = header(pr, "Content-Range");
if ((m = /\/(\d+)\s*$/.exec(cr))) total = parseFloat(m[1]);
var empty = pr.Status == 416 && total === 0;
if (pr.Status >= 400 && !empty) {
    // Show enough of the reply to tell who refused the request and why.
    var info = "The server refused the request (HTTP " + pr.Status + " " + pr.StatusText + ").";
    var hs = ["Server", "Via", "Retry-After"];
    for (var i = 0; i < hs.length; i++) if (header(pr, hs[i]) != "") info += "\r\n  " + hs[i] + ": " + header(pr, hs[i]);
    if (pr.Status == 503) info += "\r\nIt may be busy, or limiting how many downloads you can run at once; try again later.";
    fail(info);
}
var eff = URL;
try { eff = pr.Option(1); } catch (e) {}
if (eff && eff != URL) sayln("Redirected to " + eff);

if (NAME == "") {
    var cd = header(pr, "Content-Disposition");
    // RFC 5987 filename*=UTF-8''name wins over plain filename=.
    if ((m = /filename\*\s*=\s*[^']*'[^']*'([^;]+)/i.exec(cd))) NAME = trim(m[1]);
    else if ((m = /filename\s*=\s*"?([^";]+)"?/i.exec(cd))) NAME = trim(m[1]);
    else {
        NAME = eff.split("#")[0].split("?")[0];
        NAME = NAME.substr(NAME.lastIndexOf("/") + 1);
    }
    try { NAME = decodeURIComponent(NAME); } catch (e) {}
    NAME = NAME.substr(Math.max(NAME.lastIndexOf("/"), NAME.lastIndexOf("\\")) + 1);
    NAME = NAME.replace(/[:*?"<>|]/g, "_");
    if (NAME == "" || NAME == "." || NAME == "..") NAME = "download.bin";
    NAME = ask("Save as [" + NAME + "]: ", NAME);
}
var OUT = fso.BuildPath(DEST, NAME);
var PARTS = fso.BuildPath(DEST, "." + NAME + ".parts");
if (fso.FileExists(OUT)) fail(OUT + " already exists; pick another name (/o) or move it away first.");

function verify() {
    if (WANT_SUM == "") WANT_SUM = ask("Expected SHA-256 to verify (Enter to skip): ", "");
    if (WANT_SUM == "") return true;
    // certutil can hash files from Windows 7 on; XP has no tool for it at all.
    var gotSum = "";
    try {
        var ho = sh.Exec("certutil -hashfile " + q(OUT) + " SHA256").StdOut.ReadAll().split("\n");
        if (ho.length > 1) gotSum = trim(ho[1]).replace(/ /g, "").toLowerCase();
    } catch (e) {}
    if (!/^[0-9a-f]{64}$/.test(gotSum)) {
        sayln("Can't check SHA-256 on this Windows (XP has no tool for it); check it on another machine.");
        return true;
    }
    if (gotSum == WANT_SUM.toLowerCase()) { sayln("SHA-256 OK"); return true; }
    sayln("SHA-256 MISMATCH: got " + gotSum);
    return false;
}

if (empty) {
    fso.CreateTextFile(OUT, false).Close();
    sayln("Saved " + OUT + " (empty file)");
    finish(verify() ? 0 : 1);
}
if (pr.Status != 206 || total === "") {
    // The server ignored the range request, so the probe already holds the whole file.
    sayln("Server does not support ranged downloads; saved in a single piece.");
    saveBody(pr.ResponseBody, OUT);
    sayln("Saved " + OUT + " (" + human(fsize(OUT)) + ")");
    finish(verify() ? 0 : 1);
}

// ---- Parallel download in blocks ----
// Blocks of 1 MB, growing so that big files stay under ~2000 blocks.
var MB = 1048576;
// Small files are split evenly across the connections instead.
var BLOCK = Math.min(MB, Math.ceil(total / CHUNKS));
if (total > 2000 * MB) BLOCK = Math.ceil(total / 2000 / MB) * MB;
var COUNT = Math.ceil(total / BLOCK);
if (CHUNKS > COUNT) CHUNKS = COUNT;

if (!fso.FolderExists(PARTS)) fso.CreateFolder(PARTS);
var meta = fso.BuildPath(PARTS, "meta.txt");
if (fso.FileExists(meta)) {
    var mt = fso.OpenTextFile(meta, 1).ReadAll().split("\n");
    if (parseFloat(mt[0]) != total)
        fail("The file on the server changed size (" + parseFloat(mt[0]) + " -> " + total + ").\r\nMove or remove " + PARTS + " before downloading it again.");
    BLOCK = parseFloat(mt[1]);
    COUNT = Math.ceil(total / BLOCK);
    if (CHUNKS > COUNT) CHUNKS = COUNT;
    sayln("Resuming: finished blocks are kept.");
} else {
    var mf = fso.CreateTextFile(meta, true);
    mf.Write(total + "\n" + BLOCK + "\n");
    mf.Close();
}
sayln("Size: " + human(total) + " in " + COUNT + " blocks of " + human(BLOCK) + ", " + CHUNKS + " connections");
sayln("  -> " + OUT);

function blockBytes(b) { return Math.min(BLOCK, total - b * BLOCK); }
function blockFile(b) { return fso.BuildPath(PARTS, blockName(b)); }
var errlog = fso.BuildPath(PARTS, "errors.log");
function lastError() {
    try {
        var l = fso.OpenTextFile(errlog, 1).ReadAll().replace(/\s+$/, "").split("\n");
        return l[l.length - 1].replace(/^.*?  /, "");
    } catch (e) { return ""; }
}
// Workers use the original URL, so a link that redirects to a short-lived
// signed address gets a fresh one on every request.
var workerCmd = "cscript //nologo //E:JScript " + q(WScript.ScriptFullName) + " /worker " + q(PARTS) + " " + q(URL) +
                " " + total + " " + BLOCK + " ";
var done = [], W = [], TRIES = [];
for (var b = 0; b < COUNT; b++) done[b] = false;
for (var k = 0; k < CHUNKS; k++) { W[k] = null; TRIES[k] = 0; }
function workerFinished(k) {
    for (var b = k; b < COUNT; b += CHUNKS) if (!done[b]) return false;
    return true;
}
function stopWorkers() { for (var k = 0; k < CHUNKS; k++) try { if (W[k] && W[k].Status == 0) W[k].Terminate(); } catch (e) {} }

sayln("Downloading:");
var t0 = new Date().getTime(), base = -1;
while (true) {
    var have = 0, complete = 0;
    for (b = 0; b < COUNT; b++) {
        if (!done[b] && fso.FileExists(blockFile(b))) done[b] = true;
        if (done[b]) { have += blockBytes(b); complete++; }
    }
    for (k = 0; k < CHUNKS; k++) {
        if (workerFinished(k)) continue;
        if (W[k] == null || W[k].Status != 0) {
            if (W[k] != null && W[k].ExitCode == 2) {
                stopWorkers();
                fail(lastError() + "\r\nBlocks kept in " + PARTS);
            }
            if (TRIES[k] >= 20) { stopWorkers(); fail("Downloads keep failing: " + lastError() + "\r\nBlocks kept in " + PARTS); }
            TRIES[k]++;
            W[k] = sh.Exec(workerCmd + k + " " + CHUNKS);
        }
    }
    if (base < 0) base = have;
    var el = Math.max(1, (new Date().getTime() - t0) / 1000);
    var speed = (have - base) / el;
    var pct = Math.floor(have * 100 / total);
    var eta = speed > 0 ? Math.round((total - have) / speed) + "s" : "--";
    line("[" + bar(pct) + "] " + pct + "% " + human(have) + "/" + human(total) +
         " " + human(Math.round(speed)) + "/s ETA " + eta + " " + complete + "/" + COUNT);
    if (complete == COUNT) break;
    WScript.Sleep(1000);
}
sayln("");

// ---- Join the blocks in groups with copy /b; listing the output file first
// makes copy append to it ----
var startDir = sh.CurrentDirectory;
sh.CurrentDirectory = PARTS;
var joined = "joined.tmp", GROUP = 25, names;
sayln("Joining:");
for (var g = 0; g < COUNT; g += GROUP) {
    names = [];
    for (b = g; b < Math.min(g + GROUP, COUNT); b++) names.push(blockName(b));
    var rc = sh.Run("cmd /c copy /b " + (g == 0 ? "" : joined + "+") + names.join("+") + " " + joined + " >nul", 0, true);
    if (rc != 0) { sh.CurrentDirectory = startDir; fail("Join failed (copy exit " + rc + "); blocks kept in " + PARTS); }
    var jsz = fsize(fso.BuildPath(PARTS, joined));
    pct = Math.floor(jsz * 100 / total);
    line("[" + bar(pct) + "] " + pct + "% " + human(jsz) + "/" + human(total));
}
sayln("");
sh.CurrentDirectory = startDir;
if (fsize(fso.BuildPath(PARTS, joined)) != total) fail("Joined size is wrong; blocks kept in " + PARTS);
fso.MoveFile(fso.BuildPath(PARTS, joined), OUT);
sayln("Saved " + OUT + " (" + human(total) + ")");

if (!verify()) fail("Blocks kept in " + PARTS);
if (CLEAN) { fso.DeleteFolder(PARTS, true); sayln("Block folder deleted."); }
else if (!YES && /^y/i.test(ask("Delete the block folder " + PARTS + "? [y/N]: ", "n"))) {
    fso.DeleteFolder(PARTS, true); sayln("Block folder deleted.");
} else sayln("Blocks kept in " + PARTS + (YES ? " (use /c to delete them automatically)." : ""));
finish(0);
