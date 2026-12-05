// Renders the README banner to docs/banner.png (2560×800, shown at 1280×400).
// Only needs re-running when the design or copy changes: node scripts/make-banner.mjs
//
// Uses @resvg/resvg-js from the website project (../perspace-website) and macOS system fonts,
// so run it on a Mac with the website's dependencies installed (pnpm install there).
import { readFile, writeFile, mkdir } from 'node:fs/promises'
import { existsSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const websiteDir = process.env.PERSPACE_WEBSITE ?? join(root, '..', 'perspace-website')
const require = createRequire(join(websiteDir, 'package.json'))
const { Resvg } = require('@resvg/resvg-js')

const W = 1280
const H = 400
const SCALE = 2

const icon = `data:image/png;base64,${(await readFile(join(root, 'Resources/icon-1024.png'))).toString('base64')}`
const font = 'Helvetica Neue'

/** Rough text width for Helvetica Neue semibold at the given size. */
const textWidth = (s, size) => s.length * size * 0.6

const BAR = 20

/** Window chrome shared by every mock: rounded card, traffic lights, workspace name pill. */
function chrome(x, y, w, h, color, name) {
  const pillW = Math.round(textWidth(name, 10) + 20)
  const pillX = x + w - 9 - pillW
  const cy = y + BAR / 2
  return `
    <rect x="${x}" y="${y}" width="${w}" height="${h}" rx="9" fill="#fbfafc" filter="url(#shadow)"/>
    <rect x="${x}" y="${y}" width="${w}" height="${h}" rx="9" fill="none" stroke="#000" stroke-opacity="0.08"/>
    <path d="M${x} ${y + BAR}H${x + w}" stroke="#000" stroke-opacity="0.06"/>
    <circle cx="${x + 12}" cy="${cy}" r="3.3" fill="#ff5f57"/>
    <circle cx="${x + 23}" cy="${cy}" r="3.3" fill="#febc2e"/>
    <circle cx="${x + 34}" cy="${cy}" r="3.3" fill="#28c840"/>
    <rect x="${pillX}" y="${cy - 7.5}" width="${pillW}" height="15" rx="7.5" fill="${color}" fill-opacity="0.16"/>
    <circle cx="${pillX + 8.5}" cy="${cy}" r="2.5" fill="${color}"/>
    <text x="${pillX + 14}" y="${cy + 3.5}" font-family="${font}" font-size="10" font-weight="600" fill="${color}">${name}</text>`
}

/** Tinted sidebar with a few folder entries; returns its width. */
function sidebar(x, y, w, h, color) {
  const side = Math.round(w * 0.27)
  let out = `<path d="M${x + 0.5} ${y + BAR}H${x + side}V${y + h - 0.5}H${x + 9.5}a9 9 0 0 1 -9 -9z" fill="${color}" fill-opacity="0.10"/>`
  for (let i = 0; i < 4; i++) {
    const ry = y + BAR + 10 + i * 14
    out += `<rect x="${x + 8}" y="${ry}" width="7" height="7" rx="2" fill="${color}" fill-opacity="${i === 0 ? 0.9 : 0.42}"/>
      <rect x="${x + 19}" y="${ry + 1.5}" width="${Math.max(8, side - 28 - (i % 3) * 5)}" height="4" rx="2" fill="#000" fill-opacity="${i === 0 ? 0.22 : 0.13}"/>`
  }
  return { side, svg: out }
}

/** List view: sidebar + rows with name and date columns. */
function listWindow(x, y, w, h, color, name) {
  const { side, svg: sb } = sidebar(x, y, w, h, color)
  let out = chrome(x, y, w, h, color, name) + sb
  const left = x + side + 6
  const right = x + w - 6
  const rowH = 14
  out += `<rect x="${left + 6}" y="${y + BAR + 7}" width="22" height="3.5" rx="1.75" fill="#000" fill-opacity="0.10"/>
    <rect x="${right - 24}" y="${y + BAR + 7}" width="16" height="3.5" rx="1.75" fill="#000" fill-opacity="0.10"/>
    <path d="M${left} ${y + BAR + 15}H${right}" stroke="#000" stroke-opacity="0.05"/>`
  const rows = Math.floor((h - BAR - 24) / rowH)
  for (let i = 0; i < rows; i++) {
    const ry = y + BAR + 19 + i * rowH
    const folder = i < 2
    if (i === 1) out += `<rect x="${left}" y="${ry}" width="${right - left}" height="${rowH - 1}" rx="3.5" fill="${color}" fill-opacity="0.15"/>`
    out += `<rect x="${left + 6}" y="${ry + 3.5}" width="7" height="6" rx="1.5" fill="${folder ? color : '#9aa0a6'}" fill-opacity="${folder ? 0.85 : 0.5}"/>
      <rect x="${left + 17}" y="${ry + 4.5}" width="${(right - left - 60) * (0.55 + ((i * 37) % 31) / 90)}" height="4" rx="2" fill="#000" fill-opacity="0.15"/>
      <rect x="${right - 24}" y="${ry + 4.5}" width="16" height="4" rx="2" fill="#000" fill-opacity="0.08"/>`
  }
  return out
}

/** Icon view: sidebar + a grid of image thumbnails. */
function gridWindow(x, y, w, h, color, name) {
  const { side, svg: sb } = sidebar(x, y, w, h, color)
  let out = chrome(x, y, w, h, color, name) + sb
  const cols = 3
  const gapX = 10
  const left = x + side + 12
  const cw = x + w - 12 - left
  const tile = (cw - gapX * (cols - 1)) / cols
  const tileH = Math.round(tile * 0.74)
  const step = tileH + 17
  const rows = Math.floor((h - BAR - 10) / step)
  const top = y + BAR + (h - BAR - rows * step) / 2 + 3
  const hues = [
    ['#ffd6b8', '#f7a76c'], ['#ffd0dc', '#ef8aa6'], ['#d9d2ff', '#9d8cf0'],
    ['#cfeaff', '#7fb8ec'], ['#d6f3e4', '#7fcfa6'], ['#fff0c2', '#f3c64f'],
  ]
  for (let r = 0; r < rows; r++) {
    for (let c = 0; c < cols; c++) {
      const i = r * cols + c
      const tx = left + c * (tile + gapX)
      const ty = top + r * step
      const [a, b] = hues[i % hues.length]
      if (i === 1) out += `<rect x="${tx - 4}" y="${ty - 4}" width="${tile + 8}" height="${tileH + 18}" rx="6" fill="${color}" fill-opacity="0.15"/>`
      out += `<defs><linearGradient id="t${i}-${Math.round(x)}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${a}"/><stop offset="1" stop-color="${b}"/></linearGradient>
        <clipPath id="c${i}-${Math.round(x)}"><rect x="${tx}" y="${ty}" width="${tile}" height="${tileH}" rx="3.5"/></clipPath></defs>
        <g clip-path="url(#c${i}-${Math.round(x)})">
          <rect x="${tx}" y="${ty}" width="${tile}" height="${tileH}" fill="url(#t${i}-${Math.round(x)})"/>
          <circle cx="${tx + tile * 0.72}" cy="${ty + tileH * 0.3}" r="${tileH * 0.12}" fill="#fff" fill-opacity="0.8"/>
          <path d="M${tx} ${ty + tileH}L${tx + tile * 0.35} ${ty + tileH * 0.5}L${tx + tile * 0.55} ${ty + tileH * 0.72}L${tx + tile * 0.72} ${ty + tileH * 0.58}L${tx + tile} ${ty + tileH}z" fill="#fff" fill-opacity="0.45"/>
        </g>
        <rect x="${tx}" y="${ty}" width="${tile}" height="${tileH}" rx="3.5" fill="none" stroke="#000" stroke-opacity="0.06"/>
        <rect x="${tx + tile * 0.18}" y="${ty + tileH + 6}" width="${tile * 0.64}" height="4" rx="2" fill="${i === 1 ? color : '#000'}" fill-opacity="${i === 1 ? 0.7 : 0.15}"/>`
    }
  }
  return out
}

/** Split view without sidebar: a document list on the left, a Quick Look-style preview on the right. */
function splitWindow(x, y, w, h, color, name) {
  let out = chrome(x, y, w, h, color, name)
  const mid = x + Math.round(w * 0.46)
  out += `<path d="M${mid} ${y + BAR}V${y + h}" stroke="#000" stroke-opacity="0.07"/>`
  const rowH = 14
  const rows = Math.floor((h - BAR - 12) / rowH)
  for (let i = 0; i < rows; i++) {
    const ry = y + BAR + 7 + i * rowH
    if (i === 0) out += `<rect x="${x + 5}" y="${ry}" width="${mid - x - 10}" height="${rowH - 1}" rx="3.5" fill="${color}" fill-opacity="0.15"/>`
    out += `<path d="M${x + 11} ${ry + 3}h4.5l2.5 2.5v5h-7z" fill="${i === 0 ? color : '#9aa0a6'}" fill-opacity="${i === 0 ? 0.85 : 0.5}"/>
      <rect x="${x + 22}" y="${ry + 4.5}" width="${(mid - x - 36) * (0.5 + ((i * 29) % 37) / 80)}" height="4" rx="2" fill="#000" fill-opacity="0.15"/>`
  }
  const px = mid + 10
  const pw = x + w - 10 - px
  const py = y + BAR + 9
  const ph = h - BAR - 18
  out += `<rect x="${px}" y="${py}" width="${pw}" height="${ph}" rx="4" fill="#fff" stroke="#000" stroke-opacity="0.07"/>
    <rect x="${px + 8}" y="${py + 9}" width="${pw * 0.55}" height="5.5" rx="2.75" fill="${color}" fill-opacity="0.75"/>`
  const lines = Math.floor((ph - 30) / 9)
  for (let i = 0; i < lines; i++) {
    const lw = i === lines - 1 || i === 2 ? 0.5 : 0.82 - ((i * 13) % 9) / 100
    out += `<rect x="${px + 8}" y="${py + 23 + i * 9 + (i > 2 ? 4 : 0)}" width="${(pw - 16) * lw}" height="3.5" rx="1.75" fill="#000" fill-opacity="0.12"/>`
  }
  return out
}

const layouts = { list: listWindow, grid: gridWindow, split: splitWindow }

/** One desktop (Space): a soft rounded screen with its own workspace window inset evenly on every side. */
function desktop(index, x, y, w, h, active) {
  const { color, label, name, layout } = desktops[index]
  const pad = active ? 20 : 16
  return `
    <g>
      <rect x="${x}" y="${y}" width="${w}" height="${h}" rx="16" fill="url(#screen-${index})"
            stroke="${active ? '#ffffff' : '#000'}" stroke-opacity="${active ? 1 : 0.06}" stroke-width="${active ? 3 : 1}"
            filter="url(#${active ? 'lift' : 'soft'})"/>
      ${layouts[layout](x + pad, y + pad, w - pad * 2, h - pad * 2, color, name)}
      <text x="${x + w / 2}" y="${y + h + 26}" text-anchor="middle" font-family="${font}" font-size="13"
            font-weight="${active ? 700 : 500}" fill="#1d1d1f" fill-opacity="${active ? 0.75 : 0.45}">${label}</text>
    </g>`
}

const desktops = [
  { color: '#3B8FE8', label: 'Desktop 1', name: 'Development', layout: 'list', tint: ['#dbe9fb', '#eef4fd'] },
  { color: '#F08A3C', label: 'Desktop 2', name: 'Design', layout: 'grid', tint: ['#fde3cf', '#fdf1e7'] },
  { color: '#2FB89A', label: 'Desktop 3', name: 'Writing', layout: 'split', tint: ['#d3f1e9', '#ebf8f4'] },
]

const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#fde6d2"/>
      <stop offset="0.45" stop-color="#fbe0e6"/>
      <stop offset="1" stop-color="#e6dcfa"/>
    </linearGradient>
    <radialGradient id="glow1" cx="0.12" cy="0.1" r="0.5">
      <stop offset="0" stop-color="#ffd3ad" stop-opacity="0.9"/>
      <stop offset="1" stop-color="#ffd3ad" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glow2" cx="0.85" cy="0.05" r="0.45">
      <stop offset="0" stop-color="#ffc2d4" stop-opacity="0.85"/>
      <stop offset="1" stop-color="#ffc2d4" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glow3" cx="0.7" cy="1" r="0.55">
      <stop offset="0" stop-color="#d9c8ff" stop-opacity="0.9"/>
      <stop offset="1" stop-color="#d9c8ff" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="headline" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#F08A3C"/>
      <stop offset="0.5" stop-color="#EF6F6C"/>
      <stop offset="1" stop-color="#C36FD6"/>
    </linearGradient>
    ${desktops.map((d, i) => `<linearGradient id="screen-${i}" x1="0" y1="0" x2="0.4" y2="1">
      <stop offset="0" stop-color="${d.tint[0]}"/><stop offset="1" stop-color="${d.tint[1]}"/></linearGradient>`).join('')}
    <filter id="shadow" x="-20%" y="-20%" width="140%" height="150%">
      <feDropShadow dx="0" dy="4" stdDeviation="6" flood-color="#5a3d6e" flood-opacity="0.16"/>
    </filter>
    <filter id="soft" x="-20%" y="-20%" width="140%" height="150%">
      <feDropShadow dx="0" dy="6" stdDeviation="10" flood-color="#5a3d6e" flood-opacity="0.12"/>
    </filter>
    <filter id="lift" x="-20%" y="-20%" width="140%" height="150%">
      <feDropShadow dx="0" dy="14" stdDeviation="18" flood-color="#5a3d6e" flood-opacity="0.24"/>
    </filter>
  </defs>

  <rect width="${W}" height="${H}" fill="url(#bg)"/>
  <rect width="${W}" height="${H}" fill="url(#glow1)"/>
  <rect width="${W}" height="${H}" fill="url(#glow2)"/>
  <rect width="${W}" height="${H}" fill="url(#glow3)"/>

  <image href="${icon}" x="64" y="62" width="76" height="76"/>
  <text x="152" y="113" font-family="${font}" font-size="38" font-weight="700" fill="#1d1d1f" letter-spacing="-0.5">Perspace</text>

  <text x="72" y="208" font-family="${font}" font-size="50" font-weight="700" fill="#1d1d1f" letter-spacing="-1.2">Every desktop,</text>
  <text x="72" y="266" font-family="${font}" font-size="50" font-weight="700" fill="url(#headline)" letter-spacing="-1.2">its own workspace.</text>
  <text x="74" y="322" font-family="${font}" font-size="18" fill="#1d1d1f" fill-opacity="0.58">A folder workspace for every macOS Space, restored after restart.</text>

  ${desktop(0, 594, 113, 212, 160, false)}
  ${desktop(2, 1046, 113, 212, 160, false)}
  ${desktop(1, 794, 80, 264, 206, true)}
</svg>`

const fontFiles = ['/System/Library/Fonts/HelveticaNeue.ttc'].filter((f) => existsSync(f))
const png = new Resvg(svg, {
  fitTo: { mode: 'width', value: W * SCALE },
  font: { fontFiles, loadSystemFonts: false, defaultFontFamily: font },
}).render().asPng()

await mkdir(join(root, 'docs'), { recursive: true })
await writeFile(join(root, 'docs/banner.png'), png)
console.log(`docs/banner.png (${W * SCALE}×${H * SCALE})`)
