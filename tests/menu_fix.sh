#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PremiereNux contributors
# Checks menu-fix/premierenux_menus.so without Wine: stand-ins for win32u.so and ntdll.so, loaded outside the global
# scope as Wine loads its libraries. The stand-in's own NtUserDeleteMenu destroys a submenu with the lock held, as
# Wine's does.
#   tests/menu_fix.sh
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [ -z "${CC:-}" ]; then
    for CC in cc gcc clang; do command -v "$CC" > /dev/null 2>&1 && break; done
fi
command -v "$CC" > /dev/null 2>&1 || { echo "menu_fix: skipped (no C compiler)"; exit 0; }
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
CC=$CC bash menu-fix/build.sh "$t/premierenux_menus.so" > /dev/null

cat > "$t/ntdll.c" <<'EOF'
#include <stdint.h>
uintptr_t *test_table;
unsigned test_limit, test_index;
unsigned char KeAddSystemServiceTable(uintptr_t *funcs, uintptr_t *counters, uint32_t limit, unsigned char *arguments,
                                      uint32_t index)
{
    (void)counters; (void)arguments;
    test_table = funcs; test_limit = limit; test_index = index;
    return 1;
}
EOF
# one menu with the items 0 (a submenu, handle 7), 1 (plain) and, by command, 77 for item 0
cat > "$t/win32u.c" <<'EOF'
#include <stdint.h>
struct info { uint32_t size, mask, type, state, id; void *submenu, *checked, *unchecked; uintptr_t data; void *text;
              uint32_t length; void *bitmap; };
unsigned char KeAddSystemServiceTable(uintptr_t *, uintptr_t *, uint32_t, unsigned char *, uint32_t);
int test_lock, test_bad, test_removed, test_destroyed, test_original;
static int item(uint32_t id, uint32_t flags) { return flags & 0x400 ? (id < 2 ? (int)id : -1) : id == 77 ? 0 : -1; }
int NtUserDestroyMenu(void *menu)
{
    test_bad += test_lock || test_destroyed;
    test_destroyed = (int)(intptr_t)menu;
    return 1;
}
int NtUserRemoveMenu(void *menu, uint32_t id, uint32_t flags)
{
    (void)menu;
    if (item(id, flags) < 0) return 0;
    test_removed++;
    return 1;
}
int NtUserDeleteMenu(void *menu, uint32_t id, uint32_t flags)
{
    int i = item(id, flags);
    test_original++;
    if (i < 0) return 0;
    test_lock++;
    if (!i) NtUserDestroyMenu((void *)7);
    NtUserRemoveMenu(menu, i, 0x400);
    test_lock--;
    return 1;
}
#ifndef LESS
uint32_t NtUserThunkedMenuItemInfo(void *menu, uint32_t pos, uint32_t flags, uint32_t method, struct info *info,
                                   void *s)
{
    int i = item(pos, flags);
    (void)menu;
    if (method != 6 || s || info->size != 80 || info->mask != 4) { test_bad++; return 0; }
    if (i < 0) return 0;
    info->submenu = i ? 0 : (void *)7;
    return 1;
}
#endif
static int other(void) { return 5; }
uintptr_t test_own[3];
void test_start(int with)
{
    test_own[0] = (uintptr_t)other;
    test_own[1] = with ? (uintptr_t)NtUserDeleteMenu : (uintptr_t)other;
    test_own[2] = (uintptr_t)NtUserRemoveMenu;
    KeAddSystemServiceTable(test_own, 0, 3, 0, 1);
}
EOF
cat > "$t/main.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
static int failed;
static void expect(const char *what, intptr_t got, intptr_t want)
{
    printf("%s %s\n", got == want ? "ok  " : "FAIL", what);
    failed |= got != want;
}
#define INT(name) (*(int *)dlsym(win32u, name))
int main(int argc, char **argv)
{
    /* Wine opens ntdll.so before win32u.so, both outside the global scope */
    void *ntdll = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL), *win32u = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    if (!ntdll || !win32u) { puts(dlerror()); return 2; }
    void (*start)(int) = (void (*)(int))dlsym(win32u, "test_start");
    uintptr_t *own = dlsym(win32u, "test_own"), **table = dlsym(ntdll, "test_table");

    start(0);
    expect("a table without the call stays as it is", (intptr_t)*table, (intptr_t)own);
    start(1);
    expect("the size and the number of the table stay", *(int *)dlsym(ntdll, "test_limit") * 10 +
           *(int *)dlsym(ntdll, "test_index"), 31);
    if (argc > 3) {
        expect("a win32u.so that lacks a function is left alone", (intptr_t)*table, (intptr_t)own);
        return failed;
    }
    expect("the other calls stay", (*table)[0] == own[0] && (*table)[2] == own[2], 1);
    expect("the call is replaced, in a copy of the table",
           (*table)[1] != own[1] && own[1] == (uintptr_t)dlsym(win32u, "NtUserDeleteMenu"), 1);
    int (*del)(void *, uint32_t, uint32_t) = (int (*)(void *, uint32_t, uint32_t))(*table)[1];
    expect("an item with a submenu is deleted", del((void *)1, 0, 0x400), 1);
    expect("its submenu is destroyed, once and without the lock", INT("test_destroyed") == 7 && !INT("test_bad"), 1);
    expect("the item is removed once", INT("test_removed"), 1);
    INT("test_destroyed") = 0;
    expect("the same by command", del((void *)1, 77, 0) && INT("test_destroyed") == 7 && INT("test_removed") == 2, 1);
    expect("Wine's own call was not needed", INT("test_original"), 0);
    INT("test_destroyed") = 0;
    expect("a plain item goes to Wine's own call", del((void *)1, 1, 0x400) && INT("test_original") == 1, 1);
    expect("no submenu is destroyed for it", INT("test_destroyed"), 0);
    expect("an item that is not there", del((void *)1, 9, 0x400) == 0 && INT("test_removed") == 3, 1);
    expect("nothing ran with the lock held", INT("test_bad"), 0);
    return failed;
}
EOF
mkdir "$t/less"
"$CC" -O2 -Wall -Wextra -fPIC -shared -Wl,-soname,ntdll.so -o "$t/ntdll.so" "$t/ntdll.c"
"$CC" -O2 -Wall -Wextra -fPIC -shared -Wl,-Bsymbolic -o "$t/win32u.so" "$t/win32u.c" "$t/ntdll.so"
"$CC" -DLESS -O2 -Wall -Wextra -fPIC -shared -Wl,-Bsymbolic -o "$t/less/win32u.so" "$t/win32u.c" "$t/ntdll.so"
"$CC" -O2 -Wall -Wextra -o "$t/main" "$t/main.c" -ldl
run() { LD_LIBRARY_PATH="$t" LD_PRELOAD="$t/premierenux_menus.so" "$t/main" "$@"; }
run "$t/ntdll.so" "$t/win32u.so" || { echo "menu_fix: FAILED"; exit 1; }
run "$t/ntdll.so" "$t/less/win32u.so" less || { echo "menu_fix: FAILED"; exit 1; }
echo "menu_fix: passed"
