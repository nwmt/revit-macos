/*
 * SPDX-License-Identifier: MIT
 * richedit.c -- fix 18 of rvtfix (rvtfix.c, item 18): Wine's builtin RichEdit, as Revit uses it.
 *
 * Revit draws text through a windowless RichEdit: riched20!CreateTextServices and TOM (ITextDocument, ITextRange,
 * ITextFont, ITextPara). Wine leaves parts of TOM as stubs (E_NOTIMPL). We hook the CreateTextServices export when
 * riched20 loads; at the first object it creates we check how Wine lays out its objects (self-check), then put our
 * functions into Wine's method tables, in groups that go in whole or not at all.
 *
 * Each group: the original slots are read and every page is made writable before the first write; a write that fails
 * puts the written slots back. Its flag is raised by one atomic write after the last slot, and until then each of its
 * functions just calls the original, so a call from another thread in between gets Wine's answer.
 *
 * Diagnostics: "[rvtfix] richedit: ..." lines (OutputDebugString).
 */
#define COBJMACROS
#include <windows.h>
#include <ole2.h>
#include <richedit.h>
#include <richole.h>
#include <tom.h>
#define SHIM_NAME "rvtfix"
#include "hook.h"
#include "richedit.h"

static const GUID rx_IID_ITextServices = {0x8d33f740, 0xcf58, 0x11ce, {0xa8, 0x9d, 0x00, 0xaa, 0x00, 0x6c, 0xad, 0xc5}};
static const GUID rx_IID_ITextDocument = {0x8CC497C0, 0xA1DF, 0x11CE, {0x80, 0x98, 0x00, 0xAA, 0x00, 0x47, 0xBE, 0x5D}};

typedef HRESULT (WINAPI *cts_fn)(IUnknown *, void *, IUnknown **);
typedef HRESULT (WINAPI *txsend_fn)(void *, UINT, WPARAM, LPARAM, LRESULT *);

static BOOL rx_armed;                 /* Revit.exe, not disabled, riched20 not loaded before us */
static DWORD rx_tls = TLS_OUT_OF_INDEXES;   /* set while this thread installs the groups */
static BYTE *rx_base;                 /* riched20's image */
static SIZE_T rx_size;
static cts_fn orig_cts;
static INIT_ONCE rx_once = INIT_ONCE_STATIC_INIT;
static LONG rx_called;
static int rx_test;                   /* RVTFIX_RX_TEST (harness only): 1 test group, 2 also spoil the self-check */
static int rx_fail;                   /* RVTFIX_RX_FAIL=n (harness only): the test group's n-th write fails */

/* Wine's layout, from the self-check: method tables, and where an object keeps its way back to the text services */
static void *vt_ts, *vt_doc, *vt_range, *vt_sel, *vt_font, *vt_para;
static int sel_off, font_off, para_off, doc_off;

/* ---- memory we did not allocate is read only after VirtualQuery says it can be ---- */

static BOOL rx_readable(const void *p, SIZE_T n)
{
    const BYTE *a = p, *end = a + n;
    MEMORY_BASIC_INFORMATION m;
    if (!p) return FALSE;
    while (a < end) {
        if (!VirtualQuery(a, &m, sizeof(m)) || m.State != MEM_COMMIT || (m.Protect & (PAGE_GUARD | PAGE_NOACCESS)) ||
            !(m.Protect & (PAGE_READONLY | PAGE_READWRITE | PAGE_WRITECOPY | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE |
                           PAGE_EXECUTE_WRITECOPY)))
            return FALSE;
        a = (const BYTE *)m.BaseAddress + m.RegionSize;
    }
    return TRUE;
}

static BOOL rd(const void *at, void **out)   /* one pointer */
{
    if (!rx_readable(at, sizeof(void *))) return FALSE;
    *out = *(void *const *)at;
    return TRUE;
}

static BOOL in_image(const void *p) { return (const BYTE *)p >= rx_base && (const BYTE *)p < rx_base + rx_size; }

/* ---- from an object to its ITextServices (Wine's text_services: IUnknown_inner, then ITextServices_iface) ---- */

