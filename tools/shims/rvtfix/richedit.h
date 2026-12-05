/*
 * SPDX-License-Identifier: MIT
 * richedit.h -- fix 18 of rvtfix (richedit.c): Wine's builtin RichEdit as Revit uses it. See rvtfix.c, item 18.
 */
#ifndef RVTFIX_RICHEDIT_H
#define RVTFIX_RICHEDIT_H
#include <windows.h>

/* At process attach, before rvtfix watches DLL loads. Only Revit.exe; reads RVTFIX_RICHEDIT. riched20 already
 * loaded: fix 18 stays off (its CreateTextServices address may be kept somewhere already). */
void richedit_at_start(void);

/* A DLL named riched20.dll has loaded (LdrRegisterDllNotification): full_path is the path the loader gives. Wine's
 * builtin from system32 gets its CreateTextServices export hooked; anything else is left alone. */
void richedit_on_load(HMODULE riched20, const WCHAR *full_path);

#endif
