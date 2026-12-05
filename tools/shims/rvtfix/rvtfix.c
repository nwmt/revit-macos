/*
 * SPDX-License-Identifier: MIT
 * rvtfix -- fixes for Wine behavior inside the Revit process, made in memory: no Autodesk file is changed
 * (Autodesk assemblies are signed: Revit checks add-in .sig files and won't load modified ones -- "Verify failed!").
 * Loaded by our ncrypt.dll (tools/shims/ncryptshim) if it sits next to Revit.exe, and by our version.dll
 * (tools/shims/wv2fix) in AdPreviewGenerator.exe (material previews: fix 4) and in Enscape's renderer (fix 2).
 *
 * 1. RegisterDragDrop/RevokeDragDrop on a window of ANOTHER process.
 *    Revit 2026 start screen (ModelBrowser add-in): after WebView2 initializes,
 *    DragDropManager.RegisterDragDropHook calls RevokeDragDrop on the browser window (msedgewebview2.exe process).
 *    Windows returns DRAGDROP_E_INVALIDHWND; Wine's ole32 (CrossOver 26.3) reads the IDropTarget pointer from the
 *    foreign window's property and dereferences it locally -> AccessViolationException, Revit dies silently.
 *    Fix: replace the RegisterDragDrop/RevokeDragDrop entries in ole32's export table (GetProcAddress sees them,
 *    and .NET resolves P/Invoke through it). Already bound imports of other modules are left alone. Own windows get the original.
 *
 * 2. WebView2 browser arguments (start screen, Manage Links): CrossOver 26.3 (rule Hack 22330) appends
 *    "--in-process-gpu --use-gl=swiftshader" to msedgewebview2.exe -> the GPU thread keeps failing to create a GL
 *    context, the page stays white, ~60% CPU. Fixed by "--disable-gpu --disable-software-rasterizer
 *    --disable-features=ForceSWDCompWhenDCompFallbackRequired". Revit sets the arguments
 *    itself, so WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS never reaches the browser. Fix: in every loaded
 *    WebView2Loader.dll replace the CreateCoreWebView2EnvironmentWithOptions export and append the flags to
 *    AdditionalBrowserArguments of Revit's options. Custom flags: RVTFIX_WV2_ARGS; empty disables.
 *
 * 3. CefSharp browser (Revit 2023 start screen): Chromium's GPU process draws into Revit's window from another
 *    process, which winemac doesn't show -> the page loads (DevTools on port 8088 shows it) but the screen stays blank.
 *    "--in-process-gpu" keeps the GPU thread inside Revit. Revit sets CefSettings itself, but CEF also reads the
 *    browser process command line (GetCommandLineW), so give it ours plus the flag: replace the GetCommandLineW exports
 *    of kernelbase and kernel32 (Wine's returns its own copy, not the PEB string) before libcef.dll loads.
 *    Only in Revit.exe, and only if libcef.dll sits next to it (2025) or in its CefSharp folder (2023).
 *    2025 also gets "--disable-gpu": with only --in-process-gpu its start screen turns black after a few
 *    maximize/restore toggles (until the window is resized); software drawing keeps it right at the same speed.
 *    Not tried on 2023 yet, so 2023 keeps the flag it was tested with.
 *    Custom flags: RVTFIX_CEF_ARGS; empty disables.
 *
 * 4. Material browser: OGSDeviceDX11.dll asks D3D11 for a WARP device, which D3DMetal lacks -> "Can't get OGS device",
 *    the dialog does not open. Our d3dwp.dll (tools/shims/d3dwp) asks for HARDWARE instead. Fix: in the loaded
 *    OGSDeviceDX11.dll replace the name it loads, L"D3D11.dll", with L"d3dwp.dll" (same length).
 *    Only if d3dwp.dll sits next to Revit.exe.
 *
 * 5. DesktopMFC.dll imports USER32!SetDialogControlDpiChangeBehavior (Win10 1703+), missing in CrossOver 26.3 Wine ->
 *    the loader binds a stub; opening a view raises EXCEPTION_WINE_STUB, the project closes, Revit crashes.
 *    Fix: bind the import to USER32!IsWindow (same registers, no side effects, TRUE for a live window): rename it in
 *    the import table if the loader has not bound it yet, otherwise put IsWindow into its import address table slot.
 *
 * 6. WebView2 host window destroyed with the browser's window inside (Dynamo 4.2 in 2027: its splash screen closes):
 *    the browser (msedgewebview2.exe) puts its own top-level Chrome_WidgetWin_1 into the client's Chrome_WidgetWin_0
 *    with SetParent. When the WebView closes, the client destroys its host window; Wine destroys the browser's window
 *    with it, in the browser process, and Chromium frees its window objects. The "WebView closed" message that comes
 *    next makes Chromium hide or close those freed objects (aura::Window::Hide, HWNDMessageHandler::Close: IsWindow is
 *    TRUE, delegate_ is null) -> the browser crashes, every page it serves goes with it, Dynamo crashes.
 *    Fix: replace user32's DestroyWindow export; before a window of ours is destroyed, move the Chrome_WidgetWin_*
 *    windows of another process inside it to HWND_MESSAGE. The browser then closes them itself.
 *
 * 7. Maximize on a secondary monitor: Revit answers WM_GETMINMAXINFO with its monitor's work area and the work area's
 *    origin relative to that monitor (e.g. 0,33). Windows moves such an answer onto the monitor the window maximizes
 *    on; Wine (get_min_max_info) moves only its own defaults and takes the answer as absolute -> Revit lands at the
 *    main monitor's origin with the other monitor's size. Fix: when a top-level window with a maximize box is shown
 *    (WinEvent hook in the window's thread, after MFC/WPF have put their procedures), put our window procedure in
 *    front; after the original answers on a secondary monitor, an answer of exactly that form (position = work area
 *    relative to the monitor, size = work area) gets the work area's absolute origin. Other answers stay as they are.
 *    Only in Revit.exe. The first show of an already maximized window comes before the hook: not fixed.
 *    RVTFIX_MAXPOS set and empty disables.
 *
 * 8. Web panels go blank (Project Browser 2027: one row left in an empty panel, all of it back when the mouse passes):
 *    Revit puts the WebView2 host window (Chrome_WidgetWin_0) into a Static with WS_EX_TRANSPARENT. Wine does not clip
 *    such a child out of its parent's drawing (WS_CLIPCHILDREN skips it), so when the WPF pane or the docking windows
 *    above it repaint (a theme change does), they paint over the browser's area. The browser window belongs to another
 *    process and gets no WM_PAINT; CrossOver shows only what the browser draws again by itself.
 *    Fix: when a Chrome_WidgetWin_* window of ours is created, shown or gets a new parent (WinEvent hook in its thread),
 *    clear WS_EX_TRANSPARENT on its ancestors of this process. WindowFromPoint still finds the browser's window.
 *    Only in Revit.exe. RVTFIX_WV2_OPAQUE set and empty disables.
 * 9. Status bar in the dark theme (2027): Revit's status bar is a msctls_statusbar32 whose parts it draws itself
 *    (SBT_OWNERDRAW), text only, on a background it leaves to the control. Wine's comctl32 fills that background with
 *    the visual style (light.msstyles, class Status) in both themes -> a light text area and light gaps between the
 *    controls. Fix: replace uxtheme's DrawThemeBackground for comctl32 (its export, and the delay import slots of the
 *    comctl32 already loaded); on a status bar's window, while the bottle's Windows theme is dark (Personalize
 *    AppsUseLightTheme = 0, which the step theme keeps equal to Revit's theme), fill with Revit's dark status bar color
 *    instead. The size grip and every other window are drawn as before. Only in Revit.exe. RVTFIX_STATUSBAR set and
 *    empty disables.
 *
 * 10. Orbiting in the Textures visual style (2027): for every textured material, on every frame, Revit asks
 *    OGS::Devices::OIIOImageHandler::GetImageDesc (OGSOIIOIntegration.dll) for the texture's size and format, and
 *    OpenImageIO opens the image file to read its header. Under Wine each open, stat and read costs much more than on
 *    Windows: about a fifth of the orbit time on the Snowdon Towers sample. Fix: a jump at the start of the function
 *    (12 bytes of prologue, checked before the patch) to a cache: the 0x30-byte ImageDesc it returns (a vtable,
 *    numbers only) is kept per path for 2 s, and the caller gets a new copy from the allocator the function itself
 *    uses (it deletes the result through the vtable). Only in Revit.exe. RVTFIX_IMGCACHE set and empty disables.
 *
 * 11. Dialogs drag in jumps (2027 on macOS 27): winemac makes a window with an owner a child window of its owner's Cocoa
 *    window (addChildWindow), and macOS 27 moves a child window dragged by its title bar about once a second; the
 *    same window without a parent moves smoothly. Wine takes the Cocoa parent from the window's owner at every
 *    SetWindowPos. Fix: our window procedure in front of each top-level window with a title bar (WinEvent hook, as
 *    in 7); on WM_ENTERSIZEMOVE (a drag begins) a posted message drops the owner (GWLP_HWNDPARENT = 0) and lets
 *    winemac see it; on WM_EXITSIZEMOVE (the mouse is released) it goes back. It also goes back when the window or
 *    its owner is hidden or destroyed; a window hidden while detached (EndDialog read no owner, so it did not
 *    enable it) also enables an owner that was disabled when the drag began. Only owners of the same thread that
 *    have our procedure too. Only in Revit.exe. RVTFIX_DRAGOWNER set and empty disables.
 *
 * 12. Docked panels squeezed into a corner on white (2027 on Retina: a file opened after the last one closed, Properties and
 *    Project Browser): with the last project closed, WPF parks the panels' windows in its hidden
 *    SystemResourceNotifyWindow, which it creates in an unaware thread context. Wine's SetParent gives a window the DPI
 *    context of its new parent, and windows created under it inherit that: a panel back in Revit gets 192 again, its new
 *    children stay at 96 and are laid out at the wrong scale. Fix: that one window, when asked for in an unaware
 *    context, is created system aware (CreateWindowExW export), so a parked window keeps its context. WPF looks these
 *    windows up by awareness, so per-monitor and system requests stay as they are. Only in Revit 2027's Revit.exe, the
 *    one tested. RVTFIX_DPIPARK set and empty disables.
 *
 * 4, 5, 10, 14, 15 and 18 run when the DLL loads (LdrRegisterDllNotification), or at once if it is already loaded.
 *
 * Diagnostics: OutputDebugString with the "[rvtfix]" prefix (CX_DEBUGMSG=+debugstr).
 * 13. Models that crash on open while pyRevit is loaded (2020: ArchiveException 105, "can't fix the ordering of
 *    container", then Revit quits): pyRevit's output window is a WebBrowser, so Wine Gecko loads into Revit, and xul.dll
 *    and mozglue.dll call setlocale(). On Windows no such library comes into Revit; here they share ucrtbase with it, so
 *    the C locale of the whole process leaves "C", and Revit, reading a model's elements, finds their order wrong.
 *    Fix: in the import address tables of these two DLLs setlocale only answers what is set and sets nothing.
 * 14. "Virtual Memory - High Usage" after every start with a project open (2020, 2027): Revit compares the process's
 *    PagefileUsage with the Mac's RAM in SysUtil::checkForExcessivePaging (Utility.dll), and Wine reports the address
 *    space reserved there, 40 to 130 GB with a few GB in use. The modal dialog then blocks Revit, an MCP server for it
 *    included. Fix: the exported function answers false (its first three bytes become xor eax,eax; ret). Only in
 *    Revit.exe. RVTFIX_PAGING set and empty disables.
 * 15. "No compatible graphics device" at start (2027, about half of the starts): before OGSDeviceDX11.dll loads, OGS loads
 *    Microsoft's compiler from Revit's folder (d3dcompiler_v2\d3dcompiler_47.dll), and Wine's own d3dcompiler_47 is
 *    already in the process too. The loader binds OGSDeviceDX11.dll's D3DCOMPILER_47 imports by name to either one;
 *    with Wine's, the test effect (fx_5_0) does not compile, VirtualDeviceDx11::CreateDevice gives up ("Unable to
 *    create a simple effect"), the hardware device and then every WARP device are dropped. Which one wins differs from
 *    start to start (56 of 56 starts on 2026-11-28 followed it). Fix: when OGSDeviceDX11.dll loads, its import address
 *    table slots for d3dcompiler_47 get the functions of the d3dcompiler_47.dll loaded from Revit's folder. Left as is
 *    if none is loaded from there.
 * 16. pyRevit 7.1's agent does not start ("Revit is running as administrator"): it asks
 *    WindowsPrincipal.IsInRole(Administrator), which is CheckTokenMembership. Wine gives Revit a limited token
 *    (TokenElevationTypeLimited), as Windows does under UAC, but its CheckTokenMembership still finds the Administrators
 *    group in it; Windows keeps that group in a limited token for deny only and answers FALSE. Fix: replace the
 *    CheckTokenMembership exports of advapi32 and kernelbase; for the Administrators group and a limited token the
 *    answer is FALSE, everything else is Wine's answer. Only in Revit.exe. RVTFIX_TOKENADMIN set and empty disables.
 * 17. PDF file names without their letters (Revit PDF printer, a Russian sheet name in a bottle with ANSI code page 1252):
 *    wineps writes the document name into %%Title in the bottle's code page (at most 128 bytes), so letters it lacks
 *    become "?" and scripts/ps2pdf-port.sh, which names the PDF from %%Title, cannot get them back. Fix: replace
 *    winspool's StartDocPrinterW export (gdi32 resolves it there at its first call). A job for a printer on port
 *    REVITPDF: whose name is not plain ASCII is started under a label instead, "[rvtpdf <process>-<n>]", after a line
 *    "<label><tab><name in UTF-8>" is appended to C:\rvt-pdf\titles.txt; the script looks its %%Title up there.
 *    If the line cannot be written, the job keeps its name. Only if C:\rvt-pdf exists (step pdfprinter). Only in
 *    Revit.exe. RVTFIX_PDFTITLE set and empty disables.
 * 18. Text on Wine's builtin RichEdit (2020 and 2027 bottles without Microsoft's RichEdit; richedit.c): Revit draws text
 *    through a windowless RichEdit (CreateTextServices and TOM), and parts of Wine's TOM are stubs: Revit 2020 crashes on
 *    its first sheet, grid labels, tags and notes go missing. Fix: when Wine's riched20 loads from system32, hook its
 *    CreateTextServices export; at the first document, check how Wine lays out its objects (self-check) and put our
 *    methods into its method tables, group by group. Text that Revit zooms (2x on Retina) kept its old widths: Wine keeps
 *    a style's Uniscribe cache across EM_SETZOOM; riched20's gdi32 ScriptShape/ScriptPlace imports free a cache whose
 *    height no longer matches the font in the DC, nothing is written to the document. Lists and indented notes lost their
 *    numbers: ITextPara answers from the paragraph's PARAFORMAT2. Revit saves in the model the RTF RichEdit streams out,
 *    and Wine's writer swaps the indents, cuts the size and adds line spacing: for Revit's own documents the output is
 *    rewritten (ITextServices::TxSendMessage), after a check that Wine still writes it so. Text sat low and was cut:
 *    GetPoint answers the baseline for TA_BASELINE. A line broke one word early when the right margin fell on a space:
 *    riched20's ScriptXtoCP import answers the character after the space, except while a mouse or caret message runs. A zoomed 9.5 pt text was
 *    2.5% narrower than in a PDF (Wine truncates the font height): EM_SETZOOM gets a ratio that lands on the rounded height,
 *    EM_GETZOOM answers the asked one. Indented lines of a model moved: Wine neither reads nor writes \deftab, the
 *    document's tab stop follows it now.
 *    Nothing if riched20 was loaded
 *    before rvtfix, or is not Wine's. Only in Revit.exe. RVTFIX_RICHEDIT set and empty disables.
 * 19. Cursor position cache (2027 and every year; was in tlbpin): revitmfc polls the mouse during long edits
 *    (GetWindowRect, GetCursorPos, GetAsyncKeyState, PtInRect), about 21 % of "modifying the group by adding a curtain
 *    wall". While the mouse is still, Wine asks the macOS driver on every GetCursorPos (~12 us; on Windows < 1 us).
 *    Fix: user32's import slot of win32u!NtUserGetCursorPos points to our function (one pointer written atomically; no
 *    code is patched); a position is reused for 10 ms, and only for a thread of the same DPI awareness context (Wine
 *    gives the point in the caller's DPI). When the mouse moves, Wine updates it from events anyway. A slot that holds
 *    something else (for one, an older tlbpin hooked it first) is left alone. Only in Revit.exe.
 *    RVTFIX_CURSOR set and empty disables.
 */
