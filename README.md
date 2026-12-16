# deBLOATazon

**Debloat Amazon Fire tablets over ADB. No root. Everything reversible.**

Fire tablets ship with Alexa, Prime Video, Kindle, lock-screen ads, cloud sync and a pile of
background services. On a tablet with 2 GB of RAM, that's most of the memory gone. deBLOATazon
turns them off in tiers, can stop Fire OS from updating itself, and writes an undo log for
every change so you can put anything back.

On a Fire 7 (2022) running Fire OS 8.3.3.8, the `chrome-only` tier took free memory from
about **560 MB to about 850 MB**.

> Not affiliated with or endorsed by Amazon. Amazon, Fire and Fire OS are trademarks of Amazon.com, Inc.
> You use this at your own risk; see [LICENSE](LICENSE).

---

## What it does (and doesn't)

- **Disables** apps with `pm disable-user`. Nothing is deleted, and nothing needs root.
- **Blocks Fire OS updates** by suspending the update apps, limiting their background running and
  restricting their background data.
- **Writes an undo log** (`backups/*.log`) for every run. `restore` replays it backwards.
- **Skips what Fire OS protects.** Some Amazon packages can't be disabled without root; the scripts try,
  report `[blocked]` and carry on. See [docs/FINDINGS.md](docs/FINDINGS.md).
