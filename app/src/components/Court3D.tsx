// 3D view of the live courts (loaded only when switched on, so phones that don't use it
// never download it).
//
// Rules (BR-01, BR-13):
//  - Shows names, court names, timers and "free / waiting / opens" only. Shirt colour marks
//    the side of the net (yellow / coral), never skill.
//  - Must never block the app: if WebGL isn't available or anything fails, onFail() is
//    called and the board falls back to the list.
//  - Drag to turn, pinch or scroll to zoom. Animation stops when the tab is hidden and is
//    off for people who ask their phone for reduced motion.
import { useEffect, useRef } from 'react'
import * as THREE from 'three'
import { OrbitControls } from 'three/examples/jsm/controls/OrbitControls.js'
import { courtName, type BoardCourt } from '../lib/board'
import { clock, minutesSince } from '../lib/time'

// Badminton doubles court, metres. Other sports use the same box for now.
const W = 6.1
const L = 13.4
const GAP = 2.2
const SIDE_COLOURS = [0xf2c94c, 0xff7f6e]

type Props = { courts: BoardCourt[]; venue: string; perSide: number; now: number; onFail: () => void }

export default function Court3D({ courts, venue, perSide, now, onFail }: Props) {
  const host = useRef<HTMLDivElement>(null)
  const sceneRef = useRef<{ scene: THREE.Scene; dynamic: THREE.Group; render: () => void } | null>(null)
  const failRef = useRef(onFail)
  useEffect(() => { failRef.current = onFail }, [onFail])

  // Set up once: renderer, camera, lights, floor, controls, animation loop.
  useEffect(() => {
    const el = host.current
    if (!el) return
    let renderer: THREE.WebGLRenderer
    try {
      renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true })
    } catch {
      failRef.current()
      return
    }
    const reduce = window.matchMedia?.('(prefers-reduced-motion: reduce)').matches ?? false
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2))
    el.appendChild(renderer.domElement)

    const scene = new THREE.Scene()
    const camera = new THREE.PerspectiveCamera(40, 1, 0.1, 200)
    scene.add(new THREE.HemisphereLight(0xffffff, 0x8a7a66, 2.2))
    const sun = new THREE.DirectionalLight(0xffffff, 1.4)
    sun.position.set(6, 14, 8)
    scene.add(sun)

    const dynamic = new THREE.Group()
    scene.add(dynamic)

    const controls = new OrbitControls(camera, renderer.domElement)
    controls.enableDamping = true
    controls.enablePan = false
    controls.minDistance = 6
    controls.maxDistance = 60
    controls.maxPolarAngle = Math.PI * 0.45

    const render = () => renderer.render(scene, camera)
    sceneRef.current = { scene, dynamic, render }

    let framedFor = -1
    function resize() {
      const w = el!.clientWidth || 300
      const h = Math.round(Math.min(420, Math.max(240, w * 0.62)))
      renderer.setSize(w, h)
      camera.aspect = w / h
      camera.updateProjectionMatrix()
      framedFor = -1 // re-frame for the new shape
      render()
    }
    const ro = new ResizeObserver(resize)
    ro.observe(el)

    // Frame the courts the first time, when the count changes and when the screen turns.
    function frame() {
      const n = Number(dynamic.userData.count ?? 0)
      if (n === framedFor) return
      framedFor = n
      // Fit the hall's width (and length) in view at about 50 degrees down.
      const span = Math.max(1, n) * (W + GAP) + 1
      const vfov = (camera.fov * Math.PI) / 180
      const hfov = 2 * Math.atan(Math.tan(vfov / 2) * camera.aspect)
      const dist = Math.max((span / 2) / Math.tan(hfov / 2), (L + 4) / 2 / Math.tan(vfov / 2)) * 1.05
      const tilt = (50 * Math.PI) / 180
      camera.position.set(0, dist * Math.sin(tilt), dist * Math.cos(tilt))
      controls.target.set(0, 0, 0)
      controls.update()
    }

    let raf = 0
    let errors = 0
    const clockT = new THREE.Clock()
    function tick() {
      raf = requestAnimationFrame(tick)
      if (document.hidden) return
      try {
        frame()
        const t = clockT.getElapsedTime()
        if (!reduce) {
          dynamic.traverse((o) => {
            const d = o.userData
            if (d.bob !== undefined) o.position.y = d.baseY + Math.abs(Math.sin(t * 2.4 + d.bob)) * 0.08
            if (d.shuttle) {
              // the shuttle flies back and forth over the net
              const p = (t * 0.45 + d.phase) % 1
              const dir = Math.floor(t * 0.45 + d.phase) % 2 === 0 ? 1 : -1
              o.position.z = dir * (p * 2 - 1) * (L / 2 - 1.6)
              o.position.y = 1.2 + Math.sin(p * Math.PI) * 2.2
            }
          })
        }
        controls.update()
        render()
        errors = 0
      } catch {
        // A phone dropping the GPU context: give it a few frames, then fall back to the list.
        if (++errors > 30) failRef.current()
      }
    }
    resize()
    tick()

    const lost = (e: Event) => { e.preventDefault(); failRef.current() }
    renderer.domElement.addEventListener('webglcontextlost', lost)

    return () => {
      cancelAnimationFrame(raf)
      ro.disconnect()
      renderer.domElement.removeEventListener('webglcontextlost', lost)
      controls.dispose()
      clear(dynamic)
      renderer.dispose()
      renderer.domElement.remove()
      sceneRef.current = null
    }
  }, [])

  // Rebuild the courts and players whenever the board changes (and each minute for timers).
  useEffect(() => {
    const s = sceneRef.current
    if (!s) return
    try {
      clear(s.dynamic)
      build(s.dynamic, courts, venue, perSide, now)
      s.render()
    } catch {
      failRef.current()
    }
  }, [courts, venue, perSide, now])

  return <div ref={host} className="court3d" aria-label={`3D view of the ${venue}s`} role="img" />
}