#include <windows.h>
#include <ole2.h>
#include <winternl.h>
#include <psapi.h>
#include <winspool.h>
#define SHIM_NAME "rvtfix"
#include "hook.h"
#include "richedit.h"

typedef HRESULT (WINAPI *revoke_fn)(HWND);
typedef HRESULT (WINAPI *register_fn)(HWND, IDropTarget *);
static revoke_fn orig_revoke;
static register_fn orig_register;

static BOOL foreign(HWND hwnd)
{
    DWORD pid = 0;
    if (!GetWindowThreadProcessId(hwnd, &pid)) return TRUE;   /* no such window: also INVALIDHWND, as on Windows */
    return pid != GetCurrentProcessId();
}

static HRESULT WINAPI hook_revoke(HWND hwnd)
{
    if (foreign(hwnd)) return DRAGDROP_E_INVALIDHWND;
    return orig_revoke(hwnd);
}

static HRESULT WINAPI hook_register(HWND hwnd, IDropTarget *target)
{
    if (foreign(hwnd)) return DRAGDROP_E_INVALIDHWND;
    return orig_register(hwnd, target);
}

/* --- 2. WebView2: browser arguments --- */
typedef struct opts_vtbl { /* ICoreWebView2EnvironmentOptions: IUnknown + get/put AdditionalBrowserArguments + ... */
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(void *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(void *);
    ULONG (STDMETHODCALLTYPE *Release)(void *);
    HRESULT (STDMETHODCALLTYPE *get_AdditionalBrowserArguments)(void *, LPWSTR *);
    HRESULT (STDMETHODCALLTYPE *put_AdditionalBrowserArguments)(void *, LPCWSTR);
} opts_vtbl;
typedef HRESULT (STDAPICALLTYPE *create_env_fn)(PCWSTR, PCWSTR, void *, void *);
#define MAX_LOADERS 8
static struct { HMODULE mod; create_env_fn orig; BYTE *thunk; } loaders[MAX_LOADERS];
static int nloaders;
static WCHAR wv2_args[1024] = L"--disable-gpu --disable-software-rasterizer --disable-features=ForceSWDCompWhenDCompFallbackRequired";

static HRESULT create_env_common(int i, PCWSTR folder, PCWSTR udf, void *options, void *handler)
{
    if (options && wv2_args[0]) {
        opts_vtbl *vt = *(opts_vtbl **)options;
        LPWSTR cur = NULL;
        if (SUCCEEDED(vt->get_AdditionalBrowserArguments(options, &cur))) {
            static WCHAR buf[4096];
            lstrcpynW(buf, cur ? cur : L"", 2048);
            if (buf[0]) lstrcatW(buf, L" ");
            lstrcatW(buf, wv2_args);
            HRESULT hr = vt->put_AdditionalBrowserArguments(options, buf);
            trace("WebView2 #%d: AdditionalBrowserArguments \"%ls\" -> \"%ls\" (hr=%08lx)\n", i, cur ? cur : L"", buf, hr);
            if (cur) CoTaskMemFree(cur);
        }
    } else {
        trace("WebView2 #%d: options=%p, arguments left unchanged\n", i, options);
    }
    return loaders[i].orig(folder, udf, options, handler);
}
#define CREATE_ENV(n) static HRESULT STDAPICALLTYPE create_env_##n(PCWSTR f, PCWSTR u, void *o, void *h) \
    { return create_env_common(n, f, u, o, h); }
CREATE_ENV(0) CREATE_ENV(1) CREATE_ENV(2) CREATE_ENV(3) CREATE_ENV(4) CREATE_ENV(5) CREATE_ENV(6) CREATE_ENV(7)
static void *create_env_hooks[MAX_LOADERS] = {create_env_0, create_env_1, create_env_2, create_env_3,
                                              create_env_4, create_env_5, create_env_6, create_env_7};

static void patch_loader(HMODULE mod, const WCHAR *path)
{
    int i;
    for (i = 0; i < nloaders; i++) if (loaders[i].mod == mod) return;
    if (nloaders == MAX_LOADERS) return;
    i = nloaders;
    BYTE *thunk = alloc_near((BYTE *)mod, 0x1000);
    if (thunk && patch_export(mod, "CreateCoreWebView2EnvironmentWithOptions", create_env_hooks[i], (void **)&loaders[i].orig, thunk)) {
        loaders[i].mod = mod; loaders[i].thunk = thunk; nloaders++;
        FlushInstructionCache(GetCurrentProcess(), thunk, 16);
        trace("WebView2 #%d: hooked %ls\n", i, path);
    } else trace("WebView2: failed to hook %ls\n", path);
}

typedef struct { ULONG Flags; const UNICODE_STRING *FullDllName, *BaseDllName; void *DllBase; ULONG SizeOfImage; } dll_notif_data;
typedef VOID (CALLBACK *dll_notif_fn)(ULONG reason, const dll_notif_data *data, void *ctx);
typedef NTSTATUS (NTAPI *ldr_register_fn)(ULONG, dll_notif_fn, void *, void **);

static void patch_autodesk(HMODULE mod, const WCHAR *name); /* 4, 5 */
static void patch_gecko(BYTE *base, const WCHAR *name); /* 13 */

static VOID CALLBACK on_dll(ULONG reason, const dll_notif_data *d, void *ctx)
{
    WCHAR name[64];
    if (reason != 1 /* LDR_DLL_NOTIFICATION_REASON_LOADED */ || !d->BaseDllName) return;
    lstrcpynW(name, d->BaseDllName->Buffer, min(64, d->BaseDllName->Length / 2 + 1));
    if (wv2_args[0] && !lstrcmpiW(name, L"WebView2Loader.dll")) {
        WCHAR full[MAX_PATH]; lstrcpynW(full, d->FullDllName->Buffer, min(MAX_PATH, d->FullDllName->Length / 2 + 1));
        patch_loader((HMODULE)d->DllBase, full);
    } else if (!lstrcmpiW(name, L"riched20.dll")) {
        WCHAR full[MAX_PATH]; lstrcpynW(full, d->FullDllName->Buffer, min(MAX_PATH, d->FullDllName->Length / 2 + 1));
        richedit_on_load((HMODULE)d->DllBase, full);
    } else if (!lstrcmpiW(name, L"xul.dll") || !lstrcmpiW(name, L"mozglue.dll")) patch_gecko((BYTE *)d->DllBase, name);
    else patch_autodesk((HMODULE)d->DllBase, name);
}

static void fix_webview2(void)
{
    WCHAR env[1024];
    DWORD n = GetEnvironmentVariableW(L"RVTFIX_WV2_ARGS", env, 1024);
    if (n && n < 1024) lstrcpyW(wv2_args, env);
    else if (!n && GetLastError() != ERROR_ENVVAR_NOT_FOUND) wv2_args[0] = 0;
    if (!wv2_args[0]) { trace("WebView2: disabled (RVTFIX_WV2_ARGS is empty)\n"); return; }
    HMODULE m = GetModuleHandleW(L"WebView2Loader.dll"); /* already loaded: patch it too; later ones in on_dll */
    if (m) patch_loader(m, L"(already loaded)");
}

/* --- 3. CefSharp: browser process command line --- */
static WCHAR *cef_cmdline;
static LPWSTR WINAPI hook_getcmdline(void) { return cef_cmdline; }

static void fix_cef(void)
{
    WCHAR args[1024], path[MAX_PATH], *slash;
    const WCHAR *def = L"--in-process-gpu";                  /* 2023: CefSharp\libcef.dll */
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\'))) return;
    if (lstrcmpiW(slash + 1, L"Revit.exe")) return; /* AdPreviewGenerator.exe sits in the same folder: not its flags */
    lstrcpyW(slash + 1, L"CefSharp\\libcef.dll");
    if (GetFileAttributesW(path) == INVALID_FILE_ATTRIBUTES) {
        lstrcpyW(slash + 1, L"libcef.dll");
        if (GetFileAttributesW(path) == INVALID_FILE_ATTRIBUTES) return; /* no CefSharp in this Revit */
        def = L"--in-process-gpu --disable-gpu";             /* 2025: libcef.dll next to Revit.exe */
    }
    DWORD n = GetEnvironmentVariableW(L"RVTFIX_CEF_ARGS", args, 1024);
    if (!n && GetLastError() != ERROR_ENVVAR_NOT_FOUND) args[0] = 0;
    else if (!n || n >= 1024) lstrcpyW(args, def);
    if (!args[0]) { trace("CefSharp: disabled (RVTFIX_CEF_ARGS is empty)\n"); return; }
    const WCHAR *cur = GetCommandLineW();
    cef_cmdline = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, (lstrlenW(cur) + 2 + lstrlenW(args)) * sizeof(WCHAR)); /* never freed */
    if (!cef_cmdline) return;
    lstrcpyW(cef_cmdline, cur); lstrcatW(cef_cmdline, L" "); lstrcatW(cef_cmdline, args);
    const WCHAR *dlls[] = {L"kernelbase.dll", L"kernel32.dll"};
    int i, ok = 0;
    for (i = 0; i < 2; i++) {
        HMODULE m = GetModuleHandleW(dlls[i]);
        BYTE *thunk = m ? alloc_near((BYTE *)m, 0x1000) : NULL;
        void *orig;
        if (thunk && patch_export(m, "GetCommandLineW", (void *)hook_getcmdline, &orig, thunk)) {
            FlushInstructionCache(GetCurrentProcess(), thunk, 16); ok++;
        }
    }
    trace("CefSharp: GetCommandLineW += \"%ls\" (%d of 2 exports)\n", args, ok);
}

