// Runs pdm.bat against the test server (tests/testserver.py) and checks every
// download case: exit code, output, file name and size.
//
// Usage: cscript //nologo tests\run-tests.js [BASE_URL]
//   BASE_URL defaults to http://127.0.0.1:8099. From a VM using QEMU's user
//   networking, the host's server is http://10.0.2.2:8099.
// Windows XP has no SHA-256 tool, so the runner writes work\run-<time>\manifest.txt
// (path relative to work|size per line); tests/verify-manifest.sh checks the content
// against the server on any machine that can see the files.

var sh = new ActiveXObject("WScript.Shell");
var fso = new ActiveXObject("Scripting.FileSystemObject");
var out = WScript.StdOut;
var HERE = fso.GetParentFolderName(WScript.ScriptFullName);
var PDM = fso.BuildPath(fso.GetParentFolderName(HERE), "pdm.bat");
var B = WScript.Arguments.length > 0 ? WScript.Arguments(0) : "http://127.0.0.1:8099";
// Each run gets its own folder, so runs never collide with earlier files.
var now = new Date();
function two(x) { return (x < 10 ? "0" : "") + x; }
var WORK = fso.BuildPath(HERE, "work");
if (!fso.FolderExists(WORK)) fso.CreateFolder(WORK);
WORK = fso.BuildPath(WORK, "run-" + now.getFullYear() + two(now.getMonth() + 1) + two(now.getDate()) +
                     "-" + two(now.getHours()) + two(now.getMinutes()) + two(now.getSeconds()));
var pass = 0, failed = 0, skipped = 0, n = 0;
var T, D, LOG, RC, ok, why, skip;

function say(s) {
    try { out.WriteLine(s); } catch (e) { out.WriteLine(String(s).replace(/[^\x20-\x7e]/g, "?")); }
}
function q(s) { return '"' + s + '"'; }
function fsize(p) { return fso.FileExists(p) ? fso.GetFile(p).Size : -1; }
function readFile(p) {
    try { var f = fso.OpenTextFile(p, 1); var s = f.AtEndOfStream ? "" : f.ReadAll(); f.Close(); return s; }
    catch (e) { return ""; }
}
function append(p, s) { var f = fso.OpenTextFile(p, 8, true); f.WriteLine(s); f.Close(); }
// The manifest is UTF-16 so file names outside the ANSI code page survive.
function appendU(p, s) { var f = fso.OpenTextFile(p, 8, true, -1); f.WriteLine(s); f.Close(); }

if (!fso.FolderExists(WORK)) fso.CreateFolder(WORK);
var RESULTS = fso.BuildPath(WORK, "results.txt");
var MANIFEST = fso.BuildPath(WORK, "manifest.txt");
fso.CreateTextFile(RESULTS, true).Close();
fso.CreateTextFile(MANIFEST, true, true).Close();

// Kills every running pdm process (the main script and its workers).
function killPdm() {
    var procs = GetObject("winmgmts:").ExecQuery("select * from Win32_Process where Name = 'cscript.exe'");
    for (var e = new Enumerator(procs); !e.atEnd(); e.moveNext()) {
        var p = e.item();
        if (p.CommandLine && p.CommandLine.indexOf("pdm.bat") >= 0) try { p.Terminate(); } catch (x) {}
    }
}

