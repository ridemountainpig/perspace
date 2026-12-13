// Renders the illustrated desktop wallpapers used by the intro animation and onboarding to Resources/Wallpapers/wallpaper-N.jpg.
// Only needs re-running when the design changes: node scripts/make-wallpapers.mjs
//
// Same look as the website footer (../perspace-website/src/components/Footer.tsx): a soft aurora of light colors with the
// "Perspace" wordmark in Instrument Serif, cut off by the bottom edge. Each wallpaper uses a different set of colors,
// so the illustrated desktops can be told apart. These replace the user's own wallpaper, which can live in a protected
// folder (Desktop, Documents, iCloud Drive…) where reading it would interrupt the intro with a permission prompt.
//
// Uses @resvg/resvg-js and @fontsource/instrument-serif from the website project, and sips to write JPEG.
import { execFileSync } from 'node:child_process'
import { readFile, writeFile, mkdir, rm } from 'node:fs/promises'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { inflateSync } from 'node:zlib'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const websiteDir = process.env.PERSPACE_WEBSITE ?? join(root, '..', 'perspace-website')
const require = createRequire(join(websiteDir, 'package.json'))
const { Resvg } = require('@resvg/resvg-js')

const W = 2880
const H = 1800
const outDir = join(root, 'Resources', 'Wallpapers')

// Light base color plus aurora blobs: [color, opacity, x, y, radius] with positions and radius as fractions of the width/height.
// The first set is the website footer's (orange, pink, coral, amber); the others swap in the app's workspace colors.
const wallpapers = [
  { base: '#fcf8f4', blobs: [['#f8b35d', 0.55, 0.12, 0.78, 0.55], ['#ff8aa5', 0.5, 0.78, 0.86, 0.55], ['#ef6f6c', 0.22, 0.42, 1.0, 0.45], ['#ffc56b', 0.4, 0.3, 0.6, 0.4], ['#ffe3c4', 0.6, 0.9, 0.1, 0.5]] },
  { base: '#f8f7fd', blobs: [['#8e7cf0', 0.4, 0.15, 0.82, 0.55], ['#3b8fe8', 0.3, 0.8, 0.88, 0.55], ['#e86aa6', 0.25, 0.5, 1.0, 0.45], ['#c9bcff', 0.45, 0.32, 0.55, 0.42], ['#dde9ff', 0.6, 0.9, 0.12, 0.5]] },
  { base: '#f5fbf8', blobs: [['#2fb89a', 0.38, 0.14, 0.8, 0.55], ['#3b8fe8', 0.22, 0.82, 0.86, 0.55], ['#e8b020', 0.25, 0.48, 1.0, 0.45], ['#a8e6cf', 0.5, 0.34, 0.58, 0.42], ['#e3f4d6', 0.6, 0.88, 0.1, 0.5]] },
  { base: '#fbf7f7', blobs: [['#ec5f67', 0.32, 0.16, 0.84, 0.55], ['#8e7cf0', 0.3, 0.8, 0.84, 0.55], ['#f08a3c', 0.3, 0.46, 1.0, 0.45], ['#ffc2c6', 0.5, 0.3, 0.6, 0.42], ['#efe4ff', 0.6, 0.9, 0.12, 0.5]] },
]

/** WOFF 1.0 → TrueType: each table is zlib-compressed on its own, so unpack them and rebuild the sfnt directory. */
function woffToTtf(woff) {
  const numTables = woff.readUInt16BE(12)
  const tables = []
  for (let i = 0; i < numTables; i++) {
    const at = 44 + i * 20
    const tag = woff.readUInt32BE(at)
    const offset = woff.readUInt32BE(at + 4)
    const compLength = woff.readUInt32BE(at + 8)
    const origLength = woff.readUInt32BE(at + 12)
    const checksum = woff.readUInt32BE(at + 16)
    const raw = woff.subarray(offset, offset + compLength)
    tables.push({ tag, checksum, data: compLength < origLength ? inflateSync(raw) : Buffer.from(raw) })
  }
  const header = Buffer.alloc(12 + numTables * 16)
  header.writeUInt32BE(woff.readUInt32BE(4), 0) // flavor
  header.writeUInt16BE(numTables, 4)
  const power = 2 ** Math.floor(Math.log2(numTables))
  header.writeUInt16BE(power * 16, 6)
  header.writeUInt16BE(Math.log2(power), 8)
  header.writeUInt16BE(numTables * 16 - power * 16, 10)
  let offset = header.length
  const bodies = []
  tables.forEach((t, i) => {
    const at = 12 + i * 16
    header.writeUInt32BE(t.tag, at)
    header.writeUInt32BE(t.checksum, at + 4)
    header.writeUInt32BE(offset, at + 8)
    header.writeUInt32BE(t.data.length, at + 12)
    const padded = Buffer.alloc(Math.ceil(t.data.length / 4) * 4)
    t.data.copy(padded)
    bodies.push(padded)
    offset += padded.length
  })
  return Buffer.concat([header, ...bodies])
}

/** Scales every blob's opacity: the footer's aurora sits at about this strength over a near-white page */
const softness = 0.62

function svg({ base, blobs }) {
  const gradients = blobs
    .map(([color, opacity], i) => `<radialGradient id="b${i}"><stop offset="0" stop-color="${color}" stop-opacity="${opacity * softness}"/><stop offset="1" stop-color="${color}" stop-opacity="0"/></radialGradient>`)
    .join('')
  const circles = blobs.map(([, , x, y, r], i) => `<circle cx="${x * W}" cy="${y * H}" r="${r * W}" fill="url(#b${i})"/>`).join('')
  // The wordmark: as wide as about three quarters of the screen, baseline just past the bottom edge so the letters are cut off like the footer's
  const size = W * 0.27
  const baseline = H + size * 0.1
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}">
    <defs>${gradients}
      <linearGradient id="ink" gradientUnits="userSpaceOnUse" x1="0" y1="${baseline - size * 0.72}" x2="0" y2="${baseline}">
        <stop offset="0" stop-color="#1c1c1e" stop-opacity="0.08"/><stop offset="1" stop-color="#1c1c1e" stop-opacity="0.01"/>
      </linearGradient>
    </defs>
    <rect width="${W}" height="${H}" fill="${base}"/>
    ${circles}
    <text x="${W / 2}" y="${baseline}" text-anchor="middle" font-family="Instrument Serif" font-size="${size}" letter-spacing="${-size * 0.02}" fill="url(#ink)">Perspace</text>
  </svg>`
}

const work = join(tmpdir(), `perspace-wallpapers-${process.pid}`)
await mkdir(work, { recursive: true })
await mkdir(outDir, { recursive: true })
const font = join(work, 'InstrumentSerif.ttf')
const woff = await readFile(join(websiteDir, 'node_modules/@fontsource/instrument-serif/files/instrument-serif-latin-400-normal.woff'))
await writeFile(font, woffToTtf(woff))

for (const [i, wallpaper] of wallpapers.entries()) {
  const png = new Resvg(svg(wallpaper), { font: { fontFiles: [font], loadSystemFonts: false, defaultFontFamily: 'Instrument Serif' } }).render().asPng()
  const pngPath = join(work, `wallpaper-${i + 1}.png`)
  await writeFile(pngPath, png)
  const out = join(outDir, `wallpaper-${i + 1}.jpg`)
  execFileSync('sips', ['-s', 'format', 'jpeg', '-s', 'formatOptions', '88', pngPath, '--out', out], { stdio: 'ignore' })
  console.log(`Wrote ${out}`)
}
await rm(work, { recursive: true, force: true })