/* ITextRangeImpl: struct reole_child { list entry; text_services *reole; } right before the ITextRange vtable */
static void *ts_of_range_with(const void *r, const void *vts)
{
    void *reole, *v;
    if (!rd((const BYTE *)r - sizeof(void *), &reole) || !reole || !rd((BYTE *)reole + sizeof(void *), &v) || v != vts)
        return NULL;
    return (BYTE *)reole + sizeof(void *);
}

/* text_selection: the iface, ref, then text_services *services (offset found by the self-check) */
static void *ts_of_sel_with(const void *s, int off, const void *vts)
{
    void *p, *v;
    if (!rd((const BYTE *)s + off, &p) || !p || !rd((BYTE *)p + sizeof(void *), &v) || v != vts) return NULL;
    return (BYTE *)p + sizeof(void *);
}

/* a range or a selection of a checked layout; NULL otherwise */
static void *rx_ts_of(const void *r)
{
    void *v;
    if (!vt_ts || !rd(r, &v)) return NULL;
    if (v == vt_range) return ts_of_range_with(r, vt_ts);
    if (v == vt_sel) return ts_of_sel_with(r, sel_off, vt_ts);
    return NULL;
}

static void *rx_range_of(const void *obj, const void *vt, int off)   /* ITextFont, ITextPara: their ITextRange * */
{
    void *v, *r;
    if (!vt_ts || !rd(obj, &v) || v != vt || !rd((const BYTE *)obj + off, &r)) return NULL;
    return r;
}

static void *rx_ts_of_font(const void *f) { void *r = rx_range_of(f, vt_font, font_off); return r ? rx_ts_of(r) : NULL; }
static void *rx_ts_of_para(const void *p) { void *r = rx_range_of(p, vt_para, para_off); return r ? rx_ts_of(r) : NULL; }
static void *rx_ts_of_doc(const void *d)
{
    void *v;
    if (!vt_ts || !rd(d, &v) || v != vt_doc || !rd((const BYTE *)d - doc_off, &v) || v != vt_ts) return NULL;
    return (BYTE *)d - doc_off;
}

static LRESULT ts_send(void *ts, UINT msg, WPARAM w, LPARAM l)
{
    LRESULT res = -1;
    return SUCCEEDED(((txsend_fn *)*(void **)ts)[3](ts, msg, w, l, &res)) ? res : -1;
}

/* ---- our own documents: ITextServices that came out of the hooked CreateTextServices ---- */

struct rx_own_doc { void *ts; float tab; BOOL tab_set; };
static SRWLOCK own_lock = SRWLOCK_INIT;
static struct rx_own_doc *own;
static LONG nown, maxown;

static struct rx_own_doc *own_find(void *ts)   /* own_lock held */
{
    LONG i;
    for (i = 0; i < nown; i++) if (own[i].ts == ts) return &own[i];
    return NULL;
}

/* a new document, maybe at the address of one that is gone: its record starts over */
static void rx_own(void *ts)
{
    struct rx_own_doc *d;
    AcquireSRWLockExclusive(&own_lock);
    if (!(d = own_find(ts))) {
        if (nown == maxown) {
            LONG n = maxown ? maxown * 2 : 64;
            void *p = own ? HeapReAlloc(GetProcessHeap(), 0, own, n * sizeof(*own)) : HeapAlloc(GetProcessHeap(), 0, n * sizeof(*own));
            if (p) { own = p; maxown = n; }
        }
        if (nown < maxown) d = &own[nown++];
    }
    if (d) { d->ts = ts; d->tab = 36.0f; d->tab_set = FALSE; }
    ReleaseSRWLockExclusive(&own_lock);
}

static BOOL rx_owned(void *ts)
{
    BOOL r;
    if (!ts) return FALSE;
    AcquireSRWLockShared(&own_lock);
    r = own_find(ts) != NULL;
    ReleaseSRWLockShared(&own_lock);
    return r;
}

/* ---- groups ---- */

#define RX_GROUP_MAX 64
struct rx_group {
    const char *name;
    int n;
    BOOL too_many;
    void **slot[RX_GROUP_MAX];
    void *hook[RX_GROUP_MAX];
    void *orig[RX_GROUP_MAX];
    volatile LONG on;
};

