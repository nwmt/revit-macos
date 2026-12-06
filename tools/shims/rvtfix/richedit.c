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
#include <usp10.h>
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
static int rx_test;                   /* RVTFIX_RX_TEST (harness only): 1 test group, 2 also spoil the self-check, 3 (nortf) also fail the saved-RTF probes */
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

/* a quiet read (para_read) running on this thread: its host does not hear the selection go and come back */
struct quiet { void *ts, *host; BOOL self, dirty; LONG depth; struct quiet *up; };   /* depth: its messages running */
static DWORD rx_quiet = TLS_OUT_OF_INDEXES;

static LRESULT ts_send(void *ts, UINT msg, WPARAM w, LPARAM l)
{
    LRESULT res = -1;
    struct quiet *q = rx_quiet == TLS_OUT_OF_INDEXES ? NULL : TlsGetValue(rx_quiet);
    if (q && q->ts == ts && !q->depth) q->self = TRUE;   /* the read's own message (not one from inside it): h_send takes the mark */
    return SUCCEEDED(((txsend_fn *)*(void **)ts)[3](ts, msg, w, l, &res)) ? res : -1;
}

/* ---- our own documents: ITextServices that came out of the hooked CreateTextServices ---- */

/* list levels (ITextPara::SetListLevelIndex): PARAFORMAT2 has no field for them, and Revit reads them back only within
 * one layout pass. Kept by paragraph start, with the story length: a text that changed since says 0. */
struct rx_level { LONG cp, len, level; };

/* Revit keeps every text it laid out (tens of thousands after a few PDF exports): found by address in a hash table
 * (open addressing, linear probing; a removal shifts the records after it back, no tombstones) */
struct rx_own_doc { void *ts; float tab; BOOL tab_set; int zn, zd, wn, wd;   /* zoom: asked, given to Wine */
                    struct rx_level *lv; LONG nlv, maxlv;
                    void *qhost; };   /* the host of a quiet read (para_read); QUIET_NO: none; NULL: not looked for */
static SRWLOCK own_lock = SRWLOCK_INIT;
static struct rx_own_doc *own;
static LONG nown, maxown;   /* maxown: a power of two, or 0 */

static ULONG own_hash(void *ts) { ULONG_PTR v = (ULONG_PTR)ts >> 4; v ^= v >> 17; v *= 0x9e3779b97f4a7c15ull; return (ULONG)(v >> 32); }

static struct rx_own_doc *own_find(void *ts)   /* own_lock held */
{
    ULONG i;
    if (!maxown) return NULL;
    for (i = own_hash(ts) & (maxown - 1); own[i].ts; i = (i + 1) & (maxown - 1)) if (own[i].ts == ts) return &own[i];
    return NULL;
}

static void rx_levels_drop(void *ts)   /* own_lock held exclusive */
{
    struct rx_own_doc *d = own_find(ts);
    if (d) d->nlv = 0;
}

static struct rx_own_doc *own_slot(void *ts)   /* own_lock held exclusive; the record of ts, new if needed */
{
    struct rx_own_doc *d;
    ULONG i;
    if ((d = own_find(ts))) return d;
    if ((nown + 1) * 2 > maxown) {   /* at most half full */
        LONG n = maxown ? maxown * 2 : 256, j;
        struct rx_own_doc *t = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, n * sizeof(*t));
        if (!t) return NULL;
        for (j = 0; j < maxown; j++)
            if (own[j].ts) {
                for (i = own_hash(own[j].ts) & (n - 1); t[i].ts; i = (i + 1) & (n - 1)) continue;
                t[i] = own[j];
            }
        if (own) HeapFree(GetProcessHeap(), 0, own);
        own = t; maxown = n;
    }
    for (i = own_hash(ts) & (maxown - 1); own[i].ts; i = (i + 1) & (maxown - 1)) continue;
    nown++;
    return &own[i];
}

static void own_remove(struct rx_own_doc *d)   /* own_lock held exclusive */
{
    ULONG i = (ULONG)(d - own), j = i, k;
    if (d->lv) HeapFree(GetProcessHeap(), 0, d->lv);
    for (;;) {
        own[i].ts = NULL;
        do {
            j = (j + 1) & (maxown - 1);
            if (!own[j].ts) { memset(&own[i], 0, sizeof(own[i])); nown--; return; }
            k = own_hash(own[j].ts) & (maxown - 1);
        } while (i <= j ? (i < k && k <= j) : (i < k || k <= j));   /* own[j] sits where it should after the hole */
        own[i] = own[j];
        i = j;
    }
}

/* a new document, maybe at the address of one that is gone: its record starts over */
static void rx_own(void *ts)
{
    struct rx_own_doc *d;
    AcquireSRWLockExclusive(&own_lock);
    if ((d = own_slot(ts))) {
        struct rx_level *lv = d->lv;
        LONG maxlv = d->maxlv;
        memset(d, 0, sizeof(*d)); d->ts = ts; d->tab = 36.0f; d->lv = lv; d->maxlv = maxlv;
    }
    ReleaseSRWLockExclusive(&own_lock);
}

/* the last reference is gone: another editor (a RichEdit window too) may get the address next */
static BOOL rx_disown(void *ts)
{
    struct rx_own_doc *d;
    AcquireSRWLockExclusive(&own_lock);
    if ((d = own_find(ts))) own_remove(d);
    ReleaseSRWLockExclusive(&own_lock);
    return d != NULL;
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
    BYTE *img;                         /* where the original slots must point; NULL: riched20 */
    SIZE_T img_size;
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
        if (g->img ? (BYTE *)g->orig[i] < g->img || (BYTE *)g->orig[i] >= g->img + g->img_size : !in_image(g->orig[i])) {
            trace("richedit: group %s: slot %d points outside %s (%p), not installed\n", g->name, i, g->img ? "its DLL" : "riched20",
                  g->orig[i]);
            return FALSE;
        }
    }
    for (; made < g->n; made++)
        if (!VirtualProtect(g->slot[made], sizeof(void *), PAGE_READWRITE, &old[made])) break;
    if (made == g->n) {
        for (; written < g->n; written++) {
            if (g == &G_test && rx_fail == written + 1) break;
            /* only over the value checked above: a hook someone else put there since stays theirs */
            if (InterlockedCompareExchangePointer(g->slot[written], g->hook[written], g->orig[written]) != g->orig[written]) {
                trace("richedit: group %s: slot %d changed under us\n", g->name, written);
                break;
            }
            if (g == &G_test && written == 0) rx_test_barrier();
        }
    }
    if (written < g->n)
        for (i = 0; i < written; i++) InterlockedCompareExchangePointer(g->slot[i], g->orig[i], g->hook[i]);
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

/* ---- methods by the TOM contract, for every object of these tables (spec: Microsoft's TOM documentation) ---- */

typedef HRESULT (WINAPI *expand_fn)(ITextRange *, LONG, LONG *);
typedef HRESULT (WINAPI *move_fn)(ITextRange *, LONG, LONG, LONG *);
typedef HRESULT (WINAPI *index_fn)(ITextRange *, LONG, LONG *);
typedef HRESULT (WINAPI *setindex_fn)(ITextRange *, LONG, LONG, LONG);
typedef HRESULT (WINAPI *findtext_fn)(ITextRange *, BSTR, LONG, LONG, LONG *);
typedef HRESULT (WINAPI *getpoint_fn)(ITextRange *, LONG, LONG *, LONG *);
typedef HRESULT (WINAPI *docnew_fn)(ITextDocument *);
static struct rx_group G_expand = {"Expand"}, G_move = {"Move"}, G_movestart = {"MoveStart"}, G_moveend = {"MoveEnd"},
                       G_getindex = {"GetIndex"}, G_setindex = {"SetIndex"}, G_findtext = {"FindText"},
                       G_getpoint = {"GetPoint"}, G_sel_getpoint = {"ITextSelection GetPoint"}, G_new = {"New"};

static BOOL range_se(ITextRange *r, LONG *s, LONG *e) { return SUCCEEDED(ITextRange_GetStart(r, s)) && SUCCEEDED(ITextRange_GetEnd(r, e)); }
static void range_set(ITextRange *r, LONG s, LONG e) { ITextRange_SetStart(r, s); ITextRange_SetEnd(r, e); }

static BSTR story_text(ITextRange *r, LONG *len)   /* the whole story, final paragraph mark included; NULL on failure */
{
    ITextRange *d = NULL;
    BSTR b = NULL;
    LONG n = 0;
    if (FAILED(ITextRange_GetStoryLength(r, &n)) || FAILED(ITextRange_GetDuplicate(r, &d)) || !d) return NULL;
    ITextRange_SetStart(d, 0); ITextRange_SetEnd(d, n);
    if (FAILED(ITextRange_GetText(d, &b)) || !b) b = NULL;
    else *len = SysStringLen(b);
    ITextRange_Release(d);
    return b;
}

/* lines: through the text services behind the range */
static LONG line_start(void *ts, LONG line) { return (LONG)ts_send(ts, EM_LINEINDEX, line, 0); }
static LONG line_of(void *ts, LONG pos) { return (LONG)ts_send(ts, EM_EXLINEFROMCHAR, 0, pos); }

static LONG para_start(const WCHAR *t, LONG pos) { while (pos > 0 && t[pos - 1] != L'\r') pos--; return pos; }
static LONG para_next(const WCHAR *t, LONG len, LONG pos) { while (pos < len && t[pos] != L'\r') pos++; return pos < len ? pos + 1 : len; }

/* character format of the character at i, for runs of the same format (tomCharFormat) */
typedef struct { BSTR name; float size, position; LONG bold, italic, under, color, back, strike, sup, sub, hidden, prot, lang, weight; } fmt_key;
static BOOL fmt_at(ITextRange *dup, LONG i, fmt_key *k)
{
    ITextFont *f = NULL;
    memset(k, 0, sizeof(*k));
    if (FAILED(ITextRange_SetRange(dup, i, i + 1)) || FAILED(ITextRange_GetFont(dup, &f)) || !f) return FALSE;
    ITextFont_GetName(f, &k->name); ITextFont_GetSize(f, &k->size); ITextFont_GetBold(f, &k->bold);
    ITextFont_GetItalic(f, &k->italic); ITextFont_GetUnderline(f, &k->under); ITextFont_GetForeColor(f, &k->color);
    ITextFont_GetStrikeThrough(f, &k->strike); ITextFont_GetSuperscript(f, &k->sup); ITextFont_GetSubscript(f, &k->sub);
    ITextFont_GetBackColor(f, &k->back); ITextFont_GetHidden(f, &k->hidden); ITextFont_GetProtected(f, &k->prot);
    ITextFont_GetLanguageID(f, &k->lang); ITextFont_GetWeight(f, &k->weight); ITextFont_GetPosition(f, &k->position);
    ITextFont_Release(f);
    return TRUE;
}
static BOOL fmt_same(const fmt_key *a, const fmt_key *b)
{
    return a->size == b->size && a->bold == b->bold && a->italic == b->italic && a->under == b->under && a->color == b->color &&
           a->strike == b->strike && a->sup == b->sup && a->sub == b->sub && a->back == b->back && a->hidden == b->hidden &&
           a->prot == b->prot && a->lang == b->lang && a->weight == b->weight && a->position == b->position &&
           ((!a->name && !b->name) || (a->name && b->name && !lstrcmpW(a->name, b->name)));
}
static void fmt_free(fmt_key *k) { if (k->name) SysFreeString(k->name); k->name = NULL; }

static LONG run_edge(ITextRange *dup, LONG pos, LONG len, BOOL forward)   /* the end (or start) of the run at pos */
{
    fmt_key key, k;
    LONG at = forward ? pos : pos - 1;
    if (at < 0 || at >= len || !fmt_at(dup, at, &key)) return pos;
    if (forward) {
        for (pos++; pos < len && fmt_at(dup, pos, &k); pos++) { BOOL same = fmt_same(&k, &key); fmt_free(&k); if (!same) break; }
    } else {
        for (pos--; pos > 0 && fmt_at(dup, pos - 1, &k); pos--) { BOOL same = fmt_same(&k, &key); fmt_free(&k); if (!same) break; }
    }
    fmt_free(&key);
    return pos;
}

/* the new edges of an Expand by unit; FALSE: cannot tell */
static BOOL expand_to(ITextRange *r, LONG unit, LONG s, LONG e, LONG *ns, LONG *ne)
{
    LONG len = 0;
    if (unit == tomParagraph) {
        BSTR t = story_text(r, &len);
        if (!t) return FALSE;
        *ns = para_start(t, min(s, len));
        *ne = (e > *ns && e <= len && t[e - 1] == L'\r') ? e : para_next(t, len, max(min(e, len), s));
        SysFreeString(t);
    } else if (unit == tomLine) {
        void *ts = rx_ts_of(r);
        if (!ts || FAILED(ITextRange_GetStoryLength(r, &len))) return FALSE;
        s = min(s, len); e = min(max(e, s), len);
        *ns = line_start(ts, line_of(ts, s));
        *ne = line_start(ts, line_of(ts, e > s ? e - 1 : s) + 1);
        if (*ns < 0) *ns = s;
        if (*ne < 0 || *ne > len) *ne = len;
    } else {   /* tomCharFormat */
        ITextRange *dup = NULL;
        if (FAILED(ITextRange_GetStoryLength(r, &len)) || FAILED(ITextRange_GetDuplicate(r, &dup)) || !dup) return FALSE;
        *ns = s < len ? run_edge(dup, s + 1, len, FALSE) : s;
        *ne = run_edge(dup, e > s ? e - 1 : s, len, TRUE);
        if (*ne < e) *ne = e;
        ITextRange_Release(dup);
    }
    return TRUE;
}

static HRESULT WINAPI h_expand(ITextRange *r, LONG unit, LONG *delta)
{
    LONG s, e, ns, ne;
    if (!G_expand.on || (unit != tomParagraph && unit != tomLine && unit != tomCharFormat)) return ORIG(G_expand, 0, expand_fn)(r, unit, delta);
    if (delta) *delta = 0;
    if (!range_se(r, &s, &e) || !expand_to(r, unit, s, e, &ns, &ne)) return E_FAIL;
    if (ns == s && ne == e) return S_FALSE;
    range_set(r, ns, ne);
    if (delta) *delta = (ne - ns) - (e - s);
    return S_OK;
}

/* one step of an edge by unit from pos, forward or back; returns pos if there is none (end of the story) */
static LONG step(ITextRange *r, LONG unit, LONG pos, BOOL forward, const WCHAR *t, LONG len, ITextRange *dup)
{
    void *ts;
    LONG l, ls;
    switch (unit) {
    case tomParagraph:
        if (forward) return para_next(t, len, pos);
        if (pos > 0 && t[pos - 1] == L'\r') pos--;
        return para_start(t, pos);
    case tomLine:
        if (!(ts = rx_ts_of(r))) return pos;
        l = line_of(ts, pos);
        if (forward) { ls = line_start(ts, l + 1); return ls > pos ? ls : (pos < len ? len : pos); }
        ls = line_start(ts, l);
        if (ls >= 0 && ls < pos) return ls;
        return l > 0 && (ls = line_start(ts, l - 1)) >= 0 ? ls : pos;
    default:   /* tomCharFormat */
        return run_edge(dup, pos, len, forward);
    }
}

static BOOL fmt_edge(ITextRange *dup, LONG pos, LONG len)   /* a char format run starts or ends at pos */
{
    fmt_key a, b;
    BOOL same;
    if (pos <= 0 || pos >= len) return TRUE;
    if (!fmt_at(dup, pos - 1, &a)) return TRUE;
    if (!fmt_at(dup, pos, &b)) { fmt_free(&a); return TRUE; }
    same = fmt_same(&a, &b);
    fmt_free(&a); fmt_free(&b);
    return !same;
}

/* a non-empty range collapsed for Move: pos to the unit boundary in the direction of motion (TOM: this is one unit) */
static LONG to_edge(ITextRange *r, LONG unit, LONG pos, BOOL forward, const WCHAR *t, LONG len, ITextRange *dup)
{
    void *ts;
    LONG p;
    switch (unit) {
    case tomParagraph:
        if (pos == 0 || pos >= len || t[pos - 1] == L'\r') return pos;
        if (!forward) return para_start(t, pos);
        p = para_next(t, len, pos);
        return p < len ? p : pos;   /* no paragraph after the final mark */
    case tomLine:
        if (!(ts = rx_ts_of(r)) || line_start(ts, line_of(ts, pos)) == pos) return pos;
        if (!forward) return (p = line_start(ts, line_of(ts, pos))) >= 0 ? p : pos;
        return (p = line_start(ts, line_of(ts, pos) + 1)) > pos ? p : pos;
    default:   /* tomCharFormat */
        return fmt_edge(dup, pos, len) ? pos : run_edge(dup, pos, len, forward);
    }
}

/* which: 0 Move (collapse, then move), 1 MoveStart, 2 MoveEnd */
static HRESULT move_unit(ITextRange *r, LONG unit, LONG count, LONG *delta, int which)
{
    LONG s, e, len = 0, pos, c = 0, p;
    BSTR t = NULL;
    ITextRange *dup = NULL;
    BOOL forward = count > 0;
    if (delta) *delta = 0;
    if (!count) return S_FALSE;   /* TOM: Count 0 leaves the range as it is */
    if (!range_se(r, &s, &e)) return E_FAIL;
    if (unit == tomParagraph) { if (!(t = story_text(r, &len))) return E_FAIL; }
    else if (FAILED(ITextRange_GetStoryLength(r, &len))) return E_FAIL;
    if (unit == tomCharFormat && (FAILED(ITextRange_GetDuplicate(r, &dup)) || !dup)) { SysFreeString(t); return E_FAIL; }
    s = max(0, min(s, len)); e = max(s, min(e, len));   /* the text may have changed under a range held for long */
    pos = which == 1 ? s : which == 2 ? e : (forward ? e : s);
    if (which == 0 && e > s) { pos = to_edge(r, unit, pos, forward, t, len, dup); c = 1; }
    while (c < (forward ? count : -count)) {
        p = step(r, unit, pos, forward, t, len, dup);
        if (p == pos || (which == 0 && unit == tomParagraph && forward && p >= len)) break;   /* no paragraph after the final mark */
        pos = p; c++;
    }
    if (t) SysFreeString(t);
    if (dup) ITextRange_Release(dup);
    if (which == 0) s = e = pos;
    else if (which == 1) { s = pos; if (e < s) e = s; }
    else { e = pos; if (s > e) s = e; }
    range_set(r, s, e);
    if (delta) *delta = forward ? c : -c;
    return c ? S_OK : S_FALSE;
}