/* --- 4, 5. Autodesk DLLs --- */
static BOOL have_d3dwp;

static BOOL write_mem(void *dst, const void *src, SIZE_T size)
{
    MEMORY_BASIC_INFORMATION mbi;
    DWORD old, rw = PAGE_READWRITE;
    if (VirtualQuery(dst, &mbi, sizeof(mbi)) && (mbi.Protect & 0xf0)) rw = PAGE_EXECUTE_READWRITE; /* keep code runnable */
    if (!VirtualProtect(dst, size, rw, &old)) return FALSE;
    CopyMemory(dst, src, size);
    VirtualProtect(dst, size, old, &old);
    return TRUE;
}

static void patch_ogs(BYTE *base)
{
    static const WCHAR from[] = L"D3D11.dll", to[] = L"d3dwp.dll"; /* with the terminating 0 */
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_SECTION_HEADER *s = IMAGE_FIRST_SECTION(nt);
    BYTE *hit = NULL;
    int i, n = 0;
    for (i = 0; i < nt->FileHeader.NumberOfSections; i++, s++) {
        BYTE *p = base + s->VirtualAddress, *end = p + (s->Misc.VirtualSize ? s->Misc.VirtualSize : s->SizeOfRawData);
        for (; p + sizeof(from) <= end; p++)
            if (*p == 'D' && !memcmp(p, from, sizeof(from))) { hit = p; n++; }
    }
    if (n == 1 && write_mem(hit, to, sizeof(to)))
        trace("OGSDeviceDX11.dll: L\"D3D11.dll\" -> L\"d3dwp.dll\" at +0x%lx\n", (DWORD)(hit - base));
    else
        trace("OGSDeviceDX11.dll: %d L\"D3D11.dll\" found, expected 1: left as is\n", n);
}

/* --- 15. OGSDeviceDX11.dll's D3DCOMPILER_47 imports: Microsoft's compiler, not Wine's --- */
static HMODULE own_compiler(void)   /* a d3dcompiler_47.dll loaded from Revit's folder (OGS loads d3dcompiler_v2\) */
{
    HMODULE mods[1024];
    WCHAR dir[MAX_PATH], path[MAX_PATH], *slash, *b;
    DWORD need, i, n;
    if (!GetModuleFileNameW(NULL, dir, MAX_PATH) || !(slash = wcsrchr(dir, L'\\'))) return NULL;
    slash[1] = 0;
    n = lstrlenW(dir);
    if (!K32EnumProcessModules(GetCurrentProcess(), mods, sizeof(mods), &need)) return NULL;
    for (i = 0; i < need / sizeof(HMODULE) && i < 1024; i++) {
        if (!GetModuleFileNameW(mods[i], path, MAX_PATH) || CompareStringOrdinal(path, n, dir, n, TRUE) != CSTR_EQUAL) continue;
        b = wcsrchr(path, L'\\');
        if (b && !lstrcmpiW(b + 1, L"d3dcompiler_47.dll")) return mods[i];
    }
    return NULL;
}

static void patch_compiler(BYTE *base)
{
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    IMAGE_IMPORT_DESCRIPTOR *imp;
    HMODULE own = NULL;
    int moved = 0, kept = 0, missing = 0;
    if (!dir.VirtualAddress) return;
    for (imp = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir.VirtualAddress); imp->Name; imp++) {
        IMAGE_THUNK_DATA *names, *slots;
        /* without OriginalFirstThunk the names are gone: FirstThunk of a loaded image holds addresses */
        if (lstrcmpiA((const char *)(base + imp->Name), "d3dcompiler_47.dll") || !imp->OriginalFirstThunk) continue;
        if (!own && !(own = own_compiler())) { trace("OGSDeviceDX11.dll: no d3dcompiler_47.dll from Revit's folder loaded, left as is\n"); return; }
        names = (IMAGE_THUNK_DATA *)(base + imp->OriginalFirstThunk);
        slots = (IMAGE_THUNK_DATA *)(base + imp->FirstThunk);
        for (; names->u1.AddressOfData; names++, slots++) {
            FARPROC want;
            ULONG_PTR v;
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) want = GetProcAddress(own, (LPCSTR)IMAGE_ORDINAL(names->u1.Ordinal));
            else want = GetProcAddress(own, (const char *)((IMAGE_IMPORT_BY_NAME *)(base + names->u1.AddressOfData))->Name);
            if (!want) { missing++; continue; }
            if (slots->u1.Function == (ULONG_PTR)want) { kept++; continue; }
            v = (ULONG_PTR)want;
            if (write_mem(&slots->u1.Function, &v, sizeof(v))) moved++;
        }
    }
    if (own) trace("OGSDeviceDX11.dll: d3dcompiler_47 imports -> Revit's own: %d moved, %d already there, %d not found\n", moved, kept, missing);
}

static void patch_mfc(BYTE *base)
{
    static const char from[] = "SetDialogControlDpiChangeBehavior";
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    IMAGE_IMPORT_DESCRIPTOR *imp;
    const char *how = "not imported";
    for (imp = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir.VirtualAddress); dir.VirtualAddress && imp->Name; imp++) {
        if (lstrcmpiA((char *)(base + imp->Name), "user32.dll") || !imp->OriginalFirstThunk) continue;
        IMAGE_THUNK_DATA *names = (IMAGE_THUNK_DATA *)(base + imp->OriginalFirstThunk);
        IMAGE_THUNK_DATA *iat = (IMAGE_THUNK_DATA *)(base + imp->FirstThunk);
        for (; names->u1.AddressOfData; names++, iat++) {
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
            IMAGE_IMPORT_BY_NAME *ibn = (IMAGE_IMPORT_BY_NAME *)(base + names->u1.AddressOfData);
            if (lstrcmpA((char *)ibn->Name, from)) continue;
            if (iat->u1.Function == names->u1.Function) { /* not bound yet: the loader binds the new name */
                char to[sizeof(from)] = "IsWindow";
                how = write_mem(ibn->Name, to, sizeof(to)) ? "renamed to IsWindow before binding" : "rename failed";
            } else {
                ULONG_PTR fn = (ULONG_PTR)IsWindow;
                how = write_mem(&iat->u1.Function, &fn, sizeof(fn)) ? "bound stub replaced with IsWindow" : "IAT write failed";
            }
        }
    }
    trace("DesktopMFC.dll: USER32!%s: %s\n", from, how);
}

/* --- 13. Wine Gecko: the C locale stays Revit's --- */
typedef char *(__cdecl *setlocale_fn)(int, const char *);
static setlocale_fn orig_setlocale;

static char *__cdecl gecko_setlocale(int category, const char *locale)
{
    return orig_setlocale(category, NULL);
}

static void patch_gecko(BYTE *base, const WCHAR *name)
{
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    IMAGE_IMPORT_DESCRIPTOR *imp;
    const char *how = "not imported";
    for (imp = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir.VirtualAddress); dir.VirtualAddress && imp->Name; imp++) {
        if (lstrcmpiA((char *)(base + imp->Name), "api-ms-win-crt-locale-l1-1-0.dll") || !imp->OriginalFirstThunk) continue;
        IMAGE_THUNK_DATA *names = (IMAGE_THUNK_DATA *)(base + imp->OriginalFirstThunk);
        IMAGE_THUNK_DATA *iat = (IMAGE_THUNK_DATA *)(base + imp->FirstThunk);
        for (; names->u1.AddressOfData; names++, iat++) {
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
            IMAGE_IMPORT_BY_NAME *ibn = (IMAGE_IMPORT_BY_NAME *)(base + names->u1.AddressOfData);
            if (lstrcmpA((char *)ibn->Name, "setlocale")) continue;
            if (iat->u1.Function == names->u1.Function) { how = "not bound yet: left as is"; continue; }
            ULONG_PTR fn = (ULONG_PTR)gecko_setlocale;
            orig_setlocale = (setlocale_fn)iat->u1.Function;
            how = write_mem(&iat->u1.Function, &fn, sizeof(fn)) ? "only answers now" : "IAT write failed";
        }
    }
    trace("%ls: setlocale: %s\n", name, how);
}

/* --- 10. Textures: cache of OIIOImageHandler::GetImageDesc --- */
#define IMGDESC_SIZE 0x30
#define IMGDESC_TTL 2000   /* ms: a texture file changed on disk is read again after this */
#define IMGDESC_SLOTS 4096
typedef void *(*get_image_desc_fn)(void *self, const void *path);
typedef const WCHAR *(*kstring_wcs_fn)(const void *str);
typedef void *(*heap_new_fn)(size_t);
static BOOL imgcache_on;
static BOOL paging_on;
static get_image_desc_fn orig_get_image_desc;   /* the moved prologue, then a jump back */
static kstring_wcs_fn kstring_wcs;              /* OGSObjects!KString::operator const wchar_t * */
static heap_new_fn *imgdesc_new_slot;           /* the import slot of the function's own operator new */
static heap_new_fn imgdesc_new;                 /* OGSObjects!HeapOperators::operator new(size_t): what that slot must hold */
static SRWLOCK imgdesc_lock = SRWLOCK_INIT;
static struct { WCHAR *path; ULONGLONG time; BOOL none; BYTE desc[IMGDESC_SIZE]; } imgdesc[IMGDESC_SLOTS];