static void rx_add(struct rx_group *g, void *slot, void *hook)
{
    if (g->n == RX_GROUP_MAX) { g->too_many = TRUE; return; }
    g->slot[g->n] = (void **)slot;
    g->hook[g->n++] = hook;
}

static void rx_test_barrier(void)   /* harness: tell it we are between two writes, then wait for it (2 s at most) */
{
    HANDLE mid = OpenEventW(EVENT_MODIFY_STATE, FALSE, L"RVTFIX_RX_MID");
    HANDLE bar = OpenEventW(SYNCHRONIZE, FALSE, L"RVTFIX_RX_BARRIER");
    if (mid) { SetEvent(mid); CloseHandle(mid); }
    if (bar) { WaitForSingleObject(bar, 2000); CloseHandle(bar); }
}

static struct rx_group G_test;

static BOOL rx_group_install(struct rx_group *g)
{
    DWORD old[RX_GROUP_MAX];
    int i, made = 0, written = 0;
    if (g->too_many || !g->n) { trace("richedit: group %s: %d slots, not installed\n", g->name, g->n); return FALSE; }
    for (i = 0; i < g->n; i++) {
        if (!rd(g->slot[i], &g->orig[i])) { trace("richedit: group %s: slot %d unreadable, not installed\n", g->name, i); return FALSE; }
        if (!in_image(g->orig[i])) {
            trace("richedit: group %s: slot %d points outside riched20 (%p), not installed\n", g->name, i, g->orig[i]);
            return FALSE;
        }
    }
    for (; made < g->n; made++)
        if (!VirtualProtect(g->slot[made], sizeof(void *), PAGE_READWRITE, &old[made])) break;
    if (made == g->n) {
        for (; written < g->n; written++) {
            if (g == &G_test && rx_fail == written + 1) break;
            g->slot[written][0] = g->hook[written];
            if (g == &G_test && written == 0) rx_test_barrier();
        }
    }
    if (written < g->n)
        for (i = 0; i < written; i++) g->slot[i][0] = g->orig[i];
    else
        InterlockedExchange(&g->on, 1);
    for (i = made - 1; i >= 0; i--) VirtualProtect(g->slot[i], sizeof(void *), old[i], &old[i]);
    trace("richedit: group %s %s\n", g->name, g->on ? "on" : "not installed");
    return g->on;
}

#define ORIG(g, i, type) ((type)(g).orig[i])

/* harness group: ITextRange::GetStoryLength and GetStoryType, answers marked once the group is on */
typedef HRESULT (WINAPI *range_long_fn)(ITextRange *, LONG *);
static HRESULT WINAPI t_story_length(ITextRange *r, LONG *v)
{
    HRESULT hr = ORIG(G_test, 0, range_long_fn)(r, v);
    if (G_test.on && v) *v += 100000;
    return hr;
}
static HRESULT WINAPI t_story_type(ITextRange *r, LONG *v)
{
    HRESULT hr = ORIG(G_test, 1, range_long_fn)(r, v);
    if (G_test.on && v) *v = 0x7777;
    return hr;
}

static void rx_install_groups(void)
{
    ITextRangeVtbl *rv = vt_range;
    if (rx_test) {
        G_test.name = "test";
        rx_add(&G_test, &rv->GetStoryLength, (void *)t_story_length);
        rx_add(&G_test, &rv->GetStoryType, (void *)t_story_type);
        rx_group_install(&G_test);
    }
}

/* ---- self-check: how this Wine lays out its objects, on the first document CreateTextServices gave ---- */

