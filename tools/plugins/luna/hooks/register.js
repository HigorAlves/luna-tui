// The luna mod: reports this Claude Code session to Luna, the notch companion
// for macOS, and carries out what the notch asks for — approve, answer, send a
// prompt. It talks only to Luna's local socket: no network, no telemetry.
//
// Luna's side is HookServer + ModBridge; docs/notch/MODS.md has the protocol.

// Where each build of Luna listens, relative to HOME: the direct build, then
// the App Store build's container (its root — Application Support there is
// too long a path for a Unix socket).
const SOCKETS = [
  '/Library/Application Support/Luna/luna.sock',
  '/Library/Containers/dev.higoralves.LunaAppStore/Data/luna.sock',
]

// The settings-hook events Luna reacts to. PreToolUse and SessionStart are
// rebuilt by hand; PermissionRequest is held for the user's click.
const FORWARDED = new Set([
  'UserPromptSubmit', 'PostToolUse', 'PostToolUseFailure', 'Notification',
  'Stop', 'StopFailure', 'SessionEnd', 'PreCompact', 'SubagentStart', 'SubagentStop',
])

// What Luna reads of a hook event; the rest stays in Claude Code. A tool event
// carries the tool's whole input and response — a file's contents, a command's
// output, megabytes at times — and Luna reads none of that. The reader is
// HookServer.processEvent: a field it starts reading has to be added here, or
// it never arrives. PermissionRequest is not cut: the notch shows its content.
const EVERY_EVENT = ['hook_event_name', 'session_id', 'cwd', 'transcript_path', 'permission_mode']
// Of those, what Luna keeps on the session and loses when it restarts.
const REMEMBERED = ['transcript_path', 'permission_mode']
// Luna shows the start of these — 60 characters of a prompt, the first line of
// a reply, 40 of a command — so a long one is cut, well past what is shown.
const TEXT_CAP = 2000
const WHOLE = Infinity
const READS = {
  UserPromptSubmit: { prompt: TEXT_CAP },
  // Whole: Luna looks at how it ends, and shows all of one that asks.
  Notification: { message: WHOLE },
  Stop: { last_assistant_message: TEXT_CAP, message: TEXT_CAP },
  PreCompact: { trigger: WHOLE },
}

// What Stop says beyond those: how much background work is still running.
// A stop with some is a pause; the work wakes the session again.
function stopFields(e) {
  const fields = hookFields(e)
  if (Array.isArray(e.background_tasks) && e.background_tasks.length > 0) fields.background_tasks = e.background_tasks.length
  return fields
}

// What /luna can ask of Luna, and what the transcript says once it has.
const ACTIONS = {
  focus: 'Started a focus session in Luna.',
  stop: 'Stopped the focus session in Luna.',
  show: 'Opened this session in the notch.',
}
const USAGE = 'Usage: /luna focus · /luna stop · /luna show — start or stop a Pomodoro focus session, or open this session in the notch.'

// The poll waits up to 1 s inside Luna (Claude Code takes the next queued
// prompt only once it returns); these only pace the next one.
const POLL_GAP_MS = 100
const RETRY_MS = 10_000
// Luna leaves an unanswered request to the terminal at 115 s. If Luna itself
// is wedged, this is the backstop luna-hook's socket timeout used to be.
const PERMISSION_TIMEOUT_MS = 118_000
// Luna answers an event at once, before acting on it. The notify tool and
// /luna wait for that answer, and no longer than this on a wedged Luna.
const DELIVER_TIMEOUT_MS = 3_000