static unsigned imgdesc_hash(const WCHAR *s)
{
    unsigned h = 2166136261u;
    for (; *s; s++) h = (h ^ (*s | 0x20)) * 16777619u;   /* paths compare without case */
    return h;
}

static void *hook_get_image_desc(void *self, const void *str)
{
    const WCHAR *path = kstring_wcs(str);
    ULONGLONG now = GetTickCount64();
    unsigned h, i;
    void *desc;
    /* the slot is bound only after the patch; another allocator there (another build): no cache, the copy needs ours */
    if (!path || !*path || *imgdesc_new_slot != imgdesc_new) return orig_get_image_desc(self, str);
    h = imgdesc_hash(path);
    AcquireSRWLockShared(&imgdesc_lock);
    for (i = 0; i < 8; i++) {
        unsigned k = (h + i) % IMGDESC_SLOTS;
        if (!imgdesc[k].path || now - imgdesc[k].time >= IMGDESC_TTL || lstrcmpiW(imgdesc[k].path, path)) continue;
        if (imgdesc[k].none) { ReleaseSRWLockShared(&imgdesc_lock); return NULL; }
        if ((desc = (*imgdesc_new_slot)(IMGDESC_SIZE))) CopyMemory(desc, imgdesc[k].desc, IMGDESC_SIZE);
        ReleaseSRWLockShared(&imgdesc_lock);
        return desc ? desc : orig_get_image_desc(self, str);
    }
    ReleaseSRWLockShared(&imgdesc_lock);
    desc = orig_get_image_desc(self, str);
    AcquireSRWLockExclusive(&imgdesc_lock);
    for (i = 0; i < 8; i++) {   /* a free, stale or same-path slot; all 8 fresh: not cached */
        unsigned k = (h + i) % IMGDESC_SLOTS;
        if (imgdesc[k].path && now - imgdesc[k].time < IMGDESC_TTL && lstrcmpiW(imgdesc[k].path, path)) continue;
        SIZE_T n = (lstrlenW(path) + 1) * sizeof(WCHAR);
        WCHAR *copy = HeapAlloc(GetProcessHeap(), 0, n);
        if (!copy) break;
        CopyMemory(copy, path, n);
        if (imgdesc[k].path) HeapFree(GetProcessHeap(), 0, imgdesc[k].path);
        imgdesc[k].path = copy; imgdesc[k].time = now; imgdesc[k].none = !desc;
        if (desc) CopyMemory(imgdesc[k].desc, desc, IMGDESC_SIZE);
        break;
    }
    ReleaseSRWLockExclusive(&imgdesc_lock);
    return desc;
}

static void patch_imagedesc(HMODULE mod)
{
    /* movq %rbx,0x18(%rsp); push rbp, rsi, rdi, r12, r13: whole instructions, nothing relative to rip */
    static const BYTE prologue[12] = {0x48, 0x89, 0x5c, 0x24, 0x18, 0x55, 0x56, 0x57, 0x41, 0x54, 0x41, 0x55};
    HMODULE objects = GetModuleHandleW(L"OGSObjects.dll");   /* imported by OGSOIIOIntegration: already mapped */
    BYTE *f = (BYTE *)GetProcAddress(mod, "?GetImageDesc@OIIOImageHandler@Devices@OGS@@UEAAPEAUImageDesc@23@AEBVKString@Objects@3@@Z");
    BYTE *tramp, back[12] = {0x48, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xe0};
    if (objects) {
        kstring_wcs = (kstring_wcs_fn)GetProcAddress(objects, "??BKString@Objects@OGS@@QEBAPEB_WXZ");
        imgdesc_new = (heap_new_fn)GetProcAddress(objects, "??2HeapOperators@Objects@OGS@@SAPEAX_K@Z");
    }
    /* +0x3b: "mov ecx, 30h; call [rip+disp]": the ImageDesc's allocation, through OGSObjects!HeapOperators::operator new */
    if (!f || !kstring_wcs || !imgdesc_new || memcmp(f, prologue, sizeof(prologue)) || f[0x3b] != 0xb9 ||
        *(DWORD *)(f + 0x3c) != IMGDESC_SIZE || f[0x40] != 0xff || f[0x41] != 0x15) {
        trace("OGSOIIOIntegration.dll: GetImageDesc not as expected: no texture cache\n");
        return;
    }
    imgdesc_new_slot = (heap_new_fn *)(f + 0x46 + *(INT32 *)(f + 0x42));   /* read at each call: bound by then */
    if (!(tramp = alloc_near(f, 0x1000))) { trace("OGSOIIOIntegration.dll: no memory for the trampoline\n"); return; }
    BYTE *cont = f + sizeof(prologue);
    CopyMemory(tramp, prologue, sizeof(prologue));
    CopyMemory(back + 2, &cont, sizeof(cont));   /* rax is free at a call's start: not an argument */
    CopyMemory(tramp + sizeof(prologue), back, sizeof(back));
    FlushInstructionCache(GetCurrentProcess(), tramp, sizeof(prologue) + sizeof(back));
    orig_get_image_desc = (get_image_desc_fn)tramp;
    if (write_jump(f, (void *)hook_get_image_desc)) trace("OGSOIIOIntegration.dll: GetImageDesc cached for %d ms\n", IMGDESC_TTL);
}

/* --- 14. The low memory check: Wine's PagefileUsage is the reserved address space --- */
static void patch_paging(HMODULE mod)
{
    static const BYTE no[] = { 0x31, 0xc0, 0xc3 };   /* xor eax,eax; ret: bool false */
    BYTE *f = (BYTE *)GetProcAddress(mod, "?checkForExcessivePaging@SysUtil@@YA_NXZ");
    if (!f) { trace("Utility.dll: no SysUtil::checkForExcessivePaging, left as is\n"); return; }
    trace("Utility.dll: low memory check %s\n", write_mem(f, no, sizeof(no)) ? "answers false" : "write failed");
}

static void patch_autodesk(HMODULE mod, const WCHAR *name)
{
    if (!lstrcmpiW(name, L"OGSDeviceDX11.dll")) {
        patch_compiler((BYTE *)mod);
        if (have_d3dwp) patch_ogs((BYTE *)mod);
        else trace("OGSDeviceDX11.dll: no d3dwp.dll next to Revit.exe, left as is\n");
    } else if (!lstrcmpiW(name, L"DesktopMFC.dll")) patch_mfc((BYTE *)mod);
    else if (imgcache_on && !lstrcmpiW(name, L"OGSOIIOIntegration.dll")) patch_imagedesc(mod);
    else if (paging_on && !lstrcmpiW(name, L"Utility.dll")) patch_paging(mod);
}

static void fix_autodesk(void)
{
    WCHAR path[MAX_PATH], *slash;
    HMODULE m;
    if (GetModuleFileNameW(NULL, path, MAX_PATH) && (slash = wcsrchr(path, L'\\'))) {
        WCHAR env[2];
        imgcache_on = !lstrcmpiW(slash + 1, L"Revit.exe");
        SetLastError(0);   /* an empty variable leaves the last error as it was */
        if (imgcache_on && !GetEnvironmentVariableW(L"RVTFIX_IMGCACHE", env, 2) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
            imgcache_on = FALSE;
            trace("texture cache: disabled (RVTFIX_IMGCACHE is empty)\n");
        }
        paging_on = !lstrcmpiW(slash + 1, L"Revit.exe");
        SetLastError(0);
        if (paging_on && !GetEnvironmentVariableW(L"RVTFIX_PAGING", env, 2) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
            paging_on = FALSE;
            trace("low memory check: left as is (RVTFIX_PAGING is empty)\n");
        }
        lstrcpyW(slash + 1, L"d3dwp.dll");
        have_d3dwp = GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES;
    }
    if ((m = GetModuleHandleW(L"OGSDeviceDX11.dll"))) patch_autodesk(m, L"OGSDeviceDX11.dll");
    if ((m = GetModuleHandleW(L"DesktopMFC.dll"))) patch_autodesk(m, L"DesktopMFC.dll");
    if ((m = GetModuleHandleW(L"OGSOIIOIntegration.dll"))) patch_autodesk(m, L"OGSOIIOIntegration.dll");
    if ((m = GetModuleHandleW(L"Utility.dll"))) patch_autodesk(m, L"Utility.dll");
}

/* DLLs loaded later: WebView2Loader.dll (2), OGSDeviceDX11.dll, DesktopMFC.dll, OGSOIIOIntegration.dll and Utility.dll (4, 5, 10, 14). */
static void watch_dlls(void)
{
    ldr_register_fn reg = (ldr_register_fn)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "LdrRegisterDllNotification");
    void *cookie;
    if (!reg || reg(0, on_dll, NULL, &cookie)) trace("no LdrRegisterDllNotification: DLLs loaded later are not fixed\n");
}

/* --- 6. WebView2 host window: the browser's window leaves before the host is destroyed --- */
typedef BOOL (WINAPI *destroy_fn)(HWND);
static destroy_fn orig_destroy;
#define MAX_RESCUE 64
struct rescue { HWND hwnd[MAX_RESCUE], parent[MAX_RESCUE]; int n, missed; };

static BOOL CALLBACK find_browser(HWND hwnd, LPARAM lp) /* the top Chrome_WidgetWin_* of another process */
{
    struct rescue *r = (struct rescue *)lp;
    char cls[32];
    HWND parent = GetAncestor(hwnd, GA_PARENT);
    if (foreign(hwnd) && parent && !foreign(parent) && GetClassNameA(hwnd, cls, sizeof(cls))) {
        cls[17] = 0;   /* the prefix: "Chrome_WidgetWin_" is 17 characters */
        if (lstrcmpA(cls, "Chrome_WidgetWin_")) return TRUE;
        if (r->n < MAX_RESCUE) r->hwnd[r->n++] = hwnd;
        else r->missed++;
    }
    return TRUE;
}

static BOOL WINAPI hook_destroy(HWND hwnd)
{
    struct rescue r = {0};
    DWORD err;
    BOOL ok;
    int i;
    /* only a window this thread may destroy: DestroyWindow fails on another thread's window */
    if (hwnd && GetWindowThreadProcessId(hwnd, NULL) == GetCurrentThreadId())
        EnumChildWindows(hwnd, find_browser, (LPARAM)&r);
    if (r.missed) trace("DestroyWindow %p: %d more browser windows left inside\n", hwnd, r.missed);
    for (i = 0; i < r.n; i++) {
        r.parent[i] = SetParent(r.hwnd[i], HWND_MESSAGE);
        trace("DestroyWindow %p: browser window %p from %p to HWND_MESSAGE%s\n", hwnd, r.hwnd[i], r.parent[i],
              r.parent[i] ? "" : " failed");
    }
    ok = orig_destroy(hwnd);
    if (!ok && r.n) { /* refused (a CBT hook): the host lives on, so its browser windows go back */
        err = GetLastError();
        for (i = 0; i < r.n; i++)
            if (r.parent[i] && IsWindow(r.hwnd[i]) && IsWindow(r.parent[i])) SetParent(r.hwnd[i], r.parent[i]);
        trace("DestroyWindow %p failed: browser windows put back\n", hwnd);
        SetLastError(err);
    }
    return ok;
}

