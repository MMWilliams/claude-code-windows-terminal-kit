# Windows Terminal Crash Kit — for Claude Code users

Your terminal vanishes. Every tab goes with it. So does the Claude Code session you had running in it.

This repo helps you find out **why**, and makes it **stop costing you work**.

Windows Terminal hosts every tab in a single `WindowsTerminal.exe` process. One crash takes down all of them at once. If you run several Claude Code sessions in tabs, a single UI bug wipes out all of them simultaneously — which is why this feels so much worse than a normal app crash.

---

## Quick start

```powershell
git clone https://github.com/MMWilliams/claude-code-windows-terminal-kit.git
cd claude-code-windows-terminal-kit\scripts

# 1. Find out what is actually happening (read-only, no admin)
.\diagnose.ps1

# 2. Make crashes non-destructive (no admin)
.\enable-tab-restore.ps1
.\enable-remote-control.ps1
```

If PowerShell blocks the scripts:

```powershell
powershell -ExecutionPolicy Bypass -File .\diagnose.ps1
```

Every script supports `-WhatIf`, backs up any file it edits, and validates the result before committing it.

---

## First: is it actually a crash?

Four different things look identical from your seat. `diagnose.ps1` tells them apart:

| What happened | Evidence | Fix direction |
|---|---|---|
| **Terminal crashed** | Application log, Event 1000 naming `WindowsTerminal.exe` | Update Terminal; mitigate below |
| **Your shell exited** | No crash event at all | Stray `exit` in your profile, an accidental Ctrl+D, a script exiting the parent shell |
| **The machine went down** | System log, Event 41 or 6008 | Fix system stability first; ignore the app |
| **Commit exhaustion** | Pagefile peak near 100% of allocation | `set-pagefile-floor.ps1` |

**No Event 1000 means it did not crash.** Do not go hunting for a Terminal bug that is not there — check your shell profile instead.

---

## Reading a crash signature

`diagnose.ps1` groups crashes by `(app, module, exception, fault offset)`. That grouping is the whole trick:

- **Same offset every time** → one deterministic bug on one code path. Not your hardware, not corruption. Update the app or work around it.
- **Offsets scattered** → memory corruption or resource pressure. Look at commit/pagefile, RAM, drivers.

Real output:

```
  6x  WindowsTerminal.exe faulting in Windows.UI.Xaml.dll
      exception 0xc000027b  offset 0x8f9773
      STATUS_APPLICATION_INTERNAL_EXCEPTION - XAML failfast
      => Identical fault offset every time. This is ONE deterministic
         bug in that module, not random corruption or bad hardware.
```

`0xc000027b` is the XAML framework's *failfast*: an exception escaped a UI event handler, so XAML terminated the process on the spot rather than trying to recover. No dialog, no warning — the window is simply gone. See [docs/exception-codes.md](docs/exception-codes.md).

Note that the offset shifts when the app or the framework updates. Two clusters at different offsets with the same exception and module usually means **one bug that survived a version bump**, not two bugs.

---

## The trap: Terminal often cannot update itself

Windows Terminal ships from the Microsoft Store. Store packages **cannot be replaced while running**. If you always have a terminal open, updates fail forever with `0x80073D02` (`ERROR_INSTALL_RESOURCES_IN_USE`), and you stay pinned on a build with a known crash bug — silently.

`diagnose.ps1` counts these failures for you. To break out:

1. Close **every** Windows Terminal window.
2. Open a standalone console: <kbd>Win</kbd>+<kbd>R</kbd> → `cmd`.
3. `winget upgrade Microsoft.WindowsTerminal`

This is the only step that addresses the root cause. Everything else here limits the damage.

---

## Scripts

