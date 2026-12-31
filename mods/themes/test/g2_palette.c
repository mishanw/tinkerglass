// SPDX-License-Identifier: AGPL-3.0-or-later
#include "../themes.c"
#include <assert.h>

static const char *name = "Original", *dark = "1";
static int path(int kind, const char *mod, char *out, int n) {
    (void)mod;
    return snprintf(out, n, "%s", kind == TG_PATH_KIND_RUN ? "ui" : ".");
}
static int cfg(const char *mod, const char *key, char *out, int n) {
    assert(!mod);
    return snprintf(out, n, "%s", !strcmp(key, "palette") ? name : dark);
}
static void log_line(char level, const char *component, const char *fmt, ...) {
    (void)level; (void)component; (void)fmt;
}
static tg_style_file load(int styled) {
    tg_style_file f = {0};
    FILE *in = fopen("ui/palette", "rb");
    assert(in);
    assert(fread(&f, 1, sizeof f, in) == (styled ? sizeof f : sizeof f.head));
    assert(fgetc(in) == EOF && !ferror(in));
    fclose(in);
    assert(f.head.magic == TG_PALETTE_MAGIC);
    assert(f.head.version == (styled ? TG_PALETTE_VERSION_STYLED : TG_PALETTE_VERSION));
    return f;
}
int main(void) {
    const tg_host h = {.mod_id = "themes", .path = path, .cfg_get = cfg, .log = log_line};
    assert(tg_mod_init(&h) == 0 && access("ui/palette", F_OK) < 0);
    for (int i = 1; i <= THEME_COUNT; ++i) {
        name = THEME_NAMES[i];
        for (int d = 0; d <= 1; ++d) {
            dark = d ? "1" : "0";
            tg_mod_changed(TG_CHANGED_CONFIG);
            const tg_style *style;
            const tg_palette *p = theme_console(name, d, &style);
            tg_style_file f = load(style != NULL);
            assert(!memcmp(&f.head.palette, p, sizeof *p));
            if (style) assert(!memcmp(&f.style, style, sizeof *style));
        }
    }
    name = "Custom";
    for (int i = 0; i < 2; ++i) {
        FILE *out = fopen("custom.conf", "w");
        assert(out);
        fprintf(out, "%s=%s\n", THEME_ROLES[0], i ? "bad" : "#232a10");
        fclose(out);
        tg_mod_changed(TG_CHANGED_DATA);
        assert((load(0).head.palette.color[0] & 0xffffff) == 0x232a10);
    }
    name = "Original";
    tg_mod_changed(TG_CHANGED_CONFIG);
    assert(access("ui/palette", F_OK) < 0);
    return 0;
}