static BOOL our_unit(LONG unit) { return unit == tomParagraph || unit == tomLine || unit == tomCharFormat; }
static HRESULT WINAPI h_move(ITextRange *r, LONG unit, LONG count, LONG *delta)
{
    if (!G_move.on || !our_unit(unit)) return ORIG(G_move, 0, move_fn)(r, unit, count, delta);
    return move_unit(r, unit, count, delta, 0);
}
static HRESULT WINAPI h_movestart(ITextRange *r, LONG unit, LONG count, LONG *delta)
{
    if (!G_movestart.on || !our_unit(unit)) return ORIG(G_movestart, 0, move_fn)(r, unit, count, delta);
    return move_unit(r, unit, count, delta, 1);
}
static HRESULT WINAPI h_moveend(ITextRange *r, LONG unit, LONG count, LONG *delta)
{
    if (!G_moveend.on || !our_unit(unit)) return ORIG(G_moveend, 0, move_fn)(r, unit, count, delta);
    return move_unit(r, unit, count, delta, 2);
}

static HRESULT WINAPI h_getindex(ITextRange *r, LONG unit, LONG *index)   /* 1-based number of the unit at the start */
{
    HRESULT hr = ORIG(G_getindex, 0, index_fn)(r, unit, index);
    LONG s, len = 0, i, n = 1;
    void *ts;
    BSTR t;
    if (!G_getindex.on || hr != E_NOTIMPL || !index || FAILED(ITextRange_GetStart(r, &s))) return hr;
    if (unit == tomParagraph) {
        if (!(t = story_text(r, &len))) return hr;
        for (i = 0; i < min(s, len); i++) if (t[i] == L'\r') n++;
        SysFreeString(t);
    } else if (unit == tomLine) {
        if (!(ts = rx_ts_of(r))) return hr;
        n = line_of(ts, s) + 1;
    } else return hr;
    *index = n;
    return S_OK;
}

static HRESULT WINAPI h_setindex(ITextRange *r, LONG unit, LONG index, LONG extend)   /* tomLine: 1 = first, -1 = last */
{
    HRESULT hr = ORIG(G_setindex, 0, setindex_fn)(r, unit, index, extend);
    LONG lines, idx, s, e, len = 0;
    void *ts;
    if (!G_setindex.on || hr != E_NOTIMPL || unit != tomLine || !index || !(ts = rx_ts_of(r))) return hr;
    lines = (LONG)ts_send(ts, EM_GETLINECOUNT, 0, 0);
    idx = index > 0 ? index - 1 : lines + index;
    if (lines <= 0 || idx < 0 || idx >= lines) return E_INVALIDARG;
    ITextRange_GetStoryLength(r, &len);
    if ((s = line_start(ts, idx)) < 0) return E_FAIL;
    e = idx + 1 < lines ? line_start(ts, idx + 1) : len;
    range_set(r, s, extend ? e : s);
    return S_OK;
}

static LONG rx_findtext_flags_logged;
static BOOL match_at(const WCHAR *t, LONG i, const WCHAR *what, LONG n, BOOL match_case)
{
    return match_case ? !memcmp(t + i, what, n * sizeof(WCHAR))
                      : CompareStringOrdinal(t + i, n, what, n, TRUE) == CSTR_EQUAL;
}
static HRESULT WINAPI h_findtext(ITextRange *r, BSTR what, LONG count, LONG flags, LONG *length)
{
    HRESULT hr = ORIG(G_findtext, 0, findtext_fn)(r, what, count, flags, length);
    LONG s, e, len = 0, n, i, from, to, hit = -1;
    BOOL back;
    BSTR t;
    if (!G_findtext.on || hr != E_NOTIMPL) return hr;
    if (flags & (tomMatchWord | tomMatchPattern)) {
        if (!InterlockedExchange(&rx_findtext_flags_logged, 1)) trace("richedit: FindText flags %lx not supported\n", flags);
        return E_NOTIMPL;
    }
    if (length) *length = 0;
    if (!what || !(n = SysStringLen(what))) return S_FALSE;
    if (!range_se(r, &s, &e) || !(t = story_text(r, &len))) return E_FAIL;
    s = min(s, len); e = min(max(e, s), len);
    /* as Microsoft's msftedit: forward from the range's start, back to its end, count from that same edge; a match
     * that is the range itself is passed over */
    back = count < 0;
    if (count == 0) { from = s; to = e; }   /* within the range: nothing in an empty one */
    else if (back) { to = e; from = count == tomBackward ? 0 : max(0, e + count); }
    else { from = s; to = (count == 0 || count == tomForward) ? len : min(len, s + count); }
    if (!back) {
        for (i = from; i + n <= to; i++)
            if (!(i == s && i + n == e) && match_at(t, i, what, n, flags & tomMatchCase)) { hit = i; break; }
    } else {
        for (i = to - n; i >= from; i--)
            if (!(i == s && i + n == e) && match_at(t, i, what, n, flags & tomMatchCase)) { hit = i; break; }
    }
    SysFreeString(t);
    if (hit < 0) return S_FALSE;
    range_set(r, hit, hit + n);
    if (length) *length = n;
    return S_OK;
}

/* the metrics of the range's font at the screen's dpi and the zoom (the height Wine lays the line out with) */
static BOOL range_metrics(ITextRange *r, void *ts, TEXTMETRICW *tm)
{
    ITextFont *f = NULL;
    float sz = 0;
    BSTR fn = NULL;
    LONG bold = 0, italic = 0;
    LRESULT zn = 0, zd = 0;
    int num, den;
    BOOL ok = FALSE;
    if (SUCCEEDED(ITextRange_GetFont(r, &f)) && f) {
        ITextFont_GetSize(f, &sz); ITextFont_GetName(f, &fn); ITextFont_GetBold(f, &bold); ITextFont_GetItalic(f, &italic);
        ITextFont_Release(f);
    }
    ts_send(ts, EM_GETZOOM, (WPARAM)&zn, (LPARAM)&zd);
    num = (int)zn; den = (int)zd;
    if (num <= 0 || den <= 0) num = den = 1;
    if (sz > 0 && sz < 2000) {
        HDC dc = GetDC(NULL);
        int px = MulDiv((int)(sz * 20 + 0.5f), GetDeviceCaps(dc, LOGPIXELSY) * num, 1440 * den);
        HFONT hf = CreateFontW(-px, 0, 0, 0, bold == tomTrue ? FW_BOLD : FW_NORMAL, italic == tomTrue, 0, 0,
                               DEFAULT_CHARSET, 0, 0, 0, 0, fn ? fn : L"Arial");
        HGDIOBJ old = SelectObject(dc, hf);
        ok = GetTextMetricsW(dc, tm);
        SelectObject(dc, old); DeleteObject(hf); ReleaseDC(NULL, dc);
    }
    if (fn) SysFreeString(fn);
    return ok;
}

static LONG ascent_at(ITextRange *r, void *ts, LONG cp)   /* of the character at cp, 0 if unknown */
{
    ITextRange *dup = NULL;
    TEXTMETRICW tm;
    LONG a = 0;
    if (FAILED(ITextRange_GetDuplicate(r, &dup)) || !dup) return 0;
    range_set(dup, cp, cp + 1);
    if (range_metrics(dup, ts, &tm)) a = tm.tmAscent;
    ITextRange_Release(dup);
    return a;
}

/* GetPoint: where the text of the range is, from EM_POSFROMCHAR. Revit stretches its text bitmap into this */
static HRESULT point_emul(ITextRange *r, LONG type, LONG *x, LONG *y)
{
    LONG s, e, pos, line, h = 0, next;
    POINTL pt = {0, 0}, nx = {0, 0};
    void *ts;
    if (!(ts = rx_ts_of(r)) || !range_se(r, &s, &e)) return E_NOTIMPL;
    pos = (type & tomStart) ? s : e;
    ts_send(ts, EM_POSFROMCHAR, (WPARAM)&pt, pos);
    /* TA_CENTER (6) contains the TA_RIGHT bit (2): compare the pair of bits, not one */
    if ((type & TA_CENTER) == TA_RIGHT || (type & TA_CENTER) == TA_CENTER) {
        /* Microsoft: the right edge (TA_RIGHT; Revit asks for 0..len-1) or the middle (TA_CENTER) of the character at pos */
        POINTL pr = {0, 0};
        LONG len = (LONG)ts_send(ts, WM_GETTEXTLENGTH, 0, 0);
        if (pos < len && line_of(ts, pos + 1) == line_of(ts, pos)) {
            ts_send(ts, EM_POSFROMCHAR, (WPARAM)&pr, pos + 1);
            if (pr.x > pt.x) pt.x = (type & TA_CENTER) == TA_CENTER ? pt.x + (pr.x - pt.x) / 2 : pr.x;
        }
    }
    /* TA_BASELINE includes the TA_BOTTOM bit: asked first. Revit puts each line there */
    if ((type & TA_BASELINE) == TA_BASELINE && (h = ascent_at(r, ts, (type & tomStart) || e == s ? pos : e - 1)) > 0)
        pt.y += h;
    else if (type & (TA_BOTTOM | TA_BASELINE)) {   /* the line's bottom: top of the next line, else a line height */
        h = 0;
        line = line_of(ts, pos);
        if ((next = line_start(ts, line + 1)) > 0) { ts_send(ts, EM_POSFROMCHAR, (WPARAM)&nx, next); h = nx.y - pt.y; }
        if (h <= 0 && line > 0) { POINTL pv = {0, 0}; ts_send(ts, EM_POSFROMCHAR, (WPARAM)&pv, line_start(ts, line - 1)); h = pt.y - pv.y; }
        if (h <= 0) {   /* one line: the height of this font */
            TEXTMETRICW tm;
            if (range_metrics(r, ts, &tm)) h = tm.tmHeight;
        }
        pt.y += h > 0 ? h : 16;
    }
    *x = pt.x; *y = pt.y;
    return S_OK;
}
static HRESULT WINAPI h_getpoint(ITextRange *r, LONG type, LONG *x, LONG *y)
{
    HRESULT hr = ORIG(G_getpoint, 0, getpoint_fn)(r, type, x, y);
    return G_getpoint.on && hr == E_NOTIMPL && x && y ? point_emul(r, type, x, y) : hr;
}
static HRESULT WINAPI h_sel_getpoint(ITextRange *r, LONG type, LONG *x, LONG *y)
{
    HRESULT hr = ORIG(G_sel_getpoint, 0, getpoint_fn)(r, type, x, y);
    return G_sel_getpoint.on && hr == E_NOTIMPL && x && y ? point_emul(r, type, x, y) : hr;
}

static HRESULT WINAPI h_new(ITextDocument *d)   /* an empty story */
{
    HRESULT hr = ORIG(G_new, 0, docnew_fn)(d);
    ITextRange *r = NULL;
    LONG len = 0;
    void *ts;
    if (!G_new.on || hr != E_NOTIMPL) return hr;
    if (FAILED(hr = ITextDocument_Range(d, 0, 0, &r)) || !r) return FAILED(hr) ? hr : E_FAIL;
    ITextRange_GetStoryLength(r, &len);
    ITextRange_SetEnd(r, len);
    hr = ITextRange_SetText(r, NULL);
    ITextRange_Release(r);
    if (SUCCEEDED(hr) && (ts = rx_ts_of_doc(d))) ts_send(ts, EM_EMPTYUNDOBUFFER, 0, 0);   /* as Microsoft's New: nothing to undo */
    return SUCCEEDED(hr) ? S_OK : hr;
}

/* ---- simplified answers, only for our own documents ---- */

/* ITextPara: Wine's stubs answer E_NOTIMPL. For our documents, indents, lists, alignment and spacing are read from and
 * written to the paragraph's PARAFORMAT2 (Revit lays lists and indented notes out from them); the rest: S_OK with 0. */
static struct rx_group G_para = {"ITextPara"};
static BOOL para_ours(ITextPara *p) { return rx_owned(rx_ts_of_para(p)); }

/* No message formats a range, so its paragraphs are selected for a moment: the host is not told (event mask 0), and an
 * empty selection gets its typing format back (Wine drops it when the selection moves). A selection that already is the
 * range is left alone; another one comes back in order: Wine's API cannot set a selection whose active end is its start. */
struct rx_sel { void *ts; ITextRange *r; LRESULT mask; CHARRANGE old, at; CHARFORMAT2W typing; BOOL empty, moved; };

static void sel_to(struct rx_sel *c, LONG s, LONG e)
{
    CHARRANGE at = {s, e};
    if (!c->moved && c->old.cpMin == s && c->old.cpMax == e) return;
    if (!c->moved && c->empty) { c->typing.cbSize = sizeof(c->typing); ts_send(c->ts, EM_GETCHARFORMAT, SCF_SELECTION, (LPARAM)&c->typing); }
    c->moved = TRUE;
    ts_send(c->ts, EM_EXSETSEL, 0, (LPARAM)&at);
}

static BOOL sel_begin(ITextPara *p, struct rx_sel *c)
{
    memset(c, 0, sizeof(*c));
    if (!(c->r = rx_range_of(p, vt_para, para_off)) || !(c->ts = rx_ts_of(c->r)) || !range_se(c->r, &c->at.cpMin, &c->at.cpMax))
        return FALSE;
    c->mask = ts_send(c->ts, EM_SETEVENTMASK, 0, 0);
    ts_send(c->ts, EM_EXGETSEL, 0, (LPARAM)&c->old);
    c->empty = c->old.cpMin == c->old.cpMax;
    sel_to(c, c->at.cpMin, c->at.cpMax);
    return TRUE;
}

static void sel_end(struct rx_sel *c)
{
    if (c->moved) {
        ts_send(c->ts, EM_EXSETSEL, 0, (LPARAM)&c->old);
        if (c->empty) ts_send(c->ts, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&c->typing);
    }
    if (c->mask != -1) ts_send(c->ts, EM_SETEVENTMASK, 0, c->mask);
}

/* Wine tells the host about every selection it sets: ITextHost::TxInvalidateRect and TxViewChange (set_selection,
 * ME_Repaint). Revit answers them with work of its own (about 28 us a selection against 0.2 us on a bare host), and a
 * schedule reads thousands of paragraphs. Microsoft reads a paragraph's format without a selection and tells the host
 * nothing; so while para_read selects and gives the selection back, these two calls from this thread do not reach the
 * document's host. Wine itself runs as before. The two slots are replaced in the table of the host Wine calls (the
 * first field of Wine's editor), once a table, the old addresses kept by table. A message to the document from
 * anything but the read itself (an edit from a host callback) is told to the host after the read. */
#define QUIET_SLOT_INVAL 9
#define QUIET_SLOT_VIEW 10
struct qvt { void **vt; void *inval, *view; };
static struct qvt qvts[8];
static LONG nqvt, rx_quiet_logged;
static SRWLOCK qvt_lock = SRWLOCK_INIT;
typedef void (WINAPI *inval_fn)(void *, const RECT *, BOOL);
typedef void (WINAPI *view_fn)(void *, BOOL);
static BYTE *editor_of(void *ts);

static const struct qvt *qvt_of(void *host)   /* entries are filled before they are counted, and never change */
{
    void **vt = *(void ***)host;
    LONG i, n = *(volatile LONG *)&nqvt;
    for (i = 0; i < n; i++) if (qvts[i].vt == vt) return &qvts[i];
    return NULL;
}

static BOOL quieted(void *host)
{
    struct quiet *q = rx_quiet == TLS_OUT_OF_INDEXES ? NULL : TlsGetValue(rx_quiet);
    for (; q; q = q->up) if (q->host == host) return TRUE;
    return FALSE;
}
static void WINAPI hq_inval(void *host, const RECT *r, BOOL erase)
{
    const struct qvt *t = qvt_of(host);
    if (t && !quieted(host)) ((inval_fn)t->inval)(host, r, erase);
}
static void WINAPI hq_view(void *host, BOOL now)
{
    const struct qvt *t = qvt_of(host);
    if (t && !quieted(host)) ((view_fn)t->view)(host, now);
}

static BOOL code_at(void *p)
{
    MEMORY_BASIC_INFORMATION m;
    return p && VirtualQuery(p, &m, sizeof(m)) && m.State == MEM_COMMIT && m.Type == MEM_IMAGE &&
           (m.Protect & (PAGE_EXECUTE | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY));
}

