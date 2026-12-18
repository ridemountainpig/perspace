# Intro video

The app's first-launch intro (`Sources/Perspace/Intro.swift`) rendered as a video, in every app language
(English, Traditional Chinese, Simplified Chinese, Japanese): 1920×1080, 60 fps, 15.5 s, with the intro's own music.

`intro.js` is a line-by-line port of `IntroStage`: the same timeline (`IntroController.T`), camera, spring and ease curves,
captions, reboot, ⌥ Space keycaps, window → icon morph and hand-off to the onboarding window (welcome step). It reads the
app's own assets, so the video follows the app:

| From the app | Used for |
| --- | --- |
| `Resources/Localization/<lang>.lproj/Localizable.strings` | every caption and label |
| `Resources/Wallpapers/wallpaper-N.jpg` | desktop N, and the blurred Mission Control backdrop |
| `Resources/Sounds/intro-music-3.m4a` | the music (volume 0.75, fading out at `T.end` like `IntroSound`) |
| `Resources/icon-1024.png` | the app icon |

It shows the default setup: light appearance, three desktops, starting on desktop 1, Reduce Motion off. The screen is
1600×900 points, drawn at 1.2 px per point. After the overlay finishes (`T.end`, 14.1 s), the video holds on the onboarding window.

## Render

Needs Node 18+ and ffmpeg.

```bash
cd promo
npm install
npx playwright install chromium      # once
node render.mjs                      # → out/perspace-intro-{en,zh-Hant,zh-Hans,ja}.mp4
```

- `node render.mjs --lang en` renders one language; `--fps 30` for a quicker draft.
- `node render.mjs --stills` writes PNG stills to `out/stills/` at the same moments as the app's `SF_INTRO_SNAPSHOT` captures
  (`--stills 3,12.5` for specific times), handy for comparing with the real app.
- Open `intro.html?lang=ja` in a browser that allows file access to watch it live (click to restart, `?t=8.5` to freeze a moment).

## Keeping it in sync

When `Intro.swift` changes (timing, layout, copy), make the same change in `intro.js`; the names match (`T`, `camera`,
`windowRect`, `dropProgress`, `hotkeyVisibility`, …). New or changed strings need no change here: they come from the
`.strings` files at render time.
