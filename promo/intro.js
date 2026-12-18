// The first-launch intro animation (Sources/Perspace/Intro.swift), rendered as a video.
// A line-by-line port of IntroStage: the same timeline (T), camera, timing curves, captions, reboot, ⌥ Space keycaps,
// window → icon morph and the hand-off to the onboarding window, on the app's own wallpapers (Resources/Wallpapers),
// with the app's own translations (Resources/Localization). The setup it shows is the default one: light appearance,
// three desktops, on desktop 1, Reduce Motion off.
// Every frame is a pure function of time: renderFrame(t) can be called for any t, in any order.

(() => {
  /** The screen, in points (shown at 1.2 px per point in the 1920×1080 video) */
  const SW = 1600
  const SH = 900

  /** Start time of each scene (seconds): IntroController.T */
  const T = {
    zoomOut: 0.6,
    drops: 2.0,
    dropGap: 0.4,
    pushIn: 4.2,
    swipe: 5.4,
    reboot: 6.4,
    hotkey: 9.4,
    morph: 10.9,
    handoff: 12.9,
    showWindow: 13.7,
    end: 14.1,
  }
  /** The overlay is gone at T.end; the video holds on the onboarding window a little longer */
  /** The video ends on the app icon and wordmark: time stops just before the hand-off, and the frame holds */
  const HOLD = T.handoff - 0.05
  const DURATION = 14.6

  const params = new URLSearchParams(location.search)
  const lang = params.get('lang') || 'en'
  document.documentElement.lang = lang

  // MARK: Localization (L() in Localization.swift: the keys are the English text)

  function parseStrings(text) {
    const table = {}
    const unescape = s => s.replace(/\\(.)/g, (_, c) => (c === 'n' ? '\n' : c))
    for (const m of text.matchAll(/^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";/gm)) table[unescape(m[1])] = unescape(m[2])
    return table
  }
  function loadStrings() {
    if (window.INTRO_STRINGS) return window.INTRO_STRINGS
    // Opened directly in a browser (allow file access, or serve the repository root)
    try {
      const xhr = new XMLHttpRequest()
      xhr.open('GET', `../Resources/Localization/${lang}.lproj/Localizable.strings`, false)
      xhr.send()
      return parseStrings(xhr.responseText)
    } catch {
      return {}
    }
  }
  const TABLE = loadStrings()
  function L(key, ...args) {
    let s = TABLE[key] ?? key.replace(/ \[[^\]]*\]$/, '')
    let i = 0
    return s.replace(/%(?:ld|lld|d|@)/g, () => String(args[i++]))
  }
  const HOTKEY = '⌥ Space' // GlobalShortcut.toggle.display (default)
  const LANGUAGE_TITLE = { 'zh-Hant': '繁體中文', en: 'English', 'zh-Hans': '简体中文', ja: '日本語' }[lang] ?? 'English'

  // MARK: Timing curves (Curve in Intro.swift)

  const clamp = x => Math.min(1, Math.max(0, x))
  const progress = (t, start, duration) => clamp((t - start) / duration)
  const easeInOut = x => { x = clamp(x); return x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2 }
  const easeOut = x => 1 - Math.pow(1 - clamp(x), 3)
  function spring(elapsed, response, damping) {
    if (elapsed <= 0) return 0
    const omega = 2 * Math.PI / response
    if (damping >= 1) return 1 - Math.exp(-omega * elapsed) * (1 + omega * elapsed)
    const decay = damping * omega
    const wd = omega * Math.sqrt(1 - damping * damping)
    return 1 - Math.exp(-decay * elapsed) * (Math.cos(wd * elapsed) + decay / wd * Math.sin(wd * elapsed))
  }
  const lerp = (a, b, p) => a + (b - a) * p
  const lerpRect = (a, b, p) => ({ x: lerp(a.x, b.x, p), y: lerp(a.y, b.y, p), w: lerp(a.w, b.w, p), h: lerp(a.h, b.h, p) })

  // MARK: Look

  const hexToRgb = hex => {
    const n = parseInt(hex.slice(1), 16)
    return [(n >> 16) & 255, (n >> 8) & 255, n & 255]
  }
  const rgba = (hex, a) => `rgba(${hexToRgb(hex).join(',')},${a})`
  /** NSColor.windowBackgroundColor and textBackgroundColor, light appearance */
  const WINDOW_BG = '#ececec'
  const TEXT_BG = '#ffffff'
  /** Brand in OnboardingViews.swift */
  const BRAND = { amber: 'rgb(242,176,84)', pink: 'rgb(235,120,145)', peach: 'rgb(255,204,158)',
    button: ['rgb(224,133,51)', 'rgb(214,84,120)'] }
  const BRAND_PINK = '#eb7891'

  /** IntroDesk.all (IntroArt.swift) with WorkspaceTheme.presets[1], [7], [2]; desktop N shows wallpaper-N */
  const DESKS = [
    { name: L('Development'), hex: '#3B8FE8', symbol: 'code', folders: ['Projects', 'Downloads', 'Notes'] },
    { name: L('Design'), hex: '#E86AA6', symbol: 'brush', folders: ['Mockups', 'Desktop', 'Fonts'] },
    { name: L('Personal'), hex: '#2FB89A', symbol: 'house', folders: ['Documents', 'Photos', 'Taxes'] },
  ]
  const WALLPAPERS = [1, 2, 3, 4].map(n => `../Resources/Wallpapers/wallpaper-${n}.jpg`)
  const APP_ICON = '../Resources/icon-1024.png'
  const N = DESKS.length
  const CURRENT = 0
  const LABEL_START = 0

  // MARK: DOM helpers

  const stage = document.getElementById('stage')
  function el(parent, style = {}, cls = '', html = '') {
    const node = document.createElement('div')
    if (cls) node.className = cls
    Object.assign(node.style, style)
    if (html) node.innerHTML = html
    parent?.appendChild(node)
    return node
  }
  function img(parent, src, style = {}, cls = '') {
    const node = document.createElement('img')
    node.src = src
    if (cls) node.className = cls
    Object.assign(node.style, style)
    parent?.appendChild(node)
    return node
  }
  const px = v => `${v}px`
  function place(node, r) {
    node.style.left = px(r.x); node.style.top = px(r.y); node.style.width = px(r.w); node.style.height = px(r.h)
  }
  const show = (node, opacity) => {
    node.style.opacity = opacity
    node.style.visibility = opacity > 0.001 ? '' : 'hidden'
  }
  /** SwiftUI's shadow radius is roughly a CSS blur of twice that */
  const shadow = (color, radius, y = 0) => `0 ${y}px ${radius * 2}px ${color}`

  /** Small icons standing in for the SF Symbols the app uses */
  const ICONS = {
    folder: '<path fill="currentColor" d="M2.5 6.2A1.7 1.7 0 0 1 4.2 4.5h4.7l2.1 2.1h8.8a1.7 1.7 0 0 1 1.7 1.7v9.5a1.7 1.7 0 0 1-1.7 1.7H4.2a1.7 1.7 0 0 1-1.7-1.7z"/>',
    code: '<path fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" d="M8.5 7 3.5 12l5 5M15.5 7l5 5-5 5"/>',
    brush: '<path fill="currentColor" d="M19.6 3.2a1.6 1.6 0 0 1 2.2 2.2l-8.3 9.2-3.1-3.1zM9.2 13c1.6 0 2.9 1.3 2.9 2.9 0 2.6-2.4 4.6-6.2 4.6-1.2 0-2.3-.2-3.3-.6 1.4-.8 1.9-1.9 2.2-3.3.4-2 1.9-3.6 4.4-3.6z"/>',
    house: '<path fill="currentColor" d="M12 3.2 2.6 11.1a1 1 0 0 0 1.3 1.5l.6-.5v7.7c0 .9.7 1.6 1.6 1.6h3.8v-5.6h4.2v5.6h3.8c.9 0 1.6-.7 1.6-1.6v-7.7l.6.5a1 1 0 0 0 1.3-1.5z"/>',
    check: '<circle cx="12" cy="12" r="11" fill="rgb(51,189,102)"/><path fill="none" stroke="#fff" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" d="m7 12.4 3.3 3.2L17 8.6"/>',
    apple: '<path fill="currentColor" d="M16.4 12.7c0-2.3 1.9-3.4 2-3.5-1.1-1.6-2.8-1.8-3.4-1.8-1.4-.1-2.8.9-3.5.9-.7 0-1.8-.8-3-.8-1.6 0-3 .9-3.8 2.3-1.6 2.8-.4 7 1.2 9.3.8 1.1 1.7 2.4 2.9 2.3 1.2 0 1.6-.7 3-.7s1.8.7 3 .7c1.3 0 2.1-1.1 2.8-2.3.9-1.3 1.3-2.6 1.3-2.6s-2.5-1-2.5-3.8zM14.1 5.9c.6-.8 1.1-1.8 1-2.9-.9 0-2.1.6-2.7 1.4-.6.7-1.1 1.8-1 2.8 1 .1 2.1-.5 2.7-1.3z"/>',
    wifi: '<path fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" d="M2.5 9.2a14 14 0 0 1 19 0M5.8 12.6a9.2 9.2 0 0 1 12.4 0M9.1 16a4.4 4.4 0 0 1 5.8 0"/><circle cx="12" cy="19.2" r="1.6" fill="currentColor"/>',
    battery: '<rect x="1.5" y="7" width="18.5" height="10" rx="3" fill="none" stroke="currentColor" stroke-width="1.6"/><rect x="3.5" y="9" width="11" height="6" rx="1.4" fill="currentColor"/><path d="M21.6 10.2v3.6" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    // StatusMenuController.icon (18×16, drawn in code), flipped to SVG coordinates
    status: '<g transform="translate(3 4)"><rect x="2" y="1.2" width="4" height="2.6" rx="1.1" fill="currentColor"/><rect x="7" y="1.2" width="4" height="2.6" rx="1.1" fill="currentColor"/><rect x="12" y="1.2" width="4" height="2.6" rx="1.1" fill="currentColor"/><rect x="1.65" y="5.45" width="14.7" height="8.9" rx="2.4" fill="none" stroke="currentColor" stroke-width="1.3"/><rect x="3.6" y="7.4" width="3.2" height="5" rx=".9" fill="currentColor"/></g>',
    globe: '<circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="1.7"/><path fill="none" stroke="currentColor" stroke-width="1.5" d="M3 12h18M12 3c2.6 2.6 3.8 5.6 3.8 9s-1.2 6.4-3.8 9c-2.6-2.6-3.8-5.6-3.8-9S9.4 5.6 12 3z"/>',
    chevDown: '<path d="M6 9.5 12 15.5 18 9.5" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/>',
    arrowRight: '<path d="M4 12h15M13 5.5 19.5 12 13 18.5" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>',
    stack: '<rect x="3" y="9" width="18" height="12" rx="2.5" fill="currentColor"/><rect x="5" y="5.5" width="14" height="2.2" rx="1.1" fill="currentColor" opacity=".75"/><rect x="7" y="2.5" width="10" height="2" rx="1" fill="currentColor" opacity=".5"/>',
    clockwise: '<path d="M19.5 12a7.5 7.5 0 1 1-2.2-5.3" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"/><path d="M20 3.5v5.2h-5.2z" fill="currentColor" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/>',
    squares: '<rect x="8" y="8" width="13" height="13" rx="2.6" fill="currentColor"/><rect x="3" y="3" width="13" height="13" rx="2.6" fill="none" stroke="currentColor" stroke-width="2"/>',
  }
  const icon = (name, size, color = 'currentColor') =>
    `<svg width="${size}" height="${size}" viewBox="0 0 24 24" style="color:${color}">${ICONS[name]}</svg>`

  // MARK: Wallpapers

  /** Blurred, slightly darkened copy (IntroController.blurredCopy: quarter size, Gaussian 18, brightness −0.1, saturation 1.1) */
  function blurredCopy(src) {
    return new Promise(resolve => {
      const image = new Image()
      image.onload = () => {
        const w = SW / 2, h = SH / 2
        const canvas = document.createElement('canvas')
        canvas.width = w; canvas.height = h
        const ctx = canvas.getContext('2d')
        // Drawn a little larger so the blur doesn't darken the edges (clampedToExtent)
        ctx.filter = 'blur(18px) brightness(0.9) saturate(1.1)'
        ctx.drawImage(image, -w * 0.08, -h * 0.08, w * 1.16, h * 1.16)
        resolve(canvas.toDataURL('image/jpeg', 0.92))
      }
      image.src = src
    })
  }
  const BLURRED = blurredCopy(WALLPAPERS[CURRENT])

  // MARK: Pieces shared with onboarding (IntroArt.swift / OnboardingViews.swift)

  const trafficLights = (size, gap) =>
    `<div class="row" style="gap:${gap}px">${['rgb(255,94,87)', 'rgb(255,189,46)', 'rgb(41,201,64)']
      .map(c => `<div style="width:${size}px;height:${size}px;border-radius:50%;background:${c}"></div>`).join('')}</div>`

  /** MiniWorkspaceWindow, light appearance, 330×210 points (scale it with a transform) */
  function miniWindow(parent, desk) {
    const c = desk.hex
    const win = el(parent, { position: 'absolute', left: 0, top: 0, width: '330px', height: '210px', borderRadius: '11px',
      overflow: 'hidden', background: `linear-gradient(${rgba(c, 0.2)}, ${rgba(c, 0.2)}), ${WINDOW_BG}`,
      boxShadow: `inset 0 0 0 1px rgba(0,0,0,.12), ${shadow('rgba(0,0,0,.2)', 16, 8)}`, display: 'flex', transformOrigin: '0 0' })
    const side = el(win, { width: '110px', padding: '10px', fontSize: '10px', color: '#1d1d1f', display: 'flex', flexDirection: 'column', gap: '4px' })
    el(side, { marginBottom: '8px' }, '', trafficLights(7, 4))
    el(side, { gap: '6px', marginBottom: '6px', fontSize: '11px', fontWeight: 600, overflow: 'hidden' }, 'row nowrap',
      `<div class="row" style="flex-shrink:0;justify-content:center;width:18px;height:18px;border-radius:5px;background:${c};color:#fff">${icon(desk.symbol, 9)}</div><span class="deskname" style="overflow:hidden;text-overflow:ellipsis">${desk.name}</span>`)
    desk.folders.forEach((f, i) => el(side, { gap: '5px', padding: '3px 6px', borderRadius: '5px',
      background: i === 0 ? rgba(c, 0.24) : 'transparent' }, 'row nowrap', `${icon('folder', 10, c)}${f}`))
    const main = el(win, { flex: 1, margin: '6px', borderRadius: '8px', background: 'rgba(255,255,255,.92)', padding: '10px',
      display: 'grid', gridTemplateColumns: 'repeat(3, 1fr)', columnGap: '8px', rowGap: '10px', alignContent: 'start' })
    for (let i = 0; i < 9; i++) {
      el(main, { display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '4px' }, '',
        `<div style="width:22px;height:26px;border-radius:3px;background:${i % 4 === 0 ? rgba(c, 0.55) : 'rgba(0,0,0,.09)'}"></div>
         <div style="width:26px;height:4px;border-radius:2px;background:rgba(0,0,0,.08)"></div>`)
    }
    return win
  }

  /** MenuBarMock: a dark translucent bar, `height * 0.045` tall */
  function menuBarMock(parent, width, height, highlight) {
    const h = height * 0.045
    const font = h * 0.52
    const bar = el(parent, { position: 'absolute', left: 0, top: 0, width: px(width), height: px(h), padding: `0 ${h * 0.6}px`,
      background: 'rgba(0,0,0,.28)', color: 'rgba(255,255,255,.92)', fontSize: px(font), fontWeight: 500, gap: px(h * 0.7) }, 'row nowrap')
    el(bar, {}, '', icon('apple', font * 1.1))
    el(bar, { fontWeight: 700 }, '', 'Finder')
    ;[L('File'), L('Edit'), L('View')].forEach(m => el(bar, {}, '', m))
    el(bar, { flex: 1 })
    el(bar, { padding: `${h * 0.08}px ${h * 0.25}px`, borderRadius: px(h * 0.2), background: highlight ? 'rgba(255,255,255,.28)' : '' }, '',
      icon('status', font * 1.25))
    el(bar, {}, '', icon('wifi', font))
    el(bar, {}, '', icon('battery', font * 1.2))
    el(bar, {}, '', '9:41')
    return bar
  }

  /** DockMock */
  function dockMock(parent, height, bottom) {
    const s = height * 0.07
    const tints = [[0.25, 0.55, 0.95], [0.95, 0.95, 0.97], [0.98, 0.45, 0.30], [0.35, 0.78, 0.45], [0.62, 0.45, 0.95], [0.98, 0.75, 0.25], [0.30, 0.30, 0.34]]
      .map(c => c.map(v => Math.round(v * 255)).join(','))
    const d = el(parent, { position: 'absolute', bottom: px(bottom), left: '50%', transform: 'translateX(-50%)', gap: px(s * 0.22),
      padding: `${s * 0.2}px ${s * 0.25}px`, borderRadius: px(s * 0.38), background: 'rgba(255,255,255,.22)',
      boxShadow: 'inset 0 0 0 0.8px rgba(255,255,255,.25)' }, 'row')
    for (const c of tints) el(d, { width: px(s), height: px(s), borderRadius: px(s * 0.24), background: `linear-gradient(rgb(${c}), rgba(${c},.75))` })
    return d
  }

  // MARK: Camera and scene (Scene in Intro.swift)

  const gap = SW * 0.08
  const mcZoom = Math.min(0.30, SW * 0.82 / (N * SW + (N - 1) * gap))
  const swipeTarget = CURRENT + 1 < N ? CURRENT + 1 : Math.max(0, CURRENT - 1)
  const planeOrigin = i => i * (SW + gap)
  const fullCamera = i => ({ zoom: 1, fx: planeOrigin(i) + SW / 2, fy: SH / 2, ax: SW / 2, ay: SH / 2 })
  const rowWidth = N * SW + (N - 1) * gap
  const mcCamera = { zoom: mcZoom, fx: rowWidth / 2, fy: SH / 2, ax: SW / 2, ay: SH * 0.46 }
  function mix(a, b, p) {
    return { zoom: Math.exp(lerp(Math.log(a.zoom), Math.log(b.zoom), p)),
      fx: lerp(a.fx, b.fx, p), fy: lerp(a.fy, b.fy, p), ax: lerp(a.ax, b.ax, p), ay: lerp(a.ay, b.ay, p) }
  }
  function camera(t) {
    const full = fullCamera(CURRENT)
    if (t < T.zoomOut) return full
    if (t < T.drops) return mix(full, mcCamera, spring(t - T.zoomOut, 1.25, 0.95))
    if (t < T.pushIn) return mcCamera
    if (t < T.swipe) return mix(mcCamera, full, easeInOut(progress(t, T.pushIn, 0.85)))
    return mix(full, fullCamera(swipeTarget), spring(t - T.swipe, 0.8, 1))
  }
  const planeRect = (i, c) => ({ x: (planeOrigin(i) - c.fx) * c.zoom + c.ax, y: (0 - c.fy) * c.zoom + c.ay, w: SW * c.zoom, h: SH * c.zoom })
  const mcAmount = c => clamp((1 - c.zoom) / (1 - mcZoom))
  const cornerRadius = c => mcAmount(c) * 12
  function windowRect(plane) {
    const w = Math.min(plane.w * 0.66, plane.h * 0.44 * 330 / 210)
    const h = w * 210 / 330
    return { x: plane.x + plane.w / 2 - w / 2, y: plane.y + plane.h * 0.45 - h / 2, w, h }
  }
  const dropStart = i => T.drops + 0.05 + i * T.dropGap
  const redropStart = T.reboot + 2.1
  const effectiveDropStart = (i, t) => (i === swipeTarget && t >= T.reboot + 0.7 ? redropStart : dropStart(i))
  const dropProgress = (i, t) => spring(t - effectiveDropStart(i, t), 0.6, 0.7)
  const shutdownVisibility = t => (t < T.reboot + 0.7 ? 1 - easeInOut(progress(t, T.reboot, 0.4)) : 1)
  function hotkeyVisibility(t) {
    const hide = easeInOut(progress(t, T.hotkey + 0.45, 0.22))
    const shown = Math.min(1, spring(t - (T.hotkey + 1.0), 0.45, 0.75))
    return 1 - hide + hide * shown
  }

  // MARK: The desktop under the overlay (the Mac as it is when the intro starts and after it ends)

  const desktop = el(stage, {}, 'full')
  img(desktop, WALLPAPERS[CURRENT], {}, 'cover')
  {
    // The real menu bar: translucent, dark text on a light wallpaper
    const bar = el(desktop, { position: 'absolute', left: 0, top: 0, width: px(SW), height: '24px', padding: '0 14px', gap: '20px',
      background: 'rgba(255,255,255,.32)', backdropFilter: 'blur(20px)', color: 'rgba(0,0,0,.85)', fontSize: '13px', fontWeight: 500 }, 'row nowrap')
    el(bar, { marginRight: '2px' }, '', icon('apple', 15))
    el(bar, { fontWeight: 700 }, '', 'Perspace')
    el(bar, { flex: 1 })
    el(bar, {}, '', icon('status', 17))
    el(bar, {}, '', icon('wifi', 15))
    el(bar, {}, '', icon('battery', 19))
    el(bar, {}, '', '9:41')
  }

  // MARK: The onboarding window (OnboardingView, welcome step), 920×760 points, centered by window.center()

  const ONBOARDING = { w: 920, h: 760 }
  const HANDOFF = { x: (SW - ONBOARDING.w) / 2, y: 24 + Math.round((SH - 24 - ONBOARDING.h) / 3), ...ONBOARDING }
  const onboarding = el(stage, { position: 'absolute', borderRadius: '12px', overflow: 'hidden',
    background: 'rgba(240,238,238,.97)', boxShadow: '0 0 0 .5px rgba(0,0,0,.18), 0 26px 70px rgba(0,0,0,.35)' })
  place(onboarding, HANDOFF)
  const welcome = buildWelcome(onboarding)

  function buildWelcome(root) {
    const { w, h } = ONBOARDING
    const margin = 40
    // OnboardingGlow (light: strength 0.75)
    const glow = el(root, { overflow: 'hidden' }, 'full')
    const blob = (color, d, cx, cy, blur, opacity) => el(glow, { position: 'absolute', left: px(cx - d / 2), top: px(cy - d / 2),
      width: px(d), height: px(d), borderRadius: '50%', background: color, filter: `blur(${blur}px)`, opacity })
    blob(BRAND.amber, w * 0.8, w * 0.08, -h * 0.05, 130, 0.5 * 0.75)
    blob(BRAND.pink, w * 0.6, w * 1.0, h * 1.05, 130, 0.42 * 0.75)
    blob(BRAND.peach, w * 0.35, w * 0.85, h * 0.08, 110, 0.25 * 0.75)

    // Bottom bar: Skip Tour, progress dots, Continue (66 pt: 10 + 34 + 22)
    const BAR = 66
    const bottom = el(root, { position: 'absolute', left: px(margin), right: px(margin), bottom: '22px', height: '34px' }, 'row')
    el(bottom, { marginLeft: '-8px', padding: '0 8px', height: '26px', fontSize: '12px', color: 'rgba(0,0,0,.5)' }, 'row nowrap', L('Skip Tour'))
    el(bottom, { flex: 1 })
    el(bottom, { height: '34px', padding: '0 20px', borderRadius: '17px', gap: '6px', color: '#fff', fontSize: '13px', fontWeight: 600,
      background: `linear-gradient(rgba(255,255,255,.15), transparent), linear-gradient(90deg, ${BRAND.button[0]}, ${BRAND.button[1]})`,
      boxShadow: shadow('rgba(214,84,120,.45)', 10, 4) }, 'row nowrap', `${L('Continue')}${icon('arrowRight', 11)}`)
    el(root, { position: 'absolute', left: '50%', bottom: px(22 + 14), transform: 'translateX(-50%)', gap: '6px' }, 'row',
      `<div style="width:20px;height:6px;border-radius:3px;background:${BRAND_PINK}"></div>` +
      '<div style="width:6px;height:6px;border-radius:3px;background:rgba(0,0,0,.15)"></div>'.repeat(2))

    // Language menu at the top right
    el(root, { position: 'absolute', right: px(margin), top: '18px', height: '26px', padding: '0 10px', borderRadius: '13px', gap: '5px',
      background: 'rgba(0,0,0,.06)', fontSize: '12px', fontWeight: 500, color: 'rgba(0,0,0,.85)' }, 'row nowrap',
    `${icon('globe', 13)}<span>${LANGUAGE_TITLE}</span><span style="margin-left:2px">${icon('chevDown', 8, 'rgba(0,0,0,.5)')}</span>`)

    // WelcomeStep, centered in the space above the bottom bar
    const page = el(root, { position: 'absolute', left: px(margin), right: px(margin), top: 0, height: px(h - BAR), justifyContent: 'center' }, 'col')
    const appIcon = img(page, APP_ICON, { width: '64px', height: '64px', marginBottom: '14px', filter: 'drop-shadow(0 4px 8px rgba(0,0,0,.16))' })
    el(page, { fontSize: '30px', fontWeight: 700, marginBottom: '8px', color: '#1d1d1f' }, 'rounded nowrap', L('One workspace for every desktop.'))
    el(page, { fontSize: '14px', color: 'rgba(0,0,0,.5)', maxWidth: '560px', textAlign: 'center', lineHeight: 1.35, marginBottom: '26px' }, '',
      L('No pile of Finder windows, no moving windows around. Each desktop remembers its own folders.'))

    // ConceptDemo (screen 520×325, thumbnails 124 wide), showing desktop 1
    const demo = el(page, { gap: '18px' }, 'col')
    const thumbs = el(demo, { gap: '20px', alignItems: 'flex-start' }, 'row')
    DESKS.forEach((desk, i) => {
      const selected = i === 0
      const cell = el(thumbs, { gap: '6px' }, 'col')
      const tw = 124, th = tw / 1.6
      const wrap = el(cell, { width: px(tw), height: px(th), position: 'relative', transform: `scale(${selected ? 1.04 : 1})`, opacity: selected ? 1 : 0.75 })
      // MiniDesktop: designed at 172 wide, scaled down
      const dw = 172, dh = dw / 1.6
      const mini = el(wrap, { position: 'absolute', left: 0, top: 0, width: px(dw), height: px(dh), transform: `scale(${tw / dw})`, transformOrigin: '0 0',
        borderRadius: '7px', overflow: 'hidden', boxShadow: `inset 0 0 0 .8px rgba(255,255,255,.16), ${shadow('rgba(0,0,0,.22)', 6, 3)}` })
      img(mini, WALLPAPERS[i], {}, 'cover')
      menuBarMock(mini, dw, 120, false)
      dockMock(mini, dh, 3)
      const ww = el(mini, { position: 'absolute', left: px((dw - 330) / 2), top: px((dh - 210) / 2 - 1), width: '330px', height: '210px',
        transform: `scale(${dw * 0.6 / 330})`, transformOrigin: '50% 50%' })
      miniWindow(ww, desk)
      if (selected) {
        el(wrap, { borderRadius: px(7 * tw / dw), boxShadow: `inset 0 0 0 3px ${desk.hex}, ${shadow(rgba(desk.hex, 0.35), 8, 2)}` }, 'full')
      }
      el(cell, { fontSize: '11px', fontWeight: selected ? 600 : 400, color: selected ? '#1d1d1f' : 'rgba(0,0,0,.5)' }, 'nowrap', L('Desktop %ld', i + 1))
    })
    const screen = el(demo, { position: 'relative', width: '520px', height: '325px', borderRadius: '12px', overflow: 'hidden',
      boxShadow: `inset 0 0 0 1px rgba(0,0,0,.14), ${shadow('rgba(0,0,0,.18)', 20, 10)}` })
    img(screen, WALLPAPERS[0], {}, 'cover')
    const sww = 520 * 0.62
    const sw = el(screen, { position: 'absolute', left: px((520 - 330) / 2), top: px((325 - 210) / 2 - 325 * 0.03), width: '330px', height: '210px',
      transform: `scale(${sww / 330})`, transformOrigin: '50% 50%' })
    miniWindow(sw, DESKS[0])
    dockMock(screen, 325, 325 * 0.03)
    menuBarMock(screen, 520, 325, true)
    el(screen, { borderRadius: '12px', boxShadow: 'inset 0 0 0 1px rgba(0,0,0,.14)' }, 'full')

    const benefits = el(page, { gap: '22px', marginTop: '24px', fontSize: '12.5px', fontWeight: 500, color: 'rgba(0,0,0,.5)' }, 'row nowrap',
      [['stack', 'No more jumping to another desktop'], ['clockwise', 'Nothing to redo after a restart'], ['squares', 'Open the same folder on every desktop']]
        .map(([sym, text]) => `<span class="row" style="gap:6px">${icon(sym, 13, BRAND_PINK)}${L(text)}</span>`).join(''))
    return { appIcon, demo, benefits }
  }

  // MARK: The intro overlay (IntroStage)

  const overlay = el(stage, {}, 'full')
  // Base: the blurred wallpaper (Mission Control)
  const mcBackdrop = el(overlay, {}, 'full')
  const mcBackdropImg = img(mcBackdrop, '', {}, 'cover')
  el(mcBackdrop, { background: 'rgba(0,0,0,.25)' }, 'full')

  // World: a row of desktops
  const world = el(overlay, {}, 'full')
  const planes = DESKS.map((desk, i) => {
    const plane = el(world, { position: 'absolute', left: 0, top: 0, width: px(SW), height: px(SH), overflow: 'hidden', transformOrigin: '0 0' })
    img(plane, WALLPAPERS[(LABEL_START + i) % 4], {}, 'cover')
    const local = windowRect({ x: 0, y: 0, w: SW, h: SH })
    const wrap = el(plane, { position: 'absolute', transformOrigin: '50% 50%' })
    place(wrap, local)
    miniWindow(wrap, desk).style.transform = `scale(${local.w / 330})`
    const ripple = el(world, { position: 'absolute', pointerEvents: 'none', borderStyle: 'solid', borderColor: desk.hex })
    return { plane, wrap, ripple, local }
  })

  // "Desktop N" labels above Mission Control
  const labels = DESKS.map((_, i) => el(overlay, { position: 'absolute', color: 'rgba(255,255,255,.92)', fontSize: '13px', fontWeight: 500,
    textShadow: '0 0 8px rgba(0,0,0,.4)', transform: 'translate(-50%, -50%)' }, 'nowrap', L('Desktop %ld', LABEL_START + i + 1)))

  // Scene 5: the blurred, darkened wallpaper covers everything
  const morphDim = el(overlay, {}, 'full')
  const morphDimImg = img(morphDim, '', {}, 'cover')
  el(morphDim, { background: 'rgba(0,0,0,.45)' }, 'full')

  // Feature 1: reboot
  const reboot = el(overlay, { overflow: 'hidden' }, 'full')
  const rebootBlur = img(reboot, '', {}, 'cover')
  const rebootDark = el(reboot, { background: '#000' }, 'full')
  const rebootBoot = el(reboot, { position: 'absolute', left: px(SW / 2), top: px(SH / 2 + 40), transform: 'translate(-50%,-50%)', gap: '18px' }, 'col')
  const bootTrack = el(rebootBoot, { width: '180px', height: '5px', borderRadius: '2.5px', background: 'rgba(255,255,255,.2)', position: 'relative' })
  const bootFill = el(bootTrack, { height: '5px', borderRadius: '2.5px', background: 'rgba(255,255,255,.9)' }, 'abs')
  el(rebootBoot, { color: 'rgba(255,255,255,.5)', fontSize: '13px', fontWeight: 500 }, 'nowrap', L('Restarting…'))

  // "Restored automatically"
  const badge = el(overlay, { position: 'absolute', gap: '8px', padding: '7px 14px 7px 9px', borderRadius: '999px', background: '#fff',
    boxShadow: shadow('rgba(0,0,0,.25)', 10, 4), transformOrigin: '100% 100%', transform: 'translate(-50%, -50%)' }, 'row nowrap',
  `${icon('check', 20)}<span class="rounded" style="font-size:16px;font-weight:700;color:rgb(38,38,38)">${L('Restored automatically')}</span>`)

  // Feature 2: the ⌥ Space keycaps
  const caps = el(overlay, { position: 'absolute', left: px(SW / 2), top: px(SH * 0.775), gap: '12px', transform: 'translate(-50%, -50%)' }, 'row')
  const capEls = [['⌥', 'option', 84], ['', 'space', 240]].map(([sym, cap, w]) =>
    el(caps, { width: px(w), height: '76px', borderRadius: '14px', padding: '12px', display: 'flex', flexDirection: 'column',
      justifyContent: 'space-between', color: '#fff', position: 'relative' }, 'rounded',
    `<span style="font-size:26px;line-height:1">${sym || '&nbsp;'}</span><span style="font-size:13px;font-weight:600;color:rgba(255,255,255,.65)">${cap}</span>`))

  // One caption line per scene
  const captionLayer = el(overlay, { position: 'absolute', left: px(SW / 2), top: px(SH * 0.885) })
  const CAPTIONS = [
    [T.zoomOut + 0.7, T.drops + 0.15, L('Your Mac has several desktops')],
    [T.drops + 0.35, T.pushIn + 0.05, L('Every desktop gets its own set of folders')],
    [T.pushIn + 0.4, T.reboot + 0.05, L('Switch desktops, and your work is right there.')],
    [T.reboot + 0.3, T.hotkey + 0.05, L("Even after a restart, bring it up and it's all as you left it")],
    [T.hotkey + 0.25, T.morph + 0.1, L('Press %@ on any desktop to show or hide it', HOTKEY)],
  ].map(([start, end, text]) => ({
    start, end,
    node: el(captionLayer, { position: 'absolute', left: 0, top: 0, color: '#fff', fontSize: '26px', fontWeight: 700,
      padding: '10px 22px', borderRadius: '999px', background: 'rgba(0,0,0,.28)', boxShadow: shadow('rgba(0,0,0,.35)', 16, 4) },
    'rounded nowrap', text),
  }))

  // Scenes 5 and 6: window → icon → onboarding window
  const DESK = DESKS[swipeTarget]
  const morphWin = el(overlay, { position: 'absolute', overflow: 'hidden', background: WINDOW_BG, boxShadow: shadow('rgba(0,0,0,.4)', 24, 10) })
  const morphTint = el(morphWin, { background: DESK.hex }, 'full')
  const morphMini = el(morphWin, { position: 'absolute', width: '330px', height: '210px', transformOrigin: '0 0' })
  miniWindow(morphMini, DESK).style.boxShadow = 'inset 0 0 0 1px rgba(0,0,0,.12)'
  const card = el(overlay, { position: 'absolute', background: WINDOW_BG, overflow: 'hidden', boxShadow: shadow('rgba(0,0,0,.35)', 30, 14) })
  const cardGlow = el(card, {}, 'full')
  el(card, { boxShadow: 'inset 0 0 0 1px rgba(0,0,0,.08)', borderRadius: 'inherit' }, 'full')
  const iconSide = Math.min(160, SH * 0.16)
  const ICON_RECT = { x: SW / 2 - iconSide / 2, y: SH * 0.42 - iconSide / 2, w: iconSide, h: iconSide }
  const appIcon = img(overlay, APP_ICON, { position: 'absolute', width: px(iconSide * 1.12), height: px(iconSide * 1.12),
    filter: 'drop-shadow(0 12px 26px rgba(0,0,0,.45))' })
  const wordmark = el(overlay, { position: 'absolute', left: px(SW / 2), gap: '8px' }, 'col nowrap',
    `<div class="rounded" style="font-size:54px;font-weight:700;color:#fff;line-height:1.1">Perspace</div>
     <div style="font-size:18px;font-weight:500;color:rgba(255,255,255,.72)">${L('One workspace for every desktop.')}</div>`)

  // Skip
  const skip = el(overlay, { position: 'absolute', left: px(SW - 90), top: px(SH - 52), transform: 'translate(-50%,-50%)', gap: '8px',
    height: '32px', padding: '0 14px', borderRadius: '16px', background: 'rgba(0,0,0,.4)', color: 'rgba(255,255,255,.85)', fontSize: '13px', fontWeight: 500 },
  'row nowrap', `${L('Skip')}<span class="rounded" style="font-size:11px;font-weight:700;padding:1px 6px;border-radius:4px;box-shadow:inset 0 0 0 1px rgba(255,255,255,.4)">esc</span>`)

  // MARK: Frame

  function renderFrame(t) {
    t = Math.min(t, HOLD)
    const fadeIn = easeOut(progress(t, 0, T.zoomOut))
    const fadeAway = 1 - easeInOut(progress(t, T.handoff + 0.3, 0.75))
    const backdrop = easeInOut(progress(t, T.zoomOut, 0.5))
    const dim = easeInOut(progress(t, T.morph, 1.1))
    const cam = camera(t)
    const overlayOn = t < T.end
    show(overlay, overlayOn ? fadeIn : 0)

    show(mcBackdrop, backdrop * fadeAway)
    show(world, fadeAway)

    // Desktops
    const radius = cornerRadius(cam)
    const mc = mcAmount(cam)
    DESKS.forEach((desk, i) => {
      const { plane, wrap, ripple: rippleEl } = planes[i]
      const r = planeRect(i, cam)
      plane.style.transform = `translate(${r.x}px, ${r.y}px) scale(${cam.zoom})`
      plane.style.borderRadius = px(radius / cam.zoom)
      const visible = r.x < SW && r.x + r.w > 0
      plane.style.visibility = visible ? '' : 'hidden'
      const drop = dropProgress(i, t)
      const ds = effectiveDropStart(i, t)
      const ripple = progress(t, ds + 0.08, 0.8)
      const toggle = i === swipeTarget ? hotkeyVisibility(t) * shutdownVisibility(t) : 1
      const rippling = ripple > 0 && ripple < 1
      const glow = rippling ? `0 0 ${48 / cam.zoom}px ${rgba(desk.hex, 0.55 * (1 - ripple))}, ` : ''
      plane.style.boxShadow = `${glow}0 ${8 / cam.zoom}px ${36 / cam.zoom}px rgba(0,0,0,${0.35 * mc})`
      const winOn = drop > 0 && !(t >= T.morph && i === swipeTarget)
      if (winOn) {
        const scale = (0.84 + 0.16 * drop) * (0.94 + 0.06 * toggle)
        const dy = -(1 - Math.min(1, drop)) * SH * 0.08
        wrap.style.transform = `translateY(${dy}px) scale(${scale})`
        show(wrap, progress(t, ds, 0.18) * toggle)
      } else show(wrap, 0)
      // The ripple: the card's edge glows in its color, spreading out once
      if (rippling) {
        const pad = 14 * ripple
        place(rippleEl, { x: r.x - pad, y: r.y - pad, w: r.w + 2 * pad, h: r.h + 2 * pad })
        rippleEl.style.borderRadius = px(radius + 6 * ripple)
        rippleEl.style.borderWidth = px(3 * (1 - ripple) + 0.5)
        show(rippleEl, (1 - ripple) * 0.9)
      } else show(rippleEl, 0)
      // Labels
      labels[i].style.left = px(r.x + r.w / 2)
      labels[i].style.top = px(r.y - 18)
      show(labels[i], progress(t, T.drops - 0.6, 0.45) * (1 - progress(t, T.pushIn, 0.3)))
    })

    show(morphDim, dim * fadeAway)

    // Reboot
    const rb = T.reboot
    const dark = easeInOut(progress(t, rb + 0.3, 0.35)) * (1 - easeInOut(progress(t, rb + 1.45, 0.3)))
    const bar = easeInOut(progress(t, rb + 0.7, 0.65))
    const bootOn = progress(t, rb + 0.55, 0.2) * (1 - progress(t, rb + 1.4, 0.15))
    const blur = progress(t, rb + 0.8, 0.01) * (1 - easeInOut(progress(t, rb + 1.65, 0.45)))
    show(reboot, Math.max(dark, blur, bootOn) > 0 ? 1 : 0)
    show(rebootBlur, blur)
    rebootBlur.style.transform = `scale(${1 + 0.03 * blur})`
    show(rebootDark, dark)
    show(rebootBoot, bootOn)
    bootFill.style.width = px(Math.max(5, 180 * bar))

    // Restored badge
    if (t > redropStart && t < T.hotkey + 0.4) {
      const start = redropStart + 0.35
      const on = progress(t, start, 0.01) * (1 - easeInOut(progress(t, T.hotkey - 0.05, 0.3)))
      const pop = spring(t - start, 0.4, 0.6)
      const w = windowRect(planeRect(swipeTarget, cam))
      badge.style.left = px(w.x + w.w - 60)
      badge.style.top = px(w.y - 24)
      badge.style.transform = `translate(-50%, -50%) scale(${Math.max(0, pop)})`
      show(badge, t < start ? 0 : on)
    } else show(badge, 0)

    // Keycaps
    const capsOn = easeOut(progress(t, T.hotkey, 0.35)) * (1 - progress(t, T.morph, 0.3))
    const press = at => { const p = progress(t, at, 0.22); return p > 0 && p < 1 ? Math.sin(p * Math.PI) : 0 }
    const pressed = Math.max(press(T.hotkey + 0.4), press(T.hotkey + 0.95))
    show(caps, capsOn)
    caps.style.transform = `translate(-50%, -50%) scale(${0.94 + 0.06 * capsOn})`
    for (const cap of capEls) {
      cap.style.background = `linear-gradient(rgba(255,255,255,${0.14 + 0.16 * pressed}), rgba(255,255,255,${0.14 + 0.16 * pressed})), rgba(0,0,0,.35)`
      cap.style.boxShadow = `inset 0 0 0 1px rgba(255,255,255,${0.3 + 0.4 * pressed}), 0 ${(1 - pressed) * 4}px ${(1 - pressed) * 6}px rgba(0,0,0,.4)`
      cap.style.transform = `translateY(${pressed * 3}px)`
    }

    // Captions
    for (const c of CAPTIONS) {
      const on = easeOut(progress(t, c.start, 0.45)) * (1 - easeInOut(progress(t, c.end - 0.3, 0.3)))
      show(c.node, on)
      if (on > 0) {
        c.node.style.transform = `translate(-50%, -50%) translateY(${8 * (1 - on)}px)`
        c.node.style.filter = on < 1 ? `blur(${6 * (1 - on)}px)` : ''
      }
    }

    // Window → icon → onboarding window
    if (t >= T.morph) {
      const winRect = windowRect(planeRect(swipeTarget, fullCamera(swipeTarget)))
      const m = spring(t - T.morph, 1.4, 0.88)
      const morphRect = lerpRect(winRect, ICON_RECT, m)
      const morphRadius = lerp(winRect.w * 0.022, iconSide * 0.225, Math.min(1, m))
      const contentFade = 1 - progress(t, T.morph + 0.1, 0.6)
      const iconOn = progress(t, T.morph + 0.6, 0.65)
      const grow = spring(t - T.handoff - 0.05, 0.85, 0.9)
      const cardRect = lerpRect(ICON_RECT, HANDOFF, grow)
      const cardRadius = lerp(iconSide * 0.225, 12, Math.min(1, grow))
      const cardOpacity = 1 - progress(t, T.showWindow + 0.05, 0.3)
      const iconAway = 1 - progress(t, T.handoff + 0.02, 0.2)
      const word = easeOut(progress(t, T.morph + 0.9, 0.8)) * iconAway
      const iconFrame = grow > 0 ? cardRect : morphRect

      if (iconOn < 1) {
        place(morphWin, morphRect)
        morphWin.style.borderRadius = px(morphRadius)
        show(morphTint, 0.35 * (1 - contentFade))
        const mw = Math.max(1, morphRect.w)
        morphMini.style.left = '0px'
        morphMini.style.top = px((morphRect.h - mw * 210 / 330) / 2)
        morphMini.style.transform = `scale(${mw / 330})`
        show(morphMini, contentFade)
        show(morphWin, (1 - iconOn) * iconAway)
      } else show(morphWin, 0)

      if (grow > 0) {
        place(card, cardRect)
        card.style.borderRadius = px(cardRadius)
        cardGlow.style.background = `radial-gradient(circle ${Math.max(1, cardRect.w) * 0.9}px at 0 0, ${rgba(DESK.hex, 0.35)}, transparent)`
        show(card, cardOpacity)
      } else show(card, 0)

      const s = Math.min(iconFrame.w, iconFrame.h) / iconSide
      appIcon.style.left = px(iconFrame.x + iconFrame.w / 2 - iconSide * 0.56)
      appIcon.style.top = px(iconFrame.y + iconFrame.h / 2 - iconSide * 0.56)
      appIcon.style.transform = `scale(${s})`
      show(appIcon, iconOn * iconAway)

      wordmark.style.top = px(ICON_RECT.y + ICON_RECT.h + 74 + 10 * (1 - word))
      wordmark.style.transform = 'translate(-50%, -50%)'
      wordmark.style.filter = word < 1 ? `blur(${10 * (1 - word)}px)` : ''
      show(wordmark, word)
    } else {
      show(morphWin, 0); show(card, 0); show(appIcon, 0); show(wordmark, 0)
    }

    show(skip, 0) // The Skip button is left out of the video

    // The onboarding window: handed over transparent at T.handoff, fades in at T.showWindow (0.25 s)
    show(onboarding, t >= T.showWindow ? Math.min(1, (t - T.showWindow) / 0.25) : 0)
    // WelcomeStep's appear animation starts when the window is created (at the hand-off), still transparent
    const appeared = spring(t - (T.handoff + 0.08), 0.7, 0.78)
    welcome.appIcon.style.transform = `scale(${0.8 + 0.2 * appeared})`
    show(welcome.appIcon, clamp(appeared))
    show(welcome.demo, clamp(appeared))
    welcome.demo.style.transform = `translateY(${12 * (1 - appeared)}px)`
    show(welcome.benefits, clamp(appeared))
  }

  const ready = (async () => {
    const blurred = await BLURRED
    for (const node of [mcBackdropImg, morphDimImg, rebootBlur]) node.src = blurred
    await document.fonts.ready
    // minimumScaleFactor(0.75): longer workspace names shrink a little before being cut off
    for (const name of document.querySelectorAll('.deskname')) {
      const fit = name.clientWidth / name.scrollWidth
      if (fit < 1) name.style.fontSize = px(11 * Math.max(0.75, fit * 0.96))
    }
    await Promise.all([...document.images].map(i => (i.complete ? null : new Promise(r => { i.onload = i.onerror = r }))))
    renderFrame(0)
  })()

  window.INTRO = { renderFrame, duration: DURATION, ready, T }

  // Opened in a browser: play it live (click to restart, ?t=8.5 to freeze a moment)
  if (!params.has('render')) {
    ready.then(() => {
      const freeze = params.get('t')
      if (freeze !== null) { renderFrame(Number(freeze)); return }
      let start = performance.now()
      document.addEventListener('click', () => { start = performance.now() })
      const tick = now => { renderFrame(Math.min(DURATION, (now - start) / 1000)); requestAnimationFrame(tick) }
      requestAnimationFrame(tick)
    })
  }
})()
