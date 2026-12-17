#!/usr/bin/env node
// Style rules for the app's Swift sources that no access control can hold. Each rule reads
// apple/Luna and the LunaDesign package as text and returns one line for each violation.
// No packages. Comment-only lines are not code, so no rule matches them.
//
//   node scripts/notch/lint-swift.mjs            every rule
//   node scripts/notch/lint-swift.mjs motion     the rules whose name starts with "motion"
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const REPO = join(here, '..', '..');
const DESIGN = 'Packages/LunaDesign/Sources/LunaDesign';

// ---- the tree -------------------------------------------------------------------------------

/** A file of the tree: `path` is relative to apple/, `code` is the text without comment-only lines. */
export function file(path, text) {
  const code = text.split('\n').filter((l) => !l.trim().startsWith('//')).join('\n');
  return { path, name: path.split('/').pop(), text, code };
}

function walk(dir, out = []) {
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) walk(full, out);
    else if (entry.endsWith('.swift')) out.push(full);
  }
  return out;
}

/** Every Swift file of apple/Luna and of LunaDesign, and the singleton allowances. */
export function loadTree(repo = REPO) {
  const apple = join(repo, 'apple');
  const files = [...walk(join(apple, 'Luna')), ...walk(join(apple, DESIGN))]
    .sort()
    .map((p) => file(relative(apple, p), readFileSync(p, 'utf8')));
  const allowDir = join(here, 'singletons');
  const allowances = {};
  for (const n of readdirSync(allowDir).filter((n) => n.endsWith('.allow'))) allowances[n] = readFileSync(join(allowDir, n), 'utf8');
  return { files, allowances, strict: true };
}