// A session Luna started for a board ticket carries the ticket and the run's
// token: then the ticket tools exist, and every report names both.
const TICKET_TOOLS = {
  task_read: {
    description: 'Read the Luna board ticket this session was started for: its title, notes, subtasks and recent comments.',
    inputSchema: { type: 'object', properties: {} },
  },
  task_comment: {
    description: 'Post a comment on the Luna board ticket this session works on, for the user to read on the board. '
      + 'Use it to say where things stand: what was done, what is next, what you need. Markdown; a few short paragraphs or a list.',
    inputSchema: {
      type: 'object',
      properties: { body: { type: 'string', description: 'The comment, in Markdown.' } },
      required: ['body'],
    },
  },
  task_status: {
    description: 'Tell the Luna board where this ticket stands. waitingOnYou or blocked puts a "Waiting on you" frame on the ticket; '
      + 'say why in reason. phase names the step of your workflow. This never approves, answers or moves anything.',
    inputSchema: {
      type: 'object',
      properties: {
        state: { type: 'string', enum: ['working', 'waitingOnYou', 'blocked', 'done', 'failed'] },
        reason: { type: 'string', description: 'Why it waits or is blocked, in a sentence.' },
        phase: { type: 'string', description: 'The workflow step, e.g. plan, implement, qa.' },
      },
      required: ['state'],
    },
  },
  task_check: {
    description: "Tick (or untick) one of the Luna ticket's subtasks, by its position from 0.",
    inputSchema: {
      type: 'object',
      properties: { index: { type: 'number' }, done: { type: 'boolean' } },
      required: ['index'],
    },
  },
}

// Luna's session tools (Labs, with the Luna machine's tickets): what a session
// outside Luna may read and propose. Luna answers the session's start with
// their list and this session's capability, kept here in memory; off, or no
// Luna, there are none. A proposal sends nothing: the user reads it as a card
// in Luna and only their click sends.
const SESSION_TOOLS = [
  'luna_search', 'ticket_list', 'ticket_read', 'pr_list', 'pr_read', 'inbox_read', 'jira_search', 'jira_read', 'slack_list', 'slack_read',
  'backlog_list', 'ticket_propose', 'jira_propose', 'slack_propose', 'github_propose', 'proposal_status',
]
// The start waits for Luna this long at most: a Luna that is there answers in milliseconds.
const GREET_TIMEOUT_MS = 1_000
// A read answers as the machine does; a proposal is held for the user's click, five minutes at most.
const READ_TIMEOUT_MS = 30_000
const PROPOSE_TIMEOUT_MS = 310_000
let capability = null
// Each registered tool's argument names: nothing else of the call goes to Luna.
const toolArgs = new Map()

let ticket = null

// Permission requests held for the notch, by the id Luna knows each by. The
// terminal shows the same request at the same time, and its answer does not
// end the hook: a Yes is heard as the call running (its PostToolUse), a No as
// the call failing or the dispatch aborting. Each tells Luna to let go.
const held = new Map()
let requests = 0

let socketPath = null
let sessionId = null
let cwd = ''
// What every post says of its sender: the terminal the session runs in, and
// which mod this is.
let sender = {}
let turnId = null
let polling = false
// A poll failed: Luna may be gone, or back as the other build.
let lost = false
// What a Luna that restarted has forgotten of this session; the hello says it.
let remembered = {}

// Luna.app carries a mod of its own and a session may still run an older
// one. The manifest is the one place the version is written.
async function modVersion($) {
  try {
    const { version } = JSON.parse(await $.fs.read($.plugin.root + '/.claude-plugin/plugin.json'))
    return typeof version === 'string' ? version : undefined
  } catch {
    return undefined
  }
}

// Where a Luna may be listening. One that quit leaves its socket file behind,
// so a file is not yet a Luna.
async function socketFiles($) {
  const home = await $.env.get('HOME')
  if (!home) return []
  const found = []
  for (const relative of SOCKETS) {
    if (await $.fs.exists(home + relative)) found.push(home + relative)
  }
  return found
}

function post($, path, body, socket = socketPath) {
  return $.http.fetch('http://luna' + path, {
    method: 'POST',
    socketPath: socket,
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ ...body, ...sender }),
  })
}

// Fire and forget: Claude Code never waits on Luna for an event.
function report($, event) {
  if (!socketPath) return
  post($, '/v1/event', { cwd, ...event }).catch(() => {})
}

// Never through a surrogate pair: half of one is JSON Luna's parser refuses,
// and the whole event would be lost with it.
function head(text, max) {
  if (text.length <= max) return text
  const high = text.charCodeAt(max - 1) >= 0xd800 && text.charCodeAt(max - 1) <= 0xdbff
  return text.slice(0, high ? max - 1 : max)
}