function build(root: THREE.Group, courts: BoardCourt[], venue: string, perSide: number, now: number) {
  root.userData.count = courts.length
  const total = courts.length * W + (courts.length - 1) * GAP
  // Hall floor
  const floor = new THREE.Mesh(
    new THREE.PlaneGeometry(total + 8, L + 8),
    new THREE.MeshStandardMaterial({ color: 0xc9a46b, roughness: 0.8 }))
  floor.rotation.x = -Math.PI / 2
  floor.position.y = -0.01
  root.add(floor)

  courts.forEach((c, i) => {
    const g = new THREE.Group()
    g.position.x = -total / 2 + W / 2 + i * (W + GAP)
    root.add(g)

    const surface = new THREE.Mesh(new THREE.PlaneGeometry(W + 1, L + 1), new THREE.MeshStandardMaterial({ color: 0x2f7d5c, roughness: 0.9 }))
    surface.rotation.x = -Math.PI / 2
    g.add(surface)
    g.add(lines())
    g.add(net())

    // Label above the far end: name and what's happening.
    const opensLater = new Date(c.opens_at).getTime() > now
    const status = c.sides
      ? `${minutesSince(c.started_at ?? new Date(now).toISOString(), now)} min${c.closing ? ' · last' : ''}`
      : opensLater ? `Opens ${clock(c.opens_at)}`
      : c.waiting_until ? `waiting`
      : 'free'
    const label = textSprite(`${courtName(c, venue)} · ${status}`, 0x1d2b25, 0xffffff, 44)
    label.position.set(0, 3.2, -L / 2 - 0.8)
    g.add(label)

    if (c.sides) {
      c.sides.forEach((names, side) => {
        const z = (side === 0 ? -1 : 1) * (L / 4)
        const n = Math.max(names.length, 1)
        names.forEach((name, k) => {
          const x = n === 1 ? 0 : (k - (n - 1) / 2) * (W / Math.max(perSide, n)) * 1.1
          g.add(player(name, SIDE_COLOURS[side], x, z, side * 2 + k))
        })
      })
      const shuttle = new THREE.Mesh(new THREE.SphereGeometry(0.09, 10, 8), new THREE.MeshStandardMaterial({ color: 0xffffff }))
      shuttle.userData = { shuttle: true, phase: i * 0.37 }
      shuttle.position.y = 1.5
      g.add(shuttle)
    }
  })
}

function lines() {
  const pts: number[] = []
  const seg = (x1: number, z1: number, x2: number, z2: number) => pts.push(x1, 0.01, z1, x2, 0.01, z2)
  const hw = W / 2, hl = L / 2, s = W / 2 - 0.46
  seg(-hw, -hl, hw, -hl); seg(-hw, hl, hw, hl); seg(-hw, -hl, -hw, hl); seg(hw, -hl, hw, hl)  // outer
  seg(-s, -hl, -s, hl); seg(s, -hl, s, hl)                                                     // singles sidelines
  for (const z of [-1.98, 1.98]) seg(-hw, z, hw, z)                                            // short service
  for (const z of [-(hl - 0.76), hl - 0.76]) seg(-hw, z, hw, z)                                // long service (doubles)
  seg(0, -hl, 0, -1.98); seg(0, 1.98, 0, hl)                                                   // centre lines
  const geo = new THREE.BufferGeometry()
  geo.setAttribute('position', new THREE.Float32BufferAttribute(pts, 3))
  return new THREE.LineSegments(geo, new THREE.LineBasicMaterial({ color: 0xffffff }))
}

