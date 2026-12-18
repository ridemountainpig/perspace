// Renders the first-launch intro (intro.js, a port of Sources/Perspace/Intro.swift) frame by frame with headless Chromium,
// then encodes it with ffmpeg, with the intro's own music (Resources/Sounds/intro-music-3.m4a).
//
//   node render.mjs                         every app language → out/perspace-intro-<lang>.mp4
//   node render.mjs --lang en --fps 60      one language, 60 fps
//   node render.mjs --stills 3,8,12.5       PNG stills of a few moments → out/stills/
//
// Needs ffmpeg on PATH. Set CHROMIUM_PATH to use a Chromium other than Playwright's own.
import { spawn } from 'node:child_process'
import { mkdirSync, readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { chromium } from 'playwright'

const here = dirname(fileURLToPath(import.meta.url))
const resources = join(here, '..', 'Resources')
const args = process.argv.slice(2)
const opt = (name, fallback) => {
  const i = args.indexOf(`--${name}`)
  if (i < 0) return fallback
  const value = args[i + 1]
  return value === undefined || value.startsWith('--') ? '' : value
}
const langs = (opt('lang', '') || 'en,zh-Hant,zh-Hans,ja').split(',')
const fps = Number(opt('fps', '') || 60)
const stills = opt('stills', null)
const out = join(here, 'out')
mkdirSync(out, { recursive: true })

/** The app's translations: Localizable.strings, whose keys are the English text */
function strings(lang) {
  const text = readFileSync(join(resources, 'Localization', `${lang}.lproj`, 'Localizable.strings'), 'utf8')
  const table = {}
  const unescape = s => s.replace(/\\(.)/g, (_, c) => (c === 'n' ? '\n' : c))
  for (const m of text.matchAll(/^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";/gm)) table[unescape(m[1])] = unescape(m[2])
  return table
}

const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM_PATH || undefined,
  args: ['--allow-file-access-from-files', '--font-render-hinting=none'],
})

async function open(lang) {
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 })
  page.on('pageerror', e => console.error(`[${lang}]`, e.message))
  await page.addInitScript(table => { window.INTRO_STRINGS = table }, strings(lang))
  await page.goto(`${pathToFileURL(join(here, 'intro.html'))}?lang=${lang}&render`)
  await page.evaluate(() => window.INTRO.ready)
  return page
}

const frame = (page, t) => page.evaluate(t => window.INTRO.renderFrame(t), t)
const shot = (page, options) => page.locator('#frame').screenshot(options)

if (stills !== null) {
  const times = stills ? stills.split(',').map(Number) : [0.4, 1.6, 2.8, 3.6, 4.8, 5.9, 7.0, 7.8, 8.8, 9.8, 10.3, 10.7, 11.6, 12.6, 13.6, 14.5]
  mkdirSync(join(out, 'stills'), { recursive: true })
  for (const lang of langs) {
    const page = await open(lang)
    for (const t of times) {
      await frame(page, t)
      await shot(page, { path: join(out, 'stills', `${lang}-${t.toFixed(2)}.png`) })
    }
    await page.close()
    console.log(`stills: ${lang}`)
  }
  await browser.close()
  process.exit(0)
}

// IntroSound: the music starts with the animation; when it ends (T.end) the music fades out over 0.8 s
const music = join(resources, 'Sounds', 'intro-music-3.m4a')

for (const lang of langs) {
  const page = await open(lang)
  const { duration, end } = await page.evaluate(() => ({ duration: window.INTRO.duration, end: window.INTRO.T.end }))
  const frames = Math.round(duration * fps)
  const file = join(out, `perspace-intro-${lang}.mp4`)
  const ffmpeg = spawn('ffmpeg', [
    '-y', '-loglevel', 'error',
    '-f', 'image2pipe', '-framerate', String(fps), '-c:v', 'mjpeg', '-i', '-',
    '-i', music,
    // Volume 0.75 like IntroSound; fade out from T.end, then silence to the end of the video
    '-af', `volume=0.75,afade=t=out:st=${duration - 1.4}:d=1.3,apad`,
    '-c:v', 'libx264', '-preset', 'slow', '-crf', '17', '-pix_fmt', 'yuv420p', '-movflags', '+faststart',
    '-c:a', 'aac', '-b:a', '192k', '-t', String(duration),
    file,
  ], { stdio: ['pipe', 'inherit', 'inherit'] })
  const done = new Promise((resolve, reject) => ffmpeg.on('close', code => (code === 0 ? resolve() : reject(new Error(`ffmpeg exited ${code}`)))))
  const started = Date.now()
  for (let i = 0; i < frames; i++) {
    await frame(page, i / fps)
    const jpeg = await shot(page, { type: 'jpeg', quality: 95 })
    if (!ffmpeg.stdin.write(jpeg)) await new Promise(r => ffmpeg.stdin.once('drain', r))
    if (i % fps === 0) process.stdout.write(`\r[${lang}] ${i}/${frames} frames, ${((Date.now() - started) / 1000).toFixed(0)} s`)
  }
  ffmpeg.stdin.end()
  await done
  await page.close()
  console.log(`\n[${lang}] wrote ${file}`)
}
await browser.close()