function t(name) {
    n++; T = name; ok = true; why = ""; skip = "";
    D = fso.BuildPath(WORK, (n < 10 ? "0" : "") + n);
    if (!fso.FolderExists(D)) fso.CreateFolder(D);
    LOG = fso.BuildPath(D, "log.txt");
}
// Runs pdm the way the batch header does, in the test's folder, and waits.
function run(argline) {
    var cmd = "cmd /c \"cscript //nologo //E:JScript " + q(PDM) + " /y " + argline + " > " + q(LOG) + " 2>&1\"";
    sh.CurrentDirectory = D;
    RC = sh.Run(cmd, 0, true);
    sh.CurrentDirectory = HERE;
}
// Starts pdm in the background, waits, then kills it, like pressing Ctrl+C.
function runAndKill(argline, seconds) {
    var cmd = "cmd /c \"cscript //nologo //E:JScript " + q(PDM) + " /y " + argline + " > " + q(LOG) + " 2>&1\"";
    sh.CurrentDirectory = D;
    sh.Run(cmd, 0, false);
    sh.CurrentDirectory = HERE;
    WScript.Sleep(seconds * 1000);
    killPdm();
    WScript.Sleep(1500);
}
function check(cond, reason) { if (ok && !cond) { ok = false; why = reason; } }
function rcIs(c) { check(RC == c, "exit code " + RC + ", expected " + c); }
function logHas(s) { check(readFile(LOG).indexOf(s) >= 0, "output lacks: " + s); }
function fileIs(name, size) {
    var p = fso.BuildPath(D, name);
    check(fsize(p) == size, name + " missing or wrong size (" + fsize(p) + ")");
    if (ok) appendU(MANIFEST, fso.GetFileName(D) + "\\" + name + "|" + size);
}
function noFile(name) { check(!fso.FileExists(fso.BuildPath(D, name)), name + " should not exist"); }
function done() {
    var line;
    if (skip) { skipped++; line = "SKIP  " + T + "  (" + skip + ")"; }
    else if (ok) { pass++; line = "PASS  " + T; }
    else {
        failed++; line = "FAIL  " + T + "  (" + why + ")";
        var l = readFile(LOG).replace(/\r(?!\n)/g, "\n").split("\n"), tail = l.slice(Math.max(0, l.length - 6));
        for (var i = 0; i < tail.length; i++) line += "\r\n      | " + tail[i].replace(/\r$/, "");
    }
    say(line);
    append(RESULTS, line);
}

say("Server: " + B);
say("Work folder: " + WORK);
var uniq = new Date().getTime();

t("8 connections, 5 MB");            run("/n 8 " + B + "/file/5242880");
rcIs(0); fileIs("5242880", 5242880); done();

t("1 connection");                   run("/n 1 " + B + "/file/1048576");
rcIs(0); fileIs("1048576", 1048576); done();

t("16 connections, 24 MB");          run("/n 16 " + B + "/file/25165824");
rcIs(0); fileIs("25165824", 25165824); done();

t("size not divisible");             run("/n 7 " + B + "/file/1000003");
rcIs(0); fileIs("1000003", 1000003); done();

t("more connections than bytes");    run("/n 8 " + B + "/file/5");
rcIs(0); fileIs("5", 5); done();

t("1-byte file");                    run("/n 4 " + B + "/file/1");
rcIs(0); fileIs("1", 1); done();

t("empty file");                     run(B + "/file/0");
rcIs(0); check(fsize(fso.BuildPath(D, "0")) == 0, "empty file not created"); done();

t("server without range support");   run("/n 8 " + B + "/norange/2097152");
rcIs(0); fileIs("2097152", 2097152); logHas("single piece"); done();

t("name from Content-Disposition");  run(B + "/cd/4096");
rcIs(0); fileIs("report final.bin", 4096); done();

t("name from filename* (UTF-8)");    run(B + "/cdstar/4096");
// Built from a char code: cscript reads this file in the ANSI code page.
rcIs(0); fileIs("na" + String.fromCharCode(0xEF) + "ve file.bin", 4096); done();

t("%-encoded name in URL");          run(q(B + "/file/4096/My%20File%20(v2).bin"));
rcIs(0); fileIs("My File (v2).bin", 4096); done();

t("query string stripped from name"); run(q(B + "/file/4096/data.bin?token=abc&x=1"));
rcIs(0); fileIs("data.bin", 4096); done();

t("/o and /d");                      fso.CreateFolder(fso.BuildPath(D, "out"));
run("/n 4 /o custom.bin /d out " + B + "/file/100000");
rcIs(0); fileIs("out\\custom.bin", 100000); done();

t("3 redirects");                    run("/n 4 " + B + "/redirect/3/file/300000/r.bin");
rcIs(0); fileIs("r.bin", 300000); logHas("Redirected to"); done();

t("flaky server (drops connections)"); run("/n 4 " + B + "/flaky/4194304");
rcIs(0); fileIs("4194304", 4194304); done();