static BOOL rx_self_check(IUnknown *unk, void *ts, const char **why)
{
    ITextDocument *doc = NULL;
    ITextRange *r = NULL;
    ITextSelection *sel = NULL;
    ITextFont *f = NULL;
    ITextPara *p = NULL;
    void *vts, *vdoc, *vr, *vs, *vf, *vp, *q;
    int so = 0, fo = 0, po = 0, off;
    BOOL ok = FALSE;
    *why = "no ITextServices table";
    if (!rd(ts, &vts) || !in_image(vts)) return FALSE;
    *why = "no ITextDocument";
    if (FAILED(IUnknown_QueryInterface(unk, &rx_IID_ITextDocument, (void **)&doc)) || !doc) return FALSE;
    *why = "no range, selection, font or paragraph";
    if (FAILED(ITextDocument_Range(doc, 0, 0, &r)) || !r || FAILED(ITextDocument_GetSelection(doc, &sel)) || !sel ||
        FAILED(ITextRange_GetFont(r, &f)) || !f || FAILED(ITextRange_GetPara(r, &p)) || !p)
        goto done;
    *why = "a method table outside riched20";
    if (!rd(doc, &vdoc) || !rd(r, &vr) || !rd(sel, &vs) || !rd(f, &vf) || !rd(p, &vp) || !in_image(vdoc) || !in_image(vr) ||
        !in_image(vs) || !in_image(vf) || !in_image(vp))
        goto done;
    *why = "range: its text services are not where Wine keeps them";
    if (ts_of_range_with(r, vts) != ts) goto done;
    *why = "selection: no text services after the interface";
    for (off = 8; off <= 48 && !so; off += 8) if (ts_of_sel_with(sel, off, vts) == ts) so = off;
    if (rx_test == 2) so = 0;   /* harness: as if this Wine kept them elsewhere */
    if (!so) goto done;
    *why = "font or paragraph: no range after the interface";
    for (off = 8; off <= 32 && !fo; off += 8) if (rd((BYTE *)f + off, &q) && q == r) fo = off;
    for (off = 8; off <= 32 && !po; off += 8) if (rd((BYTE *)p + off, &q) && q == r) po = off;
    if (!fo || !po) goto done;
    *why = "document: not inside the text services";
    off = (int)((BYTE *)doc - (BYTE *)ts);
    if (off <= 0 || off > 64) goto done;
    vt_doc = vdoc; vt_range = vr; vt_sel = vs; vt_font = vf; vt_para = vp;
    sel_off = so; font_off = fo; para_off = po; doc_off = off;
    vt_ts = vts;
    ok = TRUE;
done:
    if (p) ITextPara_Release(p);
    if (f) ITextFont_Release(f);
    if (sel) ITextSelection_Release(sel);
    if (r) ITextRange_Release(r);
    if (doc) ITextDocument_Release(doc);
    return ok;
}

struct rx_first { IUnknown *unk; void *ts; };

static BOOL CALLBACK rx_install(INIT_ONCE *once, void *param, void **ctx)
{
    struct rx_first *first = param;
    const char *why;
    if (!rx_self_check(first->unk, first->ts, &why)) {
        trace("richedit: self-check failed (%s): fix 18 off\n", why);
        return TRUE;
    }
    trace("richedit: self-check passed (selection +%d, font +%d, paragraph +%d, document +%d)\n", sel_off, font_off,
          para_off, doc_off);
    rx_install_groups();
    return TRUE;
}

static void log_caller(void *ret)
{
    HMODULE m = NULL;
    WCHAR path[MAX_PATH] = L"?", *slash;
    if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCWSTR)ret, &m))
        GetModuleFileNameW(m, path, MAX_PATH);
    slash = wcsrchr(path, L'\\');
    trace("richedit: first CreateTextServices, caller %ls\n", slash ? slash + 1 : path);
}

static HRESULT WINAPI hook_cts(IUnknown *outer, void *host, IUnknown **out)
{
    void *ret = __builtin_return_address(0);
    HRESULT hr = orig_cts(outer, host, out);
    void *ts = NULL;
    if (!InterlockedExchange(&rx_called, 1)) log_caller(ret);
    if (FAILED(hr) || !out || !*out) return hr;
    if (FAILED(IUnknown_QueryInterface(*out, &rx_IID_ITextServices, &ts)) || !ts) return hr;
    rx_own(ts);
    if (rx_tls != TLS_OUT_OF_INDEXES && !TlsGetValue(rx_tls)) {   /* Wine may call back into us while we install */
        struct rx_first first = {*out, ts};
        TlsSetValue(rx_tls, (void *)1);
        InitOnceExecuteOnce(&rx_once, rx_install, &first, NULL);
        TlsSetValue(rx_tls, NULL);
    }
    IUnknown_Release((IUnknown *)ts);
    return hr;
}

/* ---- entry points ---- */

