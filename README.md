# LED Panel

An iPhone app and a Mac app for the Vaettlo "LED Pixel Display" (a 32×32
iPixel Color panel), replacing the stock iPixel Color app.

- **Photos and GIFs**: import from Photos or Files, see a pixel-art version and
  a straight shrink-to-fit version side by side, pick one, zoom and pan, send.
  GIFs play at their full length; if one is too big for the panel it gets fewer
  colours or frames, never a shorter running time.
- **Weather**: a full-panel animated scene with the temperature at the bottom.
  Rain splashes off the digits, snow piles on them, lightning strikes them,
  wind flows over them, the sun glints off them, and the digits change colour
  from icy blue to red with the temperature.
- **Sports** (NHL, NFL, college football): a followed team's game takes over
  the panel automatically, with logos, scores, period and clock. You can pick
  any game by hand, which beats everything. A "today's scores" view shows four
  games at a time with team abbreviations in team colours. Goals and
  touchdowns by your teams get a short celebration.
- **New Year's Eve ball drop**: the ball at the top with the time left until
  January 1; at 10 seconds it slides down its pole beside big numbers, then
  fireworks. It comes on by itself on December 31 (8 PM by default). *Test from
  30 seconds* on the Mac's New Year's page runs it against a pretend clock.
- **Schedule** (on the Mac): picked game, then followed team's game, then
  night mode (panel off), then something just sent from the phone, then an idle
  playlist of weather, scores and the saved pictures you switch on. A live game keeps the panel
  on past night mode until the final. Choosing a playlist or showing something
  by hand sets aside the game on now (games later still take over); *Resume
  schedule* brings it back.

The Mac is the always-on driver. The phone sends things straight to the panel:
it asks the Mac over Wi-Fi to let go of Bluetooth, uploads, and hands the panel
back. The Mac keeps the phone's picture up for an hour (adjustable).

## Getting it running

You need Xcode 16 or newer.

1. Open `LEDPanel.xcodeproj`. (It is generated from `project.yml`; after
   changing that file, run `brew install xcodegen` once and then
   `xcodegen generate`.)
2. For each of the two targets, **LEDPanelMac** and **LEDPanelPhone**, open
   *Signing & Capabilities* and choose your team. Change the bundle identifiers
   if Xcode says they're taken.
3. Run **LEDPanelMac** on the Mac. Allow Bluetooth and local network access
   when asked. It finds the panel by itself (its name contains "LED").
4. Run **LEDPanelPhone** on your iPhone, or ship it with TestFlight.
5. Close the iPixel Color app on your phone first: the panel only talks to one
   device at a time.

### Optional: Apple Weather

Weather comes from Open-Meteo out of the box. To use Apple Weather instead,
turn on WeatherKit for the Mac app's bundle ID in the Apple Developer portal
(Certificates, Identifiers & Profiles → your App ID → Capabilities and App
Services → WeatherKit), then add the WeatherKit capability to the
**LEDPanelMac** target. The app tries Apple Weather first and falls back to
Open-Meteo automatically.

### First things to try

In the Mac app, open **Panel → Tests**:

- **Measure GIF size limit** uploads bigger and bigger GIFs until the panel
  refuses one, and saves the largest that worked. Until then uploads are kept
  under 200 KB.
- **Test live drawing speed** times pixel-by-pixel drawing to see whether live
  animation (instead of looping GIFs) is practical on this panel.

## Layout

- `Packages/PanelKit`: everything shared. Bluetooth protocol and connection,
  image conversion, fonts, the weather scene, ESPN scores, logos, the
  scheduler, and the iPhone↔Mac messages. `swift test` runs its tests;
  with `PREVIEW_DIR=/some/folder swift test` it also writes preview images of
  every scene.
- `Apps/Mac`: the Mac app (window plus menu bar item).
- `Apps/iOS`: the iPhone app.
- `Apps/Shared`: SwiftUI views used by both (LED preview, conversion editor).

## Credits

The panel's Bluetooth protocol was reverse-engineered by the MIT-licensed
[pypixelcolor](https://github.com/lucagoc/pypixelcolor) project. Scores come
from ESPN's public (unofficial) feeds, which could change without notice.