#define QUIET_NO ((void *)1)
static void *quiet_find(void *ts)   /* the host Wine calls for ts, its table hooked; NULL: none */
{
    BYTE *e = editor_of(ts);
    void *host, **vt, *a, *b;
    DWORD old;
    LONG i;
    BOOL ok = FALSE;
    MEMORY_BASIC_INFORMATION m;
    if (!e || !rd(e, &host) || !rd(host, (void **)&vt) || !rx_readable(vt, (QUIET_SLOT_VIEW + 1) * sizeof(void *)) ||
        !VirtualQuery(vt, &m, sizeof(m)) || m.Type != MEM_IMAGE)   /* a table in a loaded module, not on a heap */
        return NULL;
    if (qvt_of(host)) return host;
    AcquireSRWLockExclusive(&qvt_lock);
    for (i = 0; i < nqvt; i++) if (qvts[i].vt == vt) { ok = TRUE; break; }
    a = vt[QUIET_SLOT_INVAL]; b = vt[QUIET_SLOT_VIEW];
    if (!ok && nqvt < (LONG)ARRAYSIZE(qvts) && code_at(a) && code_at(b) &&
        VirtualProtect(&vt[QUIET_SLOT_INVAL], 2 * sizeof(void *), PAGE_READWRITE, &old)) {
        qvts[nqvt].vt = vt; qvts[nqvt].inval = a; qvts[nqvt].view = b;
        InterlockedIncrement(&nqvt);   /* counted before the slots point to us: a call finds its entry */
        vt[QUIET_SLOT_INVAL] = (void *)hq_inval;
        vt[QUIET_SLOT_VIEW] = (void *)hq_view;
        VirtualProtect(&vt[QUIET_SLOT_INVAL], 2 * sizeof(void *), old, &old);
        ok = TRUE;
    }
    ReleaseSRWLockExclusive(&qvt_lock);
    if (!InterlockedExchange(&rx_quiet_logged, 1)) trace("richedit: quiet paragraph reads %s\n", ok ? "on" : "off (host table not hooked)");
    return ok ? host : NULL;
}

static void *quiet_host(void *ts)   /* looked for once a document: Wine's editor keeps its host */
{
    struct rx_own_doc *o;
    void *h = NULL;
    AcquireSRWLockShared(&own_lock);
    if ((o = own_find(ts))) h = o->qhost;
    ReleaseSRWLockShared(&own_lock);
    if (!o) return NULL;
    if (!h) {
        h = quiet_find(ts);
        AcquireSRWLockExclusive(&own_lock);
        if ((o = own_find(ts))) o->qhost = h ? h : QUIET_NO;
        ReleaseSRWLockExclusive(&own_lock);
    }
    return h == QUIET_NO ? NULL : h;
}

static BOOL para_read(ITextPara *p, PARAFORMAT2 *pf)
{
    struct rx_sel c;
    struct quiet q;
    void *ts = rx_ts_of_para(p);
    const struct qvt *t;
    memset(&q, 0, sizeof(q));
    BOOL ok;
    if (rx_quiet != TLS_OUT_OF_INDEXES && ts && (q.host = quiet_host(ts))) {
        q.ts = ts; q.up = TlsGetValue(rx_quiet);
        IUnknown_AddRef((IUnknown *)ts);   /* a callback that closes the document does not free it under us */
        TlsSetValue(rx_quiet, &q);
    }
    if ((ok = sel_begin(p, &c))) {
        memset(pf, 0, sizeof(*pf));
        pf->cbSize = sizeof(*pf);
        ts_send(c.ts, EM_GETPARAFORMAT, 0, (LPARAM)pf);
        sel_end(&c);
    }
    if (q.ts) {
        TlsSetValue(rx_quiet, q.up);
        /* an edit got in: the host hears of it (if an outer read still quiets it, that one tells: it is dirty too) */
        if (q.dirty && (t = qvt_of(q.host)) && !quieted(q.host)) {
            ((inval_fn)t->inval)(q.host, NULL, TRUE);
            ((view_fn)t->view)(q.host, TRUE);
        }
        IUnknown_Release((IUnknown *)ts);
    }
    return ok;
}

static BOOL para_same(const PARAFORMAT2 *a, const PARAFORMAT2 *b, DWORD mask)
{
    if ((a->dwMask & mask) != mask) return FALSE;   /* mixed over the range */
    if ((mask & PFM_STARTINDENT) && a->dxStartIndent != b->dxStartIndent) return FALSE;
    if ((mask & PFM_OFFSET) && a->dxOffset != b->dxOffset) return FALSE;
    if ((mask & PFM_RIGHTINDENT) && a->dxRightIndent != b->dxRightIndent) return FALSE;
    if ((mask & PFM_ALIGNMENT) && a->wAlignment != b->wAlignment) return FALSE;
    if ((mask & PFM_NUMBERING) && a->wNumbering != b->wNumbering) return FALSE;
    if ((mask & PFM_NUMBERINGSTYLE) && a->wNumberingStyle != b->wNumberingStyle) return FALSE;
    if ((mask & PFM_NUMBERINGSTART) && a->wNumberingStart != b->wNumberingStart) return FALSE;
    if ((mask & PFM_NUMBERINGTAB) && a->wNumberingTab != b->wNumberingTab) return FALSE;
    if ((mask & PFM_SPACEBEFORE) && a->dySpaceBefore != b->dySpaceBefore) return FALSE;
    if ((mask & PFM_SPACEAFTER) && a->dySpaceAfter != b->dySpaceAfter) return FALSE;
    if ((mask & PFM_TABSTOPS) && (a->cTabCount != b->cTabCount ||
        (a->cTabCount > 0 && memcmp(a->rgxTabs, b->rgxTabs, a->cTabCount * sizeof(LONG))))) return FALSE;
    return TRUE;
}

/* only the fields of mask; a value the paragraphs already have is not written (in Wine even that drops the redo).
 * make (if given) builds the value from what the paragraphs have; where they differ in a field it reads (Wine clears its
 * bit), each paragraph is written on its own, from its own values. */
typedef HRESULT (*para_make_fn)(const PARAFORMAT2 *now, PARAFORMAT2 *want, const void *k);
static LRESULT para_put(struct rx_sel *c, const PARAFORMAT2 *now, PARAFORMAT2 *want, DWORD mask)
{
    if (para_same(now, want, mask)) return 1;
    want->cbSize = sizeof(*want);
    want->dwMask = mask;
    return ts_send(c->ts, EM_SETPARAFORMAT, 0, (LPARAM)want);
}
static HRESULT para_write_by(ITextPara *p, PARAFORMAT2 *want, DWORD mask, DWORD reads, para_make_fn make, const void *k)
{
    struct rx_sel c;
    PARAFORMAT2 now;
    LRESULT ok = 1;
    HRESULT hr = S_OK;
    if (!sel_begin(p, &c)) return E_FAIL;
    memset(&now, 0, sizeof(now));
    now.cbSize = sizeof(now);
    ts_send(c.ts, EM_GETPARAFORMAT, 0, (LPARAM)&now);
    if (!make) ok = para_put(&c, &now, want, mask);
    else if ((now.dwMask & reads) == reads) { if ((hr = make(&now, want, k)) == S_OK) ok = para_put(&c, &now, want, mask); }
    else {   /* every paragraph's value is made and checked first: none is written if one cannot be */
        LONG len, a, b, n = 0, i, cap = 16;
        BSTR t = story_text(c.r, &len);
        struct { LONG at; PARAFORMAT2 now, want; } *ps = HeapAlloc(GetProcessHeap(), 0, cap * sizeof(*ps));
        if (!t || !ps) hr = E_OUTOFMEMORY;
        for (a = t ? para_start(t, min(c.at.cpMin, len)) : 0; hr == S_OK; a = b) {
            b = para_next(t, len, a);
            if (n == cap) {
                void *q = HeapReAlloc(GetProcessHeap(), 0, ps, (cap *= 2) * sizeof(*ps));
                if (!q) { hr = E_OUTOFMEMORY; break; }
                ps = q;
            }
            sel_to(&c, a, a);
            memset(&ps[n], 0, sizeof(ps[n]));
            ps[n].at = a;
            ps[n].now.cbSize = sizeof(ps[n].now);
            ts_send(c.ts, EM_GETPARAFORMAT, 0, (LPARAM)&ps[n].now);
            if ((hr = make(&ps[n].now, &ps[n].want, k)) != S_OK) break;
            n++;
            if (b >= c.at.cpMax || b >= len) break;
        }
        for (i = 0; hr == S_OK && i < n && ok > 0; i++) {
            sel_to(&c, ps[i].at, ps[i].at);
            ok = para_put(&c, &ps[i].now, &ps[i].want, mask);   /* the caret's paragraph */
        }
        if (ps) HeapFree(GetProcessHeap(), 0, ps);
        if (t) SysFreeString(t);
    }
    sel_end(&c);
    return hr != S_OK ? hr : ok > 0 ? S_OK : E_FAIL;
}
static HRESULT para_write(ITextPara *p, PARAFORMAT2 *want, DWORD mask) { return para_write_by(p, want, mask, 0, NULL, NULL); }

static LONG twips(float pt) { return (LONG)(pt * 20.0f + (pt < 0 ? -0.5f : 0.5f)); }
static LONG tom_align(WORD a) { return a == PFA_CENTER ? 1 : a == PFA_RIGHT ? 2 : a == PFA_JUSTIFY ? 3 : 0; }
static BOOL undefined_f(float v) { return v == (float)tomUndefined; }

/* getters: read once, answer tomUndefined where the paragraphs differ */
#define PREAD(n, T, mask, value) static HRESULT WINAPI hp_##n(ITextPara *p, T *v) { \
        HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, T *))G_para.orig[P_##n])(p, v); \
        PARAFORMAT2 pf; \
        if (!G_para.on || hr != E_NOTIMPL || !v || !para_ours(p) || !para_read(p, &pf)) return hr; \
        *v = (pf.dwMask & (mask)) == (DWORD)(mask) ? (T)(value) : (T)tomUndefined; \
        return S_OK; }
#define PWRITE(n, T, mask, assign) static HRESULT WINAPI hp_##n(ITextPara *p, T v) { \
        HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, T))G_para.orig[P_##n])(p, v); \
        PARAFORMAT2 pf; \
        if (!G_para.on || hr != E_NOTIMPL || !para_ours(p)) return hr; \
        if (v == (T)tomUndefined) return S_OK; \
        memset(&pf, 0, sizeof(pf)); \
        assign; \
        return para_write(p, &pf, mask); }
/* the rest: S_OK and a neutral value */
#define PGET(n, T) static HRESULT WINAPI hp_##n(ITextPara *p, T *v) { \
        HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, T *))G_para.orig[P_##n])(p, v); \
        if (G_para.on && hr == E_NOTIMPL && v && para_ours(p)) { *v = 0; return S_OK; } return hr; }
#define PSET(n, T) static HRESULT WINAPI hp_##n(ITextPara *p, T v) { \
        HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, T))G_para.orig[P_##n])(p, v); \
        return G_para.on && hr == E_NOTIMPL && para_ours(p) ? S_OK : hr; }
enum { P_GetListType, P_GetListLevelIndex, P_GetAlignment, P_GetHyphenation, P_GetKeepTogether, P_GetKeepWithNext,
       P_GetLineSpacingRule, P_GetListAlignment, P_GetListStart, P_GetNoLineNumber, P_GetPageBreakBefore,
       P_GetWidowControl, P_GetTabCount, P_GetFirstLineIndent, P_GetLeftIndent, P_GetLineSpacing, P_GetListTab,
       P_GetRightIndent, P_GetSpaceBefore, P_GetSpaceAfter, P_SetAlignment, P_SetHyphenation, P_SetKeepTogether,
       P_SetKeepWithNext, P_SetListAlignment, P_SetListLevelIndex, P_SetListStart, P_SetListType, P_SetNoLineNumber,
       P_SetPageBreakBefore, P_SetWidowControl, P_SetListTab, P_SetRightIndent, P_SetSpaceBefore, P_SetSpaceAfter,
       P_SetIndents, P_SetLineSpacing, P_ClearAllTabs, P_AddTab, P_DeleteTab, P_COUNT };

/* a list type from 0x20 is a bullet character (Revit sets U+2022): Microsoft draws it and saves \pnlvlblt, Wine draws
 * and saves numbers, so Wine gets PFN_BULLET. 7 (a sequence) and 8-31 (TOM numbering kinds) stay. */
static WORD list_kind(WORD n) { return n >= 0x20 ? PFN_BULLET : n; }
/* TOM list types: the low word is wNumbering, 0x10000/0x20000/0x30000 are PFNS_PARENS/PERIOD/PLAIN */
PREAD(GetListType, LONG, PFM_NUMBERING | PFM_NUMBERINGSTYLE, pf.wNumbering ? pf.wNumbering | ((pf.wNumberingStyle & 0xf00) << 8) : 0)
PREAD(GetListStart, LONG, PFM_NUMBERINGSTART, pf.wNumberingStart)
PREAD(GetListTab, float, PFM_NUMBERINGTAB, pf.wNumberingTab / 20.0f)
PREAD(GetAlignment, LONG, PFM_ALIGNMENT, tom_align(pf.wAlignment))
PREAD(GetLeftIndent, float, PFM_STARTINDENT | PFM_OFFSET, (pf.dxStartIndent + pf.dxOffset) / 20.0f)
PREAD(GetFirstLineIndent, float, PFM_OFFSET, -pf.dxOffset / 20.0f)
PREAD(GetRightIndent, float, PFM_RIGHTINDENT, pf.dxRightIndent / 20.0f)
PREAD(GetSpaceBefore, float, PFM_SPACEBEFORE, pf.dySpaceBefore / 20.0f)
PREAD(GetSpaceAfter, float, PFM_SPACEAFTER, pf.dySpaceAfter / 20.0f)
PWRITE(SetListType, LONG, PFM_NUMBERING | PFM_NUMBERINGSTYLE,
       (pf.wNumbering = list_kind((WORD)(v & 0xffff)), pf.wNumberingStyle = (WORD)((v >> 8) & 0xf00)))
PWRITE(SetListStart, LONG, PFM_NUMBERINGSTART, pf.wNumberingStart = (WORD)v)
PWRITE(SetListTab, float, PFM_NUMBERINGTAB, pf.wNumberingTab = (WORD)twips(v))
PWRITE(SetAlignment, LONG, PFM_ALIGNMENT,
       pf.wAlignment = v == 1 ? PFA_CENTER : v == 2 ? PFA_RIGHT : v == 3 ? PFA_JUSTIFY : PFA_LEFT)
PWRITE(SetRightIndent, float, PFM_RIGHTINDENT, pf.dxRightIndent = twips(v))
PWRITE(SetSpaceBefore, float, PFM_SPACEBEFORE, pf.dySpaceBefore = twips(v))
PWRITE(SetSpaceAfter, float, PFM_SPACEAFTER, pf.dySpaceAfter = twips(v))

PGET(GetHyphenation, LONG) PGET(GetKeepTogether, LONG) PGET(GetKeepWithNext, LONG) PGET(GetLineSpacingRule, LONG)
PGET(GetListAlignment, LONG) PGET(GetNoLineNumber, LONG) PGET(GetPageBreakBefore, LONG) PGET(GetWidowControl, LONG)
PGET(GetTabCount, LONG) PGET(GetLineSpacing, float)
PSET(SetHyphenation, LONG) PSET(SetKeepTogether, LONG) PSET(SetKeepWithNext, LONG) PSET(SetListAlignment, LONG)
PSET(SetNoLineNumber, LONG) PSET(SetPageBreakBefore, LONG) PSET(SetWidowControl, LONG) PSET(DeleteTab, float)

static BOOL para_at_start(ITextPara *p, void **ts, LONG *cp, LONG *len)   /* the first paragraph of p's range */
{
    ITextRange *r = rx_range_of(p, vt_para, para_off);
    LONG s, e;
    BSTR t;
    if (!r || !(*ts = rx_ts_of(r)) || !range_se(r, &s, &e) || !(t = story_text(r, len))) return FALSE;
    *cp = para_start(t, min(s, *len));
    SysFreeString(t);
    return TRUE;
}

static HRESULT WINAPI hp_GetListLevelIndex(ITextPara *p, LONG *v)
{
    HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, LONG *))G_para.orig[P_GetListLevelIndex])(p, v);
    struct rx_own_doc *o;
    void *ts;
    LONG cp, len, i;
    if (!G_para.on || hr != E_NOTIMPL || !v || !para_ours(p) || !para_at_start(p, &ts, &cp, &len)) return hr;
    *v = 0;
    AcquireSRWLockShared(&own_lock);
    if ((o = own_find(ts)))
        for (i = 0; i < o->nlv; i++) if (o->lv[i].cp == cp && o->lv[i].len == len) { *v = o->lv[i].level; break; }
    ReleaseSRWLockShared(&own_lock);
    return S_OK;
}

static HRESULT WINAPI hp_SetListLevelIndex(ITextPara *p, LONG v)
{
    HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, LONG))G_para.orig[P_SetListLevelIndex])(p, v);
    struct rx_own_doc *o;
    void *ts;
    LONG cp, len, i;
    if (!G_para.on || hr != E_NOTIMPL || !para_ours(p) || !para_at_start(p, &ts, &cp, &len)) return hr;
    hr = S_OK;
    AcquireSRWLockExclusive(&own_lock);
    if ((o = own_find(ts))) {   /* a document closed meanwhile keeps nothing */
        for (i = 0; i < o->nlv; i++) if (o->lv[i].cp == cp) break;
        if (i == o->nlv) {
            if (o->nlv == o->maxlv) {
                LONG n = o->maxlv ? o->maxlv * 2 : 8;
                void *q = o->lv ? HeapReAlloc(GetProcessHeap(), 0, o->lv, n * sizeof(*o->lv)) : HeapAlloc(GetProcessHeap(), 0, n * sizeof(*o->lv));
                if (q) { o->lv = q; o->maxlv = n; }
            }
            if (o->nlv < o->maxlv) o->nlv++; else hr = E_OUTOFMEMORY;
        }
        if (hr == S_OK) { o->lv[i].cp = cp; o->lv[i].len = len; o->lv[i].level = v; }
    }
    ReleaseSRWLockExclusive(&own_lock);
    return hr;
}

