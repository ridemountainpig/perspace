// Generated wallpapers in the style of modern macOS / Raycast wallpapers: deep base, soft glowing colour fields,
// light ribbons, a pane of fluted glass that refracts them, and fine grain. Deterministic (seeded), drawn once on a canvas.
//
// To use your own wallpapers instead, put desk-1.jpg, desk-2.jpg and desk-3.jpg (or .png) in promo/wallpapers/;
// that folder is git-ignored, so downloaded images are never committed.
(() => {
  const W = 1920
  const H = 1080

  function rng(seed) {
    let s = seed >>> 0
    return () => {
      s = (s + 0x6d2b79f5) >>> 0
      let t = s
      t = Math.imul(t ^ (t >>> 15), t | 1)
      t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
      return ((t ^ (t >>> 14)) >>> 0) / 4294967296
    }
  }

  /** Palettes: base colours (top-left → bottom-right), glow colours, ribbon colours */
  const SPECS = {
    dev: { seed: 11, base: ['#070a22', '#120a35'], glows: ['#2f5bff', '#7a3cff', '#18b4ff', '#c04dff'], ribbons: ['#7fd8ff', '#a98bff', '#ffffff'], flip: false },
    design: { seed: 23, base: ['#1c0612', '#2a0a14'], glows: ['#ff4d6d', '#ff8a4c', '#e8509e', '#ffc46b'], ribbons: ['#ffd0a8', '#ff9fc8', '#ffffff'], flip: true },
    personal: { seed: 37, base: ['#03141a', '#062118'], glows: ['#10c79a', '#3fd46f', '#0ea5e9', '#b9f04a'], ribbons: ['#b8ffe6', '#9ae6ff', '#ffffff'], flip: false },
    backdrop: { seed: 51, base: ['#0d0b1e', '#1a1026'], glows: ['#6b4cff', '#e8509e', '#2f7bff', '#ff8a4c'], ribbons: ['#d7c8ff', '#ffc8e0', '#ffffff'], flip: true },
  }

  function draw(spec) {
    const r = rng(spec.seed)
    const canvas = document.createElement('canvas')
    canvas.width = W
    canvas.height = H
    const ctx = canvas.getContext('2d')

    // Base
    const base = ctx.createLinearGradient(0, 0, W, H)
    base.addColorStop(0, spec.base[0])
    base.addColorStop(1, spec.base[1])
    ctx.fillStyle = base
    ctx.fillRect(0, 0, W, H)

    // Soft colour fields
    ctx.save()
    ctx.filter = 'blur(110px)'
    ctx.globalCompositeOperation = 'lighter'
    const spots = [[0.78, 0.25, 0.42], [0.25, 0.8, 0.38], [0.55, 0.62, 0.3], [0.12, 0.18, 0.22]]
    spots.forEach(([x, y, size], i) => {
      const cx = (spec.flip ? 1 - x : x) * W + (r() - 0.5) * 160
      const cy = y * H + (r() - 0.5) * 120
      ctx.globalAlpha = i === 3 ? 0.55 : 0.8
      ctx.fillStyle = spec.glows[i]
      ctx.beginPath()
      ctx.ellipse(cx, cy, size * W * 0.75, size * H * 0.75, r() * Math.PI, 0, Math.PI * 2)
      ctx.fill()
    })
    ctx.restore()

    // Light ribbons: a wide blurred glow plus a thin bright core, sweeping across the frame
    const ribbon = (i, width, blur, alpha, color) => {
      const rr = rng(spec.seed * 100 + i)
      const y0 = H * (0.25 + 0.5 * rr())
      const pts = [[-0.1 * W, y0], [W * 0.3, H * (0.1 + 0.8 * rr())], [W * 0.65, H * (0.1 + 0.8 * rr())], [W * 1.1, H * (0.2 + 0.6 * rr())]]
      if (spec.flip) pts.forEach(p => { p[0] = W - p[0] })
      ctx.save()
      ctx.globalCompositeOperation = 'lighter'
      ctx.filter = `blur(${blur}px)`
      ctx.globalAlpha = alpha
      ctx.strokeStyle = color
      ctx.lineWidth = width
      ctx.lineCap = 'round'
      ctx.beginPath()
      ctx.moveTo(...pts[0])
      ctx.bezierCurveTo(...pts[1], ...pts[2], ...pts[3])
      ctx.stroke()
      ctx.restore()
    }
    for (let i = 0; i < 3; i++) {
      ribbon(i, 150, 70, 0.55, spec.glows[i % spec.glows.length])
      ribbon(i, 26, 14, 0.5, spec.ribbons[i % 2])
      ribbon(i, 4, 2, 0.55, spec.ribbons[2])
    }

    // Fluted glass: vertical flutes, each refracting (magnifying and shifting) what is behind it, with a lit edge
    const src = document.createElement('canvas')
    src.width = W
    src.height = H
    src.getContext('2d').drawImage(canvas, 0, 0)
    const flute = 56
    const bandStart = spec.flip ? 0 : W * 0.42
    const bandEnd = spec.flip ? W * 0.58 : W
    for (let x = bandStart; x < bandEnd; x += flute) {
      const sw = flute * 1.9
      const sx = Math.min(W - sw, Math.max(0, x - flute * 0.45))
      ctx.drawImage(src, sx, 0, sw, H, x, 0, flute, H)
      const shade = ctx.createLinearGradient(x, 0, x + flute, 0)
      shade.addColorStop(0, 'rgba(255,255,255,0.10)')
      shade.addColorStop(0.12, 'rgba(255,255,255,0.03)')
      shade.addColorStop(0.7, 'rgba(0,0,0,0)')
      shade.addColorStop(1, 'rgba(0,0,0,0.22)')
      ctx.fillStyle = shade
      ctx.fillRect(x, 0, flute, H)
    }
    // Soften the edge where the glass begins
    const edgeX = spec.flip ? bandEnd : bandStart
    const edge = ctx.createLinearGradient(edgeX - 90, 0, edgeX + 90, 0)
    edge.addColorStop(0, 'rgba(255,255,255,0)')
    edge.addColorStop(0.5, 'rgba(255,255,255,0.10)')
    edge.addColorStop(1, 'rgba(255,255,255,0)')
    ctx.fillStyle = edge
    ctx.fillRect(edgeX - 90, 0, 180, H)

    // Vignette
    const vig = ctx.createRadialGradient(W / 2, H / 2, H * 0.3, W / 2, H / 2, W * 0.75)
    vig.addColorStop(0, 'rgba(0,0,0,0)')
    vig.addColorStop(1, 'rgba(0,0,0,0.35)')
    ctx.fillStyle = vig
    ctx.fillRect(0, 0, W, H)

    // Fine grain
    const img = ctx.getImageData(0, 0, W, H)
    const d = img.data
    const g = rng(spec.seed + 999)
    for (let i = 0; i < d.length; i += 4) {
      const n = (g() - 0.5) * 14
      d[i] += n; d[i + 1] += n; d[i + 2] += n
    }
    ctx.putImageData(img, 0, 0)
    return canvas.toDataURL('image/jpeg', 0.95)
  }

  /** Loads promo/wallpapers/<name>.jpg or .png if present */
  function local(name) {
    const tryLoad = src => new Promise(resolve => {
      const img = new Image()
      img.onload = () => resolve(src)
      img.onerror = () => resolve(null)
      img.src = src
    })
    return tryLoad(`wallpapers/${name}.jpg`).then(found => found || tryLoad(`wallpapers/${name}.png`))
  }

  /** Resolves to { dev, design, personal, backdrop } image URLs */
  window.PROMO_WALLPAPERS = async () => {
    const out = {}
    const files = { dev: 'desk-1', design: 'desk-2', personal: 'desk-3', backdrop: 'backdrop' }
    for (const [key, file] of Object.entries(files)) {
      out[key] = (await local(file)) || draw(SPECS[key])
    }
    return out
  }
})()
