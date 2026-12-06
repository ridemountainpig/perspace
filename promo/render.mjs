// Renders the promo video frame by frame with headless Chromium, then encodes it with ffmpeg.
//
//   node render.mjs                         all three languages → out/perspace-promo-<lang>.mp4
//   node render.mjs --lang en --fps 60      one language, 60 fps
//   node render.mjs --stills 3,8,12.5       PNG stills of a few moments (all languages) → out/stills/
//
// Needs ffmpeg on PATH and the music from `python3 make-music.py` (out/music.wav); without it the video is silent.
// Set CHROMIUM_PATH to use a Chromium other than Playwright's own.
import { spawn } from 'node:child_process'
import { existsSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { chromium } from 'playwright'

const here = dirname(fileURLToPath(import.meta.url))
const args = process.argv.slice(2)
const opt = (name, fallback) => {
  const i = args.indexOf(`--${name}`)
  if (i < 0) return fallback
  const value = args[i + 1]
  return value === undefined || value.startsWith('--') ? '' : value
}
const langs = (opt('lang', '') || 'zh-Hant,en,ja').split(',')
const fps = Number(opt('fps', '') || 30)
const stills = opt('stills', null)
const out = join(here, 'out')
mkdirSync(out, { recursive: true })

const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM_PATH || undefined,
  args: ['--allow-file-access-from-files', '--font-render-hinting=none'],
})

async function open(lang) {
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 1 })
  page.on('pageerror', e => console.error(`[${lang}]`, e.message))
  await page.goto(`${pathToFileURL(join(here, 'promo.html'))}?lang=${lang}&render`)
  await page.evaluate(() => window.PROMO.ready)
  return page
}

const frame = (page, t) => page.evaluate(t => window.PROMO.renderFrame(t), t)
const stage = page => page.locator('#stage')

if (stills !== null) {
  const times = stills ? stills.split(',').map(Number) : [0.8, 1.5, 2.9, 4.4, 5.8, 6.6, 8.6, 10.2, 11.4, 12.4, 14.4, 15.4, 16.8, 18.0, 19.8, 20.4, 21.8, 23.6, 24.6, 26.5]
  mkdirSync(join(out, 'stills'), { recursive: true })
  for (const lang of langs) {
    const page = await open(lang)
    for (const t of times) {
      await frame(page, t)
      await stage(page).screenshot({ path: join(out, 'stills', `${lang}-${t.toFixed(2)}.png`) })
    }
    await page.close()
    console.log(`stills: ${lang}`)
  }
  await browser.close()
  process.exit(0)
}

const music = join(out, 'music.wav')
if (!existsSync(music)) console.warn('out/music.wav not found (run python3 make-music.py); rendering without sound')

for (const lang of langs) {
  const page = await open(lang)
  const duration = await page.evaluate(() => window.PROMO.duration)
  const frames = Math.round(duration * fps)
  const file = join(out, `perspace-promo-${lang}.mp4`)
  const ffmpeg = spawn('ffmpeg', [
    '-y', '-loglevel', 'error',
    '-f', 'image2pipe', '-framerate', String(fps), '-c:v', 'mjpeg', '-i', '-',
    ...(existsSync(music) ? ['-i', music] : []),
    '-c:v', 'libx264', '-preset', 'slow', '-crf', '17', '-pix_fmt', 'yuv420p', '-movflags', '+faststart',
    ...(existsSync(music) ? ['-c:a', 'aac', '-b:a', '192k', '-shortest'] : []),
    file,
  ], { stdio: ['pipe', 'inherit', 'inherit'] })
  const done = new Promise((resolve, reject) => ffmpeg.on('close', code => (code === 0 ? resolve() : reject(new Error(`ffmpeg exited ${code}`)))))
  const started = Date.now()
  for (let i = 0; i < frames; i++) {
    await frame(page, i / fps)
    const jpeg = await stage(page).screenshot({ type: 'jpeg', quality: 95 })
    if (!ffmpeg.stdin.write(jpeg)) await new Promise(r => ffmpeg.stdin.once('drain', r))
    if (i % fps === 0) process.stdout.write(`\r[${lang}] ${i}/${frames} frames, ${((Date.now() - started) / 1000).toFixed(0)} s`)
  }
  ffmpeg.stdin.end()
  await done
  await page.close()
  console.log(`\n[${lang}] wrote ${file}`)
}
await browser.close()
