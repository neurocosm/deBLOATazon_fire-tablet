# Findings: what Fire OS 8.3.3.8 allows over ADB

Tested on a Fire 7 (12th gen, 2022), model `KFQUWI`, Fire OS 8.3.3.8 (RS8338/3358), Android 11,
not registered to an Amazon account, USB debugging on, no root.

## Works

| Action | Command | Notes |
|---|---|---|
| Disable most Amazon apps | `pm disable-user --user 0 <pkg>` | Reversible with `pm enable --user 0 <pkg>` |
| Suspend protected update apps | `pm suspend --user 0 <pkg>` | Works even where `disable-user` is refused |
| Stop background running | `cmd appops set <pkg> RUN_ANY_IN_BACKGROUND ignore` | Also `RUN_IN_BACKGROUND` |
| Restrict background data | `cmd netpolicy add restrict-background-blacklist <uid>` | Per uid. The three update packages share one uid (10081 on the test tablet); check `pm list packages -U` before using it |
| Grant `WRITE_SECURE_SETTINGS` | `pm grant <pkg> android.permission.WRITE_SECURE_SETTINGS` | |
| Install / uninstall user apps | `adb install`, `adb uninstall` | |

## Refused: "protected package"

`pm disable-user` fails with
`java.lang.SecurityException: Cannot disable a protected package: <pkg>` for:

- `com.amazon.firelauncher` (home screen)
- `com.amazon.kindle.kso` (lock-screen ads / Special Offers)
- `com.amazon.client.metrics`, `com.amazon.device.metrics`
- `com.amazon.device.crashmanager`, `com.amazon.device.logmanager`
- `com.amazon.device.software.ota`, `com.amazon.device.software.ota.override` (but `pm suspend` works)
- `com.amazon.csapp`, `com.amazon.device.messaging`, `com.amazon.device.sync`, `com.amazon.sync.service`
- `com.amazon.parentalcontrols`, `com.amazon.tcomm`, `com.amazon.tcomm.client`
- `com.amazon.whisperlink.core.android`, `com.amazon.tv.launcher`

`am force-stop` is also refused for protected packages
(`Cannot force stop protected package`).

## Replacing the home screen: all blocked

| Attempt | Result |
|---|---|
| `cmd package set-home-activity --user 0 <launcher>` | Prints `Success`, but Home still opens Fire Launcher |
| `pm disable-user --user 0 com.amazon.firelauncher` | Protected package |
| `pm uninstall --user 0 com.amazon.firelauncher` | `Failure [DELETE_FAILED_INTERNAL_ERROR]` |
| [Home on Fire](https://github.com/toolicious/home-on-fire) v1.5.2 (accessibility hijack) | Installs and runs, but only watches `com.amazon.tv.launcher` and the Fire TV Kids home, never `com.amazon.firelauncher`, so Home is not redirected on tablets |

Fire OS also hides **Settings → Accessibility** for third-party services. Apps that need an
accessibility service must be granted `WRITE_SECURE_SETTINGS` over ADB so they can switch
themselves on.

Ideas not yet tried (contributions welcome):

- A fork of Home on Fire that also watches `com.amazon.firelauncher`.
- A device-owner app (`dpm set-device-owner`, possible only with no accounts on the tablet) using
  `addPersistentPreferredActivity` for the HOME intent and `setApplicationHidden`.

## Memory

`MemAvailable` on the test tablet (1.8 GB total), measured a minute after boot:

| State | Available |
|---|---|
| Stock (a few apps already off) | ~560 MB |
| After `safe` + restart | ~780 MB |
| After `aggressive` + restart | ~850 MB |
