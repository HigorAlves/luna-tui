// Each rule of lint-swift.mjs fails on a planted violation and passes on the real tree.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { file, loadTree, rules, run } from './lint-swift.mjs';

const tree = (files, allowances = {}) => ({ files: files.map(([p, t]) => file(p, t)), allowances, strict: false });
const L = 'Luna/Shells/Island/';

test('the real tree passes every rule', () => {
  for (const { rule, problems } of run(loadTree())) assert.deepEqual(problems, [], rule);
});

test('lunaEnvironment: a hosting view and a scene need the environment', () => {
  const ok = [['Luna/App/Composition.swift', 'func lunaEnvironment() -> some View'], ['Luna/App/LunaApp.swift', 'WindowGroup { X().lunaEnvironment() }'],
    ['Luna/A.swift', 'NSHostingView(rootView: X().lunaEnvironment())']];
  assert.deepEqual(rules.lunaEnvironment(tree(ok)), []);
  const bad = [...ok.slice(0, 2), ['Luna/A.swift', 'NSHostingView(rootView: X())']];
  assert.match(rules.lunaEnvironment(tree(bad))[0], /A\.swift/);
  const scene = [ok[0], ['Luna/App/LunaApp.swift', 'WindowGroup { X() }']];
  assert.match(rules.lunaEnvironment(tree(scene))[0], /scene/);
});

test('singletonCycles: a loop of two singletons fails, a lazy edge passes', () => {
  const a = (dep) => ['Luna/A.swift', `final class Aa { static let shared = Aa(); init() { _ = ${dep}.shared } }`];
  const b = ['Luna/B.swift', 'final class Bb { static let shared = Bb(); init() { _ = Aa.shared } }'];
  assert.match(rules.singletonCycles(tree([a('Bb'), b]))[0], /Aa -> Bb -> Aa/);
  assert.deepEqual(rules.singletonCycles(tree([a('Cc'), b])), []);
});

test('singletonRatchet: more than the allowance, a stale allowance and a Logic singleton fail', () => {
  const f = (n) => ['Luna/Features/Board/Live/X.swift', Array(n).fill('let a = Foo.shared').join('\n')];
  const allow = (n) => ({ 'Features-Board.allow': `Features/Board/Live/X.swift\t${n}\n` });
  assert.deepEqual(rules.singletonRatchet(tree([f(2)], allow(2))), []);
  assert.match(rules.singletonRatchet(tree([f(3)], allow(2)))[0], /3 `Type.shared`, 2 allowed/);
  assert.match(rules.singletonRatchet(tree([f(1)], allow(2)))[0], /lower its allowance/);
  assert.match(rules.singletonRatchet(tree([['Luna/Features/Board/Logic/Y.swift', 'let a = Foo.shared']]))[0], /Logic is pure/);
  assert.match(rules.singletonRatchet(tree([f(1)], { 'App.allow': 'Features/Board/Live/X.swift\t1\n' }))[0], /belongs in Features-Board/);
  assert.deepEqual(rules.singletonRatchet(tree([['Luna/A.swift', 'let a = NSWorkspace.shared']])), []);
});

test('islandDrafts: a field binds a draft', () => {
  assert.deepEqual(rules.islandDrafts(tree([[`${L}V.swift`, 'TextField("", text: $drafts.chat)']])), []);
  assert.match(rules.islandDrafts(tree([[`${L}V.swift`, 'TextField("", text: $typed)']]))[0], /V\.swift/);
  assert.match(rules.islandDrafts(tree([[`${L}V.swift`, '@State private var typed = ""']]))[0], /@State/);
});

test('islandOnAppear: a tab view does not refresh in onAppear', () => {
  const base = [['Luna/TodayIslandView.swift', 'x'], ['Luna/SessionsTabView.swift', 'y']];
  assert.deepEqual(rules.islandOnAppear(tree(base)), []);
  assert.match(rules.islandOnAppear(tree([['Luna/TodayIslandView.swift', '.onAppear { calendar.refresh() }'], base[1]]))[0], /Today/);
  assert.match(rules.islandOnAppear(tree([base[0], ['Luna/SessionsTabView.swift', '.onAppear { usage.scanNow() }']]))[0], /Sessions/);
});

const windowFiles = (extra) => WINDOW.map((n) => [`Luna/Shells/Island/${n}.swift`, extra[n] ?? '']);
const WINDOW = ['IslandWindowController', 'BuddyDrag', 'BuddyPetting', 'IslandMonitors', 'IslandSnapWiring', 'IslandFocusWiring', 'IslandDropZone'];

test('islandWindow rules', () => {
  const good = { IslandWindowController: 'func open(to view: IslandView) {\n fsm.openedElsewhere(hovering: wasInIsland)\n}', BuddyDrag: 'addLocalMonitorForEvents(matching: .leftMouseDragged) { updateDragGhost() }' };
  const t = (extra) => tree(windowFiles({ ...good, ...extra }));
  for (const name of Object.keys(rules).filter((n) => n.startsWith('islandWindow'))) assert.deepEqual(rules[name](t({})), [], name);
  assert.match(rules['islandWindow.noForcedMainScreen'](t({ BuddyPetting: 'NSScreen.main!' }))[0], /main!/);
  assert.match(rules['islandWindow.ghostFollowsDrag'](t({ BuddyDrag: 'addLocalMonitorForEvents(matching: .leftMouseDragged) { }' }))[0], /updateDragGhost/);
  assert.match(rules['islandWindow.noBareDragReset'](t({ BuddyPetting: 'attach = AttachDrag()' }))[0], /bare drag reset/);
  assert.deepEqual(rules['islandWindow.noBareDragReset'](t({ BuddyPetting: 'var attach = AttachDrag()' })), []);
  assert.match(rules['islandWindow.openTellsTheMachine'](t({ IslandWindowController: 'func open(to view: IslandView) {\n}' }))[0], /openedElsewhere/);
});

