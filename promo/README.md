# Promo video

A ~29-second promo for Perspace in Traditional Chinese, English and Japanese, built on the first-launch intro animation
(`Sources/Perspace/Intro.swift`): the same single continuous shot, camera moves, timing curves, captions and window → icon
morph, extended with the problem it solves, a closer look at the workspace window and a download end card.

| Time | Scene |
| --- | --- |
| 0–3.6 s | The problem: Finder windows jump to other desktops, and get reopened one by one after a restart |
| 3.6–5.8 s | The Perspace icon pops in and flies into the menu bar |
| 5.8–11.6 s | Mission Control → each desktop drops in its own workspace → push in and switch desktops |
| 11.6–16.3 s | Restored automatically after a restart → ⌥ Space shows or hides it |
| 16.3–23 s | Up close: tabs, split view, Quick Look → background copy and ⌘Z undo → the menu bar overview |
| 23–29 s | The window turns into the icon → wordmark, tagline, download link |

Every frame is a pure function of time (`renderFrame(t)` in `scene.js`), so the video is rendered frame by frame in headless
Chromium and encoded with ffmpeg. The music is synthesized by `make-music.py` with the same instruments as the intro's music
(`scripts/make-sounds.swift`) and follows the same timeline.

## Render

Needs Node 18+, Python 3 with numpy, and ffmpeg.

```bash
cd promo
npm install
npx playwright install chromium      # once
python3 make-music.py                # → out/music.wav
node render.mjs --fps 60             # → out/perspace-promo-{zh-Hant,en,ja}.mp4
```

- `node render.mjs --lang en` renders one language.
- `node render.mjs --stills` writes PNG stills of key moments to `out/stills/` (`--stills 3,12.5` for specific times).
- Open `promo.html?lang=ja` in a browser to watch it play live (click to restart, `?t=17.5` to freeze a moment).

## Editing

- Copy lives in `strings.js`. Strings that also appear in the app reuse its translations from `Resources/Localization`.
- Scene timing is the `P` table at the top of `scene.js`; `make-music.py` has a copy of it, so change both together.
- Fonts are bundled through `@fontsource` (Nunito for the rounded Latin, Noto Sans TC / JP) so every machine renders the same frames.
