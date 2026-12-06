// Generated wallpapers matching the Perspace website: a soft pink–peach glow on white with a large serif "Perspace"
// cropped by the bottom edge, with the glow placed a little differently on each desktop.
// halftone(), liquid() and bars() are alternatives kept for reference.
// Deterministic, drawn once on a canvas at 1920×1080.
//
// To use your own wallpapers instead, put desk-1, desk-2, desk-3 and backdrop (.jpg or .png) in promo/wallpapers/;
// that folder is git-ignored, so downloaded images are never committed.
(() => {
  const W = 1920
  const H = 1080
  /** Sampled from Resources/icon-1024.png */
  const AMBER = [253, 198, 122]
  const PINK = [253, 144, 166]
  const LILAC = [196, 170, 255]
  const BASE = '#09090b'
  const rgb = (c, a = 1) => `rgba(${c[0]},${c[1]},${c[2]},${a})`
  const mixC = (a, b, t) => a.map((v, i) => Math.round(v + (b[i] - v) * t))

  function canvas() {
    const c = document.createElement('canvas')
    c.width = W
    c.height = H
    return [c, c.getContext('2d')]
  }

  function grain(ctx, amount, seed) {
    let s = seed
    const rand = () => { s = (s * 16807) % 2147483647; return s / 2147483647 }
    const img = ctx.getImageData(0, 0, W, H)
    const d = img.data
    for (let i = 0; i < d.length; i += 4) {
      const n = (rand() - 0.5) * amount
      d[i] += n; d[i + 1] += n; d[i + 2] += n
    }
    ctx.putImageData(img, 0, 0)
  }

  /** A soft diagonal band (down to the right), as used by the halftone and the bars */
  function band(ctx, cx, cy, length, width, angle) {
    ctx.save()
    ctx.translate(cx, cy)
    ctx.rotate(angle)
    ctx.beginPath()
    ctx.roundRect(-length / 2, -width / 2, length, width, width / 2)
    ctx.restore()
  }

  // MARK: Website style (default): a soft pink–peach glow on white, with "Perspace" set large in a serif, cropped by the bottom edge

  function site({ glow = [[0.28, 0.55, 0.36, [240, 204, 206]], [0.5, 0.9, 0.38, [242, 214, 188]]], textX = 0.5, ink = [110, 70, 75] } = {}) {
    const K = 2
    const c = document.createElement('canvas')
    c.width = W * K
    c.height = H * K
    const ctx = c.getContext('2d')
    ctx.scale(K, K)
    ctx.fillStyle = '#fbfafb'
    ctx.fillRect(0, 0, W, H)
    // Soft glows: radial gradients with a smooth falloff (no hard edge anywhere)
    for (const [x, y, r, col] of glow) {
      ctx.save()
      ctx.translate(x * W, y * H)
      ctx.scale(1, 0.78)
      const R = r * W * 1.5
      const g = ctx.createRadialGradient(0, 0, 0, 0, 0, R)
      for (let i = 0; i <= 10; i++) {
        const p = i / 10
        g.addColorStop(p, rgb(col, 0.95 * Math.pow(Math.cos(p * Math.PI / 2), 2.2)))
      }
      ctx.fillStyle = g
      ctx.fillRect(-R, -R, 2 * R, 2 * R)
      ctx.restore()
    }
    // Fade back to white towards the left and right edges, like the site
    const edge = ctx.createLinearGradient(0, 0, W, 0)
    edge.addColorStop(0, 'rgba(251,250,251,0.75)')
    edge.addColorStop(0.18, 'rgba(251,250,251,0)')
    edge.addColorStop(0.78, 'rgba(251,250,251,0)')
    edge.addColorStop(1, 'rgba(251,250,251,0.9)')
    ctx.fillStyle = edge
    ctx.fillRect(0, 0, W, H)
    // The wordmark: very low contrast, so it reads as texture behind the windows
    ctx.fillStyle = rgb(ink, 0.075)
    ctx.font = '400 390px "DM Serif Display", "Times New Roman", serif'
    ctx.textAlign = 'center'
    ctx.textBaseline = 'alphabetic'
    ctx.fillText('Perspace', textX * W, H + 15)
    // A whisper of noise so the smooth gradient doesn't band in the video
    const img = ctx.getImageData(0, 0, W * K, H * K)
    const d = img.data
    let s = 12345
    for (let i = 0; i < d.length; i += 4) {
      s = (s * 16807) % 2147483647
      const n = (s / 2147483647 - 0.5) * 3
      d[i] += n; d[i + 1] += n; d[i + 2] += n
    }
    ctx.putImageData(img, 0, 0)
    return c
  }

  // MARK: Halftone (light): diagonal bands of fine dots on warm white, "Perspace" set into them

  function halftone({ mirror = false, layout = 0 } = {}) {
    // Drawn at twice the video's resolution and shown scaled down, so every dot is anti-aliased and the tones blend smoothly
    const K = 2
    const big = () => {
      const c = document.createElement('canvas')
      c.width = W * K
      c.height = H * K
      const ctx = c.getContext('2d')
      ctx.scale(K, K)
      return [c, ctx]
    }

    // 1. Intensity map: soft diagonal bands, strongest low down, fading upwards
    const [m, mc] = big()
    mc.fillStyle = '#000'
    mc.fillRect(0, 0, W, H)
    mc.save()
    if (mirror) { mc.translate(W, 0); mc.scale(-1, 1) }
    mc.filter = 'blur(34px)'
    mc.fillStyle = '#fff'
    const layouts = [
      [[380, 900, 1.0], [700, 820, 0.95], [1020, 760, 0.85], [1340, 700, 0.6], [1660, 640, 0.3]],
      [[520, 940, 0.9], [860, 860, 1.0], [1200, 790, 0.8], [1540, 730, 0.5]],
      [[300, 860, 0.7], [600, 800, 1.0], [900, 760, 0.9], [1200, 720, 0.75], [1500, 680, 0.5], [1800, 640, 0.25]],
    ][layout]
    layouts.forEach(([x, y, a], i) => {
      mc.globalAlpha = a
      band(mc, x, y, 1300 - i * 110, layout === 2 ? 160 : 210, Math.PI * 0.27)
      mc.fill()
    })
    mc.restore()
    // Long, gentle fade upwards
    const fade = mc.createLinearGradient(0, H * 0.15, 0, H)
    fade.addColorStop(0, 'rgba(0,0,0,1)')
    fade.addColorStop(0.35, 'rgba(0,0,0,0.7)')
    fade.addColorStop(0.75, 'rgba(0,0,0,0.12)')
    fade.addColorStop(1, 'rgba(0,0,0,0)')
    mc.fillStyle = fade
    mc.fillRect(0, 0, W, H)
    // The wordmark, with slightly softened edges: fewer dots inside the letters, so it reads as a lighter shape
    mc.save()
    mc.globalCompositeOperation = 'multiply'
    mc.filter = 'blur(2px)'
    mc.fillStyle = 'rgb(70,70,70)'
    mc.font = '800 230px Nunito, "SF Pro Rounded", sans-serif'
    mc.textAlign = 'center'
    mc.fillText('Perspace', W * 0.5, H * 0.79)
    mc.restore()
    const map = mc.getImageData(0, 0, W * K, H * K).data
    const at = (x, y) => map[(Math.min(H * K - 1, Math.round(y * K)) * W * K + Math.min(W * K - 1, Math.round(x * K))) * 4] / 255

    // 2. Warm white, with a faint colour wash under the dots so they sit in light rather than on paper
    const [c, ctx] = big()
    const base = ctx.createLinearGradient(0, 0, W, H)
    base.addColorStop(0, '#fdfbfa')
    base.addColorStop(1, '#faf5f3')
    ctx.fillStyle = base
    ctx.fillRect(0, 0, W, H)
    const [wash, wc] = big()
    const tint = wc.createLinearGradient(mirror ? W : 0, 0, mirror ? 0 : W, 0)
    tint.addColorStop(0, rgb(AMBER))
    tint.addColorStop(1, rgb(PINK))
    wc.fillStyle = tint
    wc.fillRect(0, 0, W, H)
    wc.globalCompositeOperation = 'destination-in'
    wc.filter = 'blur(40px)'
    wc.drawImage(m, 0, 0, W, H)
    ctx.globalAlpha = 0.16
    ctx.drawImage(wash, 0, 0, W, H)
    ctx.globalAlpha = 1

    // 3. Fine dot screen (rows offset by half a cell): dot area follows the intensity, colour drifts amber → pink
    const cell = 4.5
    for (let row = 0, y = cell / 2; y < H; y += cell * 0.866, row++) {
      for (let x = cell / 2 + (row % 2) * cell / 2; x < W; x += cell) {
        const v = at(x, y)
        if (v < 0.025) continue
        let t = Math.min(1, Math.max(0, (x / W) * 0.8 + (1 - y / H) * 0.4))
        if (mirror) t = 1 - t
        ctx.fillStyle = rgb(mixC(AMBER, PINK, t), 0.22 + 0.6 * v)
        ctx.beginPath()
        ctx.arc(x, y, cell * 0.47 * Math.sqrt(v), 0, Math.PI * 2)
        ctx.fill()
      }
    }
    return c
  }

  // MARK: Liquid glass

  function liquid() {
    const [c, ctx] = canvas()
    ctx.fillStyle = BASE
    ctx.fillRect(0, 0, W, H)
    // A very faint warm glow behind the glass
    const glow = ctx.createRadialGradient(W * 0.62, H * 0.42, 0, W * 0.62, H * 0.42, W * 0.6)
    glow.addColorStop(0, rgb(PINK, 0.10))
    glow.addColorStop(0.5, rgb(AMBER, 0.04))
    glow.addColorStop(1, 'rgba(0,0,0,0)')
    ctx.fillStyle = glow
    ctx.fillRect(0, 0, W, H)

    // Smooth curves through points (Catmull-Rom), each a glossy glass tube
    const tubes = [
      { pts: [[-150, 330], [350, 300], [800, 470], [1250, 300], [1650, 110], [2100, 60]], w: 120 },
      { pts: [[-150, 600], [400, 500], [900, 420], [1350, 330], [1750, 250], [2100, 200]], w: 70 },
      { pts: [[-150, 760], [250, 640], [620, 560], [900, 640], [1250, 470], [1700, 160], [2000, 0]], w: 90 },
      { pts: [[1100, 1180], [1230, 850], [1480, 640], [1800, 520], [2100, 470]], w: 60 },
    ]
    const path = (pts, dy = 0) => {
      ctx.beginPath()
      ctx.moveTo(pts[0][0], pts[0][1] + dy)
      for (let i = 0; i < pts.length - 1; i++) {
        const p0 = pts[Math.max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[Math.min(pts.length - 1, i + 2)]
        ctx.bezierCurveTo(p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6 + dy,
          p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6 + dy, p2[0], p2[1] + dy)
      }
    }
    ctx.save()
    ctx.lineCap = 'round'
    tubes.forEach(({ pts, w }, i) => {
      const warm = i % 2 ? PINK : AMBER
      // Body: a dim, slightly warm volume
      ctx.globalCompositeOperation = 'lighter'
      ctx.filter = `blur(${w * 0.25}px)`
      ctx.strokeStyle = rgb(mixC([150, 146, 152], warm, 0.3), 0.10)
      ctx.lineWidth = w
      path(pts); ctx.stroke()
      // Soft sheen along the upper side of the tube
      ctx.filter = `blur(${w * 0.12}px)`
      ctx.strokeStyle = rgb(mixC([255, 255, 255], warm, 0.3), 0.22)
      ctx.lineWidth = w * 0.18
      path(pts, -w * 0.28); ctx.stroke()
      // Crisp rim lights on both edges, with a faint chromatic fringe
      ctx.filter = 'blur(0.7px)'
      ;[[-w / 2, 0.9, 1.8], [w / 2, 0.45, 1.3]].forEach(([dy, a, lw]) => {
        ctx.lineWidth = lw
        ctx.strokeStyle = rgb(AMBER, a * 0.35); path(pts, dy - 2); ctx.stroke()
        ctx.strokeStyle = rgb(LILAC, a * 0.35); path(pts, dy + 2); ctx.stroke()
        ctx.strokeStyle = rgb([255, 248, 244], a); path(pts, dy); ctx.stroke()
      })
    })
    ctx.restore()
    // Fall-off into black at the edges
    const vig = ctx.createRadialGradient(W * 0.55, H * 0.45, H * 0.25, W * 0.55, H * 0.45, W * 0.72)
    vig.addColorStop(0, 'rgba(0,0,0,0)')
    vig.addColorStop(1, 'rgba(0,0,0,0.75)')
    ctx.fillStyle = vig
    ctx.fillRect(0, 0, W, H)
    grain(ctx, 6, 4242)
    return c
  }

  // MARK: Glass bars

  function bars() {
    // Light behind the glass: two warm soft fields
    const [light, lc] = canvas()
    lc.fillStyle = BASE
    lc.fillRect(0, 0, W, H)
    lc.filter = 'blur(90px)'
    lc.globalCompositeOperation = 'lighter'
    ;[[W * 0.42, H * 0.42, 320, AMBER, 0.7], [W * 0.6, H * 0.6, 300, PINK, 0.7], [W * 0.5, H * 0.36, 180, [235, 232, 238], 0.22]].forEach(([x, y, r, col, a]) => {
      lc.fillStyle = rgb(col, a)
      lc.beginPath(); lc.arc(x, y, r, 0, Math.PI * 2); lc.fill()
    })

    const [c, ctx] = canvas()
    ctx.fillStyle = BASE
    ctx.fillRect(0, 0, W, H)
    const angle = Math.PI * 0.25
    const n = 9
    const step = 118
    for (let i = 0; i < n; i++) {
      const off = (i - (n - 1) / 2) * step
      const cx = W * 0.5 + off * Math.cos(angle + Math.PI / 2)
      const cy = H * 0.48 + off * Math.sin(angle + Math.PI / 2)
      const len = 1500 - Math.abs(i - (n - 1) / 2) * 170
      ctx.save()
      band(ctx, cx, cy, len, step - 10, angle)
      ctx.clip()
      // Each bar shows the light slightly shifted: the refraction that makes it read as glass
      ctx.filter = 'blur(6px)'
      ctx.drawImage(light, (i % 2 ? 1 : -1) * 34, -18 + (i % 3) * 14)
      ctx.filter = 'none'
      // Rounded-bar shading across its width: lit edge, dark edge
      ctx.translate(cx, cy)
      ctx.rotate(angle)
      const w = step - 10
      const shade = ctx.createLinearGradient(0, -w / 2, 0, w / 2)
      shade.addColorStop(0, 'rgba(255,255,255,0.20)')
      shade.addColorStop(0.18, 'rgba(255,255,255,0.04)')
      shade.addColorStop(0.75, 'rgba(0,0,0,0.25)')
      shade.addColorStop(1, 'rgba(0,0,0,0.6)')
      ctx.fillStyle = shade
      ctx.fillRect(-len / 2, -w / 2, len, w)
      ctx.restore()
    }
    // Ends of the bars dissolve into the dark
    const vig = ctx.createRadialGradient(W / 2, H / 2, H * 0.2, W / 2, H / 2, W * 0.5)
    vig.addColorStop(0, 'rgba(9,9,11,0)')
    vig.addColorStop(1, 'rgba(9,9,11,0.95)')
    ctx.fillStyle = vig
    ctx.fillRect(0, 0, W, H)
    grain(ctx, 7, 777)
    return c
  }

  // MARK: Mission Control backdrop: dark, with the faintest warm light

  function backdrop() {
    const [c, ctx] = canvas()
    ctx.fillStyle = '#efeaea'
    ctx.fillRect(0, 0, W, H)
    ctx.filter = 'blur(140px)'
    ;[[W * 0.3, H * 0.7, 460, AMBER, 0.35], [W * 0.72, H * 0.3, 480, PINK, 0.3]].forEach(([x, y, r, col, a]) => {
      ctx.fillStyle = rgb(col, a)
      ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill()
    })
    ctx.filter = 'none'
    grain(ctx, 4, 99)
    return c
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
    const make = {
      // Same recipe for every desk; the glow moves and takes on a little of the desk's colour
      dev: () => site({ glow: [[0.2, 0.32, 0.34, [208, 216, 246]], [0.72, 0.92, 0.36, [246, 216, 196]]], textX: 0.42, ink: [70, 80, 120] }),
      design: () => site({ glow: [[0.66, 0.42, 0.36, [244, 198, 212]], [0.3, 0.92, 0.36, [246, 214, 188]]], textX: 0.5 }),
      personal: () => site({ glow: [[0.76, 0.3, 0.32, [198, 232, 218]], [0.34, 0.86, 0.38, [246, 226, 194]]], textX: 0.58, ink: [60, 100, 85] }),
      backdrop,
    }
    const files = { dev: 'desk-1', design: 'desk-2', personal: 'desk-3', backdrop: 'backdrop' }
    const out = {}
    for (const [key, file] of Object.entries(files)) {
      out[key] = (await local(file)) || make[key]().toDataURL('image/jpeg', 0.95)
    }
    return out
  }
})()
