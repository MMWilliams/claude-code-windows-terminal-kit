# Exception codes you will see in terminal crashes

Windows Event Log **Application / Event 1000** records a faulting module and an
exception code. Here is how to read the ones that actually show up for terminal
and console hosts.

> The event log stores these as **bare hex strings** (`c000027b`), not numbers.
> If you write your own parser, do not cast them to `[uint32]` — that throws.
> Treat them as text.

---

## `0xc000027b` — STATUS_APPLICATION_INTERNAL_EXCEPTION

**The XAML failfast.** By far the most common cause of Windows Terminal
vanishing without warning.

An exception escaped a XAML UI event handler. Rather than attempt to recover
from an unknown-bad UI state, the framework calls `__fastfail` and terminates
the process immediately — no error dialog, no crash prompt, nothing. From the
user's seat the window simply ceases to exist.

Usually reported in `Windows.UI.Xaml.dll` (UWP XAML) or `Microsoft.ui.xaml.dll`
(WinUI 3).

The real error is stored in a **stowed exception record**, not the visible
stack. In WinDbg, `!analyze -v` normally surfaces it; the top frame alone tells
you almost nothing.

Common triggers in Windows Terminal specifically:

- Tab teardown races (closing tabs quickly, middle-click close)
- Clipboard operations
- Clicking outside the text area bounds
- Allocation failure under commit pressure

Upstream reports: [terminal#19667](https://github.com/microsoft/terminal/issues/19667),
[terminal#19270](https://github.com/microsoft/terminal/issues/19270),
[terminal#16747](https://github.com/microsoft/terminal/issues/16747),
[terminal#18581](https://github.com/microsoft/terminal/issues/18581),
[microsoft-ui-xaml#2820](https://github.com/microsoft/microsoft-ui-xaml/issues/2820)

**What to do:** update Windows Terminal (see the `0x80073D02` trap in the
README — it often cannot update itself). Then mitigate with tab restore and
Claude Code remote control. If commit pressure is high, set a pagefile floor.

---

## `0xc0000005` — STATUS_ACCESS_VIOLATION

Classic bad memory access: null dereference, use-after-free, reading unmapped
memory.

In a terminal the faulting module usually points straight at the culprit —
a graphics driver (`nvlddmkm`, `atio6axx`, `igd*`), the renderer, or a shell
extension injected into the process.

**What to do:** note the faulting module. If it is a display driver, update or
roll back the driver. If it varies, suspect memory.

---

## `0xc0000409` — STATUS_STACK_BUFFER_OVERRUN

Misleading name. This is the `/GS` security cookie check, and modern code also
uses it for deliberate `__fastfail` aborts. It very often means *"the program
detected an invalid internal state and chose to die"* rather than a literal
stack overflow.

Common in native binaries built with MSVC — including a lot of
locally-built AI tooling (`llama-server.exe` and similar) faulting inside
`ucrtbase.dll`.

**What to do:** treat it like an assertion failure in the app that faulted, not
a security incident.

---

## `0xc0000374` — STATUS_HEAP_CORRUPTION

Heap metadata was damaged. The crash location is where the damage was
*detected*, which is generally not where it was *caused* — often far from it.

**What to do:** enable full dumps and Application Verifier / PageHeap on the
faulting binary if you need to chase it. Frequently a third-party DLL loaded
into the process.

---

## `0xc00000fd` — STATUS_STACK_OVERFLOW

Runaway recursion, or a thread created with too small a stack.

---

## `0xe0434352` — .NET unhandled managed exception

A managed exception escaped to the top. The `.NET Runtime` provider usually logs
a companion event with the actual exception type and stack — look for that; it
is far more useful than the Event 1000 entry.

---

## `0x80000003` — STATUS_BREAKPOINT

An `int 3` breakpoint executed with no debugger attached. Usually a debug build,
or a deliberate `DebugBreak()`.

---

## Not exception codes — but you will meet them

### `0x80073D02` — ERROR_INSTALL_RESOURCES_IN_USE

Not a crash. A Microsoft **Store update failure**: the package could not be
replaced because it was running.

This is the quiet killer. Windows Terminal is a Store app, and if you always
have a terminal open it can never update — so you stay pinned on a build with
a known crash bug indefinitely, while Windows Update reports failures you never
see.

**Fix:** close every Terminal window, then from a standalone `cmd`:
`winget upgrade Microsoft.WindowsTerminal`

### `nvlddmkm` Event 153

NVIDIA driver internal error / engine reset. Not fatal on its own and often
harmless, but a cluster of them around a crash time is worth noting.

### System Event 41 / 6008

The machine went down without a clean shutdown — power loss, hard bugcheck,
thermal event. If you see these, stop investigating the app. Fix the system
first.

---

## Decoding anything else

```powershell
# Most NTSTATUS values are documented; certutil can name many of them:
certutil -error 0xc000027b
```

Values beginning `0xC` are NTSTATUS **errors**; `0x8` are typically HRESULT
failures. `0xE0434352` is the special "CCR" tag for CLR exceptions —
`0xE0` + `"CCR"` in ASCII.