t("busy server, then OK (503 x2)");  run("/n 4 " + q(B + "/busy/2/200000?run=" + uniq));
rcIs(0); fileIs("200000", 200000); logHas("Server busy"); done();

t("always busy (503)");              run(B + "/status/503");
rcIs(1); logHas("HTTP 503"); noFile("503"); done();

t("not found (404)");                run(B + "/status/404");
rcIs(1); logHas("HTTP 404"); noFile("404"); done();

t("server lies about ranges");       run("/n 4 " + B + "/liar/4194304");
rcIs(1); logHas("ignored the range"); noFile("4194304"); done();

t("unreachable server");             run("http://127.0.0.1:9/file/10");
rcIs(1); logHas("Could not reach"); done();

t("correct /s SHA-256");
var good = "";
try { var hr = new ActiveXObject("WinHttp.WinHttpRequest.5.1"); hr.Open("GET", B + "/sha/50000", false); hr.Send(); good = hr.ResponseText.replace(/\s+/g, ""); } catch (e) {}
run("/s " + good + " " + B + "/file/50000");
rcIs(0);
if (readFile(LOG).indexOf("Can't check") >= 0) skip = "no SHA-256 tool on this Windows";
else logHas("SHA-256 OK");
done();

t("wrong /s SHA-256");               run("/s 0000000000000000000000000000000000000000000000000000000000000000 " + B + "/file/50000");
if (readFile(LOG).indexOf("Can't check") >= 0) skip = "no SHA-256 tool on this Windows";
else { rcIs(1); logHas("MISMATCH"); }
done();

t("/c deletes blocks, /y keeps them"); run("/c /n 4 " + B + "/file/100000");
rcIs(0); check(!fso.FolderExists(fso.BuildPath(D, ".100000.parts")), "block folder left behind with /c");
run("/o kept.bin /n 4 " + B + "/file/100000");
check(fso.FolderExists(fso.BuildPath(D, ".kept.bin.parts")), "block folder missing without /c"); done();

t("refuses to overwrite");
var old = fso.CreateTextFile(fso.BuildPath(D, "x.bin"), true); old.Write("old"); old.Close();
run("/o x.bin " + B + "/file/1000");
rcIs(1); logHas("already exists"); check(fsize(fso.BuildPath(D, "x.bin")) == 3, "existing file changed"); done();

t("interrupt and resume");           runAndKill("/n 4 " + B + "/slow/8388608", 6);
check(fso.FolderExists(fso.BuildPath(D, ".8388608.parts")), "blocks not kept after the kill");
noFile("8388608");
run("/n 4 " + B + "/slow/8388608");
rcIs(0); fileIs("8388608", 8388608); logHas("Resuming"); done();

t("resume after the link expired");  runAndKill("/n 2 /o s.bin " + B + "/signed/8388608", 5);
run("/n 2 /o s.bin " + B + "/signed/8388608");
rcIs(0); fileIs("s.bin", 8388608); done();

t("file changed size between runs"); runAndKill("/n 4 /o c.bin " + B + "/slow/8388608", 4);
run("/n 4 /o c.bin " + B + "/file/5000000");
rcIs(1); logHas("changed size"); noFile("c.bin"); done();

t("bad /n value");                   run("/n abc " + B + "/file/10");
rcIs(2); done();

t("/y without a URL");               run("");
rcIs(2); done();

t("/? shows help");                  run("/?");
rcIs(0); logHas("Usage:"); done();

t("through the .bat file itself");
sh.CurrentDirectory = D;
RC = sh.Run("cmd /c \"" + q(PDM) + " /y /n 4 " + B + "/file/1000000 > " + q(LOG) + " 2>&1\"", 0, true);
sh.CurrentDirectory = HERE;
rcIs(0); fileIs("1000000", 1000000); done();

say("");
var summary = pass + " passed, " + failed + " failed, " + skipped + " skipped.";
say(summary);
append(RESULTS, summary);
say("Results: " + RESULTS);
say("Check file contents with: tests/verify-manifest.sh " + MANIFEST);
WScript.Quit(failed == 0 ? 0 : 1);