const app = (ctx) => ctx.files.filter((f) => f.path.startsWith('Luna/'));
const design = (ctx) => ctx.files.filter((f) => f.path.startsWith(DESIGN));
const named = (ctx, name) => app(ctx).filter((f) => f.name === name);
const one = (ctx, name) => named(ctx, name)[0];
const islandViews = (ctx) => app(ctx).filter((f) => f.path.includes('/Island/') || f.path.includes('/App/LocalKeys.swift'));
const windowViews = (ctx) => app(ctx).filter((f) => f.path.includes('/Window/') && !f.path.includes('/Machine/'));
/** The island's sources: its views, three shared pieces and all of LunaDesign. */
const islandSources = (ctx) => [...islandViews(ctx), ...['Composition.swift', 'UpdateMenu.swift', 'KeyCapture.swift'].flatMap((n) => named(ctx, n)), ...design(ctx)];
/** The window's sources: its views and the Window and Content folders of LunaDesign. */
const windowSources = (ctx) => [...windowViews(ctx), ...design(ctx).filter((f) => /\/(Window|Content)\//.test(f.path))];

/** A missing file is a violation, and never a pass. */
function need(ctx, name, found) {
  const f = one(ctx, name);
  if (!f) found.push(`${name}: the rule needs this file and it is not there`);
  return f;
}

// ---- helpers --------------------------------------------------------------------------------

/** The text of the first argument of the call whose label ends at `start`. */
export function argument(text, start) {
  let depth = 0, i = start, inString = false;
  while (i < text.length) {
    const c = text[i];
    if (c === '"' && (i === 0 || text[i - 1] !== '\\')) inString = !inString;
    else if (!inString) {
      if ('([{'.includes(c)) depth++;
      else if (')]}'.includes(c)) { if (depth === 0) break; depth--; }
      else if (c === ',' && depth === 0) break;
    }
    i++;
  }
  return text.slice(start, i);
}

/** The index just past the bracket that closes the one opened before `from`. */
export function close(s, from, open, closing) {
  let depth = 1, i = from;
  while (depth > 0 && i < s.length) {
    if (s[i] === open) depth++;
    else if (s[i] === closing) depth--;
    i++;
  }
  return i;
}

const count = (text, needle) => text.split(needle).length - 1;

// ---- the rules ------------------------------------------------------------------------------

/** Every root that hosts SwiftUI puts the app's stores in the environment: a view that reads
 *  `@Environment(BoardStore.self)` crashes without it. */
export function lunaEnvironment(ctx) {
  const found = [];
  // Root views that apply `.lunaEnvironment()` in their own body, so the hosting view keeps its type.
  const applyItThemselves = { IslandRootView: 'IslandRootView.swift' };
  let checked = 0;
  for (const f of app(ctx)) {
    for (const label of ['NSHostingView(rootView: ', 'NSHostingController(rootView: ']) {
      let from = 0;
      for (;;) {
        const at = f.code.indexOf(label, from);
        if (at < 0) break;
        from = at + label.length;
        checked++;
        const arg = argument(f.code, from);
        if (arg.includes('.lunaEnvironment()')) continue;
        const name = arg.match(/^[A-Za-z0-9]*/)[0];
        const home = applyItThemselves[name] && one(ctx, applyItThemselves[name]);
        if (home && home.text.includes('.lunaEnvironment()')) continue;
        found.push(`${f.path}: ${label}${arg.slice(0, 50)} has no .lunaEnvironment()`);
      }
    }
  }
  if (ctx.strict && checked < 8) found.push(`the scan found ${checked} hosting roots, expected 8 or more`);
  const luna = need(ctx, 'LunaApp.swift', found);
  if (luna) {
    const scenes = luna.code.split('\n').filter((l) => ['Settings {', 'WindowGroup', 'Window(', 'MenuBarExtra'].some((s) => l.includes(s)));
    if (!scenes.length) found.push('LunaApp.swift: no scene found');
    for (const s of scenes) if (!s.includes('.lunaEnvironment()')) found.push(`LunaApp.swift: a scene without .lunaEnvironment(): ${s.trim()}`);
  }
  const composition = need(ctx, 'Composition.swift', found);
  if (composition && !composition.code.includes('func lunaEnvironment() -> some View')) found.push('Composition.swift: lunaEnvironment() is not composed here');
  return found;
}

/** No loop among the singletons' creations: a loop makes the one-time initialisation recurse and
 *  the app hangs at launch. A lazy edge (`x: () -> T = { .shared }`) is not followed. */
export function singletonCycles(ctx) {
  const bodies = {};
  for (const f of app(ctx)) {
    for (const m of f.text.matchAll(/(?:final\s+)?class\s+(\w+)[^{\n]*\{/g)) {
      const start = m.index + m[0].length;
      bodies[m[1]] = (bodies[m[1]] ?? '') + f.text.slice(start, close(f.text, start, '{', '}'));
    }
  }
  const singletons = new Set(Object.keys(bodies).filter((k) => /static\s+(let|var)\s+shared\b/.test(bodies[k])));
  const graph = {};
  for (const name of singletons) {
    const body = bodies[name];
    const found = new Set();
    const add = (regex, from, to) => { for (const m of body.slice(from, to).matchAll(regex)) found.add(m[1]); };
    for (const m of body.matchAll(/\binit\s*\(/g)) {
      const paramsStart = m.index + m[0].length;
      const paramsEnd = close(body, paramsStart, '(', ')');
      add(/\w+\s*:\s*(\w+)\s*=\s*\.shared\b/g, paramsStart, paramsEnd);
      const brace = body.indexOf('{', paramsEnd);
      if (brace < 0) continue;
      add(/\b([A-Z]\w+)\.shared\b/g, brace + 1, close(body, brace + 1, '{', '}'));
    }
    add(/^\s*(?:@\w+\s+)*(?:private\s+|fileprivate\s+)?(?:let|var)\s+\w+\s*(?::\s*\w+)?\s*=\s*([A-Z]\w+)\.shared\b/gm, 0, body.length);
    graph[name] = [...found].filter((n) => singletons.has(n) && n !== name);
  }
  const found = [];
  if (ctx.strict && Object.keys(graph).length <= 50) found.push(`the scan found ${Object.keys(graph).length} singletons, expected more than 50`);
  const loops = new Set();
  const go = (node, path) => {
    for (const next of graph[node] ?? []) {
      const at = path.indexOf(next);
      if (at >= 0) {
        const loop = path.slice(at);
        const k = loop.indexOf([...loop].sort()[0]);
        const turned = [...loop.slice(k), ...loop.slice(0, k)];
        loops.add([...turned, turned[0]].join(' -> '));
      } else if (path.length < 12) go(next, [...path, next]);
    }
  };
  for (const node of Object.keys(graph)) go(node, [node]);
  for (const l of [...loops].sort()) found.push(`a singleton's creation comes back to itself (make one edge lazy, \`{ .shared }\`): ${l}`);
  return found;
}

/** `Type.shared` is how a file reaches a long-lived object without being handed it. Each file keeps
 *  only as many as its folder's allowance says, and the numbers only go down. A `Logic/` folder allows none. */
export function singletonRatchet(ctx) {
  // Apple's own `.shared`, not Luna's.
  const system = new Set([
    'NSWorkspace', 'NSApplication', 'URLSession', 'FileManager', 'NSPasteboard', 'UserDefaults', 'NotificationCenter',
    'NSCursor', 'NSFontManager', 'NSSpellChecker', 'ProcessInfo', 'NSScreen', 'DistributedNotificationCenter',
    'NSRunningApplication', 'NSColorPanel', 'NSDocumentController', 'NSHelpManager', 'UNUserNotificationCenter',
    'NSAppleEventManager', 'AVAudioApplication', 'NSFontPanel', 'NSColorSampler', 'NSSharingServicePicker',
    'SMAppService', 'SCContentSharingPicker', 'CKContainer', 'NSHapticFeedbackManager', 'NSDraggingSession',
  ]);
  const counts = {};
  for (const f of app(ctx)) {
    const rel = f.path.slice('Luna/'.length);
    if (rel === 'App/Composition.swift') continue;
    let n = 0;
    for (const raw of f.text.split('\n')) {
      const line = raw.includes('//') ? raw.slice(0, raw.indexOf('//')) : raw;
      if (!line.trim() || line.includes('static let shared') || line.includes('static var shared')) continue;
      for (const m of line.matchAll(/\b([A-Z][A-Za-z0-9]+)\.shared\b/g)) if (!system.has(m[1])) n++;
    }
    if (n > 0) counts[rel] = n;
  }
  const allowed = {};
  for (const [fileName, text] of Object.entries(ctx.allowances)) {
    for (const line of text.split('\n').filter(Boolean)) {
      const cells = line.split('\t');
      if (cells.length === 2 && /^\d+$/.test(cells[1])) allowed[cells[0]] = { count: Number(cells[1]), file: fileName };
    }
  }
  const allowName = (p) => {
    const parts = p.split('/');
    if (parts[0] === 'App') return 'App';
    if (parts[0] === 'Shells') return `Shells-${parts[1]}`;
    if (parts[0] === 'Features') return parts[1] === 'Integrations' && parts.length > 3 ? `Features-Integrations-${parts[2]}` : `Features-${parts[1]}`;
    return parts[0];
  };
  const found = [];
  for (const p of Object.keys(counts).sort()) {
    if (p.includes('/Logic/')) found.push(`${p}: Logic is pure: take the collaborator in init, or read it in the Live caller`);
    const limit = allowed[p]?.count ?? 0;
    if (counts[p] > limit) found.push(`${p}: ${counts[p]} \`Type.shared\`, ${limit} allowed`);
  }
  for (const [p, a] of Object.entries(allowed).sort()) {
    if ((counts[p] ?? 0) < a.count) found.push(`${p}: lower its allowance to ${counts[p] ?? 0} (delete the line at 0)`);
    if (ctx.strict && !ctx.files.some((f) => f.path === `Luna/${p}`)) found.push(`${p}: an allowance names a file that is gone`);
    if (`${allowName(p)}.allow` !== a.file) found.push(`${p}: it is in ${a.file}, it belongs in ${allowName(p)}.allow`);
  }
  return found;
}

/** What the user typed outlives the tab it was typed on: every field under the island binds an
 *  `IslandDrafts` value, never the view's own state. */
export function islandDrafts(ctx) {
  const found = [];
  const views = islandViews(ctx);
  if (ctx.strict && views.length <= 15) found.push(`the scan found ${views.length} island views, expected more than 15`);
  for (const f of views) {
    for (const line of f.text.split('\n')) {
      if (line.includes('text: $') && !line.includes('text: $drafts.')) found.push(`${f.name}: ${line.trim()}`);
    }
    if (f.text.includes('@State private var typed')) found.push(`${f.name}: typed text in @State`);
  }
  return found;
}

/** A tab is refreshed by the code that opens it (`IslandState.open(_:)`), not by its view's onAppear. */
export function islandOnAppear(ctx) {
  const found = [];
  const today = need(ctx, 'TodayIslandView.swift', found);
  const sessions = need(ctx, 'SessionsTabView.swift', found);
  for (const bad of ['.onAppear { CalendarService.shared.refresh() }', '.onAppear { calendar.refresh() }']) {
    if (today?.text.includes(bad)) found.push(`TodayIslandView.swift: ${bad}`);
  }
  for (const bad of ['.onAppear { UsageTracker.shared.scanNow() }', '.onAppear { usage.scanNow() }']) {
    if (sessions?.text.includes(bad)) found.push(`SessionsTabView.swift: ${bad}`);
  }
  return found;
}

const WINDOW_CONTROLLER = ['IslandWindowController', 'BuddyDrag', 'BuddyPetting', 'IslandMonitors', 'IslandSnapWiring', 'IslandFocusWiring', 'IslandDropZone'];

function islandWindowSource(ctx, found) {
  return WINDOW_CONTROLLER.map((n) => need(ctx, `${n}.swift`, found)?.text ?? '').join('\n');
}

/** The island's tick reads the screen the island was last placed on, never `NSScreen.main!`. */
export function islandWindowNoForcedMainScreen(ctx) {
  const found = [];
  if (islandWindowSource(ctx, found).includes('NSScreen.main!')) found.push('the island window reads NSScreen.main!');
  return found;
}

/** The ghost follows the drag's own events, so it keeps up on a 120 Hz display. */
export function islandWindowGhostFollowsDrag(ctx) {
  const found = [];
  const source = islandWindowSource(ctx, found);
  const marker = 'addLocalMonitorForEvents(matching: .leftMouseDragged)';
  const at = source.indexOf(marker);
  if (at < 0) found.push(`the island window has no ${marker}`);
  else if (!source.slice(at + marker.length, at + marker.length + 700).includes('updateDragGhost()')) found.push('the .leftMouseDragged monitor does not call updateDragGhost()');
  return found;
}

/** Every end of the attach-drag goes through `end()`: a bare reset drops the panels without closing them. */
export function islandWindowNoBareDragReset(ctx) {
  const found = [];
  for (const l of islandWindowSource(ctx, found).split('\n')) {
    if (l.includes('attach = AttachDrag()') && !l.includes('var attach')) found.push(`a bare drag reset: ${l.trim()}`);
  }
  return found;
}

/** Opened by the hotkey or the menu, the island must close again by itself: the state machine hears of it. */
export function islandWindowOpenTellsTheMachine(ctx) {
  const found = [];
  const source = islandWindowSource(ctx, found);
  const marker = 'func open(to view: IslandView) {';
  const at = source.indexOf(marker);
  if (at < 0) found.push(`the island window has no ${marker}`);
  else if (!source.slice(at + marker.length, at + marker.length + 120).includes('fsm.openedElsewhere(hovering: wasInIsland)')) found.push('open(to:) does not call fsm.openedElsewhere');
  return found;
}

/** A file that passes a Reduce Motion setting to a token reads the setting. */
export function motionReadsReduceMotion(ctx) {
  const found = [];
  let readers = 0;
  for (const f of islandSources(ctx)) {
    if (!f.code.includes('reduceMotion)') || f.path.endsWith('Motion.swift')) continue;
    if (!f.code.includes('accessibilityReduceMotion')) found.push(`${f.path} passes a setting it never reads`);
    readers++;
  }
  if (ctx.strict && readers < 10) found.push(`the scan found ${readers} island readers, expected 10 or more`);
  const toast = need(ctx, 'SettingsView.swift', found);
  if (toast && !toast.code.includes('@Environment(\\.accessibilityReduceMotion)')) found.push('SettingsView.swift does not read Reduce Motion');
  // The views of a mode are extensions of AgentsView: they read the setting the shell declares.
  const sources = windowSources(ctx);
  const shellReads = sources.some((f) => f.path.endsWith('/AgentsView.swift') && f.code.includes('@Environment(\\.accessibilityReduceMotion)'));
  let movers = 0;
  for (const f of sources) {
    if (!f.code.includes('Motion.')) continue;
    const extendsShell = f.code.includes('extension AgentsView') && !f.code.includes(': View') && shellReads;
    if (!f.code.includes('@Environment(\\.accessibilityReduceMotion)') && !extendsShell) found.push(`${f.path} moves without reading the setting`);
    movers++;
  }
  if (ctx.strict && movers < 7) found.push(`the scan found ${movers} window movers, expected 7 or more`);
  return found;
}

/** The controller says the mode and the container animates it: one driver for the morph. */
export function motionOneMorphDriver(ctx) {
  const found = [];
  const names = ['IslandWindowController', 'PointerPoll', 'KeyGate', ...WINDOW_CONTROLLER.slice(1)];
  for (const n of names) {
    const f = need(ctx, `${n}.swift`, found);
    if (!f) continue;
    // The ghost bot's view below BuddyDrag animates its own arrival.
    const cut = f.text.indexOf('// MARK: - Ghost bot view');
    const controller = cut >= 0 ? f.text.slice(0, cut) : f.text;
    if (controller.includes('withAnimation(')) found.push(`${n}.swift: the controller says the mode; the island animates it`);
  }
  const root = need(ctx, 'IslandRootView.swift', found);
  if (root && count(root.text, 'withAnimation(animation)') !== 1) found.push(`IslandRootView.swift: withAnimation(animation) must appear once, it appears ${count(root.text, 'withAnimation(animation)')} times`);
  return found;
}

/** Nothing outside the shape's clip comes and goes with the mode: the closed island's ear sits
 *  inside the clip, the buddy outside it. */
export function motionNothingOutsideTheClip(ctx) {
  const found = [];
  const root = need(ctx, 'IslandRootView.swift', found);
  if (!root) return found;
  const clip = root.text.indexOf('.clipShape(shape)');
  const ear = root.text.indexOf('if shell.mode == .compact {');
  const buddy = root.text.indexOf('BotPlacement(state: state, mode: shell.mode');
  if (clip < 0 || ear < 0 || buddy < 0) found.push('IslandRootView.swift: the clip, the ear or the buddy is not where the rule looks');
  else {
    if (!(ear < clip)) found.push('IslandRootView.swift: the ear is outside the clipped layer');
    if (!(clip < buddy)) found.push('IslandRootView.swift: the buddy is inside the clipped layer');
  }
  return found;
}

/** A curve is named once, in `Motion`. A site that keeps a value of its own says why beside it. */
export function motionNoOwnCurve(ctx) {
  // Sites that keep a value of their own, each with its reason beside it.
  const ownCurves = ['private static let roll = ', 'private static let rollAway = '];
  const curve = /\.(spring|interpolatingSpring|easeInOut|easeOut|easeIn|timingCurve|snappy|bouncy|smooth)\(/;
  const found = [];
  const check = (files) => {
    for (const f of files) {
      f.text.split('\n').forEach((line, i) => {
        if (line.trim().startsWith('//') || !curve.test(line) || ownCurves.some((o) => line.includes(o))) return;
        found.push(`${f.path}:${i + 1}: name the gesture in Motion instead`);
      });
    }
  };
  check(islandSources(ctx).filter((f) => !f.path.endsWith('Motion.swift')));
  check(windowSources(ctx));
  return [...new Set(found)];
}

/** The toast's transition has an animation to run in. */
export function motionSettingsToast(ctx) {
  const found = [];
  const settings = need(ctx, 'SettingsView.swift', found);
  if (settings && !settings.text.includes('.animation(Motion.pop(reduceMotion), value: notice.isEmpty)')) found.push('SettingsView.swift: the settings toast has no animation');
  return found;
}

/** The upload engine stops once, after the canvas has faded, and no drop handler stops it on a timer. */
export function motionUploadStopsOnce(ctx) {
  const found = [];
  const drop = need(ctx, 'FileDropView.swift', found);
  if (drop && (drop.text.includes('asyncAfter') || drop.text.includes('deactivate()'))) found.push('FileDropView.swift: the drop handler stops the upload engine itself');
  const root = need(ctx, 'IslandRootView.swift', found);
  if (root) {
    if (!root.text.includes('private let upload: UploadSequenceEngine = .shared')) found.push('IslandRootView.swift: the root does not hold the upload engine as `upload`');
    if (count(root.text, 'upload.deactivate()') !== 1) found.push('IslandRootView.swift: upload.deactivate() must appear once');
    const done = root.text.indexOf('} completion: {');
    if (done < 0 || !root.text.slice(done).includes('upload.deactivate()')) found.push('IslandRootView.swift: upload.deactivate() is not in the fade completion');
  }
  return found;
}

/** The thread follows its end without a curve per streamed piece: an animation per piece is a frame per piece. */
export function windowNoAnimationPerStreamedPiece(ctx) {
  const found = [];
  const thread = need(ctx, 'AgentThreadView.swift', found);
  if (thread?.text.includes('withAnimation(Motion.follow(reduceMotion)) { scroller.scrollTo')) found.push('AgentThreadView.swift: an animation per streamed piece');
  return found;
}

export const rules = {
  lunaEnvironment,
  singletonCycles,
  singletonRatchet,
  islandDrafts,
  islandOnAppear,
  'islandWindow.noForcedMainScreen': islandWindowNoForcedMainScreen,
  'islandWindow.ghostFollowsDrag': islandWindowGhostFollowsDrag,
  'islandWindow.noBareDragReset': islandWindowNoBareDragReset,
  'islandWindow.openTellsTheMachine': islandWindowOpenTellsTheMachine,
  'motion.readsReduceMotion': motionReadsReduceMotion,
  'motion.oneMorphDriver': motionOneMorphDriver,
  'motion.nothingOutsideTheClip': motionNothingOutsideTheClip,
  'motion.noOwnCurve': motionNoOwnCurve,
  'motion.settingsToast': motionSettingsToast,
  'motion.uploadStopsOnce': motionUploadStopsOnce,
  'window.noAnimationPerStreamedPiece': windowNoAnimationPerStreamedPiece,
};

/** Runs the rules whose name starts with `only` (all when empty). Returns `{ rule, problems }` rows. */
export function run(ctx, only = '') {
  return Object.entries(rules).filter(([name]) => name.startsWith(only)).map(([rule, fn]) => ({ rule, problems: fn(ctx) }));
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const rows = run(loadTree(), process.argv[2] ?? '');
  let failed = 0;
  for (const { rule, problems } of rows) {
    for (const p of problems) { console.error(`${rule}: ${p}`); failed++; }
  }
  if (failed) { console.error(`${failed} violation(s) in ${rows.filter((r) => r.problems.length).length} rule(s)`); process.exit(1); }
  console.log(`${rows.length} rules, no violation`);
}
