// Renders the DMG installer background to Resources/DMG/background.png and background@2x.png (640×420 points).
// Only needs re-running when the design changes: node scripts/make-dmg-background.mjs
// With --preview <applications-icon.png>, also writes build/dmg-preview.png with both icons drawn in, to check the layout.
//
// A Mission Control scene in the README banner's colors (scripts/make-banner.mjs): desktop thumbnails around
// Perspace, with Applications below. Finder draws the real icons,
// so the icon positions here must match APP_Y / APPS_Y / CENTER_X in scripts/make-dmg.sh.
//
// Uses @resvg/resvg-js from the website project (../perspace-website) and macOS system fonts.
import { readFile, writeFile, mkdir } from 'node:fs/promises'
import { existsSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const websiteDir = process.env.PERSPACE_WEBSITE ?? join(root, '..', 'perspace-website')
const require = createRequire(join(websiteDir, 'package.json'))
const { Resvg } = require('@resvg/resvg-js')

const W = 440
const H = 580
const font = 'Helvetica Neue'

// Icon centers and size in Finder (keep in sync with scripts/make-dmg.sh). Finder centers each label
// about LABEL_DY below the icon center.
const CX = W / 2
const APP_Y = 244
const APPS_Y = 460
const ICON = 128
const LABEL_DY = 83

// Mission Control style desktop thumbnails, in the workspace colors from the README banner
const THUMB = { w: 132, h: 84, r: 11, gap: 16 }
const desktops = {
  purple: { color: '#9D6FE0', tint: ['#e9defb', '#f5f0fd'], name: 'Research' },
  blue: { color: '#3B8FE8', tint: ['#dbe9fb', '#eef4fd'], name: 'Development' },
  orange: { color: '#F08A3C', tint: ['#fde3cf', '#fdf1e7'], name: 'Design' },
  green: { color: '#2FB89A', tint: ['#d3f1e9', '#ebf8f4'], name: 'Writing' },
  pink: { color: '#FF5E7E', tint: ['#ffdbe3', '#fff0f3'], name: 'Personal' },
}

/** One desktop thumbnail: tinted wallpaper, a menu bar, and two small windows. */
function thumb(cx, cy, id, label) {
  const d = desktops[id]
  const { w, h, r } = THUMB
  const x = cx - w / 2
  const y = cy - h / 2
  return `<g>
    <rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" fill="url(#tint-${id})" filter="url(#thumb-shadow)"/>
    <rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" fill="none" stroke="#fff" stroke-opacity="0.9" stroke-width="1"/>
    <rect x="${x + 0.5}" y="${y + 0.5}" width="${w - 1}" height="7" rx="0" fill="#fff" fill-opacity="0.55" clip-path="url(#clip-${Math.round(cx)}-${Math.round(cy)})"/>
    <clipPath id="clip-${Math.round(cx)}-${Math.round(cy)}"><rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}"/></clipPath>
    <rect x="${x + 12}" y="${y + 17}" width="${w * 0.5}" height="${h * 0.56}" rx="4" fill="#fff" fill-opacity="0.92" filter="url(#mini-shadow)"/>
    <rect x="${x + 17}" y="${y + 22}" width="${w * 0.2}" height="4" rx="2" fill="${d.color}" fill-opacity="0.7"/>
    <rect x="${x + 17}" y="${y + 31}" width="${w * 0.36}" height="2.5" rx="1.25" fill="#000" fill-opacity="0.1"/>
    <rect x="${x + 17}" y="${y + 37}" width="${w * 0.3}" height="2.5" rx="1.25" fill="#000" fill-opacity="0.1"/>
    <rect x="${x + w * 0.46}" y="${y + 30}" width="${w * 0.42}" height="${h * 0.5}" rx="4" fill="#fff" fill-opacity="0.96" filter="url(#mini-shadow)"/>
    <rect x="${x + w * 0.46 + 5}" y="${y + 35}" width="${w * 0.14}" height="4" rx="2" fill="${d.color}" fill-opacity="0.55"/>
    <rect x="${x + w * 0.46 + 5}" y="${y + 44}" width="${w * 0.3}" height="2.5" rx="1.25" fill="#000" fill-opacity="0.1"/>
    ${label ? `<text x="${cx}" y="${y + h + 17}" text-anchor="middle" font-family="${font}" font-size="10.5" font-weight="500"
          fill="#1d1d1f" fill-opacity="0.45">${d.name}</text>` : ''}
  </g>`
}

/** The Spaces bar along the top, cropped at both edges, and the two desktops beside Perspace (staggered like keyboard rows). */
function scene() {
  const step = THUMB.w + THUMB.gap
  const row = ['purple', 'blue', 'orange', 'green']
  let out = row.map((id, i) => thumb(CX + (i - 1.5) * step, 76, id, true)).join('')
  const side = ICON / 2 + THUMB.gap + THUMB.w / 2 + 6
  out += thumb(CX - side, APP_Y - 8, 'pink', false)
  out += thumb(CX + side, APP_Y - 8, 'blue', false)
  return out
}

/** Space tiles falling from Perspace toward Applications, brightening as they go. */
function drop() {
  const tiles = [['orange', 0.35], ['pink', 0.65], ['purple', 1]]
  const tw = 15
  const th = 10.5
  return tiles.map(([id, o], i) => {
    const y = 356 + i * 17
    return `<rect x="${CX - tw / 2}" y="${y}" width="${tw}" height="${th}" rx="3" fill="url(#tile-${id})" opacity="${o}"
            filter="url(#tile-shadow)"/>`
  }).join('')
}

function svg(preview) {
  return `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0.6" y2="1">
      <stop offset="0" stop-color="#fde3cf"/>
      <stop offset="0.5" stop-color="#fbdde5"/>
      <stop offset="1" stop-color="#e4d9fa"/>
    </linearGradient>
    <radialGradient id="glow1" cx="0.1" cy="0" r="0.7">
      <stop offset="0" stop-color="#ffcfa6" stop-opacity="0.9"/>
      <stop offset="1" stop-color="#ffcfa6" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glow2" cx="0.95" cy="0.25" r="0.6">
      <stop offset="0" stop-color="#ffbfd1" stop-opacity="0.8"/>
      <stop offset="1" stop-color="#ffbfd1" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="spot" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0" stop-color="#fff" stop-opacity="0.75"/>
      <stop offset="1" stop-color="#fff" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="floor" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#f7f1fb" stop-opacity="0"/>
      <stop offset="0.28" stop-color="#f7f1fb" stop-opacity="0.82"/>
      <stop offset="1" stop-color="#efe8fb" stop-opacity="0.95"/>
    </linearGradient>
    <linearGradient id="vignette" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#fbe3dc" stop-opacity="0.85"/>
      <stop offset="0.16" stop-color="#fbe3dc" stop-opacity="0"/>
      <stop offset="0.84" stop-color="#f6dcea" stop-opacity="0"/>
      <stop offset="1" stop-color="#f6dcea" stop-opacity="0.85"/>
    </linearGradient>
    ${Object.entries(desktops).map(([id, d]) => `<linearGradient id="tint-${id}" x1="0" y1="0" x2="0.4" y2="1">
      <stop offset="0" stop-color="${d.tint[0]}"/><stop offset="1" stop-color="${d.tint[1]}"/></linearGradient>`).join('')}
    <linearGradient id="tile-orange" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFC47A"/><stop offset="1" stop-color="#F08A3C"/>
    </linearGradient>
    <linearGradient id="tile-pink" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FF9DB1"/><stop offset="1" stop-color="#FF5E7E"/>
    </linearGradient>
    <linearGradient id="tile-purple" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#DDA6EC"/><stop offset="1" stop-color="#C36FD6"/>
    </linearGradient>
    <filter id="thumb-shadow" x="-20%" y="-20%" width="140%" height="160%">
      <feDropShadow dx="0" dy="4" stdDeviation="6" flood-color="#5a3d6e" flood-opacity="0.13"/>
    </filter>
    <filter id="mini-shadow" x="-20%" y="-20%" width="140%" height="160%">
      <feDropShadow dx="0" dy="1" stdDeviation="1.5" flood-color="#5a3d6e" flood-opacity="0.14"/>
    </filter>
    <filter id="tile-shadow" x="-40%" y="-40%" width="180%" height="200%">
      <feDropShadow dx="0" dy="1.5" stdDeviation="1.5" flood-color="#5a3d6e" flood-opacity="0.2"/>
    </filter>
  </defs>

  <rect width="${W}" height="${H}" fill="url(#bg)"/>
  <rect width="${W}" height="${H}" fill="url(#glow1)"/>
  <rect width="${W}" height="${H}" fill="url(#glow2)"/>
  <ellipse cx="${CX}" cy="${APP_Y}" rx="150" ry="120" fill="url(#spot)"/>

  ${scene()}
  <rect width="${W}" height="${H}" fill="url(#vignette)"/>
  <rect y="${APP_Y + 30}" width="${W}" height="${H - APP_Y - 30}" fill="url(#floor)"/>
  ${drop()}
  ${preview ? `
  <image href="${preview.app}" x="${CX - ICON / 2}" y="${APP_Y - ICON / 2}" width="${ICON}" height="${ICON}"/>
  <image href="${preview.apps}" x="${CX - ICON / 2}" y="${APPS_Y - ICON / 2}" width="${ICON}" height="${ICON}"/>
  <text x="${CX}" y="${APP_Y + LABEL_DY + 5}" text-anchor="middle" font-family="${font}" font-size="13" fill="#1d1d1f">Perspace</text>
  <text x="${CX}" y="${APPS_Y + LABEL_DY + 5}" text-anchor="middle" font-family="${font}" font-size="13" fill="#1d1d1f">Applications</text>` : ''}
</svg>`
}

function render(source, width) {
  const fontFiles = ['/System/Library/Fonts/HelveticaNeue.ttc'].filter((f) => existsSync(f))
  return new Resvg(source, {
    fitTo: { mode: 'width', value: width },
    font: { fontFiles, loadSystemFonts: false, defaultFontFamily: font },
  }).render().asPng()
}

const outDir = join(root, 'Resources/DMG')
await mkdir(outDir, { recursive: true })
for (const [scale, name] of [[1, 'background.png'], [2, 'background@2x.png']]) {
  await writeFile(join(outDir, name), render(svg(null), W * scale))
  console.log(`Resources/DMG/${name} (${W * scale}×${H * scale})`)
}

const previewIdx = process.argv.indexOf('--preview')
if (previewIdx !== -1) {
  const dataURL = async (p) => `data:image/png;base64,${(await readFile(p)).toString('base64')}`
  const preview = {
    app: await dataURL(join(root, 'Resources/icon-1024.png')),
    apps: await dataURL(process.argv[previewIdx + 1]),
  }
  await mkdir(join(root, 'build'), { recursive: true })
  await writeFile(join(root, 'build/dmg-preview.png'), render(svg(preview), W * 2))
  console.log('build/dmg-preview.png')
}
