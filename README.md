# pdm

A parallel download manager in two small scripts:

- **`pdm.sh`** for Linux and macOS (bash and curl)
- **`pdm.bat`** for Windows, all the way back to **Windows XP**, with nothing to install

Both split a file into chunks, download them over several connections at once, and join them at the end. Interrupt a download at any point and run the same command again to resume it.

## Features

- **Parallel chunks:** many servers limit the speed of each connection, so several connections finish sooner.
- **Resume:** finished chunks are kept, and partial chunks continue from the byte where they stopped.
- **Progress bars:** for the download (speed and time left) and for joining the chunks.
- **Handles awkward servers:**
  - Servers that drop connections or say they're busy (HTTP 503) are retried automatically.
  - Servers that don't support partial downloads fall back to a single connection.
  - A server that claims to support partial downloads but then ignores them makes pdm stop, rather than save a corrupt file.
- **Redirects:** links that redirect are followed. Each request goes through the original link again, so short-lived signed download links keep working.
- **File names:** taken from the server's `Content-Disposition` header (including `filename*=UTF-8''…`) or from the URL. `%20` and other escapes are decoded and query strings are dropped.
- **Safety:**
  - Never overwrites an existing file.
  - Refuses to resume if the file on the server changed size.
  - Can verify a SHA-256 checksum.
- **Scriptable:** `-y` (`/y` on Windows) answers nothing interactively, and the exit codes are meaningful.
- **Windows extras:** a small window to paste the URL (pre-filled from the clipboard), and a fallback to plain `http://` on old Windows versions whose HTTPS is too old for a site. pdm always asks before falling back.

## Linux and macOS: `pdm.sh`

```bash
./pdm.sh https://example.com/big.iso
./pdm.sh -n 16 -o ubuntu.iso -d ~/Downloads -s <sha256> -y -c https://example.com/big.iso
```

| Option | Meaning |
|---|---|
| `-n N` | Parallel chunks (default 8, max 64) |
| `-o NAME` | Save as `NAME` |
| `-d DIR` | Save into `DIR` (default: current directory) |
| `-s SHA256` | Verify the finished file |
| `-y` | Don't ask anything; use the defaults |
| `-c` | Delete the chunk folder after a successful download |
| `-h` | Help |

Anything you leave out is asked for, unless `-y` is set. `./pdm.sh URL 16` also works as a short form for `-n 16`.

Needs bash 3.2 or newer and curl.

## Windows: `pdm.bat`

Double-click it and paste a URL, or run it from a command prompt:

```bat
pdm.bat "https://example.com/big.iso"
pdm.bat /n 16 /o big.iso /d C:\Downloads /y /c "https://example.com/big.iso"
```

The options are the same as `pdm.sh`, written `/n 16`, `-n 16` or `/n:16`. Put the URL in quotes when it contains `&` or `%`.

**How it works:**
- It's a batch file with JScript inside, run by Windows' own `cscript`.
- It downloads with the built-in WinHttp, so there's no curl to install.
- Each connection is a separate process that fetches 1 MB blocks. Each block is saved under a temporary name and only renamed when it's complete.
- `copy /b` joins the blocks at the end.

**On Windows XP:**
- XP's WinHttp only speaks TLS 1.0, and many HTTPS sites refuse that. pdm offers to retry those over plain `http://`, which only works if the site still serves plain HTTP. It always asks first, because plain HTTP isn't encrypted.
- XP has no SHA-256 tool, so `/s` can't be checked there. pdm says so and carries on.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Downloaded (and verified, if a SHA-256 was given) |
| 1 | Failed. Chunks are kept, so running the same command again resumes. |
| 2 | Bad usage |
| 130 | Interrupted (`pdm.sh` only) |

## How resuming works

Chunks are kept next to the output file, in a hidden folder named `.<name>.parts`. This folder holds:
- the chunks themselves
- a small `meta` file with the file's size
- `errors.log`, with the reason for each retry

Run the same command again and pdm picks up where it stopped. If the file on the server changed size in the meantime, pdm refuses to mix old and new pieces and tells you to move the folder away.

## A note on servers that limit connections

Some download sites allow only one download at a time per visitor, or cap the total speed. Extra connections don't help there, and such a site usually answers them with HTTP 503. pdm reports that and stops, rather than hammering the server. Please respect a site's limits.

## Tests

`tests/testserver.py` is a small local web server that imitates every case pdm has to handle:
- normal partial downloads
- no range support
- servers that lie about range support
- dropped connections
- busy (503) replies
- redirects
- expiring signed links
- `Content-Disposition` names
- error codes
- slow transfers, for interrupt tests

```bash
tests/run-tests.sh          # 30 cases against the local server
tests/run-tests.sh --net    # plus a real GitHub release download
```

On Windows, start the server on any machine the Windows box can reach, then:

```bat
tests\run-tests.bat http://<server>:8099
```

XP can't compute SHA-256, so each Windows run writes `tests\work\run-<time>\manifest.txt`. Check it on the server's machine:

```bash
tests/verify-manifest.sh /path/to/tests/work/run-<time>/manifest.txt
```

## License

MIT