function tail(text, max) {
  if (text.length <= max) return text
  const start = text.length - max
  const low = text.charCodeAt(start) >= 0xdc00 && text.charCodeAt(start) <= 0xdfff
  return text.slice(low ? start + 1 : start)
}

// What Luna answered a start or a hello with: this session's capability, and
// the tools it has. Only names the mod knows are registered, each once.
async function takeTools($, response) {
  let tools
  try { tools = JSON.parse(response?.text || '{}').tools } catch { return }
  if (!tools || typeof tools.capability !== 'string' || !Array.isArray(tools.list)) return
  capability = tools.capability
  for (const tool of tools.list) {
    if (!SESSION_TOOLS.includes(tool?.name) || toolArgs.has(tool.name)) continue
    try {
      await $.tool.register({ name: tool.name, description: String(tool.description ?? ''), inputSchema: tool.inputSchema })
      toolArgs.set(tool.name, Object.keys(tool.inputSchema?.properties ?? {}))
    } catch {
      // A name another plugin took.
    }
  }
}

// Announces the session and hears which tools it has; without an answer in time, it has none.
async function greet($, event) {
  if (!socketPath) return
  try {
    await takeTools($, await within($, GREET_TIMEOUT_MS, post($, '/v1/event', { cwd, ...event })))
  } catch {
    // No Luna: the session goes on as without it.
  }
}

// A session tool's call. Luna gone, off or wedged: the tool says so and the session carries on.
async function askTool($, name, e) {
  if (!socketPath || !capability) return 'Luna is not running, or its session tools are off. Carry on without it.'
  const args = {}
  for (const key of toolArgs.get(name) ?? []) if (e[key] !== undefined) args[key] = e[key]
  const held = name.endsWith('_propose')
  try {
    const response = await within($, held ? PROPOSE_TIMEOUT_MS : READ_TIMEOUT_MS, $.http.fetch('http://luna/v1/tools/' + name, {
      method: 'POST',
      socketPath,
      headers: { 'content-type': 'application/json', 'x-luna-session': sessionId, 'x-luna-capability': capability },
      body: JSON.stringify(args),
    }))
    if (!response) return 'Luna did not answer. Carry on without it.'
    const parsed = JSON.parse(response.text || '{}')
    return response.ok ? String(parsed.text ?? '') : String(parsed.error ?? 'Luna refused it.')
  } catch {
    return 'Luna is not running. Carry on without it.'
  }
}

function hookFields(e) {
  const fields = {}
  for (const name of EVERY_EVENT) {
    if (typeof e[name] === 'string') fields[name] = e[name]
  }
  const reads = READS[e.hook_event_name] ?? {}
  for (const name of Object.keys(reads)) {
    if (typeof e[name] === 'string') fields[name] = head(e[name], reads[name])
  }
  return fields
}

// The envelope carries the tool and its arguments, without the session.
function toolCallFields(e) {
  return { hook_event_name: 'PreToolUse', session_id: sessionId, tool_name: e.tool, tool_input: toolInput(e.tool, e) }
}

// The step Luna writes for a tool call — "Run · npm test", "Read · App.swift" —
// is the start of a command or a query, or the last component of a path.
function toolInput(tool, args) {
  if (tool === 'AskUserQuestion') return { questions: questions(args.questions) }
  const input = {}
  if (typeof args.command === 'string') input.command = head(args.command, TEXT_CAP)
  if (typeof args.path === 'string') input.path = tail(args.path, TEXT_CAP)
  if (typeof args.file_path === 'string') input.file_path = tail(args.file_path, TEXT_CAP)
  if (typeof args.query === 'string') input.query = head(args.query, TEXT_CAP)
  return input
}

// A question the notch shows: its text, its header and its options' labels.
function questions(asked) {
  if (!Array.isArray(asked)) return undefined
  return asked.map((q) => ({
    question: q?.question,
    header: q?.header,
    multiSelect: q?.multiSelect,
    options: Array.isArray(q?.options) ? q.options.map((option) => ({ label: option?.label })) : undefined,
  }))
}

