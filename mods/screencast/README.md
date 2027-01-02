# Screen Cast for Goggles 2

Experimental adaptation of [Screen Cast 0.8.0](https://github.com/tinkerglass-org/tinkerglass-mod-screencast/tree/v0.8.0) at ed039cd, modified 2026-12-31. AGPL-3.0-or-later. See LICENSE and NOTICE.

This package provides the goggles side of the protocol. The menu toggles a Network-only H.264 bridge. Use an external compatible viewer. USB and NV12 are omitted. Discovery defaults off. Use only a trusted network because the video has no authentication or encryption. The input is digital liveview, independent of Pigeon analog. Verify the live MDC channel layout, mapping sizes and callbacks before enabling streaming.