static void fix_destroy(void)
{
    HMODULE user = GetModuleHandleW(L"user32.dll");
    BYTE *thunk;
    if (!user || !(thunk = alloc_near((BYTE *)user, 0x1000))) { trace("user32: no thunk\n"); return; }
    if (patch_export(user, "DestroyWindow", (void *)hook_destroy, (void **)&orig_destroy, thunk))
        trace("user32!DestroyWindow: browser windows of another process leave first\n");
    else
        trace("user32: DestroyWindow not found\n");
    FlushInstructionCache(GetCurrentProcess(), thunk, 16);
}

/* --- 7. maximize on a secondary monitor --- */
#define MAXPOS_PROP L"rvtfix.maxpos"   /* the original window procedure */
static int maxpos_traces;
static LRESULT CALLBACK maxpos_proc_w(HWND, UINT, WPARAM, LPARAM);
static LRESULT CALLBACK maxpos_proc_a(HWND, UINT, WPARAM, LPARAM);

static void maxpos_adjust(HWND hwnd, MINMAXINFO *m) /* Revit's answer for this monitor, relative to it -> absolute */
{
    MONITORINFO mi = { sizeof(mi) };
    if (!GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mi) || (mi.dwFlags & MONITORINFOF_PRIMARY))
        return;   /* on the main monitor relative and absolute are the same */
    if (m->ptMaxPosition.x != mi.rcWork.left - mi.rcMonitor.left || m->ptMaxPosition.y != mi.rcWork.top - mi.rcMonitor.top ||
        m->ptMaxSize.x != mi.rcWork.right - mi.rcWork.left || m->ptMaxSize.y != mi.rcWork.bottom - mi.rcWork.top)
        return;   /* absolute, Wine's defaults (it moves them after us) or another form: not guessed */
    m->ptMaxPosition.x = mi.rcWork.left;
    m->ptMaxPosition.y = mi.rcWork.top;
    if (maxpos_traces++ < 16)
        trace("maximize %p: position moved to %ld,%ld (secondary monitor)\n", hwnd, m->ptMaxPosition.x, m->ptMaxPosition.y);
}

static LRESULT maxpos_common(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, BOOL unicode)
{
    WNDPROC orig = (WNDPROC)GetPropW(hwnd, MAXPOS_PROP), ours = unicode ? maxpos_proc_w : maxpos_proc_a;
    LRESULT r;
    if (!orig) return unicode ? DefWindowProcW(hwnd, msg, wp, lp) : DefWindowProcA(hwnd, msg, wp, lp);
    if (msg == WM_NCDESTROY) { /* the original goes back first: a procedure below that unhooks itself sees its own */
        RemovePropW(hwnd, MAXPOS_PROP);
        if (unicode && (WNDPROC)GetWindowLongPtrW(hwnd, GWLP_WNDPROC) == ours) SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)orig);
        if (!unicode && (WNDPROC)GetWindowLongPtrA(hwnd, GWLP_WNDPROC) == ours) SetWindowLongPtrA(hwnd, GWLP_WNDPROC, (LONG_PTR)orig);
    }
    r = unicode ? CallWindowProcW(orig, hwnd, msg, wp, lp) : CallWindowProcA(orig, hwnd, msg, wp, lp);
    if (msg == WM_GETMINMAXINFO && lp) maxpos_adjust(hwnd, (MINMAXINFO *)lp);
    return r;
}
static LRESULT CALLBACK maxpos_proc_w(HWND h, UINT m, WPARAM w, LPARAM l) { return maxpos_common(h, m, w, l, TRUE); }
static LRESULT CALLBACK maxpos_proc_a(HWND h, UINT m, WPARAM w, LPARAM l) { return maxpos_common(h, m, w, l, FALSE); }

/* a window is shown (in its own thread): after its own subclassing, so ours sees the final answer. Of the same type
 * (ANSI or Unicode) as the window: SetWindowLongPtrW would make an ANSI window Unicode */
static void CALLBACK maxpos_on_show(HWINEVENTHOOK hook, DWORD ev, HWND hwnd, LONG obj, LONG child, DWORD tid, DWORD time)
{
    WNDPROC orig;
    BOOL unicode;
    if (obj != OBJID_WINDOW || child != CHILDID_SELF || !hwnd || GetPropW(hwnd, MAXPOS_PROP)) return;
    if (GetAncestor(hwnd, GA_PARENT) != GetDesktopWindow() || !(GetWindowLongW(hwnd, GWL_STYLE) & WS_MAXIMIZEBOX)) return;
    if (GetWindowThreadProcessId(hwnd, NULL) != GetCurrentThreadId()) return;
    unicode = IsWindowUnicode(hwnd);
    orig = (WNDPROC)(unicode ? GetWindowLongPtrW(hwnd, GWLP_WNDPROC) : GetWindowLongPtrA(hwnd, GWLP_WNDPROC));
    if (!orig || orig == maxpos_proc_w || orig == maxpos_proc_a) return;
    if (!SetPropW(hwnd, MAXPOS_PROP, (HANDLE)orig)) return;   /* without it our procedure could not pass anything on */
    SetLastError(0);
    if (!(unicode ? SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)maxpos_proc_w)
                  : SetWindowLongPtrA(hwnd, GWLP_WNDPROC, (LONG_PTR)maxpos_proc_a)) && GetLastError())
        RemovePropW(hwnd, MAXPOS_PROP);   /* refused: the window stays as it was, the next show tries again */
}

static void fix_maxpos(HINSTANCE inst)
{
    WCHAR path[MAX_PATH], *slash, env[8];
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    SetLastError(0);   /* an empty variable leaves the last error as it was */
    if (!GetEnvironmentVariableW(L"RVTFIX_MAXPOS", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("maximize: disabled (RVTFIX_MAXPOS is empty)\n");
        return;
    }
    if (SetWinEventHook(EVENT_OBJECT_SHOW, EVENT_OBJECT_SHOW, inst, maxpos_on_show, GetCurrentProcessId(), 0, WINEVENT_INCONTEXT))
        trace("maximize: windows on a secondary monitor get its origin\n");
    else
        trace("maximize: no WinEvent hook (%lu)\n", GetLastError());
}

/* --- 8. WebView2 host window: no WS_EX_TRANSPARENT above it --- */
static int opaque_traces;

static void CALLBACK opaque_on_event(HWINEVENTHOOK hook, DWORD ev, HWND hwnd, LONG obj, LONG child, DWORD tid, DWORD time)
{
    char cls[32];
    HWND p, desk = GetDesktopWindow();
    int depth = 0;
    if (ev == EVENT_OBJECT_DESTROY || obj != OBJID_WINDOW || child != CHILDID_SELF || !hwnd || foreign(hwnd)) return;
    if (!GetClassNameA(hwnd, cls, sizeof(cls))) return;
    cls[17] = 0;   /* the prefix: "Chrome_WidgetWin_" is 17 characters */
    if (lstrcmpA(cls, "Chrome_WidgetWin_")) return;
    for (p = GetAncestor(hwnd, GA_PARENT); p && p != desk && depth++ < 32 && !foreign(p); p = GetAncestor(p, GA_PARENT)) {
        LONG_PTR ex = GetWindowLongPtrW(p, GWL_EXSTYLE);
        if (!(ex & WS_EX_TRANSPARENT)) continue;
        SetWindowLongPtrW(p, GWL_EXSTYLE, ex & ~WS_EX_TRANSPARENT);
        if (opaque_traces++ < 16) trace("WebView2 host %p: WS_EX_TRANSPARENT cleared on its ancestor %p\n", hwnd, p);
    }
}

static void fix_opaque(HINSTANCE inst)
{
    WCHAR path[MAX_PATH], *slash, env[8];
    HWINEVENTHOOK shown;
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    SetLastError(0);   /* an empty variable leaves the last error as it was */
    if (!GetEnvironmentVariableW(L"RVTFIX_WV2_OPAQUE", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("WebView2 host: disabled (RVTFIX_WV2_OPAQUE is empty)\n");
        return;
    }
    /* both hooks or none: without the parent change a host moved under a new transparent ancestor goes blank again */
    if (!(shown = SetWinEventHook(EVENT_OBJECT_CREATE, EVENT_OBJECT_SHOW, inst, opaque_on_event, GetCurrentProcessId(), 0,
                                  WINEVENT_INCONTEXT))) {
        trace("WebView2 host: no WinEvent hook (%lu)\n", GetLastError());
        return;
    }
    if (!SetWinEventHook(EVENT_OBJECT_PARENTCHANGE, EVENT_OBJECT_PARENTCHANGE, inst, opaque_on_event, GetCurrentProcessId(), 0,
                         WINEVENT_INCONTEXT)) {
        trace("WebView2 host: no WinEvent hook for parent changes (%lu)\n", GetLastError());
        UnhookWinEvent(shown);
        return;
    }
    trace("WebView2 host: no WS_EX_TRANSPARENT above it\n");
}

/* --- 9. status bar in the dark theme --- */
typedef HRESULT (WINAPI *draw_theme_bg_fn)(HANDLE, HDC, int, int, const RECT *, const RECT *);
static draw_theme_bg_fn orig_draw_theme_bg;
#define SB_DARK RGB(59, 68, 83)   /* Revit 2027's own status bar panes in the dark theme */
#define SP_GRIPPER 3              /* vssym32.h: the size grip keeps its look */

static BOOL bottle_dark(void) /* AppsUseLightTheme = 0, read at every paint: a cached value could miss a theme change */
{
    DWORD v = 1, size = sizeof(v);
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                     L"AppsUseLightTheme", RRF_RT_REG_DWORD, NULL, &v, &size)) v = 1;
    return !v;
}

static BOOL is_statusbar(HWND hwnd)
{
    WCHAR cls[32];
    return GetClassNameW(hwnd, cls, 32) && !lstrcmpiW(cls, L"msctls_statusbar32");
}

static HRESULT WINAPI hook_draw_theme_bg(HANDLE theme, HDC hdc, int part, int state, const RECT *rc, const RECT *clip)
{
    HWND hwnd;
    RECT r;
    if (part != SP_GRIPPER && rc && (hwnd = WindowFromDC(hdc)) && is_statusbar(hwnd) && bottle_dark()) {
        if (!clip || IntersectRect(&r, rc, clip)) {
            if (!clip) r = *rc;
            COLORREF old = SetDCBrushColor(hdc, SB_DARK);
            FillRect(hdc, &r, GetStockObject(DC_BRUSH));
            SetDCBrushColor(hdc, old);
        }
        return S_OK;
    }
    return orig_draw_theme_bg(theme, hdc, part, state, rc, clip);
}

static int replace_pointer(HMODULE mod, void *from, void *to) /* in the module's writable sections: its import slots */
{
    BYTE *base = (BYTE *)mod;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_SECTION_HEADER *s = IMAGE_FIRST_SECTION(nt);
    int i, n = 0;
    for (i = 0; i < nt->FileHeader.NumberOfSections; i++, s++) {
        if (!(s->Characteristics & IMAGE_SCN_MEM_WRITE)) continue;
        void **p = (void **)(base + s->VirtualAddress), **end = (void **)((BYTE *)p + s->Misc.VirtualSize);
        for (; p < end; p++)
            if (*p == from && write_mem(p, &to, sizeof(to))) n++;
    }
    return n;
}