test('motion.noOwnCurve: a curve outside Motion fails, a comment does not', () => {
  const t = (code) => tree([[`${L}V.swift`, code]]);
  assert.deepEqual(rules['motion.noOwnCurve'](t('// .spring(duration: 1)\nx.animation(Motion.fade(r))')), []);
  assert.match(rules['motion.noOwnCurve'](t('x.animation(.easeIn(duration: 1))'))[0], /V\.swift:1/);
  assert.deepEqual(rules['motion.noOwnCurve'](t('private static let roll = Animation.spring(duration: 1)')), []);
  assert.match(rules['motion.noOwnCurve'](tree([['Luna/Features/Board/Window/W.swift', '.snappy(duration: 1)']]))[0], /W\.swift/);
});

test('motion.readsReduceMotion: a file that passes the setting reads it', () => {
  const settings = ['Luna/SettingsView.swift', '@Environment(\\.accessibilityReduceMotion) var r'];
  assert.deepEqual(rules['motion.readsReduceMotion'](tree([settings, [`${L}V.swift`, 'x(reduceMotion)\n@Environment(\\.accessibilityReduceMotion) var r']])), []);
  assert.match(rules['motion.readsReduceMotion'](tree([settings, [`${L}V.swift`, 'x(reduceMotion)']]))[0], /never reads/);
  assert.match(rules['motion.readsReduceMotion'](tree([settings, ['Luna/Features/B/Window/W.swift', 'Motion.fade(x)']]))[0], /moves without reading/);
});

test('motion.oneMorphDriver: the controller never animates the mode', () => {
  const root = ['Luna/Shells/Island/IslandRootView.swift', 'withAnimation(animation) {}'];
  const names = ['IslandWindowController', 'PointerPoll', 'KeyGate', ...WINDOW.slice(1)];
  const all = (extra) => tree([root, ...names.map((n) => [`Luna/${n}.swift`, extra[n] ?? ''])]);
  assert.deepEqual(rules['motion.oneMorphDriver'](all({})), []);
  assert.match(rules['motion.oneMorphDriver'](all({ KeyGate: 'withAnimation(.x) {}' }))[0], /KeyGate/);
  assert.deepEqual(rules['motion.oneMorphDriver'](all({ BuddyDrag: '// MARK: - Ghost bot view\nwithAnimation(.x) {}' })), []);
  assert.match(rules['motion.oneMorphDriver'](tree([['Luna/Shells/Island/IslandRootView.swift', 'withAnimation(animation) {} withAnimation(animation) {}'], ...names.map((n) => [`Luna/${n}.swift`, ''])]))[0], /once/);
});

test('motion.nothingOutsideTheClip: ear, then clip, then buddy', () => {
  const t = (s) => tree([['Luna/IslandRootView.swift', s]]);
  const ear = 'if shell.mode == .compact {', clip = '.clipShape(shape)', buddy = 'BotPlacement(state: state, mode: shell.mode';
  assert.deepEqual(rules['motion.nothingOutsideTheClip'](t([ear, clip, buddy].join('\n'))), []);
  assert.match(rules['motion.nothingOutsideTheClip'](t([clip, ear, buddy].join('\n')))[0], /ear/);
  assert.match(rules['motion.nothingOutsideTheClip'](t([ear, buddy, clip].join('\n')))[0], /buddy/);
});

test('motion.settingsToast, motion.uploadStopsOnce, window.noAnimationPerStreamedPiece', () => {
  const toast = '.animation(Motion.pop(reduceMotion), value: notice.isEmpty)';
  assert.deepEqual(rules['motion.settingsToast'](tree([['Luna/SettingsView.swift', toast]])), []);
  assert.match(rules['motion.settingsToast'](tree([['Luna/SettingsView.swift', '']]))[0], /no animation/);

  const root = 'private let upload: UploadSequenceEngine = .shared\nwithAnimation {} } completion: {\n upload.deactivate()\n}';
  const t = (drop, r = root) => tree([['Luna/FileDropView.swift', drop], ['Luna/IslandRootView.swift', r]]);
  assert.deepEqual(rules['motion.uploadStopsOnce'](t('')), []);
  assert.match(rules['motion.uploadStopsOnce'](t('DispatchQueue.main.asyncAfter'))[0], /drop handler/);
  assert.match(rules['motion.uploadStopsOnce'](t('', root + '\nupload.deactivate()'))[0], /once/);

  const thread = (s) => tree([['Luna/AgentThreadView.swift', s]]);
  assert.deepEqual(rules['window.noAnimationPerStreamedPiece'](thread('scroller.scrollTo("end")')), []);
  assert.match(rules['window.noAnimationPerStreamedPiece'](thread('withAnimation(Motion.follow(reduceMotion)) { scroller.scrollTo("end") }'))[0], /per streamed piece/);
});