static BOOL env_off(const WCHAR *name)   /* set and empty */
{
    WCHAR v[2];
    SetLastError(0);
    return !GetEnvironmentVariableW(name, v, 2) && GetLastError() != ERROR_ENVVAR_NOT_FOUND;
}

void richedit_at_start(void)
{
    WCHAR path[MAX_PATH], *slash, v[16];
    if (!GetModuleFileNameW(NULL, path, MAX_PATH) || !(slash = wcsrchr(path, L'\\')) || lstrcmpiW(slash + 1, L"Revit.exe"))
        return;
    if (env_off(L"RVTFIX_RICHEDIT")) { trace("richedit: disabled (RVTFIX_RICHEDIT is empty)\n"); return; }
    if (GetEnvironmentVariableW(L"RVTFIX_RX_TEST", v, 16)) rx_test = lstrcmpW(v, L"badself") ? 1 : 2;
    if (GetEnvironmentVariableW(L"RVTFIX_RX_FAIL", v, 16)) rx_fail = v[0] - L'0';
    if (GetModuleHandleW(L"riched20.dll")) { trace("richedit: riched20 loaded before rvtfix: fix 18 off\n"); return; }
    if ((rx_tls = TlsAlloc()) == TLS_OUT_OF_INDEXES) { trace("richedit: no TLS slot: fix 18 off\n"); return; }
    rx_armed = TRUE;
}

static BOOL wine_builtin(BYTE *base)   /* the marker Wine puts after the DOS header of its own DLLs */
{
    static const char mark[] = "Wine builtin DLL";
    int i;
    if (!rx_readable(base, 0x400)) return FALSE;
    for (i = 0; i + (int)sizeof(mark) - 1 <= 0x400; i++)
        if (!memcmp(base + i, mark, sizeof(mark) - 1)) return TRUE;
    return FALSE;
}

static BOOL export_in_code(BYTE *base, const char *name)   /* the export points into a section with code */
{
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT];
    IMAGE_EXPORT_DIRECTORY *exp = (IMAGE_EXPORT_DIRECTORY *)(base + dir.VirtualAddress);
    DWORD *names = (DWORD *)(base + exp->AddressOfNames), *funcs = (DWORD *)(base + exp->AddressOfFunctions), i, rva = 0;
    WORD *ords = (WORD *)(base + exp->AddressOfNameOrdinals), s;
    IMAGE_SECTION_HEADER *sec = IMAGE_FIRST_SECTION(nt);
    if (!dir.VirtualAddress) return FALSE;
    for (i = 0; i < exp->NumberOfNames && !rva; i++)
        if (!lstrcmpA((char *)(base + names[i]), name)) rva = funcs[ords[i]];
    for (s = 0; rva && s < nt->FileHeader.NumberOfSections; s++)
        if (rva >= sec[s].VirtualAddress && rva < sec[s].VirtualAddress + max(sec[s].Misc.VirtualSize, sec[s].SizeOfRawData))
            return (sec[s].Characteristics & IMAGE_SCN_MEM_EXECUTE) != 0;
    return FALSE;
}

void richedit_on_load(HMODULE riched20, const WCHAR *full_path)
{
    static const WCHAR tail[] = L"\\system32\\riched20.dll";
    BYTE *base = (BYTE *)riched20, *thunk;
    int n = lstrlenW(full_path), t = lstrlenW(tail);
    if (!rx_armed || orig_cts) return;
    rx_armed = FALSE;   /* one riched20 per process; any other is left alone */
    if (n < t || lstrcmpiW(full_path + n - t, tail) || !wine_builtin(base) || !export_in_code(base, "CreateTextServices")) {
        trace("richedit: %ls is not Wine's builtin riched20: fix 18 off\n", full_path);
        return;
    }
    rx_base = base;
    rx_size = ((IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew))->OptionalHeader.SizeOfImage;
    if (!(thunk = alloc_near(base, 0x1000)) || !patch_export(riched20, "CreateTextServices", (void *)hook_cts, (void **)&orig_cts, thunk)) {
        trace("richedit: CreateTextServices not hooked: fix 18 off\n");
        return;
    }
    FlushInstructionCache(GetCurrentProcess(), thunk, 16);
    trace("richedit: CreateTextServices hooked (%ls)\n", full_path);
}