static void fix_statusbar(void)
{
    WCHAR path[MAX_PATH], *slash, env[8];
    HMODULE ux, mods[512];
    DWORD need = 0, i;
    BYTE *thunk;
    int n = 0;
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    SetLastError(0);
    if (!GetEnvironmentVariableW(L"RVTFIX_STATUSBAR", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("status bar: disabled (RVTFIX_STATUSBAR is empty)\n");
        return;
    }
    if (!(ux = LoadLibraryW(L"uxtheme.dll")) || !(thunk = alloc_near((BYTE *)ux, 0x1000))) { trace("uxtheme: no thunk\n"); return; }
    if (!patch_export(ux, "DrawThemeBackground", (void *)hook_draw_theme_bg, (void **)&orig_draw_theme_bg, thunk)) {
        trace("uxtheme: DrawThemeBackground not found\n");
        return;
    }
    FlushInstructionCache(GetCurrentProcess(), thunk, 16);
    /* a comctl32 that has already called it keeps the resolved address in its delay import slot */
    if (K32EnumProcessModules(GetCurrentProcess(), mods, sizeof(mods), &need))
        for (i = 0; i < need / sizeof(HMODULE) && i < 512; i++)
            if (GetModuleFileNameW(mods[i], path, MAX_PATH) && (slash = wcsrchr(path, L'\\')) &&
                !lstrcmpiW(slash + 1, L"comctl32.dll"))
                n += replace_pointer(mods[i], (void *)orig_draw_theme_bg, (void *)hook_draw_theme_bg);
    trace("status bar: DrawThemeBackground hooked (%d resolved slots in comctl32 replaced)\n", n);
}

/* --- 11. dialogs drag in jumps (macOS 27 child windows) --- */
#define DRAG_PROP L"rvtfix.dragowner"   /* our struct drag: the original procedure and the state of a drag */
enum { DRAG_NONE, DRAG_ENTERED, DRAG_DETACHED, DRAG_ENDED, DRAG_RESTORING };   /* see struct drag */
enum { DRAG_GONE, DRAG_DONE, DRAG_FAILED };
struct drag {
    WNDPROC orig;
    BOOL unicode;
    int state;      /* ENTERED: a drag began, owner still set; DETACHED: no owner while dragged; ENDED: waits for attach */
    int depth;      /* frames of our procedure (and holds) using this struct: it is freed when the last one ends */
    int gen;        /* number of the drag, carried by the posted messages: a stale one is skipped */
    BOOL pending;   /* detach came inside another message of this window: post it again when that one ends */
    BOOL refresh;   /* Cocoa still has to see the owner again: done when the owner is shown */
    BOOL disabled;  /* the owner was disabled when its owned window was detached (a modal dialog) */
    BOOL dead;      /* WM_NCDESTROY seen */
    HWND owner;
};
static UINT drag_detach_msg, drag_attach_msg;
static int drag_installs;
static LRESULT CALLBACK drag_proc_w(HWND, UINT, WPARAM, LPARAM);
static LRESULT CALLBACK drag_proc_a(HWND, UINT, WPARAM, LPARAM);

static struct drag *drag_get(HWND hwnd) { return (struct drag *)GetPropW(hwnd, DRAG_PROP); }

/* after a call that may run the application's code: is this still the same window, struct and drag? */
static BOOL drag_alive(HWND hwnd, struct drag *d, int gen)
{
    return !d->dead && IsWindow(hwnd) && drag_get(hwnd) == d && d->gen == gen;
}

static void drag_hold(struct drag *d) { d->depth++; }

static void drag_release(HWND hwnd, struct drag *d)
{
    if (--d->depth) return;
    if (d->dead) {
        trace("drag %p: freed\n", hwnd);
        HeapFree(GetProcessHeap(), 0, d);
        return;
    }
    if (d->pending && d->state == DRAG_ENTERED) {
        d->pending = FALSE;
        if (!PostMessageW(hwnd, drag_detach_msg, d->gen, 0)) d->state = DRAG_NONE;
    }
}

/* ours is the top procedure, or fix 7's is and ours is right under it */
static BOOL drag_ours(HWND hwnd, struct drag *d)
{
    WNDPROC cur = (WNDPROC)(d->unicode ? GetWindowLongPtrW(hwnd, GWLP_WNDPROC) : GetWindowLongPtrA(hwnd, GWLP_WNDPROC));
    WNDPROC ours = d->unicode ? drag_proc_w : drag_proc_a;
    if (cur == ours) return TRUE;
    return (cur == maxpos_proc_w || cur == maxpos_proc_a) && (WNDPROC)GetPropW(hwnd, MAXPOS_PROP) == ours;
}

static HWND drag_eligible(HWND hwnd, struct drag *d, const char **why)
{
    HWND desk = GetDesktopWindow(), owner;
    if (GetAncestor(hwnd, GA_PARENT) != desk) { *why = "not top-level"; return NULL; }
    if (IsZoomed(hwnd)) { *why = "maximized"; return NULL; }
    if (!drag_ours(hwnd, d)) { *why = "another procedure on top"; return NULL; }
    if (!(owner = GetWindow(hwnd, GW_OWNER))) { *why = "no owner"; return NULL; }
    if (GetWindowThreadProcessId(owner, NULL) != GetCurrentThreadId()) { *why = "owner in another thread"; return NULL; }
    if (GetAncestor(owner, GA_PARENT) != desk) { *why = "owner not top-level"; return NULL; }
    if (!IsWindowVisible(owner)) { *why = "owner hidden"; return NULL; }
    if (!drag_get(owner)) { *why = "owner without our procedure"; return NULL; }
    return owner;
}

/* the owner goes back; path "hidden" (the window is hidden: EndDialog, which read no owner, did not enable it) also
 * enables an owner that was disabled when the window was detached. The caller holds d. */
static int drag_reattach(HWND hwnd, struct drag *d, const char *path)
{
    int gen = d->gen;
    HWND owner = d->owner;
    BOOL ok;
    d->state = DRAG_RESTORING;
    if (GetAncestor(hwnd, GA_PARENT) != GetDesktopWindow() || GetWindow(hwnd, GW_OWNER) || !IsWindow(owner) ||
        GetWindowThreadProcessId(owner, NULL) != GetCurrentThreadId()) { /* changed meanwhile: left as it is */
        trace("drag %p: owner %p not put back (%s): the window or its owner changed\n", hwnd, owner, path);
        d->state = DRAG_NONE;
        d->pending = FALSE;
        return DRAG_DONE;
    }
    SetWindowLongPtrW(hwnd, GWLP_HWNDPARENT, (LONG_PTR)owner);
    if (!drag_alive(hwnd, d, gen)) return DRAG_GONE;
    if (GetWindow(hwnd, GW_OWNER) != owner) {
        trace("drag %p: owner %p could not be put back (%s)\n", hwnd, owner, path);
        d->state = DRAG_ENDED;
        return DRAG_FAILED;
    }
    if (!lstrcmpA(path, "hidden") && d->disabled && !IsWindowEnabled(owner)) {
        EnableWindow(owner, TRUE);
        if (!drag_alive(hwnd, d, gen)) return DRAG_GONE;
    }
    if (!lstrcmpA(path, "attach")) { /* the window stays: winemac makes it a child window again */
        ok = SetWindowPos(hwnd, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        if (!drag_alive(hwnd, d, gen)) return DRAG_GONE;
        if (!ok) d->refresh = TRUE;
    }
    d->state = DRAG_NONE;
    d->pending = FALSE;
    trace("drag %p: owner %p back (%s)\n", hwnd, owner, path);
    return DRAG_DONE;
}

struct drag_owner_ev { HWND owner; BOOL hide; };

static BOOL CALLBACK drag_owner_enum(HWND hwnd, LPARAM lp)
{
    struct drag_owner_ev *e = (struct drag_owner_ev *)lp;
    struct drag *d = drag_get(hwnd);
    int gen;
    BOOL ok;
    if (!d || d->dead || hwnd == e->owner) return TRUE;
    drag_hold(d);
    gen = d->gen;
    if (e->hide) {
        if (d->state == DRAG_ENTERED && GetWindow(hwnd, GW_OWNER) == e->owner)
            d->state = DRAG_NONE;   /* its pending detach is skipped */
        else if ((d->state == DRAG_DETACHED || d->state == DRAG_ENDED) && d->owner == e->owner &&
                 drag_reattach(hwnd, d, "owner hidden") != DRAG_GONE && IsWindowVisible(hwnd))
            d->refresh = TRUE;      /* a hidden owner is no Cocoa parent: done when it is shown */
    } else if (d->refresh && GetWindow(hwnd, GW_OWNER) == e->owner) {
        d->refresh = FALSE;
        ok = SetWindowPos(hwnd, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        trace("drag %p: refresh after owner %p shown (gen %d, ok %d)\n", hwnd, e->owner, gen, ok);
    }
    drag_release(hwnd, d);
    return TRUE;
}

static void drag_owner_event(HWND owner, BOOL hide)
{
    struct drag_owner_ev e = { owner, hide };
    EnumThreadWindows(GetCurrentThreadId(), drag_owner_enum, (LPARAM)&e);
}

static void drag_enter(HWND hwnd, struct drag *d)
{
    const char *why = "";
    char cls[64] = "";
    HWND owner;
    if (d->state == DRAG_ENDED) { /* a new drag before the attach of the last one: that attach is skipped */
        d->gen++;
        d->state = DRAG_DETACHED;
        return;
    }
    if (d->state != DRAG_NONE) return;
    GetClassNameA(hwnd, cls, sizeof(cls));
    if (!(owner = drag_eligible(hwnd, d, &why))) {
        trace("drag %p (%s): enter, kept (%s)\n", hwnd, cls, why);
        return;
    }
    d->gen++;
    d->state = DRAG_ENTERED;
    d->pending = FALSE;
    if (!PostMessageW(hwnd, drag_detach_msg, d->gen, 0)) d->state = DRAG_NONE;
    trace("drag %p (%s): enter, owner %p\n", hwnd, cls, owner);
}

static void drag_detach(HWND hwnd, struct drag *d, int gen)
{
    const char *why = "";
    HWND owner;
    if (d->gen != gen || d->state != DRAG_ENTERED) return;
    if (d->depth > 1) { d->pending = TRUE; return; }   /* inside another message of this window: after it */
    if (!(owner = drag_eligible(hwnd, d, &why))) {
        d->state = DRAG_NONE;
        trace("drag %p: owner kept (%s)\n", hwnd, why);
        return;
    }
    d->owner = owner;
    d->disabled = !IsWindowEnabled(owner);
    d->state = DRAG_DETACHED;
    SetWindowLongPtrW(hwnd, GWLP_HWNDPARENT, 0);
    if (!drag_alive(hwnd, d, gen)) return;
    if (GetWindow(hwnd, GW_OWNER)) {
        d->state = DRAG_NONE;
        trace("drag %p: owner %p could not be dropped\n", hwnd, owner);
        return;
    }
    if (d->state == DRAG_NONE) return;   /* the owner was hidden meanwhile and put back */
    SetWindowPos(hwnd, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    if (!drag_alive(hwnd, d, gen)) return;
    trace("drag %p: owner %p dropped%s\n", hwnd, owner, d->disabled ? " (disabled)" : "");
}

static LRESULT drag_common(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, BOOL unicode)
{
    struct drag *d = drag_get(hwnd);
    WNDPROC ours = unicode ? drag_proc_w : drag_proc_a;
    UINT flags = 0;
    LRESULT r = 0;
    if (!d) return unicode ? DefWindowProcW(hwnd, msg, wp, lp) : DefWindowProcA(hwnd, msg, wp, lp);
    drag_hold(d);   /* every frame holds d, so it outlives a WM_NCDESTROY inside the original */
    if (msg == drag_detach_msg) {
        drag_detach(hwnd, d, (int)wp);
        goto done;
    }
    if (msg == drag_attach_msg) {
        if ((int)wp == d->gen && d->state == DRAG_ENDED) drag_reattach(hwnd, d, "attach");
        goto done;
    }
    if (msg == WM_EXITSIZEMOVE) { /* before the original: a message loop inside it must not see the drag going on */
        if (d->state == DRAG_ENTERED) d->state = DRAG_NONE;
        else if (d->state == DRAG_DETACHED) {
            d->state = DRAG_ENDED;
            if (!PostMessageW(hwnd, drag_attach_msg, d->gen, 0)) trace("drag %p: attach not posted\n", hwnd);
        }
    }
    if (msg == WM_DESTROY && (d->state == DRAG_DETACHED || d->state == DRAG_ENDED)) drag_reattach(hwnd, d, "destroy");
    if (msg == WM_NCDESTROY) { /* the original goes back first, as in fix 7; d is freed when the last frame ends */
        RemovePropW(hwnd, DRAG_PROP);
        d->dead = TRUE;
        if (unicode && (WNDPROC)GetWindowLongPtrW(hwnd, GWLP_WNDPROC) == ours) SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)d->orig);
        if (!unicode && (WNDPROC)GetWindowLongPtrA(hwnd, GWLP_WNDPROC) == ours) SetWindowLongPtrA(hwnd, GWLP_WNDPROC, (LONG_PTR)d->orig);
    }
    if (msg == WM_WINDOWPOSCHANGED && lp) flags = ((WINDOWPOS *)lp)->flags;
    r = unicode ? CallWindowProcW(d->orig, hwnd, msg, wp, lp) : CallWindowProcA(d->orig, hwnd, msg, wp, lp);
    if (d->dead || drag_get(hwnd) != d) goto done;
    if (msg == WM_ENTERSIZEMOVE) drag_enter(hwnd, d);
    else if (msg == WM_WINDOWPOSCHANGED) {
        if ((flags & SWP_HIDEWINDOW) && (d->state == DRAG_DETACHED || d->state == DRAG_ENDED))
            drag_reattach(hwnd, d, "hidden");
        if (flags & SWP_HIDEWINDOW) drag_owner_event(hwnd, TRUE);
        if (flags & SWP_SHOWWINDOW) drag_owner_event(hwnd, FALSE);
    }
done:
    drag_release(hwnd, d);
    return r;
}
static LRESULT CALLBACK drag_proc_w(HWND h, UINT m, WPARAM w, LPARAM l) { return drag_common(h, m, w, l, TRUE); }
static LRESULT CALLBACK drag_proc_a(HWND h, UINT m, WPARAM w, LPARAM l) { return drag_common(h, m, w, l, FALSE); }

/* a top-level window with a title bar is shown (in its own thread); as in fix 7 */
static void CALLBACK drag_on_show(HWINEVENTHOOK hook, DWORD ev, HWND hwnd, LONG obj, LONG child, DWORD tid, DWORD time)
{
    struct drag *d;
    WNDPROC orig;
    BOOL unicode;
    char cls[64] = "";
    if (obj != OBJID_WINDOW || child != CHILDID_SELF || !hwnd || GetPropW(hwnd, DRAG_PROP)) return;
    if (GetAncestor(hwnd, GA_PARENT) != GetDesktopWindow() || (GetWindowLongW(hwnd, GWL_STYLE) & WS_CAPTION) != WS_CAPTION)
        return;
    if (GetWindowThreadProcessId(hwnd, NULL) != GetCurrentThreadId()) return;
    unicode = IsWindowUnicode(hwnd);
    orig = (WNDPROC)(unicode ? GetWindowLongPtrW(hwnd, GWLP_WNDPROC) : GetWindowLongPtrA(hwnd, GWLP_WNDPROC));
    if (!orig || orig == drag_proc_w || orig == drag_proc_a) return;
    if (!(d = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*d)))) return;
    d->orig = orig;
    d->unicode = unicode;
    if (!SetPropW(hwnd, DRAG_PROP, d)) { HeapFree(GetProcessHeap(), 0, d); return; }
    SetLastError(0);
    if (!(unicode ? SetWindowLongPtrW(hwnd, GWLP_WNDPROC, (LONG_PTR)drag_proc_w)
                  : SetWindowLongPtrA(hwnd, GWLP_WNDPROC, (LONG_PTR)drag_proc_a)) && GetLastError()) {
        RemovePropW(hwnd, DRAG_PROP);   /* refused: the window stays as it was, the next show tries again */
        HeapFree(GetProcessHeap(), 0, d);
        return;
    }
    if (drag_installs++ < 64) {
        GetClassNameA(hwnd, cls, sizeof(cls));
        trace("drag %p (%s): procedure installed\n", hwnd, cls);
    }
}