struct indents { float first, left, right; };
static HRESULT make_indents(const PARAFORMAT2 *now, PARAFORMAT2 *pf, const void *k)
{
    const struct indents *in = k;
    float first = in->first, left = in->left, right = in->right;
    if (undefined_f(first)) first = -now->dxOffset / 20.0f;
    if (undefined_f(left)) left = (now->dxStartIndent + now->dxOffset) / 20.0f;
    if (undefined_f(right)) right = now->dxRightIndent / 20.0f;
    pf->dxOffset = -twips(first);
    pf->dxStartIndent = twips(left) + twips(first);
    pf->dxRightIndent = twips(right);
    return S_OK;
}
static HRESULT WINAPI hp_SetIndents(ITextPara *p, float first, float left, float right)
{
    HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, float, float, float))G_para.orig[P_SetIndents])(p, first, left, right);
    struct indents in = {first, left, right};
    PARAFORMAT2 pf;
    DWORD mask, reads;
    if (!G_para.on || hr != E_NOTIMPL || !para_ours(p)) return hr;
    mask = (undefined_f(first) && undefined_f(left) ? 0 : PFM_STARTINDENT | PFM_OFFSET) |
           (undefined_f(right) ? 0 : PFM_RIGHTINDENT);
    if (!mask) return S_OK;
    /* the values kept from each paragraph: a field left undefined is read where the mask writes it */
    reads = (mask & PFM_OFFSET ? (undefined_f(first) ? PFM_OFFSET : 0) | (undefined_f(left) ? PFM_STARTINDENT | PFM_OFFSET : 0) : 0);
    memset(&pf, 0, sizeof(pf));
    return para_write_by(p, &pf, mask, reads, make_indents, &in);
}
static HRESULT WINAPI hp_SetLineSpacing(ITextPara *p, LONG rule, float v)
{
    HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, LONG, float))G_para.orig[P_SetLineSpacing])(p, rule, v);
    return G_para.on && hr == E_NOTIMPL && para_ours(p) ? S_OK : hr;
}
static HRESULT WINAPI hp_ClearAllTabs(ITextPara *p)
{
    HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *))G_para.orig[P_ClearAllTabs])(p);
    PARAFORMAT2 pf;
    if (!G_para.on || hr != E_NOTIMPL || !para_ours(p)) return hr;
    memset(&pf, 0, sizeof(pf));
    return para_write(p, &pf, PFM_TABSTOPS);
}
struct tab { LONG x, align, leader; };
static HRESULT make_tabs(const PARAFORMAT2 *now, PARAFORMAT2 *pf, const void *k)
{
    const struct tab *tb = k;
    LONG n = now->cTabCount < 0 ? 0 : now->cTabCount > MAX_TAB_STOPS ? MAX_TAB_STOPS : now->cTabCount, at;
    memcpy(pf->rgxTabs, now->rgxTabs, n * sizeof(LONG));
    for (at = 0; at < n && (pf->rgxTabs[at] & 0xffffff) < tb->x; at++) ;
    if (at == n || (pf->rgxTabs[at] & 0xffffff) != tb->x) {
        if (n == MAX_TAB_STOPS) return E_OUTOFMEMORY;
        memmove(pf->rgxTabs + at + 1, pf->rgxTabs + at, (n - at) * sizeof(LONG));
        n++;
    }
    pf->rgxTabs[at] = tb->x | tb->align << 24 | tb->leader << 28;
    pf->cTabCount = (SHORT)n;
    return S_OK;
}
static HRESULT WINAPI hp_AddTab(ITextPara *p, float pos, LONG align, LONG leader)
{
    HRESULT hr = ((HRESULT (WINAPI *)(ITextPara *, float, LONG, LONG))G_para.orig[P_AddTab])(p, pos, align, leader);
    struct tab tb = {twips(pos), align, leader};
    PARAFORMAT2 pf;
    if (!G_para.on || hr != E_NOTIMPL || !para_ours(p)) return hr;
    if (tb.x <= 0 || tb.x > 0xffffff || align < 0 || align > 4 || leader < 0 || leader > 5) return E_INVALIDARG;
    memset(&pf, 0, sizeof(pf));
    return para_write_by(p, &pf, PFM_TABSTOPS, PFM_TABSTOPS, make_tabs, &tb);
}

static void add_para(void)
{
    ITextParaVtbl *pv = vt_para;
    void *slots[P_COUNT] = {0}, *hooks[P_COUNT] = {0};
    int i;
#define P(n) slots[P_##n] = &pv->n; hooks[P_##n] = (void *)hp_##n;
    P(GetListType) P(GetListLevelIndex) P(GetAlignment) P(GetHyphenation) P(GetKeepTogether) P(GetKeepWithNext)
    P(GetLineSpacingRule) P(GetListAlignment) P(GetListStart) P(GetNoLineNumber) P(GetPageBreakBefore) P(GetWidowControl)
    P(GetTabCount) P(GetFirstLineIndent) P(GetLeftIndent) P(GetLineSpacing) P(GetListTab) P(GetRightIndent)
    P(GetSpaceBefore) P(GetSpaceAfter) P(SetAlignment) P(SetHyphenation) P(SetKeepTogether) P(SetKeepWithNext)
    P(SetListAlignment) P(SetListLevelIndex) P(SetListStart) P(SetListType) P(SetNoLineNumber) P(SetPageBreakBefore)
    P(SetWidowControl) P(SetListTab) P(SetRightIndent) P(SetSpaceBefore) P(SetSpaceAfter) P(SetIndents)
    P(SetLineSpacing) P(ClearAllTabs) P(AddTab) P(DeleteTab)
#undef P
    for (i = 0; i < P_COUNT; i++) rx_add(&G_para, slots[i], hooks[i]);   /* index i is P_* */
    rx_group_install(&G_para);
}

/* ITextDocument Get/SetDefaultTabStop: kept per document of ours, 36 pt until set; nothing else reads it */
typedef HRESULT (WINAPI *gettab_fn)(ITextDocument *, float *);
typedef HRESULT (WINAPI *settab_fn)(ITextDocument *, float);
static struct rx_group G_tab = {"DefaultTabStop"};
static HRESULT WINAPI h_gettab(ITextDocument *d, float *v)
{
    HRESULT hr = ORIG(G_tab, 0, gettab_fn)(d, v);
    struct rx_own_doc *o;
    void *ts;
    if (!G_tab.on || hr != E_NOTIMPL || !v || !(ts = rx_ts_of_doc(d))) return hr;
    AcquireSRWLockShared(&own_lock);
    if ((o = own_find(ts))) { *v = o->tab; hr = S_OK; }
    ReleaseSRWLockShared(&own_lock);
    return hr;
}
static HRESULT WINAPI h_settab(ITextDocument *d, float v)
{
    HRESULT hr = ORIG(G_tab, 1, settab_fn)(d, v);
    struct rx_own_doc *o;
    void *ts;
    if (!G_tab.on || hr != E_NOTIMPL || !(ts = rx_ts_of_doc(d))) return hr;
    if (v <= 0) return E_INVALIDARG;   /* as Microsoft's: 0 too, the step stays */
    AcquireSRWLockExclusive(&own_lock);
    if ((o = own_find(ts))) { o->tab = v; o->tab_set = TRUE; hr = S_OK; }
    ReleaseSRWLockExclusive(&own_lock);
    return hr;
}

/* ---- temporary formatting (tomApplyTmp), only for fonts of our documents ----
 * Revit 2027 closing its text editor: font = range.GetFont, font.Reset(tomApplyTmp), setters, font.Reset(tomApplyNow),
 * range.SetFont(font). Microsoft shows that formatting and keeps it out of the text. Wine has no tomApplyTmp, writes a
 * setter of a font with a range straight into the text, and its apply stores points where CHARFORMAT wants twips
 * (9 pt became \fs0). Wine is never told: a marked font keeps every property set in a shadow here. */
#ifndef tomApplyTmp
#define tomApplyTmp 4
#endif
#define FONT_LONGS X(Style) X(AllCaps) X(Animation) X(BackColor) X(Bold) X(Emboss) X(ForeColor) X(Hidden) X(Engrave) \
    X(Italic) X(LanguageID) X(Outline) X(Protected) X(Shadow) X(SmallCaps) X(StrikeThrough) X(Subscript) X(Superscript) \
    X(Underline) X(Weight)
#define FONT_FLOATS X(Kerning) X(Position) X(Size) X(Spacing)
enum {
#define X(n) F_##n,
    FONT_LONGS FONT_FLOATS
#undef X
    F_COUNT
};
enum {   /* slots of the group, in the order they are added */
    S_Reset, S_Release, S_SetDuplicate, S_SetName, S_GetName, S_RangeSetFont, S_SelSetFont,
#define X(n) S_Set##n, S_Get##n,
    FONT_LONGS FONT_FLOATS
#undef X
    S_COUNT
};
struct rx_tmp { ITextFont *font; BYTE set[F_COUNT]; union { float f; LONG l; } v[F_COUNT]; BSTR name; BOOL name_set; };
static struct rx_group G_font = {"temporary formatting"};
static SRWLOCK tmp_lock = SRWLOCK_INIT;
static struct rx_tmp *tmps;
static LONG ntmp, maxtmp;
static LONG rx_tmp_other_logged;

static struct rx_tmp *tmp_find(ITextFont *f)   /* tmp_lock held */
{
    LONG i;
    for (i = 0; i < ntmp; i++) if (tmps[i].font == f) return &tmps[i];
    return NULL;
}
static void tmp_drop(struct rx_tmp *t)   /* tmp_lock held exclusive */
{
    if (t->name) SysFreeString(t->name);
    *t = tmps[--ntmp];
}
static BOOL tmp_mark(ITextFont *f)   /* FALSE: no memory for the shadow */
{
    struct rx_tmp *t;
    AcquireSRWLockExclusive(&tmp_lock);
    if (!(t = tmp_find(f))) {
        if (ntmp == maxtmp) {
            LONG n = maxtmp ? maxtmp * 2 : 16;
            void *p = tmps ? HeapReAlloc(GetProcessHeap(), 0, tmps, n * sizeof(*tmps)) : HeapAlloc(GetProcessHeap(), 0, n * sizeof(*tmps));
            if (p) { tmps = p; maxtmp = n; }
        }
        if (ntmp < maxtmp) { t = &tmps[ntmp++]; t->name = NULL; }
    }
    if (t) {
        if (t->name) SysFreeString(t->name);
        memset(t, 0, sizeof(*t));
        t->font = f;
    }
    ReleaseSRWLockExclusive(&tmp_lock);
    return t != NULL;
}
static BOOL tmp_unmark(ITextFont *f)   /* TRUE if it was marked */
{
    struct rx_tmp *t;
    if (!ntmp) return FALSE;
    AcquireSRWLockExclusive(&tmp_lock);
    if ((t = tmp_find(f))) tmp_drop(t);
    ReleaseSRWLockExclusive(&tmp_lock);
    return t != NULL;
}
static BOOL tmp_marked(ITextFont *f)
{
    BOOL r;
    if (!ntmp) return FALSE;
    AcquireSRWLockShared(&tmp_lock);
    r = tmp_find(f) != NULL;
    ReleaseSRWLockShared(&tmp_lock);
    return r;
}
static BOOL tmp_set(ITextFont *f, int prop, const void *v)   /* a marked font: into the shadow */
{
    struct rx_tmp *t;
    if (!ntmp) return FALSE;
    AcquireSRWLockExclusive(&tmp_lock);
    if ((t = tmp_find(f))) { memcpy(&t->v[prop], v, sizeof(t->v[prop])); t->set[prop] = 1; }
    ReleaseSRWLockExclusive(&tmp_lock);
    return t != NULL;
}
static BOOL tmp_get(ITextFont *f, int prop, void *v)   /* a value the shadow has */
{
    struct rx_tmp *t;
    BOOL r = FALSE;
    if (!ntmp) return FALSE;
    AcquireSRWLockShared(&tmp_lock);
    if ((t = tmp_find(f)) && t->set[prop]) { memcpy(v, &t->v[prop], sizeof(t->v[prop])); r = TRUE; }
    ReleaseSRWLockShared(&tmp_lock);
    return r;
}

