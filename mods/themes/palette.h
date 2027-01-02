/* SPDX-License-Identifier: AGPL-3.0-or-later */
#ifndef THEME_PALETTE_H
#define THEME_PALETTE_H

#include <string.h>
#include "tg_palette.h"
#include "gen/tg_themes_contract.h"

static const char *const THEME_NAMES[] = TG_THEME_NAMES;
static const char *const THEME_ROLES[] = TG_THEME_ROLES;
/* In THEME_NAMES order, between Original and Custom. */
#define THEMES(X) \
    X(TINKERGLASS) X(EMBER) X(OCEAN) X(VIOLET) X(JOSHUA) X(NEON) \
    X(WINDOWS_98) X(XP_CLASSIC) X(WINDOWS_XP) X(WINDOWS_7) X(TEMPLEOS) \
    X(HANNAH_MONTANA_LINUX) X(BEBIAN) X(UBUNTU)
#define X(k) THEME_##k,
enum { THEMES(X) THEME_COUNT };
#undef X
#define X(k) { .color = TG_THEME_##k },
static const tg_palette THEME_PALETTES[] = { THEMES(X) };
#undef X
/* Dark mode off: the console's palette. DJI's menus keep the dark one, because their text stays white. */
#define X(k) { .color = TG_THEME_LIGHT_##k },
static const tg_palette THEME_LIGHT[] = { THEMES(X) };
#undef X
/* The console's dark palette where it is translucent; DJI's menus need the opaque one. */
static const tg_palette THEME_GLASS_WINDOWS_7 = { .color = TG_THEME_CONSOLE_WINDOWS_7 };
static const tg_style THEME_STYLE[THEME_COUNT] = {
    [THEME_WINDOWS_98] = TG_THEME_STYLE_WINDOWS_98, [THEME_XP_CLASSIC] = TG_THEME_STYLE_XP_CLASSIC,
    [THEME_WINDOWS_XP] = TG_THEME_STYLE_WINDOWS_XP, [THEME_WINDOWS_7] = TG_THEME_STYLE_WINDOWS_7,
    [THEME_TEMPLEOS] = TG_THEME_STYLE_TEMPLEOS,
    [THEME_HANNAH_MONTANA_LINUX] = TG_THEME_STYLE_HANNAH_MONTANA_LINUX,
    [THEME_BEBIAN] = TG_THEME_STYLE_BEBIAN,
};
static const tg_style THEME_LIGHT_STYLE[THEME_COUNT] = {
    [THEME_WINDOWS_98] = TG_THEME_LIGHT_STYLE_WINDOWS_98, [THEME_XP_CLASSIC] = TG_THEME_LIGHT_STYLE_XP_CLASSIC,
    [THEME_WINDOWS_XP] = TG_THEME_LIGHT_STYLE_WINDOWS_XP, [THEME_WINDOWS_7] = TG_THEME_LIGHT_STYLE_WINDOWS_7,
    [THEME_TEMPLEOS] = TG_THEME_LIGHT_STYLE_TEMPLEOS,
    [THEME_HANNAH_MONTANA_LINUX] = TG_THEME_LIGHT_STYLE_HANNAH_MONTANA_LINUX,
    [THEME_BEBIAN] = TG_THEME_LIGHT_STYLE_BEBIAN,
};
_Static_assert(THEME_COUNT + 2 == TG_THEME_NAMES_COUNT, "a palette for each name but Original and Custom");
_Static_assert(TG_THEME_STYLE_FIELDS_COUNT * sizeof(uint32_t) == sizeof(tg_style), "style_fields is tg_style");

static inline const tg_palette *theme_palette(const char *name) {
    if (name)
        for (size_t i = 1; i <= sizeof THEME_PALETTES / sizeof THEME_PALETTES[0]; i++)
            if (!strcmp(name, THEME_NAMES[i])) return &THEME_PALETTES[i - 1];
    return NULL;
}

/* What the console gets for a named palette: its light variant while dark mode is off, and in
 * *style its shapes (NULL: the console's own). */
static inline const tg_palette *theme_console(const char *name, int dark, const tg_style **style) {
    static const tg_style none;
    const tg_palette *p = theme_palette(name);
    *style = NULL;
    if (!p) return NULL;
    size_t i = (size_t)(p - THEME_PALETTES);
    const tg_style *s = dark ? &THEME_STYLE[i] : &THEME_LIGHT_STYLE[i];
    if (memcmp(s, &none, sizeof none)) *style = s;
    if (!dark) return &THEME_LIGHT[i];
    return i == THEME_WINDOWS_7 ? &THEME_GLASS_WINDOWS_7 : p;
}

/* Preserve role opacity (notably translucent dividers); settings contain RGB. */
static inline const char *theme_custom_palette(tg_palette *palette, const char *const *values) {
    *palette = THEME_PALETTES[0];
    for (int i = 0; i < TG_THEME_ROLES_COUNT; i++) {
        const char *value = values[i];
        if (!value || strlen(value) != 7 || value[0] != '#') return THEME_ROLES[i];
        uint32_t rgb = 0;
        for (int j = 1; j < 7; j++) {
            unsigned char c = (unsigned char)value[j];
            int digit = c >= '0' && c <= '9' ? c - '0' :
                        c >= 'a' && c <= 'f' ? c - 'a' + 10 :
                        c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
            if (digit < 0) return THEME_ROLES[i];
            rgb = rgb << 4 | (unsigned)digit;
        }
        palette->color[i] = (palette->color[i] & 0xff000000u) | rgb;
    }
    return NULL;
}

#endif