static void fix_dragowner(HINSTANCE inst)
{
    WCHAR path[MAX_PATH], *slash, env[8];
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    SetLastError(0);   /* an empty variable leaves the last error as it was */
    if (!GetEnvironmentVariableW(L"RVTFIX_DRAGOWNER", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("drag: disabled (RVTFIX_DRAGOWNER is empty)\n");
        return;
    }
    if (!(drag_detach_msg = RegisterWindowMessageW(L"rvtfix.drag.detach")) ||
        !(drag_attach_msg = RegisterWindowMessageW(L"rvtfix.drag.attach"))) {
        trace("drag: no window messages (%lu)\n", GetLastError());
        return;
    }
    if (SetWinEventHook(EVENT_OBJECT_SHOW, EVENT_OBJECT_SHOW, inst, drag_on_show, GetCurrentProcessId(), 0, WINEVENT_INCONTEXT))
        trace("drag: owned windows have no owner while dragged\n");
    else
        trace("drag: no WinEvent hook (%lu)\n", GetLastError());
}

/* --- 12. WPF's parking window has the process's DPI awareness --- */
typedef HWND (WINAPI *create_ex_fn)(DWORD, LPCWSTR, LPCWSTR, DWORD, int, int, int, int, HWND, HMENU, HINSTANCE, void *);
static create_ex_fn orig_create_ex;
/* Windows 10: not in the headers at our target */
DPI_AWARENESS_CONTEXT WINAPI GetThreadDpiAwarenessContext(void);
DPI_AWARENESS_CONTEXT WINAPI SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT);
DPI_AWARENESS WINAPI GetAwarenessFromDpiAwarenessContext(DPI_AWARENESS_CONTEXT);

static HWND WINAPI hook_create_ex(DWORD ex, LPCWSTR cls, LPCWSTR name, DWORD style, int x, int y, int w, int h, HWND parent,
                                  HMENU menu, HINSTANCE inst, void *param)
{
    DPI_AWARENESS_CONTEXT old;
    HWND hwnd;
    if (!name || IS_INTRESOURCE(name) || lstrcmpW(name, L"SystemResourceNotifyWindow") ||
        GetAwarenessFromDpiAwarenessContext(old = GetThreadDpiAwarenessContext()) != DPI_AWARENESS_UNAWARE)
        return orig_create_ex(ex, cls, name, style, x, y, w, h, parent, menu, inst, param);
    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_SYSTEM_AWARE);
    hwnd = orig_create_ex(ex, cls, name, style, x, y, w, h, parent, menu, inst, param);
    SetThreadDpiAwarenessContext(old);
    trace("WPF parking window %p: system aware\n", hwnd);
    return hwnd;
}

static void fix_dpipark(void)
{
    WCHAR path[MAX_PATH], *slash, *folder, env[8];
    HMODULE user = GetModuleHandleW(L"user32.dll");
    BYTE *thunk;
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    *slash = 0;
    if (!(folder = wcsrchr(path, L'\\')) || lstrcmpiW(folder + 1, L"Revit 2027")) return;
    SetLastError(0);   /* an empty variable leaves the last error as it was */
    if (!GetEnvironmentVariableW(L"RVTFIX_DPIPARK", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("dpipark: disabled (RVTFIX_DPIPARK is empty)\n");
        return;
    }
    if (!user || !(thunk = alloc_near((BYTE *)user, 0x1000))) { trace("user32: no thunk\n"); return; }
    if (patch_export(user, "CreateWindowExW", (void *)hook_create_ex, (void **)&orig_create_ex, thunk))
        trace("user32!CreateWindowExW: WPF's parking window keeps the process's awareness\n");
    else
        trace("user32: CreateWindowExW not found\n");
    FlushInstructionCache(GetCurrentProcess(), thunk, 16);
}

/* --- 16. CheckTokenMembership: the Administrators group of a limited token is deny only, as on Windows --- */
typedef BOOL (WINAPI *ctm_fn)(HANDLE, PSID, BOOL *);
static ctm_fn orig_ctm;

static BOOL token_limited(HANDLE token)   /* NULL: the thread's impersonation token, else the process's */
{
    TOKEN_ELEVATION_TYPE type = 0;
    HANDLE own = NULL;
    DWORD len;
    if (!token) {
        if (!OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, TRUE, &own) &&
            !OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &own))
            return FALSE;
        token = own;
    }
    if (!GetTokenInformation(token, TokenElevationType, &type, sizeof(type), &len)) type = 0;
    if (own) CloseHandle(own);
    return type == TokenElevationTypeLimited;
}

static BOOL WINAPI hook_ctm(HANDLE token, PSID sid, BOOL *is_member)
{
    static LONG told;
    if (!orig_ctm(token, sid, is_member)) return FALSE;
    if (*is_member && sid && IsValidSid(sid) && IsWellKnownSid(sid, WinBuiltinAdministratorsSid) && token_limited(token)) {
        *is_member = FALSE;
        if (!InterlockedExchange(&told, 1)) trace("CheckTokenMembership: Administrators of a limited token -> FALSE\n");
    }
    return TRUE;
}