#define FORIG(slot, type) ((type)G_font.orig[slot])
#define X(n) \
    static HRESULT WINAPI hf_Set##n(ITextFont *f, LONG v) \
    { return G_font.on && tmp_set(f, F_##n, &v) ? S_OK : FORIG(S_Set##n, HRESULT (WINAPI *)(ITextFont *, LONG))(f, v); } \
    static HRESULT WINAPI hf_Get##n(ITextFont *f, LONG *v) \
    { return G_font.on && v && tmp_get(f, F_##n, v) ? S_OK : FORIG(S_Get##n, HRESULT (WINAPI *)(ITextFont *, LONG *))(f, v); }
FONT_LONGS
#undef X
#define X(n) \
    static HRESULT WINAPI hf_Set##n(ITextFont *f, float v) \
    { return G_font.on && tmp_set(f, F_##n, &v) ? S_OK : FORIG(S_Set##n, HRESULT (WINAPI *)(ITextFont *, float))(f, v); } \
    static HRESULT WINAPI hf_Get##n(ITextFont *f, float *v) \
    { return G_font.on && v && tmp_get(f, F_##n, v) ? S_OK : FORIG(S_Get##n, HRESULT (WINAPI *)(ITextFont *, float *))(f, v); }
FONT_FLOATS
#undef X

static HRESULT WINAPI hf_SetName(ITextFont *f, BSTR v)
{
    struct rx_tmp *t = NULL;
    if (G_font.on && ntmp) {
        AcquireSRWLockExclusive(&tmp_lock);
        if ((t = tmp_find(f))) {
            if (t->name) SysFreeString(t->name);
            t->name = v ? SysAllocString(v) : NULL;
            t->name_set = TRUE;
        }
        ReleaseSRWLockExclusive(&tmp_lock);
    }
    return t ? S_OK : FORIG(S_SetName, HRESULT (WINAPI *)(ITextFont *, BSTR))(f, v);
}
static HRESULT WINAPI hf_GetName(ITextFont *f, BSTR *v)
{
    struct rx_tmp *t = NULL;
    if (G_font.on && v && ntmp) {
        AcquireSRWLockShared(&tmp_lock);
        if ((t = tmp_find(f)) && t->name_set) *v = t->name ? SysAllocString(t->name) : NULL;
        else t = NULL;
        ReleaseSRWLockShared(&tmp_lock);
    }
    return t ? S_OK : FORIG(S_GetName, HRESULT (WINAPI *)(ITextFont *, BSTR *))(f, v);
}
static HRESULT WINAPI hf_SetDuplicate(ITextFont *f, ITextFont *src)   /* marked: not kept, not written */
{
    if (G_font.on && tmp_marked(f)) {
        if (!InterlockedExchange(&rx_tmp_other_logged, 1)) trace("richedit: SetDuplicate on a temporary font, not kept\n");
        return S_OK;
    }
    return FORIG(S_SetDuplicate, HRESULT (WINAPI *)(ITextFont *, ITextFont *))(f, src);
}

static HRESULT WINAPI hf_Reset(ITextFont *f, LONG v)
{
    if (!G_font.on) return FORIG(S_Reset, HRESULT (WINAPI *)(ITextFont *, LONG))(f, v);
    if (v == tomApplyTmp) {
        if (rx_owned(rx_ts_of_font(f))) return tmp_mark(f) ? S_OK : E_OUTOFMEMORY;
    } else if (tmp_marked(f)) {
        if (v == tomApplyNow) return S_OK;   /* the shadow stays out of the text */
        tmp_unmark(f);
    }
    return FORIG(S_Reset, HRESULT (WINAPI *)(ITextFont *, LONG))(f, v);
}

static ULONG WINAPI hf_Release(ITextFont *f)   /* the mark goes with the last reference, before the address is reused */
{
    ULONG n;
    if (!G_font.on) return FORIG(S_Release, ULONG (WINAPI *)(ITextFont *))(f);
    AcquireSRWLockExclusive(&tmp_lock);   /* always: a font marked by another thread between a check and the free */
    n = FORIG(S_Release, ULONG (WINAPI *)(ITextFont *))(f);
    if (!n) { struct rx_tmp *t = tmp_find(f); if (t) tmp_drop(t); }
    ReleaseSRWLockExclusive(&tmp_lock);
    return n;
}

static HRESULT WINAPI hf_RangeSetFont(ITextRange *r, ITextFont *f)   /* the end of the sequence: nothing written */
{
    if (G_font.on && f && tmp_marked(f) && rx_owned(rx_ts_of(r)) && tmp_unmark(f)) return S_OK;
    return FORIG(S_RangeSetFont, HRESULT (WINAPI *)(ITextRange *, ITextFont *))(r, f);
}
static HRESULT WINAPI hf_SelSetFont(ITextRange *r, ITextFont *f)
{
    if (G_font.on && f && tmp_marked(f) && rx_owned(rx_ts_of(r)) && tmp_unmark(f)) return S_OK;
    return FORIG(S_SelSetFont, HRESULT (WINAPI *)(ITextRange *, ITextFont *))(r, f);
}

static void add_font(void)
{
    ITextFontVtbl *fv = vt_font;
    void *slots[S_COUNT] = {0}, *hooks[S_COUNT] = {0};
    int i;
    slots[S_Reset] = &fv->Reset; hooks[S_Reset] = (void *)hf_Reset;
    slots[S_Release] = &fv->Release; hooks[S_Release] = (void *)hf_Release;
    slots[S_SetDuplicate] = &fv->SetDuplicate; hooks[S_SetDuplicate] = (void *)hf_SetDuplicate;
    slots[S_SetName] = &fv->SetName; hooks[S_SetName] = (void *)hf_SetName;
    slots[S_GetName] = &fv->GetName; hooks[S_GetName] = (void *)hf_GetName;
    slots[S_RangeSetFont] = &((ITextRangeVtbl *)vt_range)->SetFont; hooks[S_RangeSetFont] = (void *)hf_RangeSetFont;
    slots[S_SelSetFont] = &((ITextSelectionVtbl *)vt_sel)->SetFont; hooks[S_SelSetFont] = (void *)hf_SelSetFont;
#define X(n) slots[S_Set##n] = &fv->Set##n; hooks[S_Set##n] = (void *)hf_Set##n; \
             slots[S_Get##n] = &fv->Get##n; hooks[S_Get##n] = (void *)hf_Get##n;
    FONT_LONGS FONT_FLOATS
#undef X
    for (i = 0; i < S_COUNT; i++) rx_add(&G_font, slots[i], hooks[i]);   /* index i is S_* */
    rx_group_install(&G_font);
}

static void rx_one(struct rx_group *g, void *slot, void *hook) { rx_add(g, slot, hook); rx_group_install(g); }

/* ---- the RTF Revit saves (EM_STREAMOUT) and the size it sets, for our documents ----
 * Revit keeps in the model the RTF RichEdit streams out. Wine's writer swaps the indents (\li gets dxOffset, \fi gets
 * dxStartIndent; its reader is right), cuts 189 twips to \fs18 and adds \sl-240\slmult1. The output is collected whole,
 * rewritten and only then handed to the caller; if collecting fails the caller gets an error and no text. */

static BOOL rtf_alpha(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }
static BOOL rtf_digit(char c) { return c >= '0' && c <= '9'; }

struct rtf_word { size_t end; int namelen; const char *name; BOOL has; long v; };

/* the control word or symbol at in[i] == '\\'; end is past its delimiter space (past the data of \binN) */
static void rtf_word_at(const char *in, size_t n, size_t i, struct rtf_word *w)
{
    size_t j = i + 1;
    long sign = 1;
    memset(w, 0, sizeof(*w));
    w->name = in + j;
    if (j >= n) { w->end = n; return; }
    if (!rtf_alpha(in[j])) { w->end = j + (in[j] == '\'' ? 3 : 1); if (w->end > n) w->end = n; return; }
    while (j < n && rtf_alpha(in[j])) j++;
    w->namelen = (int)(j - i - 1);
    if (j + 1 < n && in[j] == '-' && rtf_digit(in[j + 1])) { sign = -1; j++; }
    for (; j < n && rtf_digit(in[j]); j++) { w->has = TRUE; w->v = w->v * 10 + (in[j] - '0'); }
    w->v *= sign;
    if (j < n && in[j] == ' ') j++;
    w->end = j;
    if (w->namelen == 3 && !memcmp(w->name, "bin", 3) && w->v > 0) w->end = (size_t)w->v < n - j ? j + (size_t)w->v : n;
}
static BOOL rtf_is(const struct rtf_word *w, const char *name)
{
    return w->namelen == (int)strlen(name) && !memcmp(w->name, name, w->namelen);
}

/* the group at in[i] == '{' is a destination: its bytes are copied as they are */
static BOOL rtf_destination(const char *in, size_t n, size_t i)
{
    static const char *const names[] = {"fonttbl", "colortbl", "stylesheet", "info", "pntext", "pntxta", "pntxtb", "pict",
                                        "object", "header", "footer", "listtext", "field", "generator"};
    struct rtf_word w;
    size_t k;
    if (i + 2 >= n || in[i + 1] != '\\') return FALSE;
    if (in[i + 2] == '*') return TRUE;
    rtf_word_at(in, n, i + 1, &w);
    for (k = 0; k < sizeof(names) / sizeof(*names); k++) if (rtf_is(&w, names[k])) return TRUE;
    return FALSE;
}

static size_t rtf_group_end(const char *in, size_t n, size_t i)   /* past the group that starts at in[i] == '{' */
{
    int depth = 0;
    struct rtf_word w;
    while (i < n) {
        if (in[i] == '\\') { rtf_word_at(in, n, i, &w); i = w.end; continue; }
        if (in[i] == '{') depth++;
        else if (in[i] == '}' && !--depth) return i + 1;
        i++;
    }
    return n;
}

static BOOL rtf_open_word(const char *out, size_t o)   /* out ends in a control word that has no delimiter yet */
{
    size_t b = o;
    while (b && rtf_digit(out[b - 1])) b--;
    if (b && out[b - 1] == '-') b--;
    while (b && rtf_alpha(out[b - 1])) b--;
    return b < o && b && out[b - 1] == '\\' && (b < 2 || out[b - 2] != '\\');
}

/* out has room for 2 * n + 64 bytes; returns the length. Only two things change: adjacent \li and \fi, and the pair
 * \sl-240\slmult1. The delimiter space of removed words stays only after a control word: after '}' or text it would
 * become a character of the note. */
static size_t rtf_fix(const char *in, size_t n, char *out)
{
    size_t i = 0, o = 0;
    struct rtf_word w, x;
    while (i < n) {
        size_t end = i + 1;
        BOOL changed = FALSE;
        if (in[i] == '\\') {
            rtf_word_at(in, n, i, &w);
            end = w.end;
            if (w.has && (rtf_is(&w, "li") || rtf_is(&w, "fi"))) {
                long li = 0, fi = 0;   /* as Wine wrote them: li = dxOffset, fi = dxStartIndent */
                for (;;) {
                    if (rtf_is(&w, "li")) li = w.v; else fi = w.v;
                    end = w.end;
                    if (end >= n || in[end] != '\\') break;
                    rtf_word_at(in, n, end, &x);
                    if (!x.has || !(rtf_is(&x, "li") || rtf_is(&x, "fi"))) break;
                    w = x;
                }
                if (fi + li) o += wsprintfA(out + o, "\\li%ld", fi + li);
                if (li) o += wsprintfA(out + o, "\\fi%ld", -li);
                changed = TRUE;
            } else if (w.has && w.v == -240 && rtf_is(&w, "sl") && w.end < n && in[w.end] == '\\') {
                rtf_word_at(in, n, w.end, &x);
                if (x.has && x.v == 1 && rtf_is(&x, "slmult")) { end = x.end; changed = TRUE; }
            }
        } else if (in[i] == '{' && rtf_destination(in, n, i)) end = rtf_group_end(in, n, i);
        if (!changed) {
            memcpy(out + o, in + i, end - i);
            o += end - i;
        } else if (rtf_open_word(out, o) && end < n && !strchr("\\{}\r\n", in[end]))
            out[o++] = ' ';
        i = end;
    }
    return o;
}

/* the outer group is closed: Wine stops at an object it cannot write and still reports success */
static BOOL rtf_closed(const char *in, size_t n)
{
    size_t i = 0;
    int depth = 0;
    struct rtf_word w;
    while (i < n) {
        if (in[i] == '\\') { rtf_word_at(in, n, i, &w); i = w.end; continue; }
        if (in[i] == '{') depth++;
        else if (in[i] == '}' && !--depth) return TRUE;
        i++;
    }
    return FALSE;
}

struct rtf_buf { char *p; size_t n, cap; DWORD err; };
static DWORD CALLBACK rtf_collect(DWORD_PTR k, BYTE *d, LONG n, LONG *done)
{
    struct rtf_buf *b = (struct rtf_buf *)k;
    if (b->n + n + 1 > b->cap) {   /* always room for a final zero */
        size_t cap = (b->n + n) * 2 + 4096;
        void *q = b->p ? HeapReAlloc(GetProcessHeap(), 0, b->p, cap) : HeapAlloc(GetProcessHeap(), 0, cap);
        if (!q) { *done = 0; b->err = ERROR_OUTOFMEMORY; return ERROR_OUTOFMEMORY; }
        b->p = q;
        b->cap = cap;
    }
    memcpy(b->p + b->n, d, n);
    b->n += n;
    b->p[b->n] = 0;
    *done = n;
    return 0;
}

/* the default tab stop (\deftab): Microsoft's reader sets the document's, its writer writes it back. Wine does neither,
 * and Revit counts an indent's level from it. Twips, 0 if the header has none */
static LONG rtf_deftab(const char *head)
{
    size_t n = strlen(head), i = 1;
    struct rtf_word w;
    if (head[0] != '{') return 0;
    while (i < n && head[i] != '}') {
        if (head[i] == '{') i = rtf_group_end(head, n, i);   /* a group's words are its own */
        else if (head[i] == '\\') {
            rtf_word_at(head, n, i, &w);
            if (rtf_is(&w, "pard")) break;
            /* no delimiter after the digits: the head was cut inside the number */
            if (w.has && rtf_is(&w, "deftab")) return w.end < n && w.v > 0 && w.v < 100000 ? w.v : 0;
            i = w.end;
        } else i++;
    }
    return 0;
}

static size_t rtf_tab(char *s, size_t n, float tab)   /* before the first inner group, as Microsoft; s has the room */
{
    char word[32];
    size_t i, k;
    if (tab <= 0 || tab == 36.0f) return n;
    for (i = 1; i < n && s[i] != '{'; i++) ;
    if (i >= n) return n;
    k = wsprintfA(word, "\\deftab%ld", (LONG)(tab * 20 + 0.5f));
    memmove(s + i + k, s + i, n - i);
    memcpy(s + i, word, k);
    return n + k;
}

static float doc_tab(void *ts)
{
    struct rx_own_doc *o;
    float v = 36.0f;
    AcquireSRWLockShared(&own_lock);
    if ((o = own_find(ts))) v = o->tab;
    ReleaseSRWLockShared(&own_lock);
    return v;
}

struct rtf_head { EDITSTREAMCALLBACK cb; DWORD_PTR cookie; char s[1024]; int n; };
static DWORD CALLBACK rtf_head_read(DWORD_PTR k, BYTE *d, LONG n, LONG *done)
{
    struct rtf_head *h = (struct rtf_head *)k;
    DWORD r = h->cb(h->cookie, d, n, done);
    LONG take = *done < (LONG)sizeof(h->s) - 1 - h->n ? *done : (LONG)sizeof(h->s) - 1 - h->n;
    if (!r && take > 0) { memcpy(h->s + h->n, d, take); h->n += take; h->s[h->n] = 0; }
    return r;
}

static struct rx_group G_send = {"TxSendMessage"};
static BOOL rx_rtf_ok;   /* the saved-RTF probes passed: the RTF rewrite below is on (the rest of the hook is not tied to it) */
static LONG rx_selection_logged;
/* Wine's TxSendMessage: the saved slot, or the vtable's own while the group is not installed (it never was then) */
#define SORIG ((txsend_fn)(G_send.orig[0] ? G_send.orig[0] : ((void **)vt_ts)[3]))

static HRESULT stream_out_fixed(void *ts, WPARAM w, EDITSTREAM *es, LRESULT *res)
{
    struct rtf_buf b = {0};
    EDITSTREAM mine = {(DWORD_PTR)&b, 0, rtf_collect};
    LRESULT r = 0;
    char *out = NULL;
    size_t n = 0, sent = 0;
    HRESULT hr = SORIG(ts, EM_STREAMOUT, w, (LPARAM)&mine, &r);
    es->dwError = b.err ? b.err : mine.dwError;
    /* Wine stops at an object it cannot write and still reports success: a cut text is not passed on */
    if (SUCCEEDED(hr) && !es->dwError && b.n && !rtf_closed(b.p, b.n)) es->dwError = ERROR_INVALID_DATA;
    if (SUCCEEDED(hr) && !es->dwError && b.n && !(out = HeapAlloc(GetProcessHeap(), 0, 2 * b.n + 128))) es->dwError = ERROR_OUTOFMEMORY;
    if (out) {
        n = rtf_tab(out, rtf_fix(b.p, b.n, out), doc_tab(ts));
        while (sent < n) {
            LONG chunk = n - sent > 4096 ? 4096 : (LONG)(n - sent), done = 0;
            DWORD e = es->pfnCallback(es->dwCookie, (BYTE *)out + sent, chunk, &done);
            if (done > 0) sent += done;
            if (e || done <= 0) { es->dwError = e ? e : ERROR_WRITE_FAULT; break; }
        }
        HeapFree(GetProcessHeap(), 0, out);
    }
    if (b.p) HeapFree(GetProcessHeap(), 0, b.p);
    if (es->dwError) trace("richedit: saved RTF: stream out failed (%lu)\n", es->dwError);
    if (res) *res = (LRESULT)sent;
    return hr;
}

static HRESULT stream_in_tab(void *ts, WPARAM w, EDITSTREAM *es, LRESULT *res)
{
    struct rtf_head h;
    EDITSTREAM mine = {(DWORD_PTR)&h, 0, rtf_head_read};
    struct rx_own_doc *o;
    HRESULT hr;
    LONG tab;
    h.cb = es->pfnCallback; h.cookie = es->dwCookie; h.n = 0; h.s[0] = 0;
    hr = SORIG(ts, EM_STREAMIN, w, (LPARAM)&mine, res);
    es->dwError = mine.dwError;
    if (SUCCEEDED(hr) && !es->dwError && (tab = rtf_deftab(h.s)) > 0) {
        AcquireSRWLockExclusive(&own_lock);
        if ((o = own_find(ts))) { o->tab = tab / 20.0f; o->tab_set = TRUE; }
        ReleaseSRWLockExclusive(&own_lock);
    }
    return hr;
}

/* ---- zoom: Wine truncates the zoomed font height (y * dpi * num / 1440 / den), Microsoft rounds it: 9.5 pt at zoom 2
 * on a 192 dpi screen is 50 px for 51, and the text is 2.5% narrower than the font Revit writes into a PDF. Wine gets a
 * ratio whose truncation is the rounded height of the document's text; EM_GETZOOM answers what was asked. ---- */
static LONG first_size(void *ts)   /* twips, 0 if unknown */
{
    ITextDocument *d = NULL;
    ITextRange *r = NULL;
    ITextFont *f = NULL;
    float pt = 0;
    if (SUCCEEDED(IUnknown_QueryInterface((IUnknown *)ts, &rx_IID_ITextDocument, (void **)&d)) && d &&
        SUCCEEDED(ITextDocument_Range(d, 0, 1, &r)) && r && SUCCEEDED(ITextRange_GetFont(r, &f)) && f)
        ITextFont_GetSize(f, &pt);
    if (f) ITextFont_Release(f);
    if (r) ITextRange_Release(r);
    if (d) ITextDocument_Release(d);
    return pt > 0 && pt < 2000 ? (LONG)(pt * 20 + 0.5f) : 0;
}

static BOOL zoom_ratio(LONG y, int num, int den, int *out_n, int *out_d)
{
    HDC dc;
    long long dpi, d = den, nu = num, n, px;
    if (y <= 0 || num <= 0 || den <= 0) return FALSE;
    dc = GetDC(NULL);
    dpi = GetDeviceCaps(dc, LOGPIXELSY);
    ReleaseDC(NULL, dc);
    if (d < 192) { long long k = (192 + d - 1) / d; d *= k; nu *= k; }
    px = (y * dpi * nu + 720 * d) / (1440 * d);
    if (y * dpi * nu / 1440 / d == px) return FALSE;
    n = (px * 1440 * d + y * dpi - 1) / (y * dpi);
    if (y * dpi * n / 1440 / d != px || n > 4096 || n * 64 <= d || n / d >= 64) return FALSE;
    *out_n = (int)n; *out_d = (int)d;
    return TRUE;
}

static HRESULT set_zoom(void *ts, WPARAM w, LPARAM l, LRESULT *res)
{
    struct rx_own_doc *o, old = {0};
    int num = (int)w, den = (int)l, wn = 0, wd = 0;
    BOOL given = zoom_ratio(first_size(ts), num, den, &wn, &wd);
    LRESULT r = 0;
    HRESULT hr;
    AcquireSRWLockExclusive(&own_lock);   /* before Wine: it calls the host while it lays out again */
    if ((o = own_find(ts))) { old = *o; o->zn = num; o->zd = den; o->wn = given ? wn : 0; o->wd = given ? wd : 0; }
    ReleaseSRWLockExclusive(&own_lock);
    if (!o) given = FALSE;
    hr = SORIG(ts, EM_SETZOOM, given ? (WPARAM)wn : w, given ? (LPARAM)wd : l, &r);
    if (FAILED(hr) || !r) {
        AcquireSRWLockExclusive(&own_lock);
        if ((o = own_find(ts))) { o->zn = old.zn; o->zd = old.zd; o->wn = old.wn; o->wd = old.wd; }
        ReleaseSRWLockExclusive(&own_lock);
    }
    if (res) *res = r;
    return hr;
}

static HRESULT get_zoom(void *ts, WPARAM w, LPARAM l, LRESULT *res)
{
    HRESULT hr = SORIG(ts, EM_GETZOOM, w, l, res);
    struct rx_own_doc *o;
    if (FAILED(hr) || !w || !l) return hr;
    AcquireSRWLockShared(&own_lock);
    if ((o = own_find(ts)) && o->wn && *(int *)w == o->wn && *(int *)l == o->wd) { *(int *)w = o->zn; *(int *)l = o->zd; }
    ReleaseSRWLockShared(&own_lock);
    return hr;
}

/* a bullet character in wNumbering (list_kind): a copy of the caller's PARAFORMAT or PARAFORMAT2 with PFN_BULLET */
static HRESULT set_para(void *ts, WPARAM w, LPARAM l, LRESULT *res)
{
    const PARAFORMAT *pf = (const PARAFORMAT *)l;
    PARAFORMAT2 copy;
    if (!pf || (pf->cbSize != sizeof(PARAFORMAT) && pf->cbSize != sizeof(PARAFORMAT2)) || !(pf->dwMask & PFM_NUMBERING) ||
        list_kind(pf->wNumbering) == pf->wNumbering)
        return SORIG(ts, EM_SETPARAFORMAT, w, l, res);
    memcpy(&copy, pf, pf->cbSize);
    copy.wNumbering = PFN_BULLET;
    return SORIG(ts, EM_SETPARAFORMAT, w, (LPARAM)&copy, res);
}

static DWORD rx_hit = TLS_OUT_OF_INDEXES;   /* set while such a message runs (the wrap group) */

/* a message that asks which character is at a point: the wrap correction must not answer it */
static BOOL asks_point(UINT msg, WPARAM w)
{
    return (msg >= WM_MOUSEFIRST && msg <= WM_MOUSELAST && msg != WM_MOUSEWHEEL && msg != WM_MOUSEHWHEEL) ||
           msg == EM_CHARFROMPOS || (msg == WM_KEYDOWN && (w == VK_UP || w == VK_DOWN || w == VK_PRIOR || w == VK_NEXT));
}

static HRESULT send_on(void *ts, UINT msg, WPARAM w, LPARAM l, LRESULT *res)
{
    if (G_send.on && rx_hit != TLS_OUT_OF_INDEXES && asks_point(msg, w) && !TlsGetValue(rx_hit) && rx_owned(ts)) {
        HRESULT hr;
        TlsSetValue(rx_hit, (void *)1);
        hr = SORIG(ts, msg, w, l, res);
        TlsSetValue(rx_hit, NULL);
        return hr;
    }
    if (!G_send.on || (msg != EM_STREAMOUT && msg != EM_STREAMIN && msg != EM_SETCHARFORMAT && msg != WM_SETTEXT &&
                       msg != EM_SETZOOM && msg != EM_GETZOOM && msg != EM_SETPARAFORMAT) || !rx_owned(ts))
        return SORIG(ts, msg, w, l, res);
    if (msg == EM_SETZOOM) return set_zoom(ts, w, l, res);
    if (msg == EM_SETPARAFORMAT) return set_para(ts, w, l, res);
    if (msg == EM_GETZOOM) return get_zoom(ts, w, l, res);
    if (msg == EM_STREAMOUT) {
        if (rx_rtf_ok && l && ((w & 0x1f) == SF_RTF || (w & 0x1f) == SF_RTFNOOBJS) && ((EDITSTREAM *)l)->pfnCallback) {
            if (!(w & SFF_SELECTION)) return stream_out_fixed(ts, w, (EDITSTREAM *)l, res);
            if (!InterlockedExchange(&rx_selection_logged, 1)) trace("richedit: saved RTF: a selection is streamed as Wine writes it\n");
        }
    } else if (msg == EM_SETCHARFORMAT) {   /* 189 twips would be saved as \fs18; Microsoft saves \fs19 */
        const CHARFORMATW *cf = (const CHARFORMATW *)l;
        CHARFORMAT2W copy;
        if (rx_rtf_ok && cf && cf->cbSize <= sizeof(copy) && cf->cbSize >= sizeof(CHARFORMATA) && (cf->dwMask & CFM_SIZE) &&
            cf->yHeight > 0 && cf->yHeight % 10) {
            memcpy(&copy, cf, cf->cbSize);
            copy.yHeight = (cf->yHeight + 5) / 10 * 10;
            return SORIG(ts, msg, w, (LPARAM)&copy, res);
        }
    } else {   /* a new text: its list levels are gone */
        AcquireSRWLockExclusive(&own_lock);
        rx_levels_drop(ts);
        ReleaseSRWLockExclusive(&own_lock);
        if (rx_rtf_ok && msg == EM_STREAMIN && l && ((w & 0x1f) == SF_RTF || (w & 0x1f) == SF_RTFNOOBJS) && !(w & SFF_SELECTION) &&
            ((EDITSTREAM *)l)->pfnCallback)
            return stream_in_tab(ts, w, (EDITSTREAM *)l, res);
    }
    return SORIG(ts, msg, w, l, res);
}

/* ---- a paragraph lost from the rewrap list: Wine keeps the paragraphs waiting for a rewrap in a tree keyed by their
 * offset. A paragraph break at the end of a list item (Enter after End, the redo of it, the undo of a joined item, a
 * paste) marks the next items of the list first; the new paragraph then has the offset of the next item, and Wine's
 * insert into the tree fails without a word. The new paragraph is never laid out, and the caret code stops on the
 * assertion "~para->nFlags & MEPF_REWRAP" in caret.c on the caret update at the end of the edit (the document has the
 * focus): Revit dies. Without the focus the new paragraph only stays without a line.
 * For our documents a message that can put a paragraph break in runs with Wine's focus flag cleared (no caret update),
 * then the whole document is laid out again (Freeze and Unfreeze: every paragraph goes back into the tree under its now
 * unique offset; the text, the selection and the undo history stay), the flag is set again and the caret placed (the
 * same empty selection again). Without the focus, such a message is followed by the same rewrap when the document has
 * fewer lines than paragraphs.
 * The flag is found from Wine's layout: the editor (text services + 40) points back to its IRichEditOle (text services
 * + 8), and bHaveFocus is 32 bytes after that pointer; used only after WM_SETFOCUS and WM_KILLFOCUS were seen to set it. */
static int foc_off = -1;           /* bHaveFocus from the editor's start; -1: not found */
static LONG foc_state;             /* 0 not checked yet, 1 seen to follow the focus, -1 did not */
static LONG rx_rewrap_logged;

static BYTE *editor_of(void *ts)
{
    void *e, *back;
    if (foc_off < 0 || !rd((BYTE *)ts + 40, &e) || !rx_readable(e, foc_off + 8) || !rd((BYTE *)e + foc_off - 32, &back) ||
        back != (BYTE *)ts + 8)
        return NULL;
    return e;
}

static void find_focus(void *ts)   /* on the first document, from the self-check */
{
    void *e;
    int off;
    if (!rd((BYTE *)ts + 40, &e) || !rx_readable(e, 0x800)) return;
    for (off = 0x40; off + 40 <= 0x800; off += 8)
        if (*(void **)((BYTE *)e + off) == (BYTE *)ts + 8) {
            DWORD mode = *(DWORD *)((BYTE *)e + off + 16), focus = *(DWORD *)((BYTE *)e + off + 32),
                  freeze = *(DWORD *)((BYTE *)e + off + 36);
            MEMORY_BASIC_INFORMATION mi;
            if ((mode & (TM_RICHTEXT | TM_PLAINTEXT)) && focus == 0 && freeze == 0 &&
                VirtualQuery((BYTE *)e + off + 32, &mi, sizeof(mi)) && (mi.Protect & (PAGE_READWRITE | PAGE_EXECUTE_READWRITE)))
                foc_off = off + 32;
            break;
        }
    trace("richedit: rewrap: Wine's focus flag %s\n", foc_off < 0 ? "not found" : "found");
}

static BOOL rewrap_all(void *ts)
{
    ITextDocument *d = NULL;
    LONG n = -1;
    int a = 0, b = 0;
    LRESULT r = 0;
    BOOL ok = FALSE;
    if (SUCCEEDED(IUnknown_QueryInterface((IUnknown *)ts, &rx_IID_ITextDocument, (void **)&d)) && d) {
        if (SUCCEEDED(ITextDocument_Freeze(d, &n)) && n == 1) ok = ITextDocument_Unfreeze(d, &n) == S_OK && n == 0;
        else if (n > 1) ITextDocument_Unfreeze(d, &n);   /* frozen by its host: Unfreeze does not lay out */
        ITextDocument_Release(d);
    }
    /* the same zoom again: Wine lays everything out even when frozen */
    if (!ok && SUCCEEDED(SORIG(ts, EM_GETZOOM, (WPARAM)&a, (LPARAM)&b, &r))) {
        if (a > 0 && b > 0) ok = SUCCEEDED(SORIG(ts, EM_SETZOOM, a, b, &r)) && r;
        else if (!a && !b) {   /* no zoom: 1/1 lays out the same, then back to none */
            ok = SUCCEEDED(SORIG(ts, EM_SETZOOM, 1, 1, &r)) && r;
            SORIG(ts, EM_SETZOOM, 0, 0, &r);
        }
    }
    if (!InterlockedExchange(&rx_rewrap_logged, 1)) trace("richedit: rewrap: a document laid out again after a paragraph break (%d)\n", ok);
    return ok;
}

static BOOL may_break(UINT msg, WPARAM w)   /* a message that can put a paragraph break in */
{
    switch (msg) {
    case WM_KEYDOWN: return w == VK_RETURN || ((w == 'V' || w == 'Y' || w == 'Z') && GetKeyState(VK_CONTROL) < 0) ||
                            (w == VK_INSERT && GetKeyState(VK_SHIFT) < 0);
    case WM_CHAR: case WM_UNICHAR: return w == '\r' || w == '\n' || w == 0x16 || w == 0x19 || w == 0x1a;
    case EM_UNDO: case WM_UNDO: case EM_REDO: case EM_REPLACESEL: case WM_PASTE: case EM_PASTESPECIAL: case EM_SETTEXTEX: return TRUE;
    case EM_STREAMIN: return (w & SFF_SELECTION) != 0;
    }
    return FALSE;
}

static LONG rx_focus_seq;   /* focus messages through TxSendMessage: one sent from inside another hides the result */
static void focus_seen(void *ts, UINT msg)   /* WM_SETFOCUS and WM_KILLFOCUS must set the flag as Wine 11.0 does */
{
    BYTE *e = editor_of(ts);
    DWORD want = msg == WM_SETFOCUS;
    if (!e || foc_state < 0) return;
    if (*(DWORD *)(e + foc_off) != want) { InterlockedExchange(&foc_state, -1); trace("richedit: rewrap: Wine's focus flag is not where it was looked for: off\n"); }
    else if (msg == WM_SETFOCUS) InterlockedCompareExchange(&foc_state, 1, 0);
}

/* a flight: an edit of one of our documents that may break a paragraph, running on this thread. One per document, owned
 * by the outermost edit (a message, SetText, Undo): what runs inside it, a callback's message too, joins it. Wine's
 * focus flag stays down all along (no caret before the rows are there), the focus the document is to have after it is
 * kept (want: 1 or 0; -1 the flag is not known, focus messages pass as they are), and the document is laid out again
 * once, at the end. laying: that layout runs (a position asked meanwhile gets Wine's answer, no layout again);
 * setfocus: a WM_SETFOCUS waits for the end (Wine would make the caret at once, and the rows may not be there yet);
 * dirty: an edit joined it (from a callback of the layout too): one more layout. The flag is used once it was found
 * (find_focus), before a focus message was seen to follow it, and not after one was seen not to */
struct flight { void *ts; int want; BOOL laying, setfocus, dirty; struct flight *up; };
static DWORD rx_flight = TLS_OUT_OF_INDEXES, rx_stdepth = TLS_OUT_OF_INDEXES;   /* SetText calls running on this thread */
static struct flight *flight_of(void *ts)
{
    struct flight *f = rx_flight == TLS_OUT_OF_INDEXES ? NULL : TlsGetValue(rx_flight);
    for (; f; f = f->up) if (f->ts == ts) return f;
    return NULL;
}

static BOOL flight_enter(void *ts, struct flight *me)   /* FALSE: the document has one already (or no TLS), join it */
{
    BYTE *e;
    if (rx_flight == TLS_OUT_OF_INDEXES || flight_of(ts)) return FALSE;
    me->ts = ts; me->want = -1; me->laying = me->setfocus = me->dirty = FALSE; me->up = TlsGetValue(rx_flight);
    if (foc_state >= 0 && (e = editor_of(ts))) { me->want = *(DWORD *)(e + foc_off) != 0; *(DWORD *)(e + foc_off) = 0; }
    IUnknown_AddRef((IUnknown *)ts);   /* a callback that closes the document does not free it under us */
    TlsSetValue(rx_flight, me);
    return TRUE;
}

static void flight_exit(struct flight *me)
{
    void *ts = me->ts;
    BYTE *e;
    BOOL up, ok;
    LRESULT r;
    LONG seq;
    CHARRANGE c;
    int n = 0;
    do {   /* an edit from a callback of the layout itself joins the flight (flag still down): lay out again, 4 times at most */
        me->dirty = FALSE;
        me->laying = TRUE;
        ok = rewrap_all(ts);
        me->laying = FALSE;
    } while (ok && me->dirty && ++n < 4);
    if (me->dirty) ok = FALSE;
    TlsSetValue(rx_flight, me->up);   /* from here an edit has its own flight */
    up = me->want == 1 && !me->setfocus;   /* after the layout: a focus lost in its callbacks stays lost */
    if (up && !ok) trace("richedit: rewrap: the document could not be laid out again, left without focus\n");
    else if (up && (e = editor_of(ts))) {   /* the rows are there: the flag up, the caret placed (a selection keeps its direction) */
        *(DWORD *)(e + foc_off) = 1;
        if (SUCCEEDED(SORIG(ts, EM_EXGETSEL, 0, (LPARAM)&c, NULL)) && c.cpMin == c.cpMax) SORIG(ts, EM_EXSETSEL, 0, (LPARAM)&c, NULL);
    }
    if (me->setfocus && ok) {
        seq = InterlockedIncrement(&rx_focus_seq);
        send_on(ts, WM_SETFOCUS, 0, 0, &r);
        if (rx_focus_seq == seq) focus_seen(ts, WM_SETFOCUS);
    } else if (me->setfocus) trace("richedit: rewrap: the document could not be laid out again, its focus not given\n");
    IUnknown_Release((IUnknown *)ts);
}

static BOOL undoes(UINT msg, WPARAM w)
{
    return msg == EM_UNDO || msg == WM_UNDO || (msg == WM_KEYDOWN && w == 'Z' && GetKeyState(VK_CONTROL) < 0) ||
           ((msg == WM_CHAR || msg == WM_UNICHAR) && w == 0x1a);
}

static HRESULT send_in(void *ts, UINT msg, WPARAM w, LPARAM l, LRESULT *res);
static HRESULT WINAPI h_send(void *ts, UINT msg, WPARAM w, LPARAM l, LRESULT *res)
{
    struct quiet *q = rx_quiet == TLS_OUT_OF_INDEXES ? NULL : TlsGetValue(rx_quiet);
    HRESULT hr;
    if (!q) return send_in(ts, msg, w, l, res);
    for (; q->up && q->ts != ts; q = q->up) continue;
    if (q->ts != ts || !q->self) {   /* not the read's own: an edit while the host does not hear (hosts may be shared) */
        struct quiet *u;
        for (u = TlsGetValue(rx_quiet); u; u = u->up) u->dirty = TRUE;
    }
    if (q->ts == ts) q->self = FALSE;
    if (q->ts != ts) return send_in(ts, msg, w, l, res);
    q->depth++;
    hr = send_in(ts, msg, w, l, res);
    q->depth--;
    return hr;
}

static HRESULT send_in(void *ts, UINT msg, WPARAM w, LPARAM l, LRESULT *res)
{
    struct flight me, *f;
    HRESULT hr;
    BYTE *e;
    if (!G_send.on || rx_flight == TLS_OUT_OF_INDEXES ||
        (msg != WM_SETFOCUS && msg != WM_KILLFOCUS && msg != EM_POSFROMCHAR && !may_break(msg, w)) || !rx_owned(ts))
        return send_on(ts, msg, w, l, res);
    f = flight_of(ts);
    if (msg == EM_POSFROMCHAR) {   /* asked from a notification inside a break: the new paragraph needs its lines */
        if (f && !f->laying) { f->laying = TRUE; rewrap_all(ts); f->laying = FALSE; }
        return send_on(ts, msg, w, l, res);
    }
    if (msg == WM_SETFOCUS || msg == WM_KILLFOCUS) {
        LONG seq = InterlockedIncrement(&rx_focus_seq);
        if (!f || f->want < 0) { hr = send_on(ts, msg, w, l, res); if (rx_focus_seq == seq) focus_seen(ts, msg); return hr; }
        if (msg == WM_SETFOCUS) { f->want = 1; f->setfocus = TRUE; if (res) *res = 0; return S_OK; }   /* at the end */
        f->want = 0; f->setfocus = FALSE;
        hr = send_on(ts, msg, w, l, res);   /* Wine hides its caret, makes none */
        if ((e = editor_of(ts))) *(DWORD *)(e + foc_off) = 0;
        return hr;
    }
    if (undoes(msg, w)) SORIG(ts, EM_STOPGROUPTYPING, 0, 0, NULL);   /* an edit left open (Wine's TOM): Wine would assert */
    if (!flight_enter(ts, &me)) { if (f) f->dirty = TRUE; return send_on(ts, msg, w, l, res); }   /* its owner lays out */
    hr = send_on(ts, msg, w, l, res);
    flight_exit(&me);
    return hr;
}

/* ---- ITextRange::SetText: Wine 11.0 leaves the undo step open (the next Undo asserts in undo.c), inserts with only
 * the caret moved (Wine's insert first deletes from the selection's anchor: the text before the range is lost) and ends
 * the range at len - start. Microsoft replaces [start,end), ends the range at start + len, makes it a step of its own
 * and only shifts the selection. For our documents the text goes in as a replacement of a selection (EM_REPLACESEL:
 * Wine closes the step and lays the text out), all inside a flight: Wine's focus flag down, no caret before the rows.
 * The selection the host had comes back moved as Microsoft moves it (moved, below). Its active end is not kept (see
 * sel_end). Text whose line breaks Wine folds (\r\n is one position) answers S_FALSE, as Microsoft's. Other live
 * ranges are not moved (Wine's own update after a deletion would move a range after it to its start). ---- */
typedef HRESULT (WINAPI *settext_fn)(ITextRange *, BSTR);
typedef HRESULT (WINAPI *undo_fn)(ITextDocument *, LONG, LONG *);
static struct rx_group G_settext = {"SetText"}, G_undo = {"Undo"};
static LONG rx_settext_logged;

static LONG story_of(ITextRange *r) { LONG n = 0; return SUCCEEDED(ITextRange_GetStoryLength(r, &n)) ? n : -1; }

/* an end p of the selection after [s, s+del) became ins positions (measured on Microsoft's riched20, cases A-O):
 * before or at s it stays; inside, it goes to s, the start of a selection still not empty after the deletion to the
 * end of the new text; at the end or after, it follows the text, but a caret at the end goes to s */
static LONG moved(LONG p, LONG s, LONG del, LONG ins, BOOL caret, BOOL lower, BOOL still)
{
    if (p <= s) return p;
    if (p < s + del) return s + (lower && still ? ins : 0);
    return caret && p == s + del ? s : p - del + ins;
}

static HRESULT WINAPI h_settext(ITextRange *r, BSTR str)
{
    void *ts;
    struct flight me, *f;
    ITextDocument *d = NULL;
    BOOL frame, empty, frozen = FALSE;
    LONG s, e, l0, l1, del, ins, qa, qb, n;
    LRESULT mask;
    CHARRANGE old, at, got, now;
    CHARFORMAT2W typing;
    HRESULT hr = S_OK;
    INT_PTR depth;
    int i;
    if (!G_settext.on || !(ts = rx_ts_of(r)) || !rx_owned(ts) || !range_se(r, &s, &e) || (l0 = story_of(r)) < 1)
        return ORIG(G_settext, 0, settext_fn)(r, str);
    if (s == e && (!str || !*str)) return S_OK;
    frame = flight_enter(ts, &me);
    f = frame ? &me : flight_of(ts);   /* NULL: no TLS, no flight */
    depth = rx_stdepth == TLS_OUT_OF_INDEXES ? 0 : (INT_PTR)TlsGetValue(rx_stdepth);
    if (depth >= 4) {   /* a host that puts text in from the callbacks of SetText (view change, caret): refused */
        if (frame) flight_exit(&me);
        trace("richedit: SetText: called again from inside itself, refused\n");
        return E_FAIL;
    }
    if (rx_stdepth != TLS_OUT_OF_INDEXES) TlsSetValue(rx_stdepth, (void *)(depth + 1));
    if (f && !frame) f->dirty = TRUE;
    /* frozen: no TxViewChange, so no host's edit or selection inside the counts below (Unfreeze lays out) */
    if (SUCCEEDED(IUnknown_QueryInterface((IUnknown *)ts, &rx_IID_ITextDocument, (void **)&d)) && d)
        frozen = SUCCEEDED(ITextDocument_Freeze(d, &n));
    SORIG(ts, EM_STOPGROUPTYPING, 0, 0, NULL);
    mask = ts_send(ts, EM_SETEVENTMASK, 0, 0);
    ts_send(ts, EM_EXGETSEL, 0, (LPARAM)&old);
    if ((empty = old.cpMin == old.cpMax)) {
        memset(&typing, 0, sizeof(typing));
        typing.cbSize = sizeof(typing);
        ts_send(ts, EM_GETCHARFORMAT, SCF_SELECTION, (LPARAM)&typing);
    }
    if (s > l0 - 1) s = l0 - 1;   /* past the story's end mark (a range collapsed at its end): before it, as Wine's caret */
    if (e > l0 - 1) e = l0 - 1;   /* the end mark is not deleted */
    if (e < s) e = s;
    now = old;
    for (i = 0; i < 2; i++) {   /* the host moved the selection meanwhile (from a callback Freeze does not stop): once more */
        at.cpMin = s; at.cpMax = e; got.cpMin = got.cpMax = -1;
        ts_send(ts, EM_EXSETSEL, 0, (LPARAM)&at);
        ts_send(ts, EM_EXGETSEL, 0, (LPARAM)&got);
        if (got.cpMin == s && got.cpMax == e) break;
    }
    if (i == 2) { hr = E_FAIL; trace("richedit: SetText: the range could not be selected, nothing changed\n"); }
    else {   /* one replacement, one step: Wine deletes the selection, inserts, closes the step and lays out */
        ts_send(ts, EM_REPLACESEL, TRUE, (LPARAM)(str ? str : L""));
        l1 = story_of(r);
        /* Wine leaves the caret after the new text (no callback moves it: frozen, focus flag down); what was deleted
         * follows from the story's length (a break Wine keeps, before a table, is not deleted) */
        got.cpMin = got.cpMax = -1;
        ts_send(ts, EM_EXGETSEL, 0, (LPARAM)&got);
        ins = got.cpMin == got.cpMax && got.cpMin >= s ? got.cpMin - s : l1 - l0 + (e - s);
        if (ins < 0) ins = 0;
        del = l0 - l1 + ins;
        if (del < 0) del = 0;
        if (del != e - s) hr = S_FALSE;
        ITextRange_SetRange(r, s, s + ins);
        qa = old.cpMin <= s ? old.cpMin : old.cpMin >= s + del ? old.cpMin - del : s;
        qb = old.cpMax <= s ? old.cpMax : old.cpMax >= s + del ? old.cpMax - del : s;
        now.cpMin = moved(old.cpMin, s, del, ins, empty, TRUE, qa < qb);
        now.cpMax = moved(old.cpMax, s, del, ins, empty, FALSE, qa < qb);
        if (str && ins != lstrlenW(str)) hr = S_FALSE;
        if (!InterlockedExchange(&rx_settext_logged, 1)) trace("richedit: SetText: put in as a replacement, one undo step\n");
    }
    ts_send(ts, EM_EXSETSEL, 0, (LPARAM)&now);
    if (empty && SUCCEEDED(SORIG(ts, EM_EXGETSEL, 0, (LPARAM)&got, NULL)) && got.cpMin == now.cpMin && got.cpMax == now.cpMax &&
        now.cpMin == now.cpMax)
        ts_send(ts, EM_SETCHARFORMAT, SCF_SELECTION, (LPARAM)&typing);   /* the caret it had, not one a host made since */
    if (mask != -1) ts_send(ts, EM_SETEVENTMASK, 0, mask);
    if (frozen) ITextDocument_Unfreeze(d, &n);
    if (d) ITextDocument_Release(d);
    if (frame) flight_exit(&me);
    if (rx_stdepth != TLS_OUT_OF_INDEXES) TlsSetValue(rx_stdepth, (void *)depth);
    return hr;
}

/* ITextDocument::Undo and Redo bypass TxSendMessage, so the flight of the lists above: for our documents, n times
 * EM_UNDO or EM_REDO, as Wine's own loop (the first that fails ends it) */
static HRESULT undo_redo(ITextDocument *d, LONG n, LONG *count, BOOL redo)
{
    void *ts;
    struct flight me;
    BOOL frame;
    LONG done = 0;
    if (!G_undo.on || n <= 0 || !(ts = rx_ts_of_doc(d)) || !rx_owned(ts))
        return ORIG(G_undo, redo, undo_fn)(d, n, count);
    if (count) *count = 0;
    if (!(frame = flight_enter(ts, &me)) && flight_of(ts)) flight_of(ts)->dirty = TRUE;
    if (!redo) SORIG(ts, EM_STOPGROUPTYPING, 0, 0, NULL);
    while (done < n && ts_send(ts, redo ? EM_REDO : EM_UNDO, 0, 0) > 0) done++;
    if (frame) flight_exit(&me);
    if (count) *count = done;
    return done == n ? S_OK : S_FALSE;
}
static HRESULT WINAPI h_undo(ITextDocument *d, LONG n, LONG *count) { return undo_redo(d, n, count, FALSE); }
static HRESULT WINAPI h_redo(ITextDocument *d, LONG n, LONG *count) { return undo_redo(d, n, count, TRUE); }

/* the rewrite fits what Wine's writer does now: checked on a hidden RichEdit window (the same editor, not one of our
 * documents). A Wine that writes right would have its output broken by us. */
struct rtf_src { const char *p; };
static DWORD CALLBACK rtf_read(DWORD_PTR k, BYTE *d, LONG n, LONG *done)
{
    struct rtf_src *s = (struct rtf_src *)k;
    LONG l = (LONG)strlen(s->p);
    if (l > n) l = n;
    memcpy(d, s->p, l);
    s->p += l;
    *done = l;
    return 0;
}

static BOOL rtf_probe(HWND h, const char *header, const char *paragraph, LONG height, const char *must, const char *must_not)
{
    char in[256];
    struct rtf_src src = {in};
    EDITSTREAM es = {(DWORD_PTR)&src, 0, rtf_read};
    struct rtf_buf b = {0};
    BOOL ok;
    wsprintfA(in, "{\\rtf1\\ansi\\deff0%s{\\fonttbl{\\f0 Arial;}}\\pard%s x\\par}", header, paragraph);
    SendMessageW(h, EM_STREAMIN, SF_RTF, (LPARAM)&es);
    if (height) {
        CHARFORMAT2W cf;
        memset(&cf, 0, sizeof(cf));
        cf.cbSize = sizeof(cf); cf.dwMask = CFM_SIZE; cf.yHeight = height;
        SendMessageW(h, EM_SETCHARFORMAT, SCF_ALL, (LPARAM)&cf);
    }
    es.dwCookie = (DWORD_PTR)&b; es.dwError = 0; es.pfnCallback = rtf_collect;
    SendMessageW(h, EM_STREAMOUT, SF_RTF, (LPARAM)&es);
    ok = b.p && !es.dwError && !b.err && strstr(b.p, must) && (!must_not || !strstr(b.p, must_not));
    if (b.p) HeapFree(GetProcessHeap(), 0, b.p);
    return ok;
}

static void add_send(void)
{
    HWND h = CreateWindowExW(0, L"RichEdit20W", L"", ES_MULTILINE, 0, 0, 100, 100, HWND_MESSAGE, NULL, NULL, NULL);
    BOOL ok;
    rx_one(&G_send, &((void **)vt_ts)[3], (void *)h_send);   /* the flight, the hit test and the zoom need no probe */
    if (!h) { trace("richedit: saved RTF: no probe window, not installed\n"); return; }
    ok = rx_test != 3 && rtf_probe(h, "", "\\li720\\fi-360", 0, "\\li360\\fi360", NULL) && rtf_probe(h, "", "\\li720", 0, "\\fi720", "\\li") &&
         rtf_probe(h, "", "\\fi360", 0, "\\li-360\\fi360", NULL) && rtf_probe(h, "", "", 0, "\\sl-240\\slmult1", NULL) &&
         rtf_probe(h, "", "", 189, "\\fs18", NULL) && rtf_probe(h, "\\deftab360", "", 0, "\\pard", "\\deftab");
    DestroyWindow(h);
    if (!ok) { trace("richedit: saved RTF: Wine writes RTF differently here, not installed\n"); return; }
    rx_rtf_ok = TRUE;
    trace("richedit: saved RTF on\n");
}

static struct rx_group G_draw = {"draw"}, G_clip = {"text clip"};   /* text clip, below */
static HRESULT WINAPI h_txdraw(void *, DWORD, LONG, void *, DVTARGETDEVICE *, HDC, HDC, LPCRECTL, LPCRECTL, LPRECT,
                               BOOL (CALLBACK *)(DWORD_PTR), DWORD, LONG);

/* ---- natural size: Microsoft's msftedit takes the width TxGetNaturalSize is given as unzoomed and lays the text out
 * at that width times the zoom; Wine lays it out at the width as given, so a zoomed note wraps into more lines and Revit
 * makes it taller. Only Revit's measure (mode 0, TXTNS_FITTOCONTENT2) of our documents under a zoom. ---- */
typedef HRESULT (WINAPI *natsize_fn)(void *, DWORD, HDC, HDC, DVTARGETDEVICE *, DWORD, const SIZEL *, LONG *, LONG *);
static struct rx_group G_nat = {"natural size"};
static LONG rx_nat_logged;
static HRESULT WINAPI h_natsize(void *ts, DWORD aspect, HDC draw, HDC target, DVTARGETDEVICE *td, DWORD mode,
                                const SIZEL *extent, LONG *width, LONG *height)
{
    struct rx_own_doc *o;
    BOOL ours = FALSE;
    int zn = 0, zd = 0, wn = 0, wd = 0, a = 0, b = 0;
    LRESULT r = 0;
    LONG in, w;
    HRESULT hr;
    if (!G_nat.on || mode != 0 || !width || (in = *width) <= 0)
        return ORIG(G_nat, 0, natsize_fn)(ts, aspect, draw, target, td, mode, extent, width, height);
    AcquireSRWLockShared(&own_lock);
    if ((o = own_find(ts))) { ours = TRUE; zn = o->zn; zd = o->zd; wn = o->wn; wd = o->wd; }
    ReleaseSRWLockShared(&own_lock);
    /* the zoom Wine has now: the one asked (or given for it), else one set since without EM_SETZOOM (Ctrl+wheel) */
    if (!ours || FAILED(SORIG(ts, EM_GETZOOM, (WPARAM)&a, (LPARAM)&b, &r)) || a <= 0 || b <= 0)
        return ORIG(G_nat, 0, natsize_fn)(ts, aspect, draw, target, td, mode, extent, width, height);
    if ((a == wn && b == wd) || (a == zn && b == zd)) { a = zn; b = zd; }
    if (a <= 0 || b <= 0 || a == b || (w = MulDiv(in, a, b)) <= 0)
        return ORIG(G_nat, 0, natsize_fn)(ts, aspect, draw, target, td, mode, extent, width, height);
    if (!InterlockedExchange(&rx_nat_logged, 1)) trace("richedit: natural size: width %ld laid out at zoom %d/%d (%ld)\n", in, a, b, w);
    *width = w;
    hr = ORIG(G_nat, 0, natsize_fn)(ts, aspect, draw, target, td, mode, extent, width, height);
    if (FAILED(hr)) *width = in;   /* a retry is not scaled twice */
    return hr;
}

static struct rx_group G_release = {"Release"};
static ULONG WINAPI h_release(IUnknown *u)
{
    ULONG n = ORIG(G_release, 0, ULONG (WINAPI *)(IUnknown *))(u);
    static LONG logged;
    if (!n && rx_disown((BYTE *)u + sizeof(void *)) && !InterlockedExchange(&logged, 1))   /* the text services follow it */
        trace("richedit: Release: a document of ours is gone, its address is no longer ours\n");
    return n;
}

static void rx_install_groups(void *first_unk, void *first_ts)
{
    ITextRangeVtbl *rv = vt_range;
    ITextSelectionVtbl *sv = vt_sel;
    ITextDocumentVtbl *dv = vt_doc;
    rx_one(&G_expand, &rv->Expand, (void *)h_expand);
    rx_one(&G_move, &rv->Move, (void *)h_move);
    rx_one(&G_movestart, &rv->MoveStart, (void *)h_movestart);
    rx_one(&G_moveend, &rv->MoveEnd, (void *)h_moveend);
    rx_one(&G_getindex, &rv->GetIndex, (void *)h_getindex);
    rx_one(&G_setindex, &rv->SetIndex, (void *)h_setindex);
    rx_one(&G_findtext, &rv->FindText, (void *)h_findtext);
    rx_one(&G_getpoint, &rv->GetPoint, (void *)h_getpoint);
    rx_one(&G_sel_getpoint, &sv->GetPoint, (void *)h_sel_getpoint);
    rx_one(&G_new, &dv->New, (void *)h_new);
    add_para();
    rx_add(&G_tab, &dv->GetDefaultTabStop, (void *)h_gettab);
    rx_add(&G_tab, &dv->SetDefaultTabStop, (void *)h_settab);
    rx_group_install(&G_tab);
    add_font();
    add_send();
    if (G_send.on) find_focus(first_ts);
    if (G_send.on && foc_off >= 0) {   /* their edits rely on the flight: Wine's focus flag kept down until the rows are there */
        rx_one(&G_settext, &rv->SetText, (void *)h_settext);
        rx_add(&G_undo, &dv->Undo, (void *)h_undo);
        rx_add(&G_undo, &dv->Redo, (void *)h_redo);
        rx_group_install(&G_undo);
    } else trace("richedit: groups SetText and Undo: no flight here (TxSendMessage or Wine's focus flag), not installed\n");
    rx_one(&G_nat, &((void **)vt_ts)[17], (void *)h_natsize);
    if ((BYTE *)first_ts == (BYTE *)first_unk + sizeof(void *)) rx_one(&G_release, &((void **)*(void **)first_unk)[2], (void *)h_release);
    else trace("richedit: group Release: the text services do not follow the inner IUnknown, not installed\n");
    if (G_clip.on) rx_one(&G_draw, &((void **)vt_ts)[4], (void *)h_txdraw);   /* after the text clip group, from on_load */
    if (rx_test == 1 || rx_test == 2) {
        G_test.name = "test";
        rx_add(&G_test, &rv->GetStoryLength, (void *)t_story_length);
        rx_add(&G_test, &rv->GetStoryType, (void *)t_story_type);
        rx_group_install(&G_test);
    }
}

/* ---- zoom: Wine keeps a style's Uniscribe cache (style->script_cache) across EM_SETZOOM, so a zoomed text keeps the
 * glyph widths of the old size while its height grows. riched20 shapes every run through its gdi32 imports ScriptShape
 * and ScriptPlace with that cache: a cache whose height no longer matches the font selected into the DC is freed
 * first, and the original builds it again. Nothing is written to the document (undo, modify flag and RTF stay). ---- */

typedef HRESULT (WINAPI *shape_fn)(HDC, SCRIPT_CACHE *, const WCHAR *, int, int, SCRIPT_ANALYSIS *, WORD *, WORD *,
                                   SCRIPT_VISATTR *, int *);
typedef HRESULT (WINAPI *place_fn)(HDC, SCRIPT_CACHE *, const WORD *, int, const SCRIPT_VISATTR *, SCRIPT_ANALYSIS *,
                                   int *, GOFFSET *, ABC *);
typedef HRESULT (WINAPI *cache_height_fn)(HDC, SCRIPT_CACHE *, LONG *);
typedef HRESULT (WINAPI *free_cache_fn)(SCRIPT_CACHE *);
static struct rx_group G_zoom = {"zoom"};
static cache_height_fn p_cache_height;
static free_cache_fn p_free_cache;
static LONG rx_zoom_logged;

static void cache_fresh(HDC dc, SCRIPT_CACHE *sc)
{
    LONG h;
    TEXTMETRICW tm;
    if (!G_zoom.on || !dc || !sc || !*sc) return;
    if (p_cache_height(dc, sc, &h) != S_OK || !GetTextMetricsW(dc, &tm) || tm.tmHeight == h) return;
    p_free_cache(sc);
    if (!InterlockedExchange(&rx_zoom_logged, 1)) trace("richedit: zoom: a text style's glyph cache renewed (%ld -> %ld)\n", h, tm.tmHeight);
}

static HRESULT WINAPI h_shape(HDC dc, SCRIPT_CACHE *sc, const WCHAR *s, int n, int max, SCRIPT_ANALYSIS *a, WORD *g,
                              WORD *c, SCRIPT_VISATTR *v, int *ng)
{
    cache_fresh(dc, sc);
    return ORIG(G_zoom, 0, shape_fn)(dc, sc, s, n, max, a, g, c, v, ng);
}

static HRESULT WINAPI h_place(HDC dc, SCRIPT_CACHE *sc, const WORD *g, int n, const SCRIPT_VISATTR *v, SCRIPT_ANALYSIS *a,
                              int *adv, GOFFSET *off, ABC *abc)
{
    cache_fresh(dc, sc);
    return ORIG(G_zoom, 1, place_fn)(dc, sc, g, n, v, a, adv, off, abc);
}

static void **import_slot(BYTE *base, const char *dll, const char *fn)   /* its import address table entry, or NULL */
{
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    IMAGE_IMPORT_DESCRIPTOR *d;
    if (!dir.VirtualAddress) return NULL;
    for (d = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir.VirtualAddress); d->Name; d++) {
        IMAGE_THUNK_DATA *nm, *at;
        /* without OriginalFirstThunk the names are gone: FirstThunk of a loaded image holds addresses */
        if (lstrcmpiA((char *)(base + d->Name), dll) || !d->OriginalFirstThunk) continue;
        nm = (IMAGE_THUNK_DATA *)(base + d->OriginalFirstThunk);
        at = (IMAGE_THUNK_DATA *)(base + d->FirstThunk);
        for (; nm->u1.AddressOfData; nm++, at++)
            if (!IMAGE_SNAP_BY_ORDINAL(nm->u1.Ordinal) && !strcmp((char *)((IMAGE_IMPORT_BY_NAME *)(base + nm->u1.AddressOfData))->Name, fn))
                return (void **)&at->u1.Function;
    }
    return NULL;
}

static void add_zoom(BYTE *riched20)
{
    HMODULE gdi = GetModuleHandleW(L"gdi32.dll");
    void **shape = import_slot(riched20, "gdi32.dll", "ScriptShape"), **place = import_slot(riched20, "gdi32.dll", "ScriptPlace");
    if (!gdi || !shape || !place || !(p_cache_height = (cache_height_fn)GetProcAddress(gdi, "ScriptCacheGetHeight")) ||
        !(p_free_cache = (free_cache_fn)GetProcAddress(gdi, "ScriptFreeCache"))) {
        trace("richedit: group zoom: riched20 does not take ScriptShape/ScriptPlace from gdi32, not installed\n");
        return;
    }
    G_zoom.img = (BYTE *)gdi;
    G_zoom.img_size = ((IMAGE_NT_HEADERS *)((BYTE *)gdi + ((IMAGE_DOS_HEADER *)gdi)->e_lfanew))->OptionalHeader.SizeOfImage;
    rx_add(&G_zoom, shape, (void *)h_shape);
    rx_add(&G_zoom, place, (void *)h_place);
    rx_group_install(&G_zoom);
}

/* ---- wrap: Wine finds the character at the right margin with ScriptXtoCP, and when it is a space inside a run it looks
 * for a break only before it: the word before moves to the next line. Microsoft lets the space hang past the margin. Our
 * answer is the character after the space. Not while a message asks which character is at a point (rx_hit). ---- */
typedef HRESULT (WINAPI *xtocp_fn)(int, int, int, const WORD *, const SCRIPT_VISATTR *, const int *,
                                   const SCRIPT_ANALYSIS *, int *, int *);
static struct rx_group G_wrap = {"wrap"};
static HRESULT WINAPI h_xtocp(int x, int chars, int glyphs, const WORD *clust, const SCRIPT_VISATTR *attr,
                              const int *adv, const SCRIPT_ANALYSIS *a, int *cp, int *trailing)
{
    HRESULT hr = ORIG(G_wrap, 0, xtocp_fn)(x, chars, glyphs, clust, attr, adv, a, cp, trailing);
    int i;
    if (!G_wrap.on || hr != S_OK || !cp || !trailing || !clust || !attr || !a || a->fRTL ||
        (rx_hit != TLS_OUT_OF_INDEXES && TlsGetValue(rx_hit)))
        return hr;
    i = *cp;
    if (i > 0 && i + 1 < chars && clust[i] < glyphs && attr[clust[i]].uJustification == SCRIPT_JUSTIFY_BLANK &&
        clust[i + 1] != clust[i] && clust[i - 1] != clust[i]) {
        *cp = i + 1;
        *trailing = 0;
    }
    return hr;
}

static void add_wrap(BYTE *riched20)
{
    HMODULE gdi = GetModuleHandleW(L"gdi32.dll");
    void **x = import_slot(riched20, "gdi32.dll", "ScriptXtoCP");
    if (!gdi || !x) { trace("richedit: group wrap: riched20 does not take ScriptXtoCP from gdi32, not installed\n"); return; }
    G_wrap.img = (BYTE *)gdi;
    G_wrap.img_size = ((IMAGE_NT_HEADERS *)((BYTE *)gdi + ((IMAGE_DOS_HEADER *)gdi)->e_lfanew))->OptionalHeader.SizeOfImage;
    rx_add(&G_wrap, x, (void *)h_xtocp);
    rx_group_install(&G_wrap);
}

/* ---- text clip: Microsoft's msftedit writes each run with ETO_CLIPPED and a rectangle: the draw bounds across, the
 * line down. Revit's TextEngine plays the note's metafile and, for an opaque note, turns that rectangle into the
 * background (ETO_OPAQUE). Wine writes runs with no rectangle, so the background is empty. While TxDraw of one of our
 * documents runs (rx_bounds), a run without a rectangle gets one: across, the bounds; down, the font's line at the
 * text alignment (Wine draws at the baseline). Text in a line of mixed sizes is clipped to its own font's line. ---- */
typedef HRESULT (WINAPI *txdraw_fn)(void *, DWORD, LONG, void *, DVTARGETDEVICE *, HDC, HDC, LPCRECTL, LPCRECTL, LPRECT,
                                    BOOL (CALLBACK *)(DWORD_PTR), DWORD, LONG);
typedef HRESULT (WINAPI *textout_fn)(HDC, SCRIPT_CACHE *, int, int, UINT, const RECT *, const SCRIPT_ANALYSIS *,
                                     const WCHAR *, int, const WORD *, int, const int *, const int *, const GOFFSET *);
typedef BOOL (WINAPI *exttextout_fn)(HDC, int, int, UINT, const RECT *, const WCHAR *, UINT, const INT *);
static DWORD rx_bounds = TLS_OUT_OF_INDEXES;   /* the frame of the TxDraw this thread is in; NULL: none or not ours */
static LONG rx_clip_logged;
struct draw_frame { RECTL bounds; HDC dc; };

static HRESULT WINAPI h_txdraw(void *ts, DWORD aspect, LONG index, void *aux, DVTARGETDEVICE *td, HDC draw, HDC target,
                               LPCRECTL bounds, LPCRECTL wbounds, LPRECT update, BOOL (CALLBACK *cont)(DWORD_PTR),
                               DWORD k, LONG view)
{
    struct draw_frame f;
    void *was;
    HRESULT hr;
    if (!G_draw.on || !G_clip.on)
        return ORIG(G_draw, 0, txdraw_fn)(ts, aspect, index, aux, td, draw, target, bounds, wbounds, update, cont, k, view);
    /* every TxDraw has its own frame: one of another editor drawn meanwhile (from a host callback) is not clipped */
    if (bounds && draw && rx_owned(ts)) { f.bounds = *bounds; f.dc = draw; }
    else f.dc = NULL;
    was = TlsGetValue(rx_bounds);
    TlsSetValue(rx_bounds, f.dc ? &f : NULL);
    hr = ORIG(G_draw, 0, txdraw_fn)(ts, aspect, index, aux, td, draw, target, bounds, wbounds, update, cont, k, view);
    TlsSetValue(rx_bounds, was);
    return hr;
}

static BOOL clip_rect(HDC dc, int y, UINT opts, const RECT *rc, RECT *out)
{
    const struct draw_frame *f;
    TEXTMETRICW tm;
    UINT align;
    if (!G_clip.on || rc || (opts & (ETO_CLIPPED | ETO_OPAQUE)) || !(f = TlsGetValue(rx_bounds)) || f->dc != dc ||
        !GetTextMetricsW(dc, &tm))
        return FALSE;
    align = GetTextAlign(dc);
    out->left = f->bounds.left;
    out->right = f->bounds.right;
    if ((align & TA_BASELINE) == TA_BASELINE) { out->top = y - tm.tmAscent; out->bottom = y + tm.tmDescent; }
    else if (align & TA_BOTTOM) { out->top = y - tm.tmHeight; out->bottom = y; }
    else { out->top = y; out->bottom = y + tm.tmHeight; }
    if (!InterlockedExchange(&rx_clip_logged, 1)) trace("richedit: text clip: a run clipped to %ld,%ld-%ld,%ld\n", out->left, out->top, out->right, out->bottom);
    return TRUE;
}

static HRESULT WINAPI h_textout(HDC dc, SCRIPT_CACHE *sc, int x, int y, UINT opts, const RECT *rc, const SCRIPT_ANALYSIS *a,
                                const WCHAR *pwc, int nc, const WORD *g, int ng, const int *adv, const int *jadv, const GOFFSET *off)
{
    RECT mine;
    if ((nc > 0 || ng > 0) && clip_rect(dc, y, opts, rc, &mine)) { opts |= ETO_CLIPPED; rc = &mine; }
    return ORIG(G_clip, 0, textout_fn)(dc, sc, x, y, opts, rc, a, pwc, nc, g, ng, adv, jadv, off);
}

static BOOL WINAPI h_exttextout(HDC dc, int x, int y, UINT opts, const RECT *rc, const WCHAR *s, UINT n, const INT *dx)
{
    RECT mine;
    if (n > 0 && clip_rect(dc, y, opts, rc, &mine)) { opts |= ETO_CLIPPED; rc = &mine; }
    return ORIG(G_clip, 1, exttextout_fn)(dc, x, y, opts, rc, s, n, dx);
}

static void add_clip(BYTE *riched20)
{
    HMODULE gdi = GetModuleHandleW(L"gdi32.dll");
    void **to = import_slot(riched20, "gdi32.dll", "ScriptTextOut"), **eto = import_slot(riched20, "gdi32.dll", "ExtTextOutW");
    if (!gdi || !to || !eto || (rx_bounds = TlsAlloc()) == TLS_OUT_OF_INDEXES) {
        trace("richedit: group text clip: riched20 does not take ScriptTextOut/ExtTextOutW from gdi32, not installed\n");
        return;
    }
    G_clip.img = (BYTE *)gdi;
    G_clip.img_size = ((IMAGE_NT_HEADERS *)((BYTE *)gdi + ((IMAGE_DOS_HEADER *)gdi)->e_lfanew))->OptionalHeader.SizeOfImage;
    rx_add(&G_clip, to, (void *)h_textout);
    rx_add(&G_clip, eto, (void *)h_exttextout);
    rx_group_install(&G_clip);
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
    rx_install_groups(first->unk, first->ts);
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
    /* Wine may call back into us (an aggregating outer object, a document made while we install): nested calls and a
     * thread whose guard cannot be set get Wine's answer only */
    if (rx_tls == TLS_OUT_OF_INDEXES || TlsGetValue(rx_tls) || !TlsSetValue(rx_tls, (void *)1)) return hr;
    if (SUCCEEDED(IUnknown_QueryInterface(*out, &rx_IID_ITextServices, &ts)) && ts) {
        struct rx_first first = {*out, ts};
        rx_own(ts);
        InitOnceExecuteOnce(&rx_once, rx_install, &first, NULL);
        IUnknown_Release((IUnknown *)ts);
    }
    TlsSetValue(rx_tls, NULL);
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
    if (GetEnvironmentVariableW(L"RVTFIX_RX_TEST", v, 16)) rx_test = !lstrcmpW(v, L"badself") ? 2 : !lstrcmpW(v, L"nortf") ? 3 : 1;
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

/* ---- fonts: Wine keeps up to 10 fonts in each editor and frees them with the editor. Revit never releases the
 * documents it makes (Microsoft keeps them alive too), so each one keeps its fonts: about 125 documents a sheet in a PDF
 * export, and the process runs out of GDI objects around sheet 31. Microsoft shares its fonts across the process; we
 * give riched20 one font for each description and keep it for the life of the process: a delete from riched20 leaves it,
 * so no thread deletes a font another thread's drawing still records. Past FONTS_MAX descriptions riched20 gets its own
 * fonts again, as in Wine. ---- */
#define FONTS_MAX 4096
typedef HFONT (WINAPI *createfont_fn)(const LOGFONTW *);
typedef BOOL (WINAPI *delobj_fn)(HGDIOBJ);
struct rx_font { LOGFONTW lf; HFONT h; };
static struct rx_group G_fonts = {"fonts"};
static SRWLOCK font_lock = SRWLOCK_INIT;
static struct rx_font *fonts;
static LONG nfonts, maxfonts;

static BOOL font_same(const LOGFONTW *a, const LOGFONTW *b)   /* as Wine's ME_IsFontEqual */
{
    return !memcmp(a, b, FIELD_OFFSET(LOGFONTW, lfFaceName)) && !wcsncmp(a->lfFaceName, b->lfFaceName, LF_FACESIZE);
}

static HFONT WINAPI h_createfont(const LOGFONTW *lf)
{
    HFONT h;
    LONG i;
    if (!lf || !G_fonts.on) return ORIG(G_fonts, 1, createfont_fn)(lf);
    AcquireSRWLockExclusive(&font_lock);
    for (i = 0; i < nfonts; i++)
        if (font_same(&fonts[i].lf, lf)) { h = fonts[i].h; ReleaseSRWLockExclusive(&font_lock); return h; }
    h = ORIG(G_fonts, 1, createfont_fn)(lf);
    if (h && nfonts == maxfonts && maxfonts < FONTS_MAX) {
        LONG n = maxfonts ? maxfonts * 2 : 64;
        void *p = fonts ? HeapReAlloc(GetProcessHeap(), 0, fonts, n * sizeof(*fonts)) : HeapAlloc(GetProcessHeap(), 0, n * sizeof(*fonts));
        if (p) { fonts = p; maxfonts = n; }
    }
    if (h && nfonts < maxfonts) {   /* no room: the font stays riched20's own, deleted as usual */
        fonts[nfonts].lf = *lf;
        fonts[nfonts++].h = h;
    }
    ReleaseSRWLockExclusive(&font_lock);
    return h;
}

static BOOL WINAPI h_delobj(HGDIOBJ o)
{
    LONG i;
    AcquireSRWLockShared(&font_lock);
    for (i = 0; i < nfonts; i++)
        if (fonts[i].h == (HFONT)o) { ReleaseSRWLockShared(&font_lock); return TRUE; }   /* shared: kept */
    ReleaseSRWLockShared(&font_lock);
    return ORIG(G_fonts, 0, delobj_fn)(o);
}

static void add_fonts(BYTE *riched20)
{
    HMODULE gdi = GetModuleHandleW(L"gdi32.dll");
    void **c = import_slot(riched20, "gdi32.dll", "CreateFontIndirectW"), **d = import_slot(riched20, "gdi32.dll", "DeleteObject");
    if (!gdi || !c || !d) { trace("richedit: group fonts: riched20 does not take its fonts from gdi32, not installed\n"); return; }
    G_fonts.img = (BYTE *)gdi;
    G_fonts.img_size = ((IMAGE_NT_HEADERS *)((BYTE *)gdi + ((IMAGE_DOS_HEADER *)gdi)->e_lfanew))->OptionalHeader.SizeOfImage;
    /* the delete first: a shared font is never handed to the real DeleteObject; sharing starts once both are in */
    rx_add(&G_fonts, d, (void *)h_delobj);
    rx_add(&G_fonts, c, (void *)h_createfont);
    rx_group_install(&G_fonts);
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
    /* freed and loaded again, riched20 would come back without our hooks, and our groups would point into a freed image */
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN, (LPCWSTR)base, &riched20))
        trace("richedit: riched20 not pinned (%lu)\n", GetLastError());
    trace("richedit: CreateTextServices hooked (%ls)\n", full_path);
    add_zoom(base);   /* needs no self-check: it reads no Wine object */
    rx_hit = TlsAlloc();
    rx_flight = TlsAlloc();
    rx_stdepth = TlsAlloc();
    rx_quiet = TlsAlloc();
    add_wrap(base);   /* nor does this one */
    add_clip(base);   /* nor this one: it acts only inside a TxDraw of ours (the draw group, after the self-check) */
    add_fonts(base);  /* nor this one: it reads only the font descriptions riched20 passes */
}
