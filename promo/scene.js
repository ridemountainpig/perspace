// Perspace promo video (~29 s, 1920×1080).
// Built on the first-launch intro animation (Sources/Perspace/Intro.swift): the same single continuous shot,
// the same camera, timing curves, captions and window → icon morph, extended into a promo:
//   0 the problem (Finder windows jump desktops, everything has to be reopened after a restart)
//   1 brand sting: the icon appears and flies into the menu bar
//   2 zoom out to Mission Control → each desktop drops in its own workspace → push in, switch desktops
//   3 restored automatically after a restart → ⌥ Space shows or hides it
//   4 a closer look at the workspace window: tabs, split view, Quick Look, background copy + undo, the menu bar overview
//   5 the window turns into the app icon → wordmark, tagline, download
// Like the intro, every frame is a pure function of time: renderFrame(t) can be called for any t, in any order.

(() => {
  const W = 1920
  const H = 1080

  /** Start time of each scene (seconds). Keep in sync with make-music.py. */
  const P = {
    hookJump: 1.15,
    hook2: 2.0,
    brand: 3.6,
    brandOut: 5.0,
    zoomOut: 5.8,
    drops: 7.2,
    dropGap: 0.4,
    pushIn: 9.4,
    swipe: 10.6,
    reboot: 11.6,
    hotkey: 14.6,
    hero: 16.3,
    feat1: 16.9,
    feat2: 18.9,
    feat3: 20.9,
    morph: 23.0,
    outro: 25.0,
    fadeOut: 28.2,
    end: 29.0,
  }
  P.redrop = P.reboot + 2.1

  const params = new URLSearchParams(location.search)
  const lang = window.PROMO_STRINGS[params.get('lang')] ? params.get('lang') : 'zh-Hant'
  const S = window.PROMO_STRINGS[lang]
  document.documentElement.lang = lang

  // MARK: Timing curves (same as Curve in Intro.swift)

  const clamp = x => Math.min(1, Math.max(0, x))
  const progress = (t, start, duration) => clamp((t - start) / duration)
  const easeInOut = x => { x = clamp(x); return x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2 }
  const easeOut = x => 1 - Math.pow(1 - clamp(x), 3)
  const easeIn = x => Math.pow(clamp(x), 3)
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
  /** Fades in at start, out at end (the caption envelope from the intro) */
  const window_ = (t, start, end, fin = 0.45, fout = 0.3) =>
    easeOut(progress(t, start, fin)) * (1 - easeInOut(progress(t, end - fout, fout)))

  // MARK: Look

  const hexToRgb = hex => {
    const n = parseInt(hex.slice(1), 16)
    return [(n >> 16) & 255, (n >> 8) & 255, n & 255]
  }
  const rgba = (hex, a) => `rgba(${hexToRgb(hex).join(',')},${a})`
  const grad = (colors, angle = 135) =>
    `linear-gradient(${angle}deg, ${colors.map(c => `rgb(${c.map(v => Math.round(v * 255)).join(',')})`).join(', ')})`

  /** The illustrated desktops (IntroDesk.all in IntroArt.swift) */
  const DESKS = [
    { name: S.desks[0], hex: '#3B8FE8', symbol: 'code', folders: ['Projects', 'Downloads', 'Notes'],
      wall: [[0.16, 0.30, 0.62], [0.36, 0.22, 0.58]] },
    { name: S.desks[1], hex: '#E86AA6', symbol: 'brush', folders: ['Mockups', 'Desktop', 'Fonts'],
      wall: [[0.62, 0.24, 0.42], [0.86, 0.50, 0.36]] },
    { name: S.desks[2], hex: '#2FB89A', symbol: 'house', folders: ['Documents', 'Photos', 'Taxes'],
      wall: [[0.12, 0.46, 0.44], [0.30, 0.58, 0.30]] },
  ]
  const BACKDROP = [[0.28, 0.30, 0.40], [0.48, 0.42, 0.62]]
  const CURRENT = 0
  const TARGET = 1
  const DESIGN = DESKS[TARGET]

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
  const px = v => `${v}px`
  function place(node, r) {
    node.style.left = px(r.x); node.style.top = px(r.y); node.style.width = px(r.w); node.style.height = px(r.h)
  }
  const show = (node, opacity) => {
    node.style.opacity = opacity
    // visibility, not display (many nodes are flex through their inline style); '' so a hidden parent hides its children
    node.style.visibility = opacity > 0.001 ? '' : 'hidden'
  }

  /** Small line icons standing in for the SF Symbols the app uses */
  const ICONS = {
    folder: '<path fill="currentColor" d="M2.5 6.2A1.7 1.7 0 0 1 4.2 4.5h4.7l2.1 2.1h8.8a1.7 1.7 0 0 1 1.7 1.7v9.5a1.7 1.7 0 0 1-1.7 1.7H4.2a1.7 1.7 0 0 1-1.7-1.7z"/>',
    code: '<path fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" d="M8.5 7 3.5 12l5 5M15.5 7l5 5-5 5"/>',
    brush: '<path fill="currentColor" d="M19.6 3.2a1.6 1.6 0 0 1 2.2 2.2l-8.3 9.2-3.1-3.1zM9.2 13c1.6 0 2.9 1.3 2.9 2.9 0 2.6-2.4 4.6-6.2 4.6-1.2 0-2.3-.2-3.3-.6 1.4-.8 1.9-1.9 2.2-3.3.4-2 1.9-3.6 4.4-3.6z"/>',
    house: '<path fill="currentColor" d="M12 3.2 2.6 11.1a1 1 0 0 0 1.3 1.5l.6-.5v7.7c0 .9.7 1.6 1.6 1.6h3.8v-5.6h4.2v5.6h3.8c.9 0 1.6-.7 1.6-1.6v-7.7l.6.5a1 1 0 0 0 1.3-1.5z"/>',
    check: '<circle cx="12" cy="12" r="11" fill="#34bd66"/><path fill="none" stroke="#fff" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" d="m7 12.4 3.3 3.2L17 8.6"/>',
    wifi: '<path fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" d="M2.5 9.2a14 14 0 0 1 19 0M5.8 12.6a9.2 9.2 0 0 1 12.4 0M9.1 16a4.4 4.4 0 0 1 5.8 0"/><circle cx="12" cy="19.2" r="1.6" fill="currentColor"/>',
    battery: '<rect x="1.5" y="7" width="18.5" height="10" rx="3" fill="none" stroke="currentColor" stroke-width="1.6"/><rect x="3.5" y="9" width="11" height="6" rx="1.4" fill="currentColor"/><path d="M21.6 10.2v3.6" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
    apple: '<path fill="currentColor" d="M16.4 12.7c0-2.3 1.9-3.4 2-3.5-1.1-1.6-2.8-1.8-3.4-1.8-1.4-.1-2.8.9-3.5.9-.7 0-1.8-.8-3-.8-1.6 0-3 .9-3.8 2.3-1.6 2.8-.4 7 1.2 9.3.8 1.1 1.7 2.4 2.9 2.3 1.2 0 1.6-.7 3-.7s1.8.7 3 .7c1.3 0 2.1-1.1 2.8-2.3.9-1.3 1.3-2.6 1.3-2.6s-2.5-1-2.5-3.8zM14.1 5.9c.6-.8 1.1-1.8 1-2.9-.9 0-2.1.6-2.7 1.4-.6.7-1.1 1.8-1 2.8 1 .1 2.1-.5 2.7-1.3z"/>',
    cloud: '<path fill="currentColor" d="M7 19a5 5 0 0 1-.6-10 6.5 6.5 0 0 1 12.3 2.3A4 4 0 0 1 18 19z"/>',
    drive: '<rect x="2.5" y="7" width="19" height="10" rx="2.5" fill="currentColor"/><circle cx="17.5" cy="12" r="1.3" fill="#fff"/>',
    plus: '<path fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" d="M12 5v14M5 12h14"/>',
    doc: '<path fill="currentColor" d="M6 2.5h8l5 5v13a1.5 1.5 0 0 1-1.5 1.5h-11A1.5 1.5 0 0 1 5 20.5v-16A2 2 0 0 1 6 2.5z" opacity=".9"/>',
    copy: '<rect x="8" y="8" width="12" height="13" rx="2.2" fill="currentColor"/><rect x="4" y="3" width="12" height="13" rx="2.2" fill="currentColor" opacity=".45"/>',
    xmark: '<circle cx="12" cy="12" r="10" fill="currentColor" opacity=".16"/><path stroke="currentColor" stroke-width="2" stroke-linecap="round" d="m8.6 8.6 6.8 6.8m0-6.8-6.8 6.8"/>',
    list: '<path stroke="currentColor" stroke-width="2" stroke-linecap="round" d="M8 6h12M8 12h12M8 18h12M4 6h.01M4 12h.01M4 18h.01"/>',
    grid: '<rect x="3.5" y="3.5" width="7" height="7" rx="1.6" fill="currentColor"/><rect x="13.5" y="3.5" width="7" height="7" rx="1.6" fill="currentColor"/><rect x="3.5" y="13.5" width="7" height="7" rx="1.6" fill="currentColor"/><rect x="13.5" y="13.5" width="7" height="7" rx="1.6" fill="currentColor"/>',
    slider: '<path stroke="currentColor" stroke-width="2" stroke-linecap="round" d="M4 7h16M4 17h16"/><circle cx="9" cy="7" r="2.6" fill="#fff" stroke="currentColor" stroke-width="2"/><circle cx="15" cy="17" r="2.6" fill="#fff" stroke="currentColor" stroke-width="2"/>',
    window: '<rect x="3" y="4.5" width="18" height="15" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M3 9h18" stroke="currentColor" stroke-width="2"/>',
    search: '<circle cx="10.5" cy="10.5" r="6.5" fill="none" stroke="currentColor" stroke-width="2.2"/><path d="m15.5 15.5 5 5" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"/>',
    sidebar: '<rect x="2.5" y="4.5" width="19" height="15" rx="3" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M9.5 4.5v15" stroke="currentColor" stroke-width="1.8"/><path d="M5 8h2.2M5 11h2.2M5 14h2.2" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"/>',
    dock: '<rect x="2.5" y="4" width="19" height="16" rx="3" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M2.5 8h19" stroke="currentColor" stroke-width="1.6"/><rect x="6" y="15" width="12" height="2.4" rx="1.2" fill="currentColor"/>',
    download: '<circle cx="12" cy="12" r="9.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M12 7v9M8.2 12.6 12 16.4l3.8-3.8" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
    docline: '<path d="M6.5 2.8h7.2l4.8 4.8v12.2a1.6 1.6 0 0 1-1.6 1.6H6.5a1.6 1.6 0 0 1-1.6-1.6V4.4a1.6 1.6 0 0 1 1.6-1.6zM13.5 3v4.8h4.8" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round"/>',
    photoline: '<rect x="2.5" y="4.5" width="19" height="15" rx="2.6" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="m3.5 17.5 5.2-5.2 3.8 3.8 2.5-2.5 5.5 5" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linejoin="round"/><circle cx="15.8" cy="9" r="1.8" fill="currentColor"/>',
    macfolder: '<path fill="#4ea7ec" d="M2 6.4A2 2 0 0 1 4 4.4h5.2l2 2H20a2 2 0 0 1 2 2v10.2a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2z"/><path fill="#7cc4f8" d="M2 9.3a1.6 1.6 0 0 1 1.6-1.6h16.8A1.6 1.6 0 0 1 22 9.3v9.3a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2z"/>',
    docfile: '<path fill="#fff" stroke="#c9ccd2" stroke-width="1" d="M6 2.5h8.5l5 5v13a1.5 1.5 0 0 1-1.5 1.5H6a1.5 1.5 0 0 1-1.5-1.5V4A1.5 1.5 0 0 1 6 2.5z"/><path fill="#e3e5ea" d="M14.5 2.5v5h5z"/><path d="M7.5 12h9M7.5 15h9M7.5 18h6" stroke="#d3d6dc" stroke-width="1.2"/>',
    eject: '<path fill="currentColor" d="M12 4 4 14h16zM4 17h16v3H4z"/>',
    gear: '<circle cx="12" cy="12" r="3.2" fill="none" stroke="currentColor" stroke-width="1.8"/><path fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" d="M10.3 2.8h3.4l.5 2.6 1.9.8 2.2-1.5 2.4 2.4-1.5 2.2.8 1.9 2.6.5v3.4l-2.6.5-.8 1.9 1.5 2.2-2.4 2.4-2.2-1.5-1.9.8-.5 2.6h-3.4l-.5-2.6-1.9-.8-2.2 1.5-2.4-2.4 1.5-2.2-.8-1.9-2.6-.5v-3.4l2.6-.5.8-1.9-1.5-2.2 2.4-2.4 2.2 1.5 1.9-.8z"/>',
    chevL: '<path d="M15 4.5 7.5 12l7.5 7.5" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>',
    chevR: '<path d="M9 4.5 16.5 12 9 19.5" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>',
    airdrop: '<path d="M6.3 17.3a8 8 0 1 1 11.4 0M8.8 14.8a4.6 4.6 0 1 1 6.4 0" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/><circle cx="12" cy="11.6" r="1.6" fill="currentColor"/><path d="M12 14.5 9 21h6z" fill="currentColor"/>',
    share: '<path d="M8.5 9.5H7a1.5 1.5 0 0 0-1.5 1.5v8A1.5 1.5 0 0 0 7 20.5h10a1.5 1.5 0 0 0 1.5-1.5v-8A1.5 1.5 0 0 0 17 9.5h-1.5M12 14V3M8.5 6.5 12 3l3.5 3.5" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
    ellipsis: '<circle cx="12" cy="12" r="9.2" fill="none" stroke="currentColor" stroke-width="1.6"/><circle cx="8" cy="12" r="1.3" fill="currentColor"/><circle cx="12" cy="12" r="1.3" fill="currentColor"/><circle cx="16" cy="12" r="1.3" fill="currentColor"/>',
    xsmall: '<path d="m6 6 12 12M18 6 6 18" stroke="currentColor" stroke-width="2.6" stroke-linecap="round"/>',
    xfill: '<circle cx="12" cy="12" r="10" fill="currentColor"/><path d="m8.6 8.6 6.8 6.8m0-6.8-6.8 6.8" stroke="#fff" stroke-width="2.2" stroke-linecap="round"/>',
  }
  const icon = (name, size, color = 'currentColor') =>
    `<svg width="${size}" height="${size}" viewBox="0 0 24 24" style="color:${color}">${ICONS[name]}</svg>`

  const trafficLights = (size, gap) =>
    `<div class="row" style="gap:${gap}px">${['#ff5f57', '#febc2e', '#28c840']
      .map(c => `<div style="width:${size}px;height:${size}px;border-radius:50%;background:${c}"></div>`).join('')}</div>`

  /** A photo-like thumbnail (gradient sky, sun, hills), like the banner's Design window */
  function photo(colors, w, h, radius) {
    const [a, b] = colors
    return `<div style="position:relative;width:${w}px;height:${h}px;border-radius:${radius}px;overflow:hidden;background:linear-gradient(160deg,${a},${b})">
      <div style="position:absolute;right:${w * 0.16}px;top:${h * 0.16}px;width:${w * 0.16}px;height:${w * 0.16}px;border-radius:50%;background:rgba(255,255,255,.85)"></div>
      <svg style="position:absolute;left:0;bottom:0" width="${w}" height="${h * 0.62}" viewBox="0 0 100 62" preserveAspectRatio="none">
        <path d="M0 62V40l22-22 18 18 14-12 46 38z" fill="rgba(255,255,255,.55)"/>
        <path d="M0 62V50l30-20 24 18 18-10 28 24z" fill="rgba(255,255,255,.8)"/></svg></div>`
  }
  const PHOTOS = [
    ['#f6a77b', '#f07a8a'], ['#f39ac0', '#e86aa6'], ['#a99cf5', '#7d6be8'], ['#8ec5f5', '#4b8fe0'],
    ['#8fdcb5', '#3fb98a'], ['#f8d77a', '#f0a83c'], ['#f5b0a0', '#e8706a'], ['#b5c3f7', '#8e7cf0'],
  ]

  // MARK: Desktop pieces (MenuBarMock / DockMock in IntroArt.swift)

  function menuBar(parent) {
    const h = H * 0.045
    const bar = el(parent, { position: 'absolute', left: 0, top: 0, width: px(W), height: px(h), padding: `0 ${h * 0.6}px`,
      background: 'rgba(255,255,255,.5)', color: 'rgba(0,0,0,.82)', fontSize: px(h * 0.46), fontWeight: 500, gap: px(h * 0.7) },
    'row nowrap')
    el(bar, {}, '', icon('apple', h * 0.52))
    S.menu.forEach((m, i) => el(bar, { fontWeight: i === 0 ? 700 : 500 }, '', m))
    el(bar, { flex: 1 })
    const folder = el(bar, { padding: `${h * 0.1}px ${h * 0.25}px`, borderRadius: px(h * 0.2) }, '', icon('folder', h * 0.5))
    el(bar, {}, '', icon('wifi', h * 0.5))
    el(bar, {}, '', icon('battery', h * 0.6))
    el(bar, {}, '', '9:41')
    return folder
  }

  function dock(parent) {
    const s = H * 0.07
    const tints = ['#408cf2', '#f2f2f7', '#fa734d', '#59c773', '#9e73f2', '#fabf40', '#4d4d57']
    const d = el(parent, { position: 'absolute', bottom: px(10), left: '50%', transform: 'translateX(-50%)', gap: px(s * 0.22),
      padding: `${s * 0.2}px ${s * 0.25}px`, borderRadius: px(s * 0.38), background: 'rgba(255,255,255,.22)',
      border: '1px solid rgba(255,255,255,.25)' }, 'row')
    for (const c of tints) {
      el(d, { width: px(s), height: px(s), borderRadius: px(s * 0.24),
        background: `linear-gradient(${c}, ${c}bf)` })
    }
  }

  function wallpaper(parent, colors) {
    const w = el(parent, { background: grad(colors) }, 'full')
    // A couple of soft light blobs so the flat gradient reads as a wallpaper
    el(w, { background: 'radial-gradient(60% 50% at 78% 22%, rgba(255,255,255,.18), transparent 70%), radial-gradient(50% 60% at 12% 88%, rgba(0,0,0,.18), transparent 70%)' }, 'full')
    return w
  }

  /** MiniWorkspaceWindow (OnboardingViews.swift), light appearance, 330×210 points */
  function miniWindow(parent, desk) {
    const c = desk.hex
    const win = el(parent, { position: 'absolute', left: 0, top: 0, width: '330px', height: '210px', borderRadius: '11px',
      overflow: 'hidden', background: `linear-gradient(${rgba(c, 0.2)}, ${rgba(c, 0.2)}), #ececec`,
      border: '0.6px solid rgba(0,0,0,.12)', boxShadow: '0 8px 16px rgba(0,0,0,.2)', display: 'flex', transformOrigin: '0 0' })
    const side = el(win, { width: '110px', padding: '10px', fontSize: '10px', color: '#1d1d1f' })
    el(side, { marginBottom: '8px' }, '', trafficLights(7, 4))
    el(side, { gap: '6px', marginBottom: '6px', fontSize: '11px', fontWeight: 600 }, 'row nowrap',
      `<div class="row" style="justify-content:center;width:18px;height:18px;border-radius:5px;background:${c};color:#fff">${icon(desk.symbol, 10)}</div>${desk.name}`)
    desk.folders.forEach((f, i) => el(side, { gap: '5px', padding: '3px 6px', marginBottom: '4px', borderRadius: '5px',
      background: i === 0 ? rgba(c, 0.24) : 'transparent' }, 'row nowrap', `${icon('folder', 10, c)}${f}`))
    const main = el(win, { flex: 1, margin: '6px', borderRadius: '8px', background: 'rgba(255,255,255,.92)', padding: '10px',
      display: 'grid', gridTemplateColumns: 'repeat(3, 1fr)', rowGap: '10px', alignContent: 'start' })
    for (let i = 0; i < 9; i++) {
      el(main, { display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '4px' }, '',
        `<div style="width:22px;height:26px;border-radius:3px;background:${i % 4 === 0 ? rgba(c, 0.55) : 'rgba(0,0,0,.09)'}"></div>
         <div style="width:26px;height:4px;border-radius:2px;background:rgba(0,0,0,.08)"></div>`)
    }
    return win
  }

  /** An ordinary Finder-style window for the opening "problem" shot */
  function finderWindow(parent, title, w, h) {
    const win = el(parent, { position: 'absolute', width: px(w), height: px(h), borderRadius: '16px', overflow: 'hidden',
      background: '#f4f4f6', border: '1px solid rgba(0,0,0,.14)', boxShadow: '0 24px 60px rgba(0,0,0,.35)', display: 'flex',
      flexDirection: 'column' })
    const bar = el(win, { height: '52px', padding: '0 20px', gap: '20px', borderBottom: '1px solid rgba(0,0,0,.07)', fontSize: '19px',
      fontWeight: 600, color: '#333' }, 'row nowrap', `${trafficLights(14, 9)}<span>${title}</span>`)
    bar.style.background = '#ececee'
    const body = el(win, { flex: 1, display: 'flex' })
    const side = el(body, { width: px(w * 0.26), background: '#e6e6ea', padding: '18px 14px' })
    for (let i = 0; i < 5; i++) {
      el(side, { gap: '10px', marginBottom: '14px' }, 'row', `${icon('folder', 18, '#5aa0f0')}
        <div style="height:9px;width:${50 + ((i * 29) % 40)}px;border-radius:5px;background:rgba(0,0,0,.16)"></div>`)
    }
    const list = el(body, { flex: 1, padding: '16px 20px' })
    for (let i = 0; i < 8; i++) {
      el(list, { gap: '12px', height: '34px', borderRadius: '6px', padding: '0 8px', background: i === 2 ? 'rgba(59,143,232,.16)' : '' }, 'row',
        `${icon(i < 3 ? 'folder' : 'doc', 18, i < 3 ? '#5aa0f0' : '#a3a7ae')}
         <div style="height:9px;width:${140 + ((i * 53) % 120)}px;border-radius:5px;background:rgba(0,0,0,.15)"></div>
         <div style="flex:1"></div><div style="height:9px;width:70px;border-radius:5px;background:rgba(0,0,0,.08)"></div>`)
    }
    return win
  }

  // MARK: Camera (Scene / Camera in Intro.swift)

  const N = DESKS.length
  const gap = W * 0.08
  const mcZoom = Math.min(0.30, W * 0.82 / (N * W + (N - 1) * gap))
  const planeOrigin = i => i * (W + gap)
  const fullCamera = i => ({ zoom: 1, fx: planeOrigin(i) + W / 2, fy: H / 2, ax: W / 2, ay: H / 2 })
  const rowWidth = N * W + (N - 1) * gap
  const mcCamera = { zoom: mcZoom, fx: rowWidth / 2, fy: H / 2, ax: W / 2, ay: H * 0.46 }
  function mix(a, b, p) {
    return { zoom: Math.exp(lerp(Math.log(a.zoom), Math.log(b.zoom), p)),
      fx: lerp(a.fx, b.fx, p), fy: lerp(a.fy, b.fy, p), ax: lerp(a.ax, b.ax, p), ay: lerp(a.ay, b.ay, p) }
  }
  function camera(t) {
    const full = fullCamera(CURRENT)
    if (t < P.zoomOut) return full
    if (t < P.drops) return mix(full, mcCamera, spring(t - P.zoomOut, 1.25, 0.95))
    if (t < P.pushIn) return mcCamera
    if (t < P.swipe) return mix(mcCamera, full, easeInOut(progress(t, P.pushIn, 0.85)))
    return mix(full, fullCamera(TARGET), spring(t - P.swipe, 0.8, 1))
  }
  const planeRect = (i, c) => ({ x: (planeOrigin(i) - c.fx) * c.zoom + c.ax, y: (0 - c.fy) * c.zoom + c.ay, w: W * c.zoom, h: H * c.zoom })
  const mcAmount = c => clamp((1 - c.zoom) / (1 - mcZoom))
  /** The workspace window inside a desktop (same 330:210 ratio as the illustrated window) */
  function windowRect(plane) {
    const w = Math.min(plane.w * 0.66, plane.h * 0.44 * 330 / 210)
    const h = w * 210 / 330
    return { x: plane.x + plane.w / 2 - w / 2, y: plane.y + plane.h * 0.45 - h / 2, w, h }
  }
  const dropStart = i => P.drops + 0.05 + i * P.dropGap
  const effectiveDropStart = (i, t) => (i === TARGET && t >= P.reboot + 0.7 ? P.redrop : dropStart(i))
  const dropProgress = (i, t) => spring(t - effectiveDropStart(i, t), 0.6, 0.7)
  const shutdownVisibility = t => (t < P.reboot + 0.7 ? 1 - easeInOut(progress(t, P.reboot, 0.4)) : 1)
  function hotkeyVisibility(t) {
    const hide = easeInOut(progress(t, P.hotkey + 0.45, 0.22))
    const shown = Math.min(1, spring(t - (P.hotkey + 1.0), 0.45, 0.75))
    return 1 - hide + hide * shown
  }

  // MARK: Build the stage

  const backdrop = el(stage, { background: grad(BACKDROP), filter: 'blur(30px)', transform: 'scale(1.1)' }, 'full')
  el(backdrop, { background: 'rgba(0,0,0,.04)' }, 'full')

  const world = el(stage, {}, 'full')
  const desks = DESKS.map((desk, i) => {
    const plane = el(world, {}, 'plane')
    const wall = wallpaper(plane, desk.wall)
    const winLayer = el(plane, {}, 'full')
    const folder = menuBar(plane)
    // No Dock: the bottom of the frame belongs to the captions, like the intro
    const local = windowRect({ x: 0, y: 0, w: W, h: H })
    const wrap = el(winLayer, { position: 'absolute', transformOrigin: '50% 50%' })
    place(wrap, local)
    const mini = miniWindow(wrap, desk)
    mini.style.transform = `scale(${local.w / 330})`
    const ripple = el(stage, { position: 'absolute', border: `3px solid ${desk.hex}`, pointerEvents: 'none' })
    const label = el(stage, { position: 'absolute', color: 'rgba(0,0,0,.72)', fontSize: '21px', fontWeight: 600,
      textShadow: '0 0 8px rgba(255,255,255,.8)', transform: 'translate(-50%, -50%)' }, 'nowrap', S.desktop(i + 1))
    return { plane, wrap, folder, ripple, label, winLayer, wall }
  })

  // Opening shot: ordinary Finder windows on desktop 1
  const hookTitles = ['Downloads', 'Projects', 'Documents']
  const hookSpots = [{ x: 210, y: 170, w: 820, h: 520 }, { x: 900, y: 260, w: 760, h: 480 }, { x: 470, y: 460, w: 700, h: 440 }]
  const hookCascade = [{ x: 380, y: 140 }, { x: 470, y: 215 }, { x: 560, y: 290 }]
  const hookWins = hookTitles.map((title, i) => finderWindow(desks[CURRENT].winLayer, title, hookSpots[i].w, hookSpots[i].h))
  const restartFlash = el(stage, { background: '#000' }, 'full')

  // Brand sting
  const brandDim = el(stage, { background: 'rgba(255,255,255,.55)' }, 'full')
  const brandIcon = document.createElement('img')
  brandIcon.src = '../Resources/icon-1024.png'
  Object.assign(brandIcon.style, { position: 'absolute', filter: 'drop-shadow(0 14px 30px rgba(0,0,0,.45))' })
  stage.appendChild(brandIcon)
  const brandWord = el(stage, { position: 'absolute', left: px(W / 2), top: px(H * 0.42 + 175), transform: 'translate(-50%, -50%)',
    color: '#1d1d1f', fontSize: '84px', fontWeight: 800, letterSpacing: '-1px' },
  'rounded nowrap', 'Perspace')

  const labels = desks.map(d => d.label)
  labels.forEach(l => stage.appendChild(l))

  // Close look at the workspace window
  const heroDim = el(stage, { background: 'rgba(60,40,45,.35)', top: px(H * 0.045) }, 'full')
  const HERO = { x: 340, y: 100, w: 1240, h: 1240 * 210 / 330 }
  // The window's own layout in points (FileContentViewController / WorkspaceWindowController), scaled up to HERO
  const PT = { w: 920, h: 920 * 210 / 330 }
  const SIDE_R = 222
  const CARD = { x: SIDE_R + 6, y: 8, w: PT.w - 8 - SIDE_R - 6, h: PT.h - 16 }
  const THUMB = { w: 132, h: 108 }
  const hero = el(stage, { position: 'absolute', overflow: 'hidden', borderRadius: '16px', background: '#ececec',
    boxShadow: '0 30px 80px rgba(0,0,0,.45)' })
  const heroTint = el(hero, { background: DESIGN.hex }, 'full')
  const heroMini = el(hero, { transformOrigin: '0 0' }, 'abs')
  miniWindow(heroMini, DESIGN).style.boxShadow = 'none'
  const heroBody = el(hero, { width: px(HERO.w), height: px(HERO.h), transformOrigin: '0 0' }, 'abs')
  const parts = buildHero(heroBody)

  // Morph and outro
  const morphDim = el(stage, {}, 'full')
  const morphBg = el(morphDim, { background: grad(DESIGN.wall), filter: 'blur(40px)', transform: 'scale(1.15)' }, 'full')
  el(morphDim, { background: 'rgba(255,255,255,.45)' }, 'full')

  // Restart: black screen with a thin progress bar, then the blurred wallpaper sharpens
  const reboot = el(stage, {}, 'full')
  const rebootBlur = el(reboot, { background: grad(DESIGN.wall), filter: 'blur(36px)' }, 'full')
  const rebootDark = el(reboot, { background: '#000' }, 'full')
  const rebootBoot = el(reboot, { position: 'absolute', left: px(W / 2), top: px(H / 2 + 52), transform: 'translate(-50%,-50%)',
    display: 'flex', flexDirection: 'column', alignItems: 'center', gap: '22px' })
  const bootTrack = el(rebootBoot, { width: '234px', height: '6px', borderRadius: '3px', background: 'rgba(255,255,255,.2)', position: 'relative' })
  const bootFill = el(bootTrack, { height: '6px', borderRadius: '3px', background: 'rgba(255,255,255,.9)' }, 'abs')
  el(rebootBoot, { color: 'rgba(255,255,255,.5)', fontSize: '17px', fontWeight: 500 }, 'nowrap', S.restarting)

  const badge = el(stage, { position: 'absolute', gap: '10px', padding: '9px 18px 9px 11px', borderRadius: '999px', background: '#fff',
    boxShadow: '0 5px 13px rgba(0,0,0,.25)', transformOrigin: '100% 100%' }, 'row nowrap',
  `${icon('check', 27)}<span class="rounded" style="font-size:21px;font-weight:700;color:#262626">${S.restored}</span>`)

  const dropdown = buildDropdown()

  // ⌥ Space keycaps
  const caps = el(stage, { position: 'absolute', left: px(W / 2), top: px(H * 0.775), gap: '16px' }, 'row')
  const capEls = [['⌥', 'option', 110], ['', 'space', 312]].map(([sym, cap, w]) =>
    el(caps, { width: px(w), height: '99px', borderRadius: '18px', padding: '15px', display: 'flex', flexDirection: 'column',
      justifyContent: 'space-between', color: '#fff', border: '1px solid rgba(255,255,255,.3)' }, 'rounded',
    `<span style="font-size:34px;line-height:1">${sym || '&nbsp;'}</span><span style="font-size:17px;font-weight:600;color:rgba(255,255,255,.65)">${cap}</span>`))

  // Captions: one line per scene
  const captionLayer = el(stage, { position: 'absolute', left: px(W / 2), top: px(H * 0.885) })
  const CAPTIONS = [
    [0.35, P.hook2 + 0.05, S.hook1],
    [P.hook2 + 0.25, P.brand + 0.1, S.hook2],
    [P.zoomOut + 0.7, P.drops + 0.15, S.mc],
    [P.drops + 0.35, P.pushIn + 0.05, S.drops],
    [P.pushIn + 0.4, P.reboot + 0.05, S.switch],
    [P.reboot + 0.3, P.hotkey + 0.05, S.reboot],
    [P.hotkey + 0.25, P.hero + 0.35, S.hotkey],
    [P.hero + 0.55, P.feat2 + 0.05, S.feat1],
    [P.feat2 + 0.25, P.feat3 + 0.05, S.feat2],
    [P.feat3 + 0.25, P.morph + 0.1, S.feat3],
  ].map(([start, end, text]) => ({
    start, end,
    node: el(captionLayer, { position: 'absolute', left: 0, top: 0, color: '#1d1d1f', fontSize: '38px', fontWeight: 700,
      padding: '13px 30px', borderRadius: '999px', background: 'rgba(255,255,255,.82)', boxShadow: '0 8px 28px rgba(80,40,50,.18)',
      border: '1px solid rgba(0,0,0,.05)' },
    'rounded nowrap', text),
  }))

  // Window → icon → wordmark
  const morphIcon = document.createElement('img')
  morphIcon.src = '../Resources/icon-1024.png'
  Object.assign(morphIcon.style, { position: 'absolute', filter: 'drop-shadow(0 14px 30px rgba(0,0,0,.45))' })
  stage.appendChild(morphIcon)
  const ICON_SIDE = 200
  const ICON_RECT = { x: W / 2 - ICON_SIDE / 2, y: H * 0.36 - ICON_SIDE / 2, w: ICON_SIDE, h: ICON_SIDE }
  const wordmark = el(stage, { position: 'absolute', left: px(W / 2), display: 'flex', flexDirection: 'column', alignItems: 'center',
    gap: '10px', color: '#1d1d1f' }, 'nowrap',
  `<div class="rounded" style="font-size:92px;font-weight:800;letter-spacing:-1px;line-height:1.05">Perspace</div>
   <div style="font-size:30px;font-weight:500;color:rgba(0,0,0,.6)">${S.tagline}</div>`)
  const outro = el(stage, { position: 'absolute', left: px(W / 2), top: px(ICON_RECT.y + ICON_SIDE + 300), display: 'flex',
    flexDirection: 'column', alignItems: 'center', gap: '26px' }, 'nowrap',
  `<div style="font-size:24px;font-weight:500;color:rgba(0,0,0,.5);letter-spacing:.5px">${S.info}</div>
   <div class="row" style="gap:14px;padding:14px 28px 14px 16px;border-radius:999px;background:rgba(255,255,255,.95);box-shadow:0 10px 30px rgba(0,0,0,.3)">
     <span class="rounded" style="font-size:20px;font-weight:800;color:#fff;padding:6px 14px;border-radius:999px;background:linear-gradient(90deg,#f08a3c,#e86aa6)">${S.download}</span>
     <span style="font-size:24px;font-weight:600;color:#2a2a2e">github.com/ridemountainpig/perspace</span></div>`)

  const fade = el(stage, { background: '#000' }, 'full')

  // MARK: The workspace window up close

  function buildHero(root) {
    const c = DESIGN.hex
    // The real window (WorkspaceWindowController + FileContentViewController), laid out in points and scaled up
    Object.assign(root.style, { background: `linear-gradient(${rgba(c, 0.2)}, ${rgba(c, 0.2)}), linear-gradient(160deg, #f6f2f3, #eee9ec)`, overflow: 'hidden' })
    const pt = el(root, { position: 'absolute', left: 0, top: 0, width: px(PT.w), height: px(PT.h), transform: `scale(${HERO.w / PT.w})`,
      transformOrigin: '0 0', fontSize: '13px', color: '#1d1d1f' })
    const SEC = 'rgba(0,0,0,.5)', TER = 'rgba(0,0,0,.28)'
    const chromeBtn = (parent, name, size = 14, color = SEC) =>
      el(parent, { width: '28px', height: '26px', justifyContent: 'center', flexShrink: 0 }, 'row', icon(name, size, color))
    const chip = { background: 'rgba(255,255,255,.82)', boxShadow: '0 0.5px 1.5px rgba(0,0,0,.14), 0 0 0 .5px rgba(0,0,0,.04)' }

    // Sidebar
    el(pt, { position: 'absolute', left: '20px', top: '24px' }, '', trafficLights(12, 8))
    el(pt, { position: 'absolute', left: px(SIDE_R - 28), top: '17px' }, '', '').appendChild(chromeBtn(null, 'sidebar', 15))
    const sx = 14, sw = SIDE_R - sx
    el(pt, { position: 'absolute', left: px(sx), top: '54px', width: px(sw), height: '30px', borderRadius: '9px', background: 'rgba(0,0,0,.06)',
      padding: '0 9px', gap: '6px' }, 'row nowrap',
    `${icon('search', 13, SEC)}<span style="color:${TER};flex:1">${S.search}</span><span style="color:${TER};font-size:11px">⌘F</span>`)
    const favs = el(pt, { position: 'absolute', left: px(sx), top: '92px', width: px(sw), display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '6px' })
    ;['dock', 'download', 'docline', 'photoline'].forEach((sym, i) =>
      el(favs, { height: '30px', borderRadius: '8px', background: 'rgba(0,0,0,.06)', padding: '0 8px', gap: '6px', fontSize: '12px', overflow: 'hidden' },
        'row nowrap', `${icon(sym, 14, SEC)}<span>${S.favs[i]}</span>`))
    el(pt, { position: 'absolute', left: px(sx), top: '170px', gap: '5px', fontSize: '11px' }, 'row nowrap',
      `${icon(DESIGN.symbol, 10, SEC)}<b style="color:${SEC};font-weight:600">${DESIGN.name}</b><span style="color:${TER}">${S.desktop(2)}</span>`)
    // Folder rows: Mockups and Desktop become one split card when the second pane opens
    const FY = 188
    const splitCard = el(pt, { position: 'absolute', left: px(sx - 2), top: px(FY - 1), width: px(sw + 4), height: '66px', borderRadius: '10px',
      background: 'rgba(0,0,0,.07)' })
    const folderName = [DESIGN.folders[0], S.favs[0], DESIGN.folders[2]]
    const rowChips = []
    const rows = folderName.map((n, i) => {
      const r = el(pt, { position: 'absolute', left: px(sx + 1), top: px(FY + 2 + i * 32), width: px(sw - 2), height: '30px', padding: '0 8px', gap: '8px' },
        'row nowrap')
      const ch = el(r, { ...chip, borderRadius: '8px' }, 'full')
      rowChips.push(ch)
      el(r, { position: 'relative', gap: '8px', fontWeight: i === 0 ? 500 : 400 }, 'row nowrap', `${icon('macfolder', 18)}<span>${n}</span>`)
      return r
    })
    el(pt, { position: 'absolute', left: px(sx + 1), top: px(FY + 2 + 3 * 32), height: '30px', padding: '0 8px', gap: '8px', color: SEC },
      'row nowrap', `<span style="width:18px;display:flex;justify-content:center">${icon('plus', 14, SEC)}</span>${S.addFolder}`)
    el(pt, { position: 'absolute', left: px(sx), top: px(FY + 4 * 32 + 14), fontSize: '11px', fontWeight: 600, color: SEC }, 'nowrap', S.locations)
    ;[['iCloud Drive', 'cloud', '#5aa0f0', false], ['Backup', 'drive', '#8a8f98', true]].forEach(([n, ic, col, ej], i) =>
      el(pt, { position: 'absolute', left: px(sx + 1), top: px(FY + 4 * 32 + 32 + i * 28), width: px(sw - 2), height: '28px', padding: '0 8px', gap: '8px' },
        'row nowrap', `${icon(ic, 16, col)}<span style="flex:1">${n}</span>${ej ? icon('eject', 11, TER) : ''}`))
    const bottom = el(pt, { position: 'absolute', left: '8px', top: px(PT.h - 44), width: px(SIDE_R - 8), height: '40px', gap: '2px' }, 'row')
    DESKS.forEach(d => {
      const cur = d === DESIGN
      el(bottom, { width: '28px', height: '26px', justifyContent: 'center', borderRadius: '7px', ...(cur ? chip : {}) }, 'row',
        icon(d.symbol, 13, cur ? d.hex : SEC))
    })
    el(bottom, { flex: 1 })
    bottom.appendChild(chromeBtn(null, 'gear', 15))

    // Content cards
    const card = () => el(pt, { position: 'absolute', borderRadius: '10px', background: '#fff', overflow: 'hidden',
      boxShadow: '0 0 0 .5px rgba(0,0,0,.14), 0 1px 3px rgba(0,0,0,.05)' })
    const header = (parent, crumbs, mode, closable) => {
      const hd = el(parent, { position: 'absolute', left: 0, right: 0, top: 0, height: '44px', padding: '0 8px', gap: '2px' }, 'row nowrap')
      hd.appendChild(chromeBtn(null, 'chevL', 13)); hd.appendChild(chromeBtn(null, 'chevR', 13, TER))
      el(hd, { gap: '4px', marginLeft: '4px', flex: 1, minWidth: 0, overflow: 'hidden' }, 'row nowrap',
        crumbs.map((n, i) => i < crumbs.length - 1
          ? `<span class="crumbpre row" style="gap:4px"><span style="color:${SEC}">${n}</span>${icon('chevR', 8, TER)}</span>` : `<span style="font-weight:600">${n}</span>`).join(''))
      if (!closable) { hd.appendChild(chromeBtn(null, 'airdrop', 16)); hd.appendChild(chromeBtn(null, 'share', 15)) }
      el(hd, { padding: '2px', borderRadius: '8px', background: 'rgba(0,0,0,.06)', margin: '0 4px', flexShrink: 0 }, 'row',
        ['grid', 'list'].map(m => `<div class="row" style="width:28px;height:22px;justify-content:center;border-radius:6px;${m === mode
          ? 'background:#fff;box-shadow:0 .5px 1.5px rgba(0,0,0,.18)' : ''}">${icon(m, 12, m === mode ? '#1d1d1f' : SEC)}</div>`).join(''))
      hd.appendChild(chromeBtn(null, 'ellipsis', 15))
      if (closable) hd.appendChild(chromeBtn(null, 'xsmall', 11))
    }
    const statusPill = (parent, slider) => {
      const p = el(parent, { position: 'absolute', left: '50%', bottom: '10px', height: '26px', padding: '0 12px', borderRadius: '13px', gap: '10px',
        background: 'rgba(246,246,248,.92)', boxShadow: '0 0 0 .5px rgba(0,0,0,.08), 0 2px 8px rgba(0,0,0,.06)', fontSize: '11px', color: SEC,
        transform: 'translateX(-50%)' }, 'row nowrap')
      const text = el(p, {}, 'nowrap')
      if (slider) el(p, { gap: '6px' }, 'row', `${icon('photoline', 9, TER)}<div style="width:56px;height:3px;border-radius:2px;background:rgba(0,0,0,.12);position:relative">
        <div style="position:absolute;left:0;top:0;width:24px;height:3px;border-radius:2px;background:${SEC}"></div>
        <div style="position:absolute;left:19px;top:-4px;width:11px;height:11px;border-radius:50%;background:#fff;box-shadow:0 0 0 .5px rgba(0,0,0,.25),0 1px 2px rgba(0,0,0,.2)"></div></div>${icon('photoline', 13, TER)}`)
      return { p, text }
    }
    const paneA = card()
    const paneB = card()
    const focusA = el(paneA, { border: `2px solid ${c}`, borderRadius: '10px', pointerEvents: 'none', zIndex: 3 }, 'full')
    header(paneA, ['Design', DESIGN.folders[0]], 'grid', false)
    const crumbPre = paneA.querySelector('.crumbpre')
    const names = ['Hero.png', 'Landing.png', 'Onboarding.png', 'Icon.png', 'Banner.png', 'Sunset.png', 'Coral.png', 'Lavender.png']
    const thumbs = names.map((n, i) => {
      const cell = el(paneA, { position: 'absolute', width: px(THUMB.w), height: px(THUMB.h), display: 'flex', flexDirection: 'column',
        alignItems: 'center', gap: '7px', paddingTop: '6px', borderRadius: '10px' })
      el(cell, { borderRadius: '6px', boxShadow: '0 1px 3px rgba(0,0,0,.15)', overflow: 'hidden' }, '', photo(PHOTOS[i], 104, 72, 6))
      const label = el(cell, { fontSize: '12px', padding: '1px 6px', borderRadius: '5px' }, 'nowrap', n)
      return { cell, label }
    })
    const statusA = statusPill(paneA, true)

    header(paneB, [S.favs[0]], 'list', true)
    const list = el(paneB, { position: 'absolute', left: '8px', right: '8px', top: '46px' })
    const row = (name, kind, date, i) => el(list, { gap: '8px', height: '26px', padding: '0 8px', borderRadius: '6px', overflow: 'hidden',
      background: i % 2 ? 'rgba(0,0,0,.025)' : '' }, 'row nowrap',
    `${kind === 'img' ? `<div style="width:18px;height:14px;border-radius:3px;overflow:hidden;flex-shrink:0">${photo(PHOTOS[i % 8], 18, 14, 3)}</div>`
      : icon(kind === 'folder' ? 'macfolder' : 'docfile', 17)}
     <span>${name}</span><div style="flex:1"></div><span style="color:${SEC};font-size:12px">${date}</span>`)
    const fresh = [row('Hero.png', 'img', '09:41', 0), row('Landing.png', 'img', '09:41', 1), row('Onboarding.png', 'img', '09:41', 2)]
    ;[['Screenshots', 'folder'], ['Invoice.pdf', 'doc'], ['Palette.ase', 'doc'], ['Moodboard', 'folder'], ['Notes.md', 'doc'],
      ['Type specimen.pdf', 'doc'], ['Exports', 'folder'], ['Brief.pages', 'doc']].forEach(([n, k], i) => row(n, k, `12/0${(i % 5) + 1}`, i + 1))
    const statusB = statusPill(paneB, false)
    // JobProgressView: the status pill turns into the copy's progress while it runs
    const job = el(paneB, { position: 'absolute', left: '50%', bottom: '8px', height: '30px', padding: '0 6px 0 12px', borderRadius: '15px', gap: '10px',
      background: 'rgba(246,246,248,.96)', boxShadow: '0 0 0 .5px rgba(0,0,0,.08), 0 3px 10px rgba(0,0,0,.1)', transform: 'translateX(-50%)' }, 'row nowrap')
    const jobText = el(job, { display: 'flex', flexDirection: 'column', gap: '1px', lineHeight: 1.15 })
    el(jobText, { fontSize: '11px', fontWeight: 500 }, 'nowrap', S.copyTitle(3))
    const jobDetail = el(jobText, { fontSize: '10px', color: SEC, fontVariantNumeric: 'tabular-nums' }, 'nowrap', '')
    const jobTrack = el(job, { width: '110px', height: '4px', borderRadius: '2px', background: 'rgba(0,0,0,.1)', position: 'relative', overflow: 'hidden' })
    const fill = el(jobTrack, { height: '4px', borderRadius: '2px', background: c }, 'abs')
    el(job, {}, '', icon('xfill', 15, TER))

    // Flying copies (drag from Mockups to Desktop)
    const ghosts = [0, 1, 2].map(i =>
      el(pt, { position: 'absolute', opacity: 0, filter: 'drop-shadow(0 6px 10px rgba(0,0,0,.25))', transformOrigin: '0 0', zIndex: 5 }, '', photo(PHOTOS[i], 104, 72, 6)))

    // ⌘Z (an overlay for the video, not app UI)
    const undo = el(pt, { position: 'absolute', left: px(CARD.x + (CARD.w - 8) * 0.75 + 8), bottom: '60px', gap: '9px', padding: '7px 15px 7px 7px', borderRadius: '999px',
      background: 'rgba(28,28,30,.9)', color: '#fff', boxShadow: '0 10px 24px rgba(0,0,0,.3)', transformOrigin: '50% 100%', zIndex: 6 }, 'row nowrap',
    `<span class="rounded" style="font-size:15px;font-weight:700;padding:3px 9px;border-radius:8px;background:rgba(255,255,255,.18);border:1px solid rgba(255,255,255,.3)">⌘ Z</span>
     <span style="font-size:14px;font-weight:600">${S.undo}</span>`)
    const undoKey = undo.firstElementChild

    // Quick Look
    const ql = el(pt, { position: 'absolute', left: px((SIDE_R + PT.w) / 2 - 250), top: '70px', width: '500px', height: '390px', borderRadius: '12px',
      background: 'rgba(248,248,250,.97)', boxShadow: '0 24px 60px rgba(0,0,0,.35), 0 0 0 .5px rgba(0,0,0,.15)', overflow: 'hidden',
      display: 'flex', flexDirection: 'column', zIndex: 6 })
    el(ql, { height: '36px', padding: '0 12px', gap: '12px', fontWeight: 600, fontSize: '13px' }, 'row nowrap',
      `${trafficLights(12, 8)}<div style="flex:1;text-align:center;margin-right:52px">Hero.png</div>`)
    el(ql, { padding: '0 10px 10px' }, '', photo(PHOTOS[0], 480, 344, 8))

    return { paneA, paneB, focusA, crumbPre, splitCard, rows, rowChips, thumbs, statusA, statusB, fresh, ghosts, job, jobDetail, fill, undo, undoKey, ql }
  }

  // MARK: Menu bar dropdown (StatusMenu.swift)

  function buildDropdown() {
    const m = el(stage, { position: 'absolute', minWidth: '470px', width: 'max-content', padding: '8px', borderRadius: '14px', background: 'rgba(246,246,248,.995)',
      boxShadow: '0 20px 50px rgba(0,0,0,.4)', border: '1px solid rgba(0,0,0,.12)', fontSize: '18px', color: '#1d1d1f', transformOrigin: '85% 0' })
    const item = (html, style = {}) => el(m, { gap: '12px', height: '38px', padding: '0 14px', borderRadius: '8px', ...style }, 'row nowrap', html)
    const sep = () => el(m, { height: '1px', margin: '6px 12px', background: 'rgba(0,0,0,.1)' })
    const shortcut = s => `<div style="flex:1;min-width:28px"></div><span style="color:rgba(0,0,0,.4);font-size:16px">${s}</span>`
    item(`<b>${DESIGN.name}</b>`)
    item(`<span style="color:rgba(0,0,0,.45)">${S.currentlyOn(S.desktop(2))}</span>`)
    item(`${icon('slider', 18)}${S.manage}${shortcut('⇧⌥Space')}`)
    sep()
    item(`<span style="color:rgba(0,0,0,.45)">${S.allWorkspaces}</span>`)
    const rows = DESKS.map((d, i) => item(
      `<span style="width:16px;font-size:15px">${i === TARGET ? '✓' : ''}</span>
       <div class="row" style="justify-content:center;width:24px;height:24px;border-radius:7px;background:${d.hex};color:#fff">${icon(d.symbol, 13)}</div>
       <span>${d.name}</span><span style="color:rgba(0,0,0,.42);font-size:15px;margin-left:8px">${S.desktop(i + 1)}</span>
       <div style="flex:1"></div><span style="color:rgba(0,0,0,.3)">›</span>`))
    sep()
    item(`${icon('window', 18)}${S.showHere}${shortcut('⌥Space')}`)
    item(`${icon('plus', 18)}${S.newWorkspace}`)
    return { m, rows }
  }

  // MARK: One frame

  let folderLocal = { x: 0, y: 0, w: 0, h: 0 }

  function renderFrame(t) {
    const cam = camera(t)
    const mc = mcAmount(cam)
    const radius = mc * 16

    // Fade in from black, out to black
    show(fade, Math.max(1 - easeOut(progress(t, 0, 0.6)), easeInOut(progress(t, P.fadeOut, P.end - P.fadeOut))))

    const mcBackdrop = easeInOut(progress(t, P.zoomOut, 0.5))
    show(backdrop, mcBackdrop)

    // Desktops
    desks.forEach((d, i) => {
      const r = planeRect(i, cam)
      d.plane.style.transform = `translate(${r.x}px, ${r.y}px) scale(${cam.zoom})`
      d.plane.style.borderRadius = px(radius / cam.zoom)
      d.plane.style.boxShadow = `0 ${8 / cam.zoom}px ${18 / cam.zoom}px rgba(0,0,0,${0.35 * mc})`
      const visible = r.x < W && r.x + r.w > 0
      d.plane.style.display = visible ? '' : 'none'

      // Workspace window dropping in
      const drop = dropProgress(i, t)
      const ds = effectiveDropStart(i, t)
      const toggle = i === TARGET ? hotkeyVisibility(t) * shutdownVisibility(t) : 1
      const hidden = drop <= 0 || (i === TARGET && t >= P.hero)
      show(d.wrap, hidden ? 0 : progress(t, ds, 0.18) * toggle)
      if (!hidden) {
        d.wrap.style.transform = `translateY(${-(1 - Math.min(1, drop)) * H * 0.08}px) scale(${(0.84 + 0.16 * drop) * (0.94 + 0.06 * toggle)})`
      }

      // Ripple of the desktop's color when its workspace lands
      const ripple = progress(t, ds + 0.08, 0.8)
      const rippling = ripple > 0 && ripple < 1 && drop > 0
      show(d.ripple, rippling ? (1 - ripple) * 0.9 : 0)
      if (rippling) {
        const pad = 14 * ripple
        place(d.ripple, { x: r.x - pad, y: r.y - pad, w: r.w + 2 * pad, h: r.h + 2 * pad })
        d.ripple.style.borderRadius = px(radius + 6 * ripple)
        d.ripple.style.borderWidth = px(3 * (1 - ripple) + 0.5)
        d.ripple.style.boxShadow = `0 0 24px ${rgba(DESKS[i].hex, 0.55 * (1 - ripple))}`
      }

      // "Desktop N" above Mission Control
      d.label.style.left = px(r.x + r.w / 2)
      d.label.style.top = px(r.y - 26)
      show(d.label, progress(t, P.drops - 0.6, 0.45) * (1 - progress(t, P.pushIn, 0.3)))
    })

    // Opening: Finder windows jump away, the restart flash, reopening them one by one, then they clear for the brand
    const clear = easeInOut(progress(t, P.brand, 0.45))
    hookWins.forEach((w, i) => {
      const reopen = P.hook2 + 0.55 + i * 0.3
      let x, y, s, op, blur
      if (t < reopen) {
        const jump = easeIn(progress(t, P.hookJump + i * 0.13, 0.42))
        x = hookSpots[i].x + jump * 2300
        y = hookSpots[i].y - jump * 60
        s = 1; op = 1 - progress(t, P.hookJump + i * 0.13 + 0.3, 0.12); blur = jump * 16
      } else {
        const pop = spring(t - reopen, 0.45, 0.75)
        x = hookCascade[i].x; y = hookCascade[i].y
        s = (0.9 + 0.1 * pop) * (1 - 0.08 * clear); op = progress(t, reopen, 0.12) * (1 - clear); blur = 10 * clear
      }
      w.style.left = px(x); w.style.top = px(y)
      w.style.transform = `scale(${s})`
      w.style.filter = blur > 0.05 ? `blur(${blur}px)` : ''
      show(w, op)
    })
    show(restartFlash, Math.sin(Math.PI * progress(t, P.hook2 + 0.05, 0.5)) * 0.85)

    // Brand sting: icon pops in, then flies into the menu bar
    show(brandDim, easeInOut(progress(t, P.brand, 0.5)) * (1 - easeInOut(progress(t, P.brandOut + 0.2, 0.5))))
    const pop = spring(t - (P.brand + 0.25), 0.6, 0.7)
    const fly = easeInOut(progress(t, P.brandOut, 0.7))
    const startSide = 230
    const from = { x: W / 2 - startSide / 2, y: H * 0.42 - startSide / 2 - 30, w: startSide, h: startSide }
    const to = { x: folderLocal.x + folderLocal.w / 2 - 18, y: folderLocal.y + folderLocal.h / 2 - 18, w: 36, h: 36 }
    const ir = lerpRect(from, to, fly)
    const sc = fly > 0 ? 1 : Math.max(0, pop)
    place(brandIcon, { x: ir.x + ir.w * (1 - sc) / 2, y: ir.y + ir.h * (1 - sc) / 2, w: ir.w * sc, h: ir.h * sc })
    show(brandIcon, t < P.brand ? 0 : progress(t, P.brand + 0.25, 0.15) * (1 - progress(t, P.brandOut + 0.62, 0.1)))
    const word = easeOut(progress(t, P.brand + 0.55, 0.6)) * (1 - easeInOut(progress(t, P.brandOut - 0.1, 0.3)))
    show(brandWord, word)
    brandWord.style.filter = `blur(${10 * (1 - word)}px)`
    brandWord.style.marginTop = px(10 * (1 - word))

    // Menu bar icon lights up when the icon lands in it, and again for the dropdown
    const land = window_(t, P.brandOut + 0.62, P.zoomOut + 0.4, 0.1, 0.4)
    const menuOn = window_(t, P.feat3 + 0.05, P.morph - 0.1, 0.15, 0.25)
    desks.forEach((d, i) => {
      const on = i === CURRENT ? land : i === TARGET ? menuOn : 0
      d.folder.style.background = `rgba(0,0,0,${0.12 * on})`
      d.folder.style.boxShadow = on > 0 ? `0 0 ${20 * on}px rgba(253,144,166,${0.6 * on})` : ''
    })

    // Restart
    const r0 = P.reboot
    const dark = easeInOut(progress(t, r0 + 0.3, 0.35)) * (1 - easeInOut(progress(t, r0 + 1.45, 0.3)))
    const bar = easeInOut(progress(t, r0 + 0.7, 0.65))
    const bootOn = progress(t, r0 + 0.55, 0.2) * (1 - progress(t, r0 + 1.4, 0.15))
    const blurAmt = progress(t, r0 + 0.8, 0.01) * (1 - easeInOut(progress(t, r0 + 1.65, 0.45)))
    show(reboot, Math.max(dark, blurAmt, bootOn))
    show(rebootBlur, blurAmt)
    rebootBlur.style.transform = `scale(${1.06 + 0.03 * blurAmt})`
    show(rebootDark, dark)
    show(rebootBoot, bootOn)
    bootFill.style.width = px(Math.max(6, 234 * bar))

    // "Restored automatically"
    const bStart = P.redrop + 0.35
    const bOn = t < bStart ? 0 : 1 - easeInOut(progress(t, P.hotkey - 0.05, 0.3))
    show(badge, bOn)
    if (bOn > 0) {
      const wr = windowRect(planeRect(TARGET, cam))
      // Right edge flush with the window's right edge, sitting just above it
      badge.style.left = px(wr.x + wr.w)
      badge.style.top = px(wr.y - 14)
      badge.style.transform = `translate(-100%, -100%) scale(${Math.max(0, spring(t - bStart, 0.4, 0.6))})`
    }

    // ⌥ Space
    const capsOn = easeOut(progress(t, P.hotkey, 0.35)) * (1 - progress(t, P.hero, 0.3))
    show(caps, capsOn)
    const press = at => { const p = progress(t, at, 0.22); return p > 0 && p < 1 ? Math.sin(p * Math.PI) : 0 }
    const pressed = Math.max(press(P.hotkey + 0.4), press(P.hotkey + 0.95))
    caps.style.transform = `translate(-50%, -50%) scale(${0.94 + 0.06 * capsOn})`
    capEls.forEach(cap => {
      cap.style.background = `linear-gradient(rgba(255,255,255,${0.14 + 0.16 * pressed}), rgba(255,255,255,${0.14 + 0.16 * pressed})), rgba(0,0,0,.35)`
      cap.style.borderColor = `rgba(255,255,255,${0.3 + 0.4 * pressed})`
      cap.style.boxShadow = `0 ${(1 - pressed) * 5}px ${(1 - pressed) * 4}px rgba(0,0,0,.4)`
      cap.style.transform = `translateY(${pressed * 4}px)`
    })

    // The workspace window up close
    renderHero(t, cam)

    // Captions
    CAPTIONS.forEach(c => {
      const on = window_(t, c.start, c.end)
      show(c.node, on)
      if (on > 0) {
        c.node.style.transform = `translate(-50%, -50%) translateY(${8 * (1 - on)}px)`
        c.node.style.filter = on < 0.99 ? `blur(${6 * (1 - on)}px)` : ''
      }
    })

    // Window → icon → wordmark → download
    const morphOn = easeInOut(progress(t, P.morph, 1.1))
    show(morphDim, morphOn)
    const iconOn = progress(t, P.morph + 0.6, 0.65)
    const m = spring(t - P.morph, 1.4, 0.88)
    const mr = lerpRect(HERO, ICON_RECT, m)
    const iconScale = Math.min(mr.w, mr.h) / ICON_SIDE
    const iconSize = ICON_SIDE * 1.12 * iconScale
    place(morphIcon, { x: mr.x + mr.w / 2 - iconSize / 2, y: mr.y + mr.h / 2 - iconSize / 2, w: iconSize, h: iconSize })
    show(morphIcon, t < P.morph ? 0 : iconOn)
    const wm = easeOut(progress(t, P.morph + 0.9, 0.8))
    show(wordmark, wm)
    wordmark.style.top = px(ICON_RECT.y + ICON_SIDE + 40 + 12 * (1 - wm))
    wordmark.style.transform = 'translateX(-50%)'
    wordmark.style.filter = wm < 0.99 ? `blur(${10 * (1 - wm)}px)` : ''
    const oo = easeOut(progress(t, P.outro, 0.7))
    show(outro, oo)
    outro.style.transform = `translate(-50%, ${14 * (1 - oo)}px)`
    outro.style.filter = oo < 0.99 ? `blur(${8 * (1 - oo)}px)` : ''
  }

  function renderHero(t, cam) {
    const h = parts
    // 1. Mini window grows into the full window
    const grow = spring(t - P.hero, 0.9, 0.9)
    const mini = windowRect(planeRect(TARGET, fullCamera(TARGET)))
    let rect = lerpRect(mini, HERO, grow)
    let radius = lerp(11 * mini.w / 330, 16, clamp(grow))
    let content = progress(t, P.hero + 0.05, 0.35)
    let tint = 0
    let op = t < P.hero ? 0 : 1
    // 2. At the end it shrinks into the app icon (the intro's morph)
    if (t >= P.morph) {
      const m = spring(t - P.morph, 1.4, 0.88)
      rect = lerpRect(HERO, ICON_RECT, m)
      radius = lerp(16, ICON_SIDE * 0.225, Math.min(1, m))
      const contentFade = 1 - progress(t, P.morph + 0.1, 0.6)
      content = contentFade
      tint = 0.35 * (1 - contentFade)
      op = 1 - progress(t, P.morph + 0.6, 0.65)
    }
    show(hero, op)
    show(heroDim, easeInOut(progress(t, P.hero, 0.6)) * (0.25 + 0.25 * menuDim(t)) * (1 - easeInOut(progress(t, P.morph, 0.6))))
    if (op <= 0) { show(h.ql, 0); show(dropdown.m, 0); return }
    place(hero, rect)
    hero.style.borderRadius = px(radius)
    show(heroTint, tint)
    heroMini.style.transform = `scale(${rect.w / 330})`
    show(heroMini, t < P.morph ? 1 - content : 0)
    heroBody.style.transform = `scale(${rect.w / HERO.w})`
    show(heroBody, content)

    // Feature 1: split view, then Quick Look
    const split = spring(t - (P.feat1 + 0.15), 0.7, 0.86)
    const sp = clamp(split)
    const A = CARD, half = (A.w - 8) / 2
    place(h.paneA, { x: A.x, y: A.y, w: lerp(A.w, half, split), h: A.h })
    place(h.paneB, { x: A.x + lerp(A.w + 8, half + 8, split), y: A.y, w: half, h: A.h })
    show(h.paneB, progress(t, P.feat1 + 0.15, 0.2))
    show(h.focusA, sp)
    h.crumbPre.style.display = sp > 0.5 ? 'none' : ''
    show(h.splitCard, sp)
    h.rows.forEach((r, i) => { if (i < 2) { r.style.left = px(15 + sp * 2); r.style.width = px(206 - 2 - sp * 4) } })
    show(h.rowChips[0], 1)
    show(h.rowChips[1], 0)
    show(h.rowChips[2], 0)
    const lay = (i, cols, w) => {
      const gap = 24, x0 = (w - cols * THUMB.w - (cols - 1) * gap) / 2
      return { x: x0 + (i % cols) * (THUMB.w + gap), y: 52 + Math.floor(i / cols) * 116 }
    }
    h.thumbs.forEach((th, i) => {
      const a = lay(i, 4, A.w), b = lay(i, 2, half)
      th.cell.style.left = px(lerp(a.x, b.x, split)); th.cell.style.top = px(lerp(a.y, b.y, split))
    })

    // Selection: Hero.png for Quick Look, then the first three for the copy
    const qlSel = window_(t, P.feat1 + 0.75, P.feat2 + 0.1, 0.1, 0.1)
    const copySel = window_(t, P.feat2 + 0.05, P.feat2 + 1.0, 0.1, 0.2)
    h.thumbs.forEach((th, i) => {
      const sel = i === 0 ? Math.max(qlSel, copySel) : i < 3 ? copySel : 0
      th.cell.style.background = `rgba(0,0,0,${0.07 * sel})`
      th.label.style.background = rgba(DESIGN.hex, sel)
      th.label.style.color = sel > 0.5 ? '#fff' : '#1d1d1f'
    })
    h.statusA.text.textContent = copySel > 0.5 ? S.selected(3, 8) : qlSel > 0.5 ? S.selected(1, 8) : `${S.items(8)} · ${S.available('186 GB')}`
    const qlOn = t < P.feat2 - 0.15 ? Math.max(0, spring(t - (P.feat1 + 1.0), 0.45, 0.8)) : 1 - easeInOut(progress(t, P.feat2 - 0.15, 0.2))
    show(h.ql, Math.min(1, progress(t, P.feat1 + 1.0, 0.12)) * (t < P.feat2 - 0.15 ? 1 : qlOn))
    h.ql.style.transform = `scale(${0.7 + 0.3 * qlOn})`

    // Feature 2: copy to Desktop with progress, then ⌘Z takes it back
    h.ghosts.forEach((g, i) => {
      const p = easeInOut(progress(t, P.feat2 + 0.2 + i * 0.08, 0.6))
      const s = lay(i, 2, half)
      const sx = A.x + s.x + 14, sy = A.y + s.y + 6
      const ex = A.x + half + 8 + 16, ey = A.y + 48
      const x = lerp(sx, ex, p), y = lerp(sy, ey, p) - Math.sin(p * Math.PI) * 30
      g.style.left = px(x); g.style.top = px(y)
      g.style.transform = `scale(${1 - 0.8 * p})`
      show(g, p > 0 && p < 1 ? Math.min(1, p * 6) * (1 - progress(p, 0.85, 0.15)) : 0)
    })
    const undoPress = progress(t, P.feat2 + 1.55, 0.25)
    let count = 8
    h.fresh.forEach((r, i) => {
      const add = easeOut(progress(t, P.feat2 + 0.75 + i * 0.07, 0.3))
      const remove = easeInOut(progress(t, P.feat2 + 1.7 + i * 0.05, 0.3))
      const v = add * (1 - remove)
      if (v > 0.5) count++
      r.style.height = px(26 * v)
      r.style.opacity = v
      r.style.background = rgba(DESIGN.hex, 0.16 * v)
    })
    h.statusB.text.textContent = `${S.items(count)} · ${S.available('186 GB')}`
    const jobOn = window_(t, P.feat2 + 0.3, P.feat2 + 1.5, 0.2, 0.2)
    show(h.job, jobOn)
    show(h.statusB.p, 1 - jobOn)
    h.job.style.transform = `translateX(-50%) scale(${0.9 + 0.1 * jobOn})`
    const fillP = easeInOut(progress(t, P.feat2 + 0.4, 0.95))
    h.fill.style.width = `${fillP * 100}%`
    h.jobDetail.textContent = S.bytes(`${(12.6 * fillP).toFixed(1)} MB`, '12.6 MB')
    const undoOn = Math.max(0, spring(t - (P.feat2 + 1.2), 0.45, 0.75)) * (1 - easeInOut(progress(t, P.feat3 - 0.2, 0.25)))
    show(h.undo, t < P.feat2 + 1.2 ? 0 : Math.min(1, undoOn * 1.5))
    const kp = undoPress > 0 && undoPress < 1 ? Math.sin(undoPress * Math.PI) : 0
    h.undo.style.transform = `translateX(-50%) scale(${0.85 + 0.15 * undoOn})`
    h.undoKey.style.transform = `translateY(${kp * 3}px)`
    h.undoKey.style.background = `rgba(255,255,255,${0.18 + 0.3 * kp})`

    // Feature 3: the menu bar dropdown
    const dOn = window_(t, P.feat3 + 0.1, P.morph - 0.05, 0.01, 0.3)
    const dPop = spring(t - (P.feat3 + 0.1), 0.4, 0.85)
    show(dropdown.m, t < P.feat3 + 0.1 ? 0 : dOn)
    const dw = dropdown.m.offsetWidth
    dropdown.m.style.left = px(Math.min(W - dw - 14, folderLocal.x + folderLocal.w / 2 - dw * 0.85))
    dropdown.m.style.top = px(folderLocal.y + folderLocal.h + 8)
    dropdown.m.style.transform = `scale(${0.92 + 0.08 * dPop}, ${0.8 + 0.2 * dPop})`
    const hover = [P.feat3 + 0.75, P.feat3 + 1.15, P.feat3 + 1.55]
    dropdown.rows.forEach((r, i) => {
      const on = t >= hover[i] && (i === 2 ? t < P.morph : t < hover[i + 1])
      r.style.background = on ? '#3B8FE8' : ''
      r.style.color = on ? '#fff' : ''
      r.querySelectorAll('span').forEach(s => { s.style.color = on ? '#fff' : '' })
    })
  }

  /** Extra dimming of the window while the dropdown is open */
  const menuDim = t => window_(t, P.feat3 + 0.05, P.morph - 0.1, 0.3, 0.3)

  // MARK: Ready

  async function ready() {
    // Lay out every string once so the browser fetches the font subsets they need, then wait for them
    const probe = el(stage, { visibility: 'hidden', position: 'absolute', left: 0, top: 0 })
    const all = JSON.stringify(S) + Object.values(S).filter(v => typeof v === 'function').map(f => f(1) + f(2) + f(3)).join('')
    for (const family of ['var(--ui)', 'var(--rounded)']) {
      for (const weight of [400, 500, 600, 700, 800]) el(probe, { fontFamily: family, fontWeight: weight }, '', all.replace(/</g, ''))
    }
    await document.fonts.ready
    await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))
    await document.fonts.ready
    await Promise.all([...stage.querySelectorAll('img')].map(img => img.decode().catch(() => {})))
    probe.remove()
    // Wallpapers (wallpaper.js): generated, or the user's own from promo/wallpapers/
    await document.fonts.load('400 100px "DM Serif Display"')
    const walls = await window.PROMO_WALLPAPERS()
    const cover = url => `center / cover no-repeat url("${url}")`
    const keys = ['dev', 'design', 'personal']
    desks.forEach((d, i) => {
      d.wall.style.background = cover(walls[keys[i]])
      d.wall.firstChild.remove()
    })
    backdrop.style.background = cover(walls.backdrop)
    morphBg.style.background = cover(walls.design)
    rebootBlur.style.background = cover(walls.design)
    await Promise.all(Object.values(walls).map(src => { const img = new Image(); img.src = src; return img.decode().catch(() => {}) }))
    // Where the Perspace icon sits in the menu bar (desktop planes are untransformed before the first frame)
    const r = desks[CURRENT].folder.getBoundingClientRect()
    const s = stage.getBoundingClientRect()
    folderLocal = { x: r.left - s.left, y: r.top - s.top, w: r.width, h: r.height }
    renderFrame(0)
  }

  window.PROMO = { duration: P.end, timeline: P, lang, renderFrame, ready: ready() }

  // Opened directly in a browser (no ?render): play it in real time; click to restart, ?t=12 to freeze a moment
  if (!params.has('render')) {
    window.PROMO.ready.then(() => {
      if (params.has('t')) { renderFrame(Number(params.get('t'))); return }
      let start = performance.now()
      document.addEventListener('click', () => { start = performance.now() })
      const loop = now => { renderFrame(((now - start) / 1000) % (P.end + 1)); requestAnimationFrame(loop) }
      requestAnimationFrame(loop)
    })
  }
})()
