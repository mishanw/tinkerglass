// SPDX-License-Identifier: AGPL-3.0-or-later
/* Exercise the G2 notice wrappers and mode transitions with only the symbols
 * the G2 presentation path needs. Stock views keep their own notification. */
#include <assert.h>
#include <dlfcn.h>
static void *lookup(void *, const char *);
#define dlsym lookup
#include "../stock_ui.c"

static int capsule_type, toast_type, notes_type, note_type, rendered, hidden, posts, queue_full, missing;
static void *capsule = &capsule_type, *toast = &toast_type, *group = &notes_type, *root;
static void *line[32], *box[32], *presented;
static int count(void *v) { return v == &root ? 1 : v == &group ? 2 : 0; }
static void *at(void *v, int i) { return v == &root ? &group : i ? &toast : &capsule; }
static void visible(void *v, unsigned char show) { assert(v == &capsule && !show); hidden++; }
static void draw_line(void *v, void *n) { assert(v == &capsule && n == line); rendered++; }
static void draw_box(void *v, void *n) { assert(v == &toast); presented = n; }
static void notify_line(void *v, void *sender) { assert(v == sender); DuNotificationViewCapsule_UpdateCaption(v, line); }
static void notify_box(void *v, void *sender) { assert(v == sender); DuNotificationViewToast_PopUpWithNotification(v, box); }
static uint16_t letter(void *s, int i) { return ((const uint16_t *)s)[i]; }
static void *lookup(void *handle, const char *s)
{
    (void)handle;
    if (!strcmp(s,"CoreGroup_CountViews")) return count;
    if (!strcmp(s,"CoreGroup_GetViewAtIndex")) return at;
    if (!strcmp(s,"DuNotificationViewCapsule_onEvent")) return notify_line;
    if (!strcmp(s,"DuNotificationViewToast_onEvent")) return notify_box;
    if (!strcmp(s,"__vmt_DuNotificationViewCapsule")) return &capsule_type;
    if (!strcmp(s,"__vmt_DuNotificationViewToast")) return &toast_type;
    if (!strcmp(s,"__vmt_DuNotificationViewView")) return &notes_type;
    if (!strcmp(s,"__vmt_MxNotificationNotification")) return &note_type;
    if (!strcmp(s,"EwGetStringChar")) return letter;
    if (!strcmp(s,"CoreGroup_OnSetVisible") && !missing) return visible;
    if (!strcmp(s,"DuNotificationViewCapsule_UpdateCaption")) return draw_line;
    if (!strcmp(s,"DuNotificationViewToast_PopUpWithNotification")) return draw_box;
    return NULL;
}
static int post(void (*fn)(void *), void *arg) {
    if (queue_full) return -1;
    posts++; fn(arg); return 0;
}
static const void *service(const char *name, int version) {
    static const tg_display_api display = { .ui_post = post };
    return !strcmp(name,TG_SERVICE_DISPLAY) && version == 2 ? &display : NULL;
}
static void log_msg(char level, const char *mod, const char *fmt, ...) { (void)level; (void)mod; (void)fmt; }
int record_runs(void) { return 0; }
int record_press(int trigger, int hold) { (void)trigger; (void)hold; return 0; }
int request_digital(void) { return 0; }

int main(void)
{
    const tg_host host = { .log = log_msg, .service_get = service };
    line[LINE_CAPTION/sizeof(void *)] = (void *)u"Connecting to DJI Avata 2…";
    box[NOTE_CAPTION/sizeof(void *)] = (void *)u"Connection failed.\nTry to link with the aircraft.";
    g_root = &root;
    missing = 1;
    stock_ui_start(&host);
    stock_ui_set(1, 0, 1, "");
    notify_line(&capsule,&capsule);
    assert(rendered == 1 && !hidden && !g2_display);
    missing = 0;
    stock_ui_start(&host);
    queue_full = 1;
    stock_ui_set(1,1,1,"");
    assert(!posts);
    queue_full = 0;
    stock_ui_set(1,1,1,"");
    assert(posts == 1 && hidden == 1 && !presented && !stock_ui_analog());
    stock_ui_set(1,0,1,"");
    assert(posts == 1);
    line[LINE_CAPTION/sizeof(void *)] = (void *)u"Goggles battery low";
    notify_line(&capsule,&capsule);
    assert(rendered == 2 && hidden == 1);
    box[NOTE_CAPTION/sizeof(void *)] = (void *)u"Connection failed. Try to link a phone.";
    notify_box(&toast,&toast);
    assert(presented == box);
    box[NOTE_CAPTION/sizeof(void *)] = (void *)u"Connection failed";
    notify_box(&toast,&toast);
    assert(presented == box);
    box[0] = &note_type;
    int32_t ids[] = {8, 12};
    memcpy((char *)box + NOTE_KIND, ids, sizeof ids);
    notify_box(&toast,&toast);
    assert(!presented);
    box[NOTE_CAPTION/sizeof(void *)] = (void *)u"Temperature too high";
    notify_box(&toast,&toast);
    assert(presented == box);
    assert(!g2_hide_notice(&group, line, 0) && !g2_hide_notice(&capsule, NULL, 0));
    line[LINE_CAPTION/sizeof(void *)] = (void *)u"Connecting to Avata";
    box[NOTE_CAPTION/sizeof(void *)] = (void *)u"Connection failed. Try to link the aircraft.";
    stock_ui_set(0,0,0,"");
    assert(posts == 2 && rendered == 3 && presented == box && hidden == 1);
}
