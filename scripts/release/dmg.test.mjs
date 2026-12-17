// The disk image's look: docs/design/dmg/dmg-background.html draws the window's
// background, scripts/notch/export-dmg-background.py exports it to
// apple/dmg/background.tiff, and apple/dmg/dmg-settings.py tells dmgbuild
// where Finder puts the icons on it. The art and the layout are two files:
// these tests keep them saying the same thing.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'

const root = new URL('../../', import.meta.url)
const page = readFileSync(new URL('docs/design/dmg/dmg-background.html', root), 'utf8')
const settingsPath = new URL('apple/dmg/dmg-settings.py', root).pathname
const tiff = new URL('apple/dmg/background.tiff', root).pathname
const hasPython = spawnSync('python3', ['--version']).status === 0
const macOnly = { skip: process.platform !== 'darwin' && 'needs tiffutil' }

/** The page's layout: the JSON block every position on it is drawn from. */
function layout() {
  const m = page.match(/<script type="application\/json" id="layout">([\s\S]*?)<\/script>/)
  assert.ok(m, 'the page keeps its layout in <script type="application/json" id="layout">')
  return JSON.parse(m[1])
}

/** The settings file, run as dmgbuild runs it: exec'd over its defaults, with -D defines. */
function settings() {
  const py = `
import json, sys
options = {"defines": {"app": "/build/Luna.app", "icon": "/build/VolumeIcon.icns", "dmg_dir": "/repo/apple/dmg"},
           "filename": "Luna.dmg", "volume_name": "x"}
exec(compile(open(sys.argv[1]).read(), sys.argv[1], "exec"), options, options)
keys = ["volume_name", "format", "filesystem", "files", "symlinks", "icon", "background", "window_rect",
        "default_view", "show_toolbar", "show_sidebar", "show_status_bar", "show_pathbar", "show_tab_view",
        "icon_size", "text_size", "icon_locations", "title_bar"]
print(json.dumps({k: options.get(k) for k in keys}))
`
  const r = spawnSync('python3', ['-c', py, settingsPath], { encoding: 'utf8' })
  assert.equal(r.status, 0, r.stderr)
  return JSON.parse(r.stdout)
}

test('the window, the icons and their size are the page\'s', { skip: !hasPython && 'needs python3' }, () => {
  const L = layout(), s = settings()
  // Finder's bounds are the whole window: the picture, and the title bar above it.
  assert.equal(s.title_bar, 32, 'Finder\'s title bar with no toolbar, as measured on macOS 27')
  assert.deepEqual(s.window_rect[1], [L.window[0], L.window[1] + s.title_bar], 'the window\'s content is the background\'s size')
  assert.equal(s.icon_size, L.iconSize)
  assert.equal(s.text_size, L.textSize)
  assert.deepEqual(s.icon_locations, { 'Luna.app': L.icons.luna, Applications: L.icons.applications })
})

test('the settings: Luna.app and an Applications link, Eclipse on the volume, no chrome', { skip: !hasPython && 'needs python3' }, () => {
  const s = settings()
  assert.equal(s.volume_name, 'Luna')
  assert.deepEqual([s.format, s.filesystem], ['ULFO', 'APFS'], 'what release.sh made with hdiutil before')
  assert.deepEqual(s.files, ['/build/Luna.app'])
  assert.deepEqual(s.symlinks, { Applications: '/Applications' })
  assert.equal(s.icon, '/build/VolumeIcon.icns')
  assert.equal(s.background, '/repo/apple/dmg/background.tiff')
  assert.equal(s.default_view, 'icon-view')
  for (const bar of ['show_toolbar', 'show_sidebar', 'show_status_bar', 'show_pathbar', 'show_tab_view']) assert.equal(s[bar], false, bar)
})

// Retina: one TIFF with the 1× and the 2× picture, which Finder picks between.
test('background.tiff holds the 1× and the 2× background', macOnly, () => {
  const r = spawnSync('tiffutil', ['-info', tiff], { encoding: 'utf8' })
  assert.equal(r.status, 0, r.stderr)
  const sizes = [...r.stdout.matchAll(/Image Width: (\d+) Image Length: (\d+)/g)].map((m) => [+m[1], +m[2]])
  const [w, h] = layout().window
  assert.deepEqual(sizes, [[w, h], [w * 2, h * 2]])
})
