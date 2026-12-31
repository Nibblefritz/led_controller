# Design decisions

Agreed with Kyle in the design interview on 2026-12-13.

| Topic | Decision |
| --- | --- |
| Panel | Vaettlo LED Pixel Display, 32×32, iPixel Color protocol over BLE |
| Platforms | Native SwiftUI: one iPhone app, one Mac app, shared `PanelKit` package |
| Roles | Mac is the always-on driver for live modes; iPhone is the remote and quick uploader |
| Phone uploads | Go straight to the panel. Phone asks the Mac (Bonjour on home Wi-Fi) to release Bluetooth, uploads, then the Mac reconnects. If no Mac is found the phone just connects. |
| Hold | A phone upload stays up for 1 hour (adjustable) unless something higher-priority starts. "Resume schedule" ends it early. |
| Priority | 1. hand-picked game, 2. followed team's game (pregame window, live, final for 15 min), 3. night mode, 4. phone hold, 5. the playing playlist (several named playlists can be saved and swapped on the Mac, menu bar or phone). Choosing a playlist or showing something by hand sets aside the followed-team games on now (and any picked game), so the last thing chosen wins; games that start later still take over, and "Resume schedule" brings set-aside games back. |
| New Year's countdown | Sent as GIF clips timed to start when their upload ends. The last minute, the drop and the first fireworks are one clip, so nothing uploads around midnight. On Dec 31 it beats night mode and the playlist from a set time, and everything (games included) from 11:50 to 12:10. |
| Night mode | Display fully off, hours set by the user. Followed or picked live games keep it on until the final. |
| Sports data | ESPN public scoreboard feeds (NHL, NFL, FBS college football) |
| Followed teams | Utah Mammoth, Utah Utes, San Francisco 49ers |
| Logos | ESPN logos shrunk automatically; hand-drawn for the followed teams and rivals (Avalanche, Golden Knights, BYU, Cowboys) |
| Multi-score view | 2×2 quadrants of 16×16, team abbreviations in team colours, scores below, pages of four |
| Weather | Apple WeatherKit when enabled, Open-Meteo otherwise; refreshed every 12 minutes |
| Weather scene | Full-panel animation, temperature bottom-middle; weather physically interacts with the digits; digit colour follows temperature |
| Live modes | Short looping GIFs re-uploaded only when the picture changes; scores polled every 20 s during games |
| Photos and GIFs | Both conversion modes (pixel art, shrink to fit) previewed side by side; user picks. GIFs keep their full length. |

## Open questions to settle on real hardware

- The panel's maximum GIF size (the Mac app has a test that measures it).
- Whether live pixel streaming is fast enough to replace looping GIFs (also a
  built-in test).
- ESPN's abbreviation for the Utah Mammoth; the code matches by name as well.