// A hook event, cut down by `fields` to what Luna reads of it. Nothing in here
// may reach Claude Code as a throw: an event Luna misses costs a stale pill.
function forward($, e, fields = hookFields) {
  if (!socketPath) return
  try {
    const sent = fields(e)
    for (const name of REMEMBERED) if (sent[name]) remembered[name] = sent[name]
    report($, sent)
  } catch {
    // Not an event in the shape Luna reads.
  }
}

// For the few calls whose outcome the user or Claude should hear about.
async function deliver($, event) {
  return socketPath ? answers($, post($, '/v1/event', { cwd, session_id: sessionId, ...event })) : false
}

// A ticket tool's request, answered within the time a Luna that is there takes.
// Luna gone or wedged: the tool says so and the session carries on.
async function askTicket($, action, body) {
  if (!socketPath || !ticket) return { error: 'Luna is not running, so the ticket was not updated. Carry on and say it in your reply.' }
  const path = '/v1/tasks/' + encodeURIComponent(ticket.id) + (action === 'read' ? '' : '/' + action)
  try {
    const response = await within($, DELIVER_TIMEOUT_MS, $.http.fetch('http://luna' + path, {
      method: action === 'read' ? 'GET' : 'POST',
      socketPath,
      headers: { 'content-type': 'application/json', 'x-luna-token': ticket.token },
      body: action === 'read' ? undefined : JSON.stringify(body),
    }))
    if (!response) return { error: 'Luna did not answer, so the ticket was not updated. Carry on.' }
    const parsed = JSON.parse(response.text || '{}')
    return response.ok ? { value: parsed } : { error: parsed.error ?? 'Luna refused it.' }
  } catch {
    return { error: 'Luna is not running, so the ticket was not updated. Carry on and say it in your reply.' }
  }
}

// A tool input as one comparable string: the same call has the same text.
// A question answered in the terminal runs with its answers added to its
// input, so a question is its questions alone.
function same(tool, input) {
  try {
    return JSON.stringify((tool === 'AskUserQuestion' ? input?.questions : input) ?? null)
  } catch {
    return ''
  }
}

// A call that ran, failed or was refused was answered already: if the notch
// still holds it, the terminal answered it. Only the same thread's (a
// subagent's identical call is another call).
const SETTLES = new Set(['PostToolUse', 'PostToolUseFailure', 'PermissionDenied'])

function settledElsewhere($, e) {
  const input = same(e.tool_name, e.tool_input)
  for (const [id, request] of held) {
    if (request.tool === e.tool_name && request.input === input && request.agent === (e.agent_id ?? null)) letGo($, id)
  }
}

// The terminal answered a request the notch holds: Luna drops its card, and
// the hook gives the request back to Claude Code, which has moved on.
function letGo($, id) {
  const request = held.get(id)
  if (!request) return
  held.delete(id)
  request.settle()
  if (socketPath) post($, '/v1/permission/cancel', { luna_request: id }).catch(() => {})
}

// Resolves with `promise`, or with null once `ms` pass.
function within($, ms, promise) {
  return new Promise((resolve, reject) => {
    const timer = $.clock.after(ms, () => resolve(null))
    promise.then(
      (value) => { timer.cancel(); resolve(value) },
      (error) => { timer.cancel(); reject(error) },
    )
  })
}

// Whether Luna answered, within the time a Luna that is there takes.
async function answers($, request) {
  try {
    return (await within($, DELIVER_TIMEOUT_MS, request))?.ok ?? false
  } catch {
    return false
  }
}

// The first socket whose Luna answers a hello. The hello also puts the session
// back in the notch of a Luna that restarted, with what it had forgotten of
// it, and without the sound SessionStart gets: the session is not new.
async function findLuna($) {
  const hello = { cwd, hook_event_name: 'LunaHello', session_id: sessionId, ...remembered }
  for (const socket of await socketFiles($)) {
    const answer = post($, '/v1/event', hello, socket)
    if (!await answers($, answer)) continue
    // A Luna that restarted forgot what it gave this session: it says it again.
    await takeTools($, await answer)
    return socket
  }
  return null
}

