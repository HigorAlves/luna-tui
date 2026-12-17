// Luna's bridge for Codex in a terminal (Labs: Session tools). Codex runs it
// for each hook event Luna installed in ~/.codex/hooks.json (Settings → Mod);
// it is macOS's own JavaScript (`osascript -l JavaScript`), nothing to install.
//
// It tells Luna, over luna.sock, only what HookServer.processEvent reads, as
// `agent: "codex-terminal"`, and holds a PermissionRequest for the notch's
// click. It fails open: Luna not running, slow or silent, it prints nothing
// and Codex carries on as without it (a permission is then asked in the
// terminal). Never longer than 118 s on a permission, 3 s on anything else.
// A tool's output never leaves Codex: PostToolUse is never installed, and a
// tool's input is cut to what the notch shows, but on a permission request.

'use strict'

const AGENT = 'codex-terminal'
const EVERY_EVENT = ['hook_event_name', 'session_id', 'cwd', 'transcript_path', 'permission_mode']
const TEXT_CAP = 2000
const READS = {
  UserPromptSubmit: { prompt: TEXT_CAP },
  Stop: { last_assistant_message: TEXT_CAP },
}
const EVENTS = new Set(['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'Stop', 'Interrupt'])
const PERMISSION_TIMEOUT_S = 118
const EVENT_TIMEOUT_S = 3

function head(text, n) { return text.length > n ? text.slice(0, n) : text }
function tail(text, n) { return text.length > n ? text.slice(text.length - n) : text }

// What the notch's step shows of a tool call: a command's or query's start, a path's end.
function toolInput(args) {
  const input = {}
  if (!args || typeof args !== 'object') return input
  if (typeof args.command === 'string') input.command = head(args.command, TEXT_CAP)
  if (Array.isArray(args.command)) input.command = head(args.command.join(' '), TEXT_CAP)
  if (typeof args.path === 'string') input.path = tail(args.path, TEXT_CAP)
  if (typeof args.file_path === 'string') input.file_path = tail(args.file_path, TEXT_CAP)
  if (typeof args.query === 'string') input.query = head(args.query, TEXT_CAP)
  return input
}

// The event cut down to what Luna reads, plus where it runs.
function fields(e, env) {
  const out = { agent: AGENT }
  for (const name of EVERY_EVENT) if (typeof e[name] === 'string') out[name] = e[name]
  const reads = READS[e.hook_event_name] || {}
  for (const name of Object.keys(reads)) if (typeof e[name] === 'string') out[name] = head(e[name], reads[name])
  if (e.hook_event_name === 'PreToolUse') {
    if (typeof e.tool_name === 'string') out.tool_name = e.tool_name
    out.tool_input = toolInput(e.tool_input)
  }
  if (env && typeof env.TERM_PROGRAM === 'string') out.term_program = env.TERM_PROGRAM
  if (env && typeof env.__CFBundleIdentifier === 'string') out.bundle_id = env.__CFBundleIdentifier
  return out
}

// Where an event goes, with what and for how long; null for one Luna doesn't hear.
function request(e, env, id) {
  if (!e || typeof e !== 'object') return null
  if (e.hook_event_name === 'PermissionRequest') {
    // Whole, as Claude Code's mod sends it: the notch shows what is asked.
    const body = { ...e, agent: AGENT, luna_request: id }
    if (env && typeof env.TERM_PROGRAM === 'string') body.term_program = env.TERM_PROGRAM
    if (env && typeof env.__CFBundleIdentifier === 'string') body.bundle_id = env.__CFBundleIdentifier
    return { path: '/v1/permission', body, timeout: PERMISSION_TIMEOUT_S }
  }
  if (!EVENTS.has(e.hook_event_name)) return null
  return { path: '/v1/event', body: fields(e, env), timeout: EVENT_TIMEOUT_S }
}

// What Codex reads back: a decision only for a permission Luna answered with
// allow or deny from a click. Anything else is no output, and Codex asks.
function output(e, replyText) {
  if (!e || e.hook_event_name !== 'PermissionRequest' || !replyText) return ''
  let reply
  try { reply = JSON.parse(replyText) } catch (_) { return '' }
  const d = reply && reply.decision
  if (!d || (d.behavior !== 'allow' && d.behavior !== 'deny')) return ''
  const decision = { behavior: d.behavior }
  if (d.behavior === 'deny' && typeof d.message === 'string') decision.message = d.message
  return JSON.stringify({ hookSpecificOutput: { hookEventName: 'PermissionRequest', decision } })
}

// osascript's entry: stdin in, curl to luna.sock, Codex's answer out.
function run() {
  try {
    ObjC.import('Foundation')
    const stdin = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile
    const text = $.NSString.alloc.initWithDataEncoding(stdin, $.NSUTF8StringEncoding).js
    const e = JSON.parse(text)
    const env = ObjC.deepUnwrap($.NSProcessInfo.processInfo.environment)
    const id = (e.session_id || 'codex') + ':' + Date.now()
    const req = request(e, env, id)
    if (!req) return
    // LUNA_SOCKET only for checking the bridge against a socket of one's own.
    const socket = env.LUNA_SOCKET || ($.NSHomeDirectory().js + '/Library/Application Support/Luna/luna.sock')
    if (!$.NSFileManager.defaultManager.fileExistsAtPath(socket)) return
    const task = $.NSTask.alloc.init
    task.executableURL = $.NSURL.fileURLWithPath('/usr/bin/curl')
    task.arguments = ['-s', '--unix-socket', socket, '--max-time', String(req.timeout),
                      '-H', 'content-type: application/json', '--data-binary', '@-', 'http://luna' + req.path]
    const input = $.NSPipe.pipe, out = $.NSPipe.pipe
    task.standardInput = input
    task.standardOutput = out
    task.standardError = $.NSFileHandle.fileHandleWithNullDevice
    if (!task.launchAndReturnError(null)) return
    const body = $.NSString.alloc.initWithUTF8String(JSON.stringify(req.body))
    input.fileHandleForWriting.writeData(body.dataUsingEncoding($.NSUTF8StringEncoding))
    input.fileHandleForWriting.closeFile
    const answer = out.fileHandleForReading.readDataToEndOfFile
    task.waitUntilExit
    const said = output(e, $.NSString.alloc.initWithDataEncoding(answer, $.NSUTF8StringEncoding).js)
    if (said) $.NSFileHandle.fileHandleWithStandardOutput.writeData($.NSString.alloc.initWithUTF8String(said).dataUsingEncoding($.NSUTF8StringEncoding))
  } catch (_) {
    // Fails open: Codex carries on as without Luna.
  }
}

if (typeof module !== 'undefined') module.exports = { fields, request, output, toolInput, AGENT, PERMISSION_TIMEOUT_S, EVENT_TIMEOUT_S }