function net() {
  const g = new THREE.Group()
  const postMat = new THREE.MeshStandardMaterial({ color: 0x333333 })
  for (const x of [-W / 2 - 0.1, W / 2 + 0.1]) {
    const post = new THREE.Mesh(new THREE.CylinderGeometry(0.04, 0.04, 1.55, 8), postMat)
    post.position.set(x, 0.775, 0)
    g.add(post)
  }
  const mesh = new THREE.Mesh(new THREE.PlaneGeometry(W + 0.2, 0.76),
    new THREE.MeshStandardMaterial({ color: 0x111111, transparent: true, opacity: 0.45, side: THREE.DoubleSide }))
  mesh.position.set(0, 1.55 - 0.38, 0)
  g.add(mesh)
  const tape = new THREE.Mesh(new THREE.BoxGeometry(W + 0.2, 0.05, 0.02), new THREE.MeshStandardMaterial({ color: 0xffffff }))
  tape.position.set(0, 1.55, 0)
  g.add(tape)
  return g
}

// A rounded little player: shirt colour = side of the net, name above.
function player(name: string, colour: number, x: number, z: number, seed: number) {
  const g = new THREE.Group()
  const shirt = new THREE.MeshStandardMaterial({ color: colour, roughness: 0.6 })
  const body = new THREE.Mesh(new THREE.CapsuleGeometry(0.32, 0.55, 6, 12), shirt)
  body.position.y = 0.6
  g.add(body)
  const head = new THREE.Mesh(new THREE.SphereGeometry(0.3, 16, 12), new THREE.MeshStandardMaterial({ color: 0xe9d6c2, roughness: 0.7 }))
  head.position.y = 1.35
  g.add(head)
  const racket = new THREE.Mesh(new THREE.TorusGeometry(0.16, 0.025, 6, 16), new THREE.MeshStandardMaterial({ color: 0x444444 }))
  racket.position.set(0.42, 1.1, 0)
  g.add(racket)
  const tag = textSprite(name, 0xffffff, 0x1d2b25, 40)
  tag.position.y = 2.25
  g.add(tag)
  g.position.set(x, 0, z)
  g.userData = { bob: seed * 0.9, baseY: 0 }
  return g
}

// Text drawn on a canvas, shown as a sprite that always faces the camera.
function textSprite(text: string, bg: number, fg: number, px: number) {
  const canvas = document.createElement('canvas')
  const ctx = canvas.getContext('2d')!
  const font = `600 ${px}px system-ui, -apple-system, Segoe UI, sans-serif`
  ctx.font = font
  const w = Math.ceil(ctx.measureText(text).width) + px
  canvas.width = w
  canvas.height = Math.round(px * 1.6)
  ctx.font = font
  ctx.fillStyle = `#${bg.toString(16).padStart(6, '0')}`
  const r = canvas.height / 2
  ctx.beginPath()
  ctx.roundRect(0, 0, w, canvas.height, r)
  ctx.globalAlpha = 0.85
  ctx.fill()
  ctx.globalAlpha = 1
  ctx.fillStyle = `#${fg.toString(16).padStart(6, '0')}`
  ctx.textBaseline = 'middle'
  ctx.textAlign = 'center'
  ctx.fillText(text, w / 2, canvas.height / 2 + 2)
  const tex = new THREE.CanvasTexture(canvas)
  tex.colorSpace = THREE.SRGBColorSpace
  const sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map: tex, depthTest: false }))
  const h = px / 55
  sprite.scale.set((h * w) / canvas.height, h, 1)
  sprite.renderOrder = 10
  return sprite
}

// Free the GPU memory of everything in a group before rebuilding it.
function clear(root: THREE.Group) {
  root.traverse((o) => {
    const m = o as THREE.Mesh
    m.geometry?.dispose?.()
    const mats = Array.isArray(m.material) ? m.material : m.material ? [m.material] : []
    for (const mat of mats) {
      ;(mat as THREE.MeshStandardMaterial).map?.dispose()
      mat.dispose()
    }
  })
  root.clear()
}