async function run($, command) {
  try {
    switch (command.kind) {
      // The user typed it in the notch, so it is their prompt. Not awaited:
      // it resolves only once the session is idle and the turn starts.
      case 'submit': void $.prompt.submit({ text: command.text, asUser: true }).catch(() => {}); break
      case 'fill': await $.prompt.fill({ text: command.text }); break
      case 'abort': if (turnId) await $.turn.abort({ turnId }); break
      // Not awaited: a compaction can outlast the heartbeat the poll keeps.
      case 'compact': void $.session.compact({}).catch(() => {}); break
    }
  } catch {
    // A command that no longer applies, such as abort after the turn ended.
  }
}

function poll($) {
  const again = (ms) => $.clock.after(ms, () => poll($))
  if (!sessionId) return
  if (!socketPath || lost) {
    // No Luna when the session started, or a poll failed since.
    findLuna($).then((found) => {
      socketPath = found
      lost = false
      again(found ? POLL_GAP_MS : RETRY_MS)
    }, () => again(RETRY_MS))
    return
  }
  $.http.fetch('http://luna/v1/sessions/' + encodeURIComponent(sessionId) + '/commands', { socketPath })
    .then(async (response) => {
      // A Luna that refuses the poll is asked again like one that is not there.
      if (!response.ok) return again(RETRY_MS)
      for (const command of JSON.parse(response.text || '[]')) await run($, command)
      again(POLL_GAP_MS)
    })
    .catch(() => {
      // Events keep going to this socket, in case Luna is there after all.
      // The next retry finds out, and looks for the other build too.
      lost = true
      again(RETRY_MS)
    })
}

