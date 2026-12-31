/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Copyright (C) 2026 PremiereNux contributors
 *
 * premierenux_menus.so keeps Wine from ending Premiere when a program deletes a menu item whose submenu is open.
 * launch_premiere.sh loads it into Wine with LD_PRELOAD.
 *
 * NtUserDeleteMenu of Wine 11.17 (dlls/win32u/menu.c) destroys the item's submenu while it holds Wine's lock for user
 * objects. An open submenu has a window. Destroying a window sends messages, and sending a message with that lock held
 * is a failed assertion (user_check_not_lock in sysparams.c), which ends the program: Premiere was gone without a
 * question about unsaved work. Premiere deletes such items when it builds a menu again, also while the menu is open.
 *
 * This library puts its own NtUserDeleteMenu into the table of system calls that win32u.so hands to ntdll.so
 * (KeAddSystemServiceTable). It makes the same change with three other calls of win32u.so, and none of them leaves the
 * lock held: look up the submenu, remove the item, destroy the submenu. win32u.so is linked with -Bsymbolic, so a
 * function of that name in a preloaded library alone would not be called. A table without the function stays as it is.
 *
 * Checked with Wine 11.17 (staging-tkg).
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <link.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

/* include/winuser.h and include/ntuser.h (Wine 11.17), 64-bit */
#define MIIM_SUBMENU 4
#define NT_USER_GET_MENU_ITEM_INFO_W 6
struct menu_item_info
{
    uint32_t size, mask, type, state, id;
    void *submenu, *checked, *unchecked;
    uintptr_t data;
    void *text;
    uint32_t length;
    void *bitmap;
};

typedef unsigned char (*add_table_fn)(uintptr_t *funcs, uintptr_t *counters, uint32_t limit, unsigned char *arguments,
                                      uint32_t index);

static struct
{
    int (*delete_menu)(void *menu, uint32_t id, uint32_t flags);
    int (*remove_menu)(void *menu, uint32_t id, uint32_t flags);
    int (*destroy_menu)(void *menu);
    uint32_t (*item_info)(void *menu, uint32_t pos, uint32_t flags, uint32_t method, struct menu_item_info *info,
                          void *text);
} real;

struct lookup
{
    const char *base, *path;
};

static int match_base(struct dl_phdr_info *info, size_t size, void *arg)
{
    struct lookup *lookup = arg;
    const char *slash = strrchr(info->dlpi_name, '/');

    (void)size;
    if (!slash || strcmp(slash + 1, lookup->base)) return 0;
    lookup->path = info->dlpi_name;
    return 1;
}

/* a library that is already loaded; Wine loads its own libraries outside the global scope */
static void *loaded(const char *base)
{
    struct lookup lookup = {base, NULL};

    return dl_iterate_phdr(match_base, &lookup) ? dlopen(lookup.path, RTLD_NOW | RTLD_NOLOAD) : NULL;
}

static int delete_menu(void *menu, uint32_t id, uint32_t flags)
{
    struct menu_item_info info = {.size = sizeof(info), .mask = MIIM_SUBMENU};

    if (!real.item_info(menu, id, flags, NT_USER_GET_MENU_ITEM_INFO_W, &info, NULL) || !info.submenu)
        return real.delete_menu(menu, id, flags);
    if (!real.remove_menu(menu, id, flags)) return 0;
    real.destroy_menu(info.submenu);
    return 1;
}

static uintptr_t *mended(uintptr_t *funcs, uint32_t limit)
{
    const struct
    {
        const char *name;
        void *fn;
    } need[] = {{"NtUserDeleteMenu", &real.delete_menu}, {"NtUserRemoveMenu", &real.remove_menu},
                {"NtUserDestroyMenu", &real.destroy_menu}, {"NtUserThunkedMenuItemInfo", &real.item_info}};
    void *win32u = loaded("win32u.so");
    uintptr_t *copy;
    uint32_t i;

    if (!win32u) return funcs;
    for (i = 0; i < COUNT(need); i++)
        if (!(*(void **)need[i].fn = dlsym(win32u, need[i].name))) return funcs;
    for (i = 0; i < limit; i++) if (funcs[i] == (uintptr_t)real.delete_menu) break;
    /* the table stays in use until the process ends, and so does the copy */
    if (i == limit || !(copy = malloc(limit * sizeof(*copy)))) return funcs;
    memcpy(copy, funcs, limit * sizeof(*copy));
    copy[i] = (uintptr_t)delete_menu;
    return copy;
}

EXPORT unsigned char KeAddSystemServiceTable(uintptr_t *funcs, uintptr_t *counters, uint32_t limit,
                                             unsigned char *arguments, uint32_t index)
{
    static const char missing[] = "premierenux_menus: KeAddSystemServiceTable of ntdll.so not found\n";
    add_table_fn add = (add_table_fn)dlsym(RTLD_NEXT, "KeAddSystemServiceTable");
    void *ntdll;

    if (!add && (ntdll = loaded("ntdll.so"))) add = (add_table_fn)dlsym(ntdll, "KeAddSystemServiceTable");
    if (!add)
    {
        if (write(2, missing, sizeof(missing) - 1) < 0) return 0;
        return 0;
    }
    return add(mended(funcs, limit), counters, limit, arguments, index);
}
