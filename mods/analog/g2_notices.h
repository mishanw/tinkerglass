/* G2 build 39158. Match the aircraft pairing captions in the English UI.
 * Other notifications, including other connection failures, stay visible. */
#ifndef ANALOG_G2_NOTICES_H
#define ANALOG_G2_NOTICES_H

#include <string.h>
#include <stdint.h>

static inline int g2_pairing_caption(void *caption, uint16_t (*get_char)(void *, int), int pairing_id)
{
    if (!caption) return 0;
    char text[192];
    size_t n = 0;
    for (int i = 0; i < (int)sizeof text; ++i) {
        unsigned c = get_char(caption, i);
        if (!c) {
            if (n && text[n - 1] == ' ') --n;
            text[n] = 0;
            const char *name = "connecting to ";
            if (!strncmp(text, name, strlen(name))) {
                const char *model = text + strlen(name);
                if (!strncmp(model, "dji ", 4)) model += 4;
                return !strcmp(model, "avata") || !strcmp(model, "avata 2");
            }
            if (pairing_id && !strcmp(text, "connection failed")) return 1;
            const char *failure = "connection failed try to link ";
            return !strncmp(text, failure, strlen(failure)) &&
                   (strstr(text, " aircraft") || strstr(text, " avata") ||
                    (pairing_id && !strcmp(text + strlen(failure), "again")));
        }
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == 0xa0 ||
            c == '.' || c == 0x2026) {
            if (n && text[n - 1] != ' ') text[n++] = ' ';
        } else {
            if (c >= 128) return 0;
            text[n++] = (char)((c >= 'A' && c <= 'Z') ? c + ('a' - 'A') : c);
        }
    }
    return 0;
}
#endif