| Script | Admin | Reboot | What it does |
|---|:---:|:---:|---|
| `diagnose.ps1` | no | no | Read-only forensics. Changes nothing. |
| `enable-tab-restore.ps1` | no | no | Terminal reopens your tab layout after a crash |
| `enable-remote-control.ps1` | no | no | Claude Code sessions survive the terminal dying |
| `set-pagefile-floor.ps1` | **yes** | **yes** | Fixed pagefile floor; refuses to fill your disk |
| `enable-crash-dumps.ps1` | **yes** | no | Capture a real stack next time |

### `enable-tab-restore.ps1`

Sets `"firstWindowPreference": "persistedWindowLayout"`.

Restores tab/pane layout and each tab's working directory. Does **not** restore scrollback or running processes. Edits are done by targeted text insertion, so comments and formatting in your `settings.json` survive a JSON round-trip that would otherwise destroy them.

### `enable-remote-control.ps1`

Sets `"remoteControlAtStartup": true` in `~/.claude/settings.json`, so every new Claude Code session registers with [claude.ai/code](https://claude.ai/code) automatically. A dead terminal window stops meaning a dead session — pick it back up from the web or your phone.

Also sets `daemonColdStart` (`transient` by default, `ask` to be offered a persistent background service).

After a crash, reattach locally with:

```powershell
claude --continue
```

The script refuses to run if `disableRemoteControl` is set in managed settings, and refuses to edit a `settings.json` that is already malformed — a broken settings file silently disables *every* setting in it, so it will not compound the problem.

### `set-pagefile-floor.ps1`

Windows grows the pagefile **reactively** — only after pressure appears. A fast allocation burst (a compile, a model load, forty Chrome tabs, several Claude Code sessions) can outrun that growth. When commit hits the limit, allocations fail, and a UI framework that does not handle a failed allocation gracefully will failfast.

An explicit `InitialSize` reserves the space up front and removes the lag.

```powershell
.\set-pagefile-floor.ps1                                  # 32 GB floor / 40 GB ceiling
.\set-pagefile-floor.ps1 -InitialMB 16384 -MaximumMB 24576
.\set-pagefile-floor.ps1 -Revert                          # hand back to Windows
```

It **aborts** if the ceiling would leave less than `-MinFreeGB` free (default 40 GB). Requires a reboot; until then `Win32_PageFileUsage` still reports the old size.

### `enable-crash-dumps.ps1`

Event logs give you a module and an offset — enough to fingerprint a crash, not enough to explain it. This configures WER LocalDumps so the next crash writes a full user-mode dump to `%LOCALAPPDATA%\CrashDumps`.

```powershell
winget install Microsoft.WinDbg
# open the .dmp, then:
!analyze -v
```

For a XAML failfast the useful detail is usually in the **stowed exception record**, not the top frame.

---

## Making Claude Code itself resilient

Beyond this kit:

- `claude --continue` resumes your most recent session in the current directory.
- `claude --resume` lets you pick from a list.
- Transcripts live in `~/.claude/projects/` and survive the crash — the conversation is not lost even when the window is.
- `cleanupPeriodDays` in `~/.claude/settings.json` controls how long transcripts are kept (default 30).
- Prefer several separate Terminal **windows** over many tabs in one. Windows Terminal may still share a process, but it reduces how much a single failure can take with it.

---

## Safety

Every script here:

- supports `-WhatIf`
- writes a timestamped `.bak-<stamp>` before editing any file, and removes it again if nothing changed
- validates JSON **before** committing a write, and aborts leaving the file untouched if the result would not parse
- checks free disk space before anything that consumes it
- refuses to run rather than half-apply when it lacks the rights it needs

`diagnose.ps1` is strictly read-only.

## Compatibility

Windows 10 and 11, Windows PowerShell 5.1 and PowerShell 7+. No external modules. Tested against Windows 11 26H1 with Windows Terminal 1.24.

## Contributing

Crash signatures vary by machine. If you hit an exception code that is not in [docs/exception-codes.md](docs/exception-codes.md), a PR adding it — with the module and what you found — is welcome.

## License

MIT — see [LICENSE](LICENSE).