- **Does not** replace the home screen, remove the lock-screen ads, root the tablet or install anything.
  Fire OS 8 blocks all of those without root. See [What Fire OS won't let you do](#what-fire-os-wont-let-you-do).

## Tested on

| Tablet | Model code | Fire OS | Result |
|---|---|---|---|
| Fire 7 (12th gen, 2022) | KFQUWI | 8.3.3.8 (Android 11) | All tiers and update block work |

Other Fire OS 8 tablets (Fire HD 8, HD 10, Max 11) use mostly the same packages and should work.
Please [report your tablet](../../issues/new?template=device-report.md) either way.

## The tiers

Each tier includes the ones before it. The full list, with what each package is, is in
[packages.txt](packages.txt) and [docs/PACKAGES.md](docs/PACKAGES.md).

| Tier | Turns off | Good for |
|---|---|---|
| `safe` | Alexa, Prime Video, Freevee, Amazon Music, Photos, Audible, Amazon Kids, Shopping, ads and telemetry | Anyone. Nothing the tablet needs. |
| `aggressive` | + Kindle, Amazon Appstore, Silk browser, Luna, Email, cloud sync and backup, Amazon search, home-screen recommendations, wallpapers | People who use Play Store and Chrome instead of Amazon's apps |
| `chrome-only` | + Calendar, Clock, Calculator, Contacts, Camera app, Gallery | A web or PWA test device, kiosk or reader that only needs a browser |

Always kept: the home screen, Settings, the keyboard, Wi-Fi, Files (the file picker web pages use),
the system WebView and everything needed to sign in and boot.

> **Before `aggressive`:** it turns off the Amazon Appstore. Install Google Play first if you want
> to keep installing apps.

---

## Setup

### 1. Turn on USB debugging on the tablet

1. **Settings → Device Options → About Fire Tablet** and tap **Serial Number** 7 times.
2. **Settings → Device Options → Developer Options** → turn on **USB debugging**.
3. Plug the tablet into your computer and unlock it. Tap **Allow** when it asks
   "Allow USB debugging?" (tick "Always allow from this computer").

### 2. Get ADB

ADB comes in Google's free [SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools).

- **Windows:** download the Windows zip and extract it **into this folder**, so you have
  `deBLOATazon\platform-tools\adb.exe`. Or put adb on your PATH.
- **macOS:** `brew install android-platform-tools`, or extract the Mac zip into this folder.
- **Linux:** `sudo apt install adb` (or your distro's package), or extract the Linux zip into this folder.

### 3. Check the tablet is seen

Windows (PowerShell):

```powershell
powershell -ExecutionPolicy Bypass -File .\deBLOATazon.ps1 status
```

macOS / Linux / Git Bash:

```bash
chmod +x deBLOATazon.sh
./deBLOATazon.sh status
```

> **Windows tip:** `-ExecutionPolicy Bypass` only applies to that one command. If you'd rather allow
> scripts permanently for your account: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, then
> right-click the .ps1 → Properties → **Unblock**.

---

## Usage

Always try a **dry run** first: it shows exactly what would change and changes nothing.

| What | Windows (PowerShell) | macOS / Linux |
|---|---|---|
| See the tablet and what's on | `.\deBLOATazon.ps1 status` | `./deBLOATazon.sh status` |
| List every package by tier | `.\deBLOATazon.ps1 list` | `./deBLOATazon.sh list` |
| Preview a tier | `.\deBLOATazon.ps1 debloat -Tier safe -DryRun` | `./deBLOATazon.sh debloat --tier safe --dry-run` |
| Debloat | `.\deBLOATazon.ps1 debloat -Tier aggressive` | `./deBLOATazon.sh debloat --tier aggressive` |
| Block Fire OS updates | `.\deBLOATazon.ps1 block-updates` | `./deBLOATazon.sh block-updates` |
| Allow updates again | `.\deBLOATazon.ps1 unblock-updates` | `./deBLOATazon.sh unblock-updates` |
| Undo one run | `.\deBLOATazon.ps1 restore -LogFile .\backups\<file>.log` | `./deBLOATazon.sh restore backups/<file>.log` |
| Re-enable a whole tier | `.\deBLOATazon.ps1 restore-all -Tier chrome-only` | `./deBLOATazon.sh restore-all --tier chrome-only` |

Options: `-Yes` / `--yes` skips the confirmation, `-Serial` / `--serial` picks a device when more
than one is plugged in, `-AdbPath` / `--adb` points at a specific adb.

Both scripts read the same `packages.txt` and write the same undo-log format, so a log made on
Windows can be restored from a Mac and the other way round.

**Restart the tablet after debloating.** Disabled apps keep their memory until a restart.

### Fire OS updates

Blocking updates stops Fire OS security fixes. Chrome and Play Store apps keep updating on their
own, so for a browser-only device the risk is small, but it's your call. An update that does get
through can turn some apps back on: just run `debloat` again.

---

## Undo and recovery

- **One run:** `restore` with that run's log from `backups/`.
- **Everything in a tier:** `restore-all -Tier chrome-only` re-enables every listed app, log or no log.
- **By hand:** `adb shell pm enable --user 0 <package>`. For a suspended app: `adb shell pm unsuspend --user 0 <package>`.
- **Last resort:** Settings → Device Options → **Reset to Factory Defaults**. A factory reset
  re-enables everything (it also erases the tablet).

Disabling apps never touches ADB itself, so as long as the tablet boots you can undo from a computer.

---

## What Fire OS won't let you do

Tested on Fire OS 8.3.3.8. Details and error messages in [docs/FINDINGS.md](docs/FINDINGS.md).

- **Change the home screen.** `com.amazon.firelauncher` is protected: it can't be disabled, uninstalled
  for the user or overridden with `cmd package set-home-activity`. Accessibility-based "launcher hijack"
  apps are the usual workaround. [Home on Fire](https://github.com/toolicious/home-on-fire) is one,
  but it only watches the Fire TV home screen, so it does nothing on tablets.
- **Remove the lock-screen ads** (`com.amazon.kindle.kso`). Protected. Amazon sells ad removal on
  the device's page at amazon.com.
- **Disable the telemetry apps** (`client.metrics`, `device.metrics`, `crashmanager`, `logmanager`). Protected.
- **Disable the update apps.** Protected, but they *can* be suspended, which is what `block-updates` does.
- **Root it or install a custom ROM.** There's no public bootloader unlock for this tablet that we know of.

---

## Bonus: using a Fire tablet as a PWA / web test device

This project started as a cheap Chrome-only device for testing PWAs. With ADB already set up:

- **Remote DevTools:** open `chrome://inspect` in desktop Chrome to debug any tab or installed PWA on
  the tablet: console, network, Lighthouse, service workers.
- **Test your local dev server:** `adb reverse tcp:5173 tcp:5173` (use your port). The tablet can now
  open `http://localhost:5173`, which counts as a secure context, so service workers and "Install app" work.
- **Mirror and control the screen** from your computer with [scrcpy](https://github.com/Genymobile/scrcpy).

Google Play and Chrome aren't on Fire tablets out of the box. Installing them is outside this
project, but well covered elsewhere.

---

## Contributing

- **Tablet reports** are the most useful thing: model, Fire OS version, which tier you ran and the
  `[blocked]` / `[failed]` lines. Use the [device report template](../../issues/new?template=device-report.md).
- **Adding a package:** add a line to `packages.txt` (`tier|package|what it is|note`) and regenerate
  `docs/PACKAGES.md`. Only add packages you've disabled yourself and rebooted fine with.
- Keep `deBLOATazon.ps1` (Windows PowerShell 5.1 and PowerShell 7) and `deBLOATazon.sh` (bash 3.2+)
  doing the same thing.

## License

[MIT](LICENSE)