static void fix_tokenadmin(void)
{
    WCHAR path[MAX_PATH], *slash, env[8];
    HMODULE kb = LoadLibraryW(L"kernelbase.dll"), adv = LoadLibraryW(L"advapi32.dll");
    void *ignored;
    BYTE *t1, *t2;
    int n = 0;
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    SetLastError(0);   /* an empty variable leaves the last error as it was */
    if (!GetEnvironmentVariableW(L"RVTFIX_TOKENADMIN", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("token admin: disabled (RVTFIX_TOKENADMIN is empty)\n");
        return;
    }
    /* advapi32 forwards it to kernelbase in Wine: its export entry names a string, not code, so the original comes
     * from GetProcAddress before either entry is replaced */
    if (!kb || !(orig_ctm = (ctm_fn)GetProcAddress(kb, "CheckTokenMembership"))) { trace("kernelbase: no CheckTokenMembership\n"); return; }
    if ((t1 = alloc_near((BYTE *)kb, 0x1000)) && patch_export(kb, "CheckTokenMembership", (void *)hook_ctm, &ignored, t1)) {
        FlushInstructionCache(GetCurrentProcess(), t1, 16);
        n++;
    }
    if (adv && (t2 = alloc_near((BYTE *)adv, 0x1000)) && patch_export(adv, "CheckTokenMembership", (void *)hook_ctm, &ignored, t2)) {
        FlushInstructionCache(GetCurrentProcess(), t2, 16);
        n++;
    }
    trace("CheckTokenMembership: %d export(s) replaced; process token %s\n", n, token_limited(NULL) ? "limited" : "not limited");
}

/* --- 17. PDF file names: the job runs under an ASCII label, the Unicode name waits in C:\rvt-pdf\titles.txt --- */
typedef DWORD (WINAPI *start_doc_printer_fn)(HANDLE, DWORD, BYTE *);
typedef BOOL (WINAPI *get_printer_fn)(HANDLE, DWORD, BYTE *, DWORD, DWORD *);
static start_doc_printer_fn orig_sdp;
static get_printer_fn get_printer;
#define PDF_DIR L"C:\\rvt-pdf"
#define PDF_TITLES PDF_DIR L"\\titles.txt"
#define PDF_TITLES_MAX (64 * 1024)   /* then the file starts over */

static BOOL pdf_plain(const WCHAR *name) /* printable ASCII: wineps writes it as it is */
{
    for (; *name; name++) if (*name < 0x20 || *name > 0x7e) return FALSE;
    return TRUE;
}

static BOOL pdf_ours(HANDLE printer) /* a printer on port REVITPDF: */
{
    BYTE buf[4096];
    DWORD need = 0;
    PRINTER_INFO_2W *pi = (PRINTER_INFO_2W *)buf;
    return get_printer && get_printer(printer, 2, buf, sizeof(buf), &need) && pi->pPortName &&
           !lstrcmpiW(pi->pPortName, L"REVITPDF:");
}

static BOOL pdf_note(const WCHAR *label, const WCHAR *doc) /* appends "<label>\t<name>\n"; FALSE if not all written */
{
    static SRWLOCK lock = SRWLOCK_INIT;
    WCHAR name[512];
    char line[64 + 3 * 512 + 2];
    int i, len, n;
    DWORD done = 0;
    LARGE_INTEGER size;
    HANDLE f;
    BOOL ok = FALSE;
    lstrcpynW(name, doc, 512);
    for (i = 0; name[i]; i++) if (name[i] < 0x20) name[i] = L' ';   /* one line per job */
    len = WideCharToMultiByte(CP_UTF8, 0, label, -1, line, 64, NULL, NULL) - 1;
    if (len <= 0) return FALSE;
    line[len++] = '\t';
    n = WideCharToMultiByte(CP_UTF8, 0, name, -1, line + len, sizeof(line) - len - 1, NULL, NULL);
    if (n <= 1) return FALSE;
    len += n - 1;
    line[len++] = '\n';
    AcquireSRWLockExclusive(&lock);
    f = CreateFileW(PDF_TITLES, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_ALWAYS,
                    FILE_ATTRIBUTE_NORMAL, NULL);
    if (f != INVALID_HANDLE_VALUE && GetFileSizeEx(f, &size) && size.QuadPart > PDF_TITLES_MAX) {
        CloseHandle(f);
        f = CreateFileW(PDF_TITLES, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    }
    if (f != INVALID_HANDLE_VALUE) {
        ok = WriteFile(f, line, len, &done, NULL) && done == (DWORD)len;
        CloseHandle(f);
    }
    ReleaseSRWLockExclusive(&lock);
    if (!ok) trace("PDF title: cannot write titles.txt (%lu), the job keeps its name\n", GetLastError());
    return ok;
}

static DWORD WINAPI hook_sdp(HANDLE printer, DWORD level, BYTE *info)
{
    static LONG jobs;
    union { DOC_INFO_1W d1; DOC_INFO_2W d2; DOC_INFO_3W d3; } copy;
    WCHAR label[48];
    const WCHAR *name;
    /* DOC_INFO_1W, _2W and _3W all begin with pDocName */
    if (!info || level < 1 || level > 3 || !(name = *(WCHAR **)info) || pdf_plain(name) || !pdf_ours(printer))
        return orig_sdp(printer, level, info);
    wsprintfW(label, L"[rvtpdf %lu-%ld]", GetCurrentProcessId(), InterlockedIncrement(&jobs));
    if (!pdf_note(label, name)) return orig_sdp(printer, level, info);
    CopyMemory(&copy, info, level == 1 ? sizeof(DOC_INFO_1W) : level == 2 ? sizeof(DOC_INFO_2W) : sizeof(DOC_INFO_3W));
    copy.d1.pDocName = label;
    trace("PDF title: job started as %ls\n", label);
    return orig_sdp(printer, level, (BYTE *)&copy);
}

static void fix_pdftitle(void)
{
    WCHAR path[MAX_PATH], *slash, env[8];
    HMODULE ws, mods[512];
    DWORD need = 0, i, attr;
    BYTE *thunk;
    int n = 0;
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    attr = GetFileAttributesW(PDF_DIR);
    if (attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_DIRECTORY)) return;   /* no Revit PDF printer */
    SetLastError(0);
    if (!GetEnvironmentVariableW(L"RVTFIX_PDFTITLE", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("PDF title: disabled (RVTFIX_PDFTITLE is empty)\n");
        return;
    }
    if (!(ws = LoadLibraryW(L"winspool.drv")) || !(get_printer = (get_printer_fn)GetProcAddress(ws, "GetPrinterW")) ||
        !(thunk = alloc_near((BYTE *)ws, 0x1000))) {
        trace("winspool: no GetPrinterW or no thunk\n");
        return;
    }
    if (!patch_export(ws, "StartDocPrinterW", (void *)hook_sdp, (void **)&orig_sdp, thunk)) {
        trace("winspool: StartDocPrinterW not found\n");
        return;
    }
    FlushInstructionCache(GetCurrentProcess(), thunk, 16);
    /* a gdi32 that has printed already keeps the resolved address in its delay import slot */
    if (K32EnumProcessModules(GetCurrentProcess(), mods, sizeof(mods), &need))
        for (i = 0; i < need / sizeof(HMODULE) && i < 512; i++)
            if (GetModuleFileNameW(mods[i], path, MAX_PATH) && (slash = wcsrchr(path, L'\\')) &&
                !lstrcmpiW(slash + 1, L"gdi32.dll"))
                n += replace_pointer(mods[i], (void *)orig_sdp, (void *)hook_sdp);
    trace("PDF title: StartDocPrinterW hooked (%d resolved slots replaced)\n", n);
}

static void fix_dragdrop(void)
{
    HMODULE ole = LoadLibraryW(L"ole32.dll");
    BYTE *thunks;
    if (!ole || !(thunks = alloc_near((BYTE *)ole, 0x1000))) { trace("ole32: no thunk\n"); return; }
    if (patch_export(ole, "RevokeDragDrop", (void *)hook_revoke, (void **)&orig_revoke, thunks) &&
        patch_export(ole, "RegisterDragDrop", (void *)hook_register, (void **)&orig_register, thunks + 16))
        trace("ole32!RevokeDragDrop/RegisterDragDrop: foreign window check\n");
    else
        trace("ole32: export not found\n");
    FlushInstructionCache(GetCurrentProcess(), thunks, 32);
}

/* ---- 19: cursor position cache ---- */
#define CURSOR_TTL_MS 10
typedef BOOL (WINAPI *cursor_fn)(POINT *);
static cursor_fn orig_cursor;              /* win32u!NtUserGetCursorPos, from user32's import slot */
/* Wine converts the point to the calling thread's DPI: a cached point is given only to a thread of the same context */
static SRWLOCK cursor_lock = SRWLOCK_INIT;
static POINT cursor_pt;
static void *cursor_ctx;                   /* the DPI awareness context of the thread that asked */
static ULONGLONG cursor_at;                /* GetTickCount64 of the last real query; 0: none */
static LONG cursor_hits;
static void *(WINAPI *p_thread_dpi)(void);

static BOOL WINAPI hook_NtUserGetCursorPos(POINT *pt)
{
    ULONGLONG now = GetTickCount64();
    void *ctx = p_thread_dpi();
    BOOL ret, hit = FALSE;
    if (pt) {
        AcquireSRWLockShared(&cursor_lock);
        if (cursor_at && now - cursor_at < CURSOR_TTL_MS && cursor_ctx == ctx) { *pt = cursor_pt; hit = TRUE; }
        ReleaseSRWLockShared(&cursor_lock);
        if (hit) { InterlockedIncrement(&cursor_hits); return TRUE; }
    }
    ret = orig_cursor(pt);
    if (ret && pt) {
        AcquireSRWLockExclusive(&cursor_lock);
        if (now >= cursor_at) { cursor_pt = *pt; cursor_ctx = ctx; cursor_at = now; }   /* an older sample does not win */
        ReleaseSRWLockExclusive(&cursor_lock);
    }
    return ret;
}

static void **user32_import(HMODULE user32, const char *dll, const char *fn)   /* its import slot, or NULL */
{
    BYTE *base = (BYTE *)user32;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    IMAGE_IMPORT_DESCRIPTOR *imp;
    for (imp = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir.VirtualAddress); dir.VirtualAddress && imp->Name; imp++) {
        IMAGE_THUNK_DATA *names, *slots;
        /* without OriginalFirstThunk the names are gone: FirstThunk of a loaded image holds addresses */
        if (lstrcmpiA((char *)(base + imp->Name), dll) || !imp->OriginalFirstThunk) continue;
        names = (IMAGE_THUNK_DATA *)(base + imp->OriginalFirstThunk);
        slots = (IMAGE_THUNK_DATA *)(base + imp->FirstThunk);
        for (; names->u1.AddressOfData; names++, slots++)
            if (!IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal) &&
                !lstrcmpA((char *)((IMAGE_IMPORT_BY_NAME *)(base + names->u1.AddressOfData))->Name, fn))
                return (void **)&slots->u1.Function;
    }
    return NULL;
}

static void fix_cursor(void)
{
    WCHAR path[MAX_PATH], *slash, env[8];
    HMODULE w32u = GetModuleHandleW(L"win32u.dll"), user32 = GetModuleHandleW(L"user32.dll");
    void **slot, *was, *real;
    DWORD old;
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    SetLastError(0);   /* an empty variable leaves the last error as it was */
    if (!GetEnvironmentVariableW(L"RVTFIX_CURSOR", env, 8) && GetLastError() != ERROR_ENVVAR_NOT_FOUND) {
        trace("cursor: disabled (RVTFIX_CURSOR is empty)\n");
        return;
    }
    if (!user32 || !(p_thread_dpi = (void *(WINAPI *)(void))GetProcAddress(user32, "GetThreadDpiAwarenessContext"))) {
        trace("cursor: no GetThreadDpiAwarenessContext, not hooked\n");
        return;
    }
    /* user32's import slot: one pointer, written atomically; a thread inside the original keeps running it */
    real = w32u ? (void *)GetProcAddress(w32u, "NtUserGetCursorPos") : NULL;
    slot = user32_import(user32, "win32u.dll", "NtUserGetCursorPos");
    if (!real || !slot || *slot != real) {
        trace("cursor: user32 does not take win32u!NtUserGetCursorPos from its import slot, not hooked\n");
        return;
    }
    orig_cursor = (cursor_fn)real;
    if (!VirtualProtect(slot, sizeof(void *), PAGE_READWRITE, &old)) { trace("cursor: import slot not writable, not hooked\n"); return; }
    was = InterlockedCompareExchangePointer(slot, (void *)hook_NtUserGetCursorPos, real);
    VirtualProtect(slot, sizeof(void *), old, &old);
    if (was != real) { trace("cursor: import slot changed under us, not hooked\n"); return; }
    trace("cursor: hooked user32's import of win32u!NtUserGetCursorPos (cache %u ms)\n", CURSOR_TTL_MS);
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(inst);
        GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                           (LPCWSTR)DllMain, &(HMODULE){0}); /* thunks point here, so never unload */
        fix_dragdrop();
        fix_destroy();
        fix_webview2();
        fix_cef();
        fix_autodesk();
        fix_maxpos(inst);
        fix_opaque(inst);
        fix_statusbar();
        fix_dragowner(inst);
        fix_dpipark();
        fix_tokenadmin();
        fix_pdftitle();
        fix_cursor();
        richedit_at_start();
        watch_dlls(); /* under the loader lock: no DLL loads between the checks above and this */
    } else if (reason == DLL_PROCESS_DETACH && cursor_hits) {
        trace("cursor cache hits: %ld\n", cursor_hits);
    }
    return TRUE;
}