export function register(on) {
  on('session.start', async ($, e, next) => {
    socketPath = (await socketFiles($))[0] ?? null
    sessionId = await $.session.id()
    cwd = await $.session.cwd()
    sender = {
      term_program: (await $.env.get('TERM_PROGRAM')) ?? '',
      bundle_id: (await $.env.get('__CFBundleIdentifier')) ?? '',
      mod_version: await modVersion($),
    }
    await greet($, { hook_event_name: 'SessionStart', session_id: sessionId })
    if (!polling) {
      polling = true
      $.clock.after(POLL_GAP_MS, () => poll($))
    }

    const task = await $.env.get('LUNA_TASK')
    const token = await $.env.get('LUNA_TASK_TOKEN')
    ticket = task && token ? { id: task, token } : null
    if (ticket) {
      for (const [name, tool] of Object.entries(TICKET_TOOLS)) {
        try { await $.tool.register({ name, ...tool }) } catch {}
      }
    }

    // Each on its own: a name another plugin took must not cost the other.
    try {
      await $.tool.register({
        name: 'notify',
        description: 'Show a short message to the user in Luna, the companion that lives in the notch of their Mac. '
          + 'Use it when a long task finishes or when you need the user and they may not be watching the terminal. '
          + 'One or two plain sentences; it is not a substitute for your reply.',
        inputSchema: {
          type: 'object',
          properties: { message: { type: 'string', description: 'What the user should read in the notch.' } },
          required: ['message'],
        },
      })
    } catch {}
    try {
      await $.command.register({
        name: 'luna',
        description: 'Luna in the notch: start or stop a focus session, or open this session there',
        argumentHint: 'focus | stop | show',
        immediate: true,
      })
    } catch {}
    return next(e)
  })

  on('turn.start', async ($, e, next) => {
    turnId = e.turnId
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    if (!e.agentId) {
      turnId = null
      report($, {
        hook_event_name: 'LunaTurn', session_id: sessionId,
        durationMs: e.durationMs, usage: { model: e.usage?.model },
      })
    }
    return next(e)
  })

  // Context fill, rate limits and cost, as the status line has them — pushed
  // after each turn, so Luna never has to estimate them from transcripts.
  on('session.measure', async ($, e, next) => {
    report($, {
      hook_event_name: 'LunaMeasure', session_id: sessionId,
      context: e.context, rateLimits: e.rateLimits, cost: e.cost,
    })
    return next(e)
  })

  on('tool.call', { tool: 'mcp__luna__notify' }, async ($, e) => {
    const shown = await deliver($, { hook_event_name: 'LunaNotify', message: String(e.message ?? '') })
    return {
      result: shown
        ? 'Shown in the notch.'
        : 'Luna is not running, so the message was not shown. Tell the user in your reply instead.',
    }
  })

  on('tool.call', { tool: 'mcp__luna__task_read' }, async ($) => {
    const out = await askTicket($, 'read')
    return { result: out.error ?? JSON.stringify(out.value) }
  })

  on('tool.call', { tool: 'mcp__luna__task_comment' }, async ($, e) => {
    const out = await askTicket($, 'comment', { body: String(e.body ?? '') })
    return { result: out.error ?? 'Posted on the ticket.' }
  })

  on('tool.call', { tool: 'mcp__luna__task_status' }, async ($, e) => {
    const body = { state: String(e.state ?? '') }
    if (e.reason) body.reason = String(e.reason)
    if (e.phase) body.phase = String(e.phase)
    const out = await askTicket($, 'status', body)
    return { result: out.error ?? 'The ticket shows it.' }
  })

  on('tool.call', { tool: 'mcp__luna__task_check' }, async ($, e) => {
    const out = await askTicket($, 'check', { index: Number(e.index), done: e.done !== false })
    return { result: out.error ?? 'Ticked.' }
  })

  for (const name of SESSION_TOOLS) {
    on('tool.call', { tool: 'mcp__luna__' + name }, async ($, e) => ({ result: await askTool($, name, e) }))
  }

  on('command.run', { command: 'luna' }, async ($, e) => {
    const action = (e.args ?? '').trim().split(/\s+/)[0]
    if (!ACTIONS[action]) return { text: USAGE }
    const done = await deliver($, { hook_event_name: 'LunaAction', action })
    return { text: done ? ACTIONS[action] : 'Luna is not running.' }
  })

  on('classic.PreToolUse', async ($, e, next) => {
    forward($, e, toolCallFields)
    return next(e)
  })

  // Held until the user clicks in the notch. A decision is final, and nothing
  // beneath this hook runs — luna-hook included. Anything else falls through
  // to the terminal, exactly as if the mod were not installed.
  on('classic.PermissionRequest', async ($, e, next) => {
    if (!socketPath) return next(e)
    const id = (sessionId ?? 'session') + ':' + (++requests)
    let settle = () => {}
    const settled = new Promise((resolve) => { settle = () => resolve(null) })
    held.set(id, { tool: e.tool_name, input: same(e.tool_name, e.tool_input), agent: e.agent_id ?? null, settle })
    // Answered in the terminal with a No, or the turn interrupted.
    const aborted = () => letGo($, id)
    next.signal?.addEventListener?.('abort', aborted)
    let reply = {}
    try {
      const response = await Promise.race([
        within($, PERMISSION_TIMEOUT_MS, post($, '/v1/permission', { ...e, luna_request: id })),
        settled,
      ])
      if (response?.ok && held.has(id)) reply = JSON.parse(response.text || '{}')
    } catch {
      // Luna is not running.
    } finally {
      held.delete(id)
      next.signal?.removeEventListener?.('abort', aborted)
    }
    return reply.decision ? { decision: reply.decision } : next(e)
  }).catch(($, e, next) => next(e))

  // /clear and /resume start a new session without a new session.start.
  on('classic.SessionStart', async ($, e, next) => {
    if (e.session_id && e.session_id !== sessionId) remembered = {}
    const fresh = e.session_id && e.session_id !== sessionId
    if (e.session_id) sessionId = e.session_id
    if (e.cwd) cwd = e.cwd
    if (fresh && toolArgs.size > 0) {
      // Another session: its own capability, and the old one speaks for nobody.
      capability = null
      await greet($, hookFields(e))
    } else {
      forward($, e)
    }
    return next(e)
  })

  on('classic.*', async ($, e, next) => {
    if (SETTLES.has(e.hook_event_name)) settledElsewhere($, e)
    if (FORWARDED.has(e.hook_event_name)) forward($, e, e.hook_event_name === 'Stop' ? stopFields : hookFields)
    return next(e)
  })
}
