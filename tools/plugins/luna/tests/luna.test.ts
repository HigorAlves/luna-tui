import { expect, mock, test } from 'claude-code/testing'

const HOME = '/Users/tester'
const SOCKET = HOME + '/Library/Application Support/Luna/luna.sock'

type Call = { url: string; method: string; socketPath?: string; headers?: any; body: any }

/// Answers the calls the mod makes at session start, and records every
/// request it sends to Luna. `luna` decides what Luna answers.
function stubLuna($: any, on: any, luna: (call: Call) => any = () => ({ text: '{}' }),
                  { sockets = [SOCKET], env = {} }: { sockets?: string[], env?: Record<string, string> } = {}) {
  const calls: Call[] = []
  const registered: { tools: any[], commands: any[] } = { tools: [], commands: [] }
  const clock = mock.clock(on)
  mock.env(on, { HOME, TERM_PROGRAM: 'ghostty', __CFBundleIdentifier: 'com.mitchellh.ghostty', ...env })
  on('session.start', () => ({ cwd: '/work/demo' }))
  on('session.id', () => ({ value: 'sess-1' }))
  on('session.cwd', () => ({ value: '/work/demo' }))
  on('fs.exists', ($: any, e: any) => ({ value: sockets.includes(e.path) }))
  on('tool.register', ($: any, e: any) => { registered.tools.push(e); return { value: { tool: 'mcp__luna__' + e.name } } })
  on('command.register', ($: any, e: any) => { registered.commands.push(e); return { value: { command: e.name } } })
  on('http.fetch', ($: any, e: any) => {
    const call = {
      url: e.url,
      method: e.init?.method ?? 'GET',
      socketPath: e.init?.socketPath,
      headers: e.init?.headers,
      body: e.init?.body ? JSON.parse(e.init.body) : undefined,
    }
    calls.push(call)
    const answer = luna(call)
    if (answer.deny) return { deny: answer.deny }
    // Luna holding the request: the answer comes when the test says, if ever.
    if (answer.held) return answer.held
    const status = answer.status ?? 200
    return { value: { status, ok: status < 300, headers: {}, text: answer.text } }
  })
  return { calls, clock, registered }
}

async function start($: any) {
  await $.session.start({ surface: 'terminal', isInteractive: true, cwd: '/work/demo' })
}

const events = (calls: Call[]) => calls.filter(c => c.url === 'http://luna/v1/event').map(c => c.body)
const sent = (calls: Call[], name: string) => events(calls).filter(b => b.hook_event_name === name)

/// What `stubLuna`'s environment adds to every request.
const TERMINAL = { term_program: 'ghostty', bundle_id: 'com.mitchellh.ghostty' }
/// The fields Luna reads of every hook event.
const BASE = { session_id: 'sess-1', cwd: '/work/demo', transcript_path: '/t/sess-1.jsonl', permission_mode: 'plan' }
const MEGABYTE = 'x'.repeat(1 << 20)

test('a hook event reaches Luna over its socket with the terminal it runs in', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('classic.Stop', () => ({}))
  await start($)
  await $.classic.Stop({ hook_event_name: 'Stop', session_id: 'sess-1', cwd: '/work/demo' })

  const stop = events(calls).find(b => b.hook_event_name === 'Stop')
  expect(stop).toMatchObject({ session_id: 'sess-1', term_program: 'ghostty', bundle_id: 'com.mitchellh.ghostty' })
  expect(calls.every(c => c.socketPath === SOCKET)).toBe(true)
})

/// Luna.app carries a mod of its own; a session may still run an older one.
/// It can only tell if the mod says which it is.
test('every post says which mod sent it', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('fs.read', ($: any, e: any) => e.path.endsWith('/.claude-plugin/plugin.json')
    ? { value: JSON.stringify({ name: 'luna', version: '9.9.9' }) }
    : { deny: 'ENOENT' })
  on('classic.Stop', () => ({}))
  await start($)
  await $.classic.Stop({ hook_event_name: 'Stop', session_id: 'sess-1', cwd: '/work/demo' })

  const posts = calls.filter(c => c.method === 'POST')
  expect(posts.length).toBeGreaterThan(1)
  expect(posts.map(c => c.body.mod_version)).toEqual(posts.map(() => '9.9.9'))
})

test('a mod that cannot read its own manifest still reports', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('fs.read', () => ({ deny: 'EACCES' }))
  on('classic.Stop', () => ({}))
  await start($)
  await $.classic.Stop({ hook_event_name: 'Stop', session_id: 'sess-1', cwd: '/work/demo' })

  const stop = events(calls).find(b => b.hook_event_name === 'Stop')
  expect(stop).toMatchObject({ session_id: 'sess-1' })
  expect('mod_version' in stop).toBe(false)
})

test('the session announces itself, since classic.SessionStart fires before mods load', async ($, on) => {
  const { calls } = stubLuna($, on)
  await start($)
  expect(events(calls)[0]).toMatchObject({ hook_event_name: 'SessionStart', session_id: 'sess-1', cwd: '/work/demo' })
})

test('a tool call is reported in the PreToolUse shape Luna reads', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('tool.call', () => ({ result: 'ok' }))
  await start($)
  await $.tool.call({ tool: 'Bash', tool_use_id: 't1', command: 'npm test', description: 'Run tests' })

  expect(events(calls).find(b => b.hook_event_name === 'PreToolUse')).toEqual({
    hook_event_name: 'PreToolUse', session_id: 'sess-1', cwd: '/work/demo',
    tool_name: 'Bash', tool_input: { command: 'npm test' },
    ...TERMINAL,
  })
})

// What Luna reads of each event is HookServer.processEvent's business; these
// pin the mod's half. A field dropped here silently blanks part of the notch,
// and one sent for nothing is paid for on every tool call of every session.

test('a tool result reaches Luna without the tool input or its response', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('classic.PostToolUse', ($: any, e: any) => ({ response: e.tool_response.content.length }))
  on('classic.PostToolUseFailure', () => ({}))
  await start($)
  const out = await $.classic.PostToolUse({
    hook_event_name: 'PostToolUse', ...BASE, tool_name: 'Write', tool_use_id: 't1',
    tool_input: { file_path: '/work/demo/big.txt', content: MEGABYTE },
    tool_response: { type: 'create', filePath: '/work/demo/big.txt', content: MEGABYTE },
  })
  await $.classic.PostToolUseFailure({
    hook_event_name: 'PostToolUseFailure', ...BASE, tool_name: 'Bash', tool_use_id: 't2',
    tool_input: { command: 'npm test' }, error: MEGABYTE, is_interrupt: false,
  })

  expect(sent(calls, 'PostToolUse')).toEqual([{ hook_event_name: 'PostToolUse', ...BASE, ...TERMINAL }])
  expect(sent(calls, 'PostToolUseFailure')).toEqual([{ hook_event_name: 'PostToolUseFailure', ...BASE, ...TERMINAL }])
  // Only Luna's copy is cut: what runs beneath the mod still gets it all.
  expect(out).toEqual({ response: 1 << 20 })
})

test('every field Luna reads of an event survives the cut', async ($, on) => {
  const { calls } = stubLuna($, on)
  for (const name of ['SessionStart', 'UserPromptSubmit', 'Notification', 'Stop', 'PreCompact']) on('classic.' + name, () => ({}))
  await start($)
  await $.classic.SessionStart({ hook_event_name: 'SessionStart', ...BASE, source: 'resume', model: 'claude-opus-5-5' })
  await $.classic.UserPromptSubmit({ hook_event_name: 'UserPromptSubmit', ...BASE, prompt: 'fix the flaky test' })
  await $.classic.Notification({ hook_event_name: 'Notification', ...BASE, message: 'Which branch?', notification_type: 'idle_prompt' })
  await $.classic.Stop({ hook_event_name: 'Stop', ...BASE, last_assistant_message: 'All 42 tests pass.', stop_hook_active: false })
  await $.classic.PreCompact({ hook_event_name: 'PreCompact', ...BASE, trigger: 'manual', custom_instructions: 'keep the plan' })

  expect(sent(calls, 'SessionStart')[1]).toEqual({ hook_event_name: 'SessionStart', ...BASE, ...TERMINAL })
  expect(sent(calls, 'UserPromptSubmit')).toEqual([
    { hook_event_name: 'UserPromptSubmit', ...BASE, prompt: 'fix the flaky test', ...TERMINAL }])
  expect(sent(calls, 'Notification')).toEqual([
    { hook_event_name: 'Notification', ...BASE, message: 'Which branch?', ...TERMINAL }])
  expect(sent(calls, 'Stop')).toEqual([
    { hook_event_name: 'Stop', ...BASE, last_assistant_message: 'All 42 tests pass.', ...TERMINAL }])
  expect(sent(calls, 'PreCompact')).toEqual([
    { hook_event_name: 'PreCompact', ...BASE, trigger: 'manual', ...TERMINAL }])
})

test('a tool call sends only what its step in the notch is written from', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('tool.call', () => ({ result: 'ok' }))
  await start($)
  await $.tool.call({ tool: 'Write', tool_use_id: 't1', file_path: '/work/demo/App.swift', content: MEGABYTE })
  await $.tool.call({ tool: 'Grep', tool_use_id: 't2', pattern: 'TODO', path: '/work/demo/Luna', output_mode: 'content' })
  await $.tool.call({ tool: 'WebSearch', tool_use_id: 't3', query: 'swift observation', allowed_domains: ['swift.org'] })
  await $.tool.call({ tool: 'Task', tool_use_id: 't4', description: 'Explore', prompt: MEGABYTE })

  expect(sent(calls, 'PreToolUse').map(b => [b.tool_name, b.tool_input])).toEqual([
    ['Write', { file_path: '/work/demo/App.swift' }],
    ['Grep', { path: '/work/demo/Luna' }],
    ['WebSearch', { query: 'swift observation' }],
    ['Task', {}],
  ])
})

test('a question Claude asks keeps what the notch shows of it', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('tool.call', () => ({ result: 'ok' }))
  await start($)
  await $.tool.call({ tool: 'AskUserQuestion', tool_use_id: 't1', questions: [{
    question: 'Which database?', header: 'Database', multiSelect: true,
    options: [{ label: 'Postgres', description: 'Relational', preview: MEGABYTE }, { label: 'SQLite', description: 'Embedded' }],
  }] })

  expect(sent(calls, 'PreToolUse')[0].tool_input).toEqual({ questions: [{
    question: 'Which database?', header: 'Database', multiSelect: true,
    options: [{ label: 'Postgres' }, { label: 'SQLite' }],
  }] })
})

/// Luna shows 60 characters of a prompt, the first line of a reply, 40 of a
/// command and a path's last component.
test('long text is cut well past what Luna shows of it', async ($, on) => {
  const { calls } = stubLuna($, on)
  for (const name of ['UserPromptSubmit', 'Notification', 'Stop']) on('classic.' + name, () => ({}))
  on('tool.call', () => ({ result: 'ok' }))
  await start($)
  await $.classic.UserPromptSubmit({ hook_event_name: 'UserPromptSubmit', ...BASE, prompt: 'refactor the calendar card\n' + MEGABYTE })
  await $.classic.Stop({ hook_event_name: 'Stop', ...BASE, last_assistant_message: '## Done\n' + MEGABYTE })
  await $.classic.Notification({ hook_event_name: 'Notification', ...BASE, message: 'x'.repeat(5000) + '?' })
  await $.tool.call({ tool: 'Bash', tool_use_id: 't1', command: 'echo ' + MEGABYTE })
  await $.tool.call({ tool: 'Read', tool_use_id: 't2', file_path: '/' + 'd'.repeat(5000) + '/App.swift' })

  const prompt = sent(calls, 'UserPromptSubmit')[0].prompt
  expect(prompt.length).toBe(2000)
  expect(prompt.startsWith('refactor the calendar card\n')).toBe(true)
  const reply = sent(calls, 'Stop')[0].last_assistant_message
  expect(reply.length).toBe(2000)
  expect(reply.startsWith('## Done\n')).toBe(true)
  // Luna looks at how a notification ends, so it is not cut.
  expect(sent(calls, 'Notification')[0].message.length).toBe(5001)
  const [bash, read] = sent(calls, 'PreToolUse').map(b => b.tool_input)
  expect(bash.command.length).toBe(2000)
  expect(bash.command.startsWith('echo x')).toBe(true)
  expect(read.file_path.length).toBe(2000)
  expect(read.file_path.endsWith('/App.swift')).toBe(true)
})

/// Half a surrogate pair is JSON that Luna's parser refuses: the whole event
/// would be lost for a cut landing inside an emoji.
test('a cut never goes through a character', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('classic.UserPromptSubmit', () => ({}))
  on('tool.call', () => ({ result: 'ok' }))
  await start($)
  await $.classic.UserPromptSubmit({ hook_event_name: 'UserPromptSubmit', ...BASE, prompt: 'a'.repeat(1999) + '😀 and more' })
  await $.tool.call({ tool: 'Read', tool_use_id: 't1', file_path: '/tmp/😀' + 'a'.repeat(1999) })

  expect(sent(calls, 'UserPromptSubmit')[0].prompt).toBe('a'.repeat(1999))
  expect(sent(calls, 'PreToolUse')[0].tool_input.file_path).toBe('a'.repeat(1999))
})

/// Luna reads each of these as a string; anything else it would ignore.
test('a field in a shape Luna would not read is left out, and nothing breaks', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('classic.UserPromptSubmit', ($: any, e: any) => ({ prompt: e.prompt }))
  on('tool.call', () => ({ result: 'ok' }))
  await start($)
  const out = await $.classic.UserPromptSubmit({ hook_event_name: 'UserPromptSubmit', ...BASE, prompt: ['not', 'text'] })
  await $.tool.call({ tool: 'AskUserQuestion', tool_use_id: 't1', questions: 'not a list' })
  await $.tool.call({ tool: 'mcp__files__stat', tool_use_id: 't2', path: { not: 'a string' }, command: 7 })

  expect(out).toEqual({ prompt: ['not', 'text'] })
  expect(sent(calls, 'UserPromptSubmit')).toEqual([{ hook_event_name: 'UserPromptSubmit', ...BASE, ...TERMINAL }])
  expect(sent(calls, 'PreToolUse').map(b => b.tool_input)).toEqual([{}, {}])
})

/// The approval and the question moments show its content, and the answer to
/// a question goes back as its whole input with the answers filled in.
test('a permission request reaches Luna whole', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('classic.PermissionRequest', () => ({}))
  await start($)
  const request = {
    hook_event_name: 'PermissionRequest', ...BASE, tool_name: 'Write',
    tool_input: { file_path: '/work/demo/App.swift', content: 'x'.repeat(5000), description: 'Write the app' },
    permission_suggestions: [{ type: 'addRules', rules: [{ toolName: 'Write' }], behavior: 'allow', destination: 'localSettings' }],
  }
  await $.classic.PermissionRequest(request)

  const body = calls.find(c => c.url === 'http://luna/v1/permission')!.body
  const { luna_request, ...rest } = body
  expect(rest).toEqual({ ...request, ...TERMINAL })
  expect(typeof luna_request).toBe('string')
})

/// The terminal shows the same request while the notch does, and its Yes
/// does not end this hook: the call running is how the mod learns. It tells
/// Luna to let the card go, and gives the request back to Claude Code.
test('a request answered in the terminal lets go of the notch', async ($, on) => {
  let hold = (_: any) => {}
  const { calls } = stubLuna($, on, c => c.url.endsWith('/v1/permission')
    ? { held: new Promise(resolve => { hold = resolve }) }
    : { text: '{}' })
  on('classic.PermissionRequest', () => ({ decision: { behavior: 'deny', message: 'reached the terminal' } }))
  on('classic.PostToolUse', () => ({}))
  await start($)
  const input = { command: 'npm test' }
  const pending = $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', ...BASE, tool_name: 'Bash', tool_input: input })
  // Another call of the same thread runs first: the request still waits.
  await $.classic.PostToolUse({ hook_event_name: 'PostToolUse', ...BASE, tool_name: 'Bash', tool_input: { command: 'ls' }, tool_use_id: 'a' })
  expect(calls.some(c => c.url.endsWith('/v1/permission/cancel'))).toBe(false)
  // A subagent's identical call is not this one.
  await $.classic.PostToolUse({ hook_event_name: 'PostToolUse', ...BASE, agent_id: 'sub-1', tool_name: 'Bash', tool_input: input, tool_use_id: 'b' })
  expect(calls.some(c => c.url.endsWith('/v1/permission/cancel'))).toBe(false)

  await $.classic.PostToolUse({ hook_event_name: 'PostToolUse', ...BASE, tool_name: 'Bash', tool_input: input, tool_use_id: 'c' })
  expect(await pending).toEqual({ decision: { behavior: 'deny', message: 'reached the terminal' } })
  const asked = calls.find(c => c.url === 'http://luna/v1/permission')!.body.luna_request
  expect(calls.find(c => c.url === 'http://luna/v1/permission/cancel')!.body).toMatchObject({ luna_request: asked })
  hold({ value: { status: 200, ok: true, headers: {}, text: JSON.stringify({ decision: { behavior: 'allow' } }) } })
})

/// A No, or a feedback, in the terminal: the call fails or is refused instead.
test('a request refused in the terminal lets go of the notch too', async ($, on) => {
  const { calls } = stubLuna($, on, c => c.url.endsWith('/v1/permission') ? { held: new Promise(() => {}) } : { text: '{}' })
  on('classic.PermissionRequest', () => ({}))
  on('classic.PostToolUseFailure', () => ({}))
  await start($)
  const pending = $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', ...BASE, tool_name: 'Edit', tool_input: { file_path: '/a' } })
  await $.classic.PostToolUseFailure({ hook_event_name: 'PostToolUseFailure', ...BASE, tool_name: 'Edit', tool_input: { file_path: '/a' }, tool_use_id: 'x', error: 'denied' })
  expect(await pending).toEqual({})
  expect(calls.some(c => c.url === 'http://luna/v1/permission/cancel')).toBe(true)
})

/// A question answered in the terminal runs with its answers added to its
/// input: the same questions are the same call.
const QUESTIONS = [{ question: 'Which layout?', header: 'Layout', options: [{ label: 'A' }, { label: 'B' }], multiSelect: false }]

test('a question answered in the terminal lets go of the notch', async ($, on) => {
  const { calls } = stubLuna($, on, c => c.url.endsWith('/v1/permission') ? { held: new Promise(() => {}) } : { text: '{}' })
  on('classic.PermissionRequest', () => ({ reached: 'the terminal' }))
  on('classic.PostToolUse', () => ({}))
  await start($)
  const pending = $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', ...BASE, tool_name: 'AskUserQuestion', tool_input: { questions: QUESTIONS } })
  await $.classic.PostToolUse({ hook_event_name: 'PostToolUse', ...BASE, tool_name: 'AskUserQuestion', tool_use_id: 'q',
                                tool_input: { questions: QUESTIONS, answers: { 'Which layout?': 'A' }, annotations: {} } })
  expect(await pending).toEqual({ reached: 'the terminal' })
  const asked = calls.find(c => c.url === 'http://luna/v1/permission')!.body.luna_request
  expect(calls.find(c => c.url === 'http://luna/v1/permission/cancel')!.body).toMatchObject({ luna_request: asked })
})

test('another question answered in the terminal leaves the notch its own', async ($, on) => {
  const { calls } = stubLuna($, on, c => c.url.endsWith('/v1/permission') ? { held: new Promise(() => {}) } : { text: '{}' })
  on('classic.PermissionRequest', () => ({}))
  on('classic.PostToolUse', () => ({}))
  await start($)
  $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', ...BASE, tool_name: 'AskUserQuestion', tool_input: { questions: QUESTIONS } })
  const other = [{ ...QUESTIONS[0], question: 'Which colour?' }]
  await $.classic.PostToolUse({ hook_event_name: 'PostToolUse', ...BASE, tool_name: 'AskUserQuestion', tool_use_id: 'q',
                                tool_input: { questions: other, answers: { 'Which colour?': 'A' }, annotations: {} } })
  expect(calls.some(c => c.url.endsWith('/v1/permission/cancel'))).toBe(false)
})

/// Stop while background work runs is a pause: the work wakes the session again.
test('a stop says how much background work is still running', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('classic.Stop', () => ({}))
  await start($)
  await $.classic.Stop({ hook_event_name: 'Stop', ...BASE, stop_hook_active: false,
                         background_tasks: [{ id: 'a' }, { id: 'b' }], session_crons: [] })
  await $.classic.Stop({ hook_event_name: 'Stop', ...BASE, stop_hook_active: false, background_tasks: [] })
  expect(sent(calls, 'Stop').map(b => b.background_tasks)).toEqual([2, undefined])
})

test('a tool event passes through untouched when Luna is gone', async ($, on) => {
  stubLuna($, on, () => ({ deny: 'connect ENOENT' }))
  on('classic.PostToolUse', () => ({ reached: 'the terminal' }))
  on('tool.call', () => ({ result: 'ok' }))
  await start($)
  const out = await $.classic.PostToolUse({ hook_event_name: 'PostToolUse', ...BASE, tool_name: 'Bash', tool_response: { stdout: MEGABYTE } })
  expect(out).toEqual({ reached: 'the terminal' })
  expect((await $.tool.call({ tool: 'Bash', tool_use_id: 't1', command: 'ls' })).result).toBe('ok')
})

test('streaming noise is not forwarded', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('classic.MessageDisplay', () => ({}))
  await start($)
  await $.classic.MessageDisplay({ hook_event_name: 'MessageDisplay', session_id: 'sess-1', delta: 'hi' })
  expect(events(calls).some(b => b.hook_event_name === 'MessageDisplay')).toBe(false)
})

test('a click in the notch answers the permission request', async ($, on) => {
  stubLuna($, on, c => c.url.endsWith('/v1/permission')
    ? { text: JSON.stringify({ decision: { behavior: 'allow' } }) }
    : { text: '{}' })
  on('classic.PermissionRequest', () => ({ decision: { behavior: 'deny', message: 'reached the terminal' } }))
  await start($)
  const out = await $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', session_id: 'sess-1', tool_name: 'Bash' })
  expect(out).toEqual({ decision: { behavior: 'allow' } })
})

test('an always-allow or an answer goes back to Claude Code whole', async ($, on) => {
  const decision = {
    behavior: 'allow',
    updatedPermissions: [{ type: 'addRules', rules: [{ toolName: 'Bash', ruleContent: 'npm run migrate:*' }], behavior: 'allow', destination: 'localSettings' }],
    updatedInput: { questions: [{ question: 'Which layout?' }], answers: { 'Which layout?': 'Now and next' } },
  }
  stubLuna($, on, c => ({ text: c.url.endsWith('/v1/permission') ? JSON.stringify({ decision }) : '{}' }))
  on('classic.PermissionRequest', () => ({ decision: { behavior: 'deny', message: 'reached the terminal' } }))
  await start($)
  const out = await $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', session_id: 'sess-1', tool_name: 'Bash' })
  expect(out).toEqual({ decision })
})

test('an error from Luna leaves the request to the terminal', async ($, on) => {
  stubLuna($, on, c => c.url.endsWith('/v1/permission')
    ? { status: 500, text: JSON.stringify({ decision: { behavior: 'allow' } }) }
    : { text: '{}' })
  on('classic.PermissionRequest', () => ({ decision: { behavior: 'deny', message: 'reached the terminal' } }))
  await start($)
  const out = await $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', session_id: 'sess-1', tool_name: 'Bash' })
  expect(out).toEqual({ decision: { behavior: 'deny', message: 'reached the terminal' } })
})

test('no decision from Luna leaves the request to the terminal', async ($, on) => {
  stubLuna($, on)
  on('classic.PermissionRequest', () => ({ decision: { behavior: 'deny', message: 'reached the terminal' } }))
  await start($)
  const out = await $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', session_id: 'sess-1', tool_name: 'Bash' })
  expect(out).toEqual({ decision: { behavior: 'deny', message: 'reached the terminal' } })
})

test('Luna not running never blocks Claude Code', async ($, on) => {
  stubLuna($, on, () => ({ deny: 'connect ENOENT' }))
  on('classic.PermissionRequest', () => ({ decision: { behavior: 'deny', message: 'reached the terminal' } }))
  on('classic.Stop', () => ({ stopped: true }))
  await start($)
  const out = await $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', session_id: 'sess-1', tool_name: 'Bash' })
  expect(out).toEqual({ decision: { behavior: 'deny', message: 'reached the terminal' } })
  expect(await $.classic.Stop({ hook_event_name: 'Stop', session_id: 'sess-1' })).toEqual({ stopped: true })
})

test('a prompt sent from the notch is submitted as the user', async ($, on) => {
  const { clock } = stubLuna($, on, lunaAsking({ kind: 'submit', text: 'run the tests' }))
  const submitted: any[] = []
  on('prompt.submit', ($: any, e: any) => { submitted.push(e); return { text: e.text } })
  await start($)
  await clock.advance(1000)
  expect(submitted.length).toBe(1)
  expect(submitted[0]).toMatchObject({ text: 'run the tests' })
  expect(submitted[0].origin).toMatchObject({ kind: 'plugin', asUser: true })
})

/// One command from the notch, served on the first poll.
function lunaAsking(command: object) {
  let served = false
  return (c: Call) => {
    if (!c.url.endsWith('/commands') || served) return { text: c.method === 'GET' ? '[]' : '{}' }
    served = true
    return { text: JSON.stringify([{ id: '1', ...command }]) }
  }
}

test('Stop in the notch stops the turn that is running', async ($, on) => {
  const { clock } = stubLuna($, on, lunaAsking({ kind: 'abort' }))
  const stopped: any[] = []
  on('turn.start', ($: any, e: any) => ({ turnId: e.turnId }))
  on('turn.abort', ($: any, e: any) => { stopped.push(e.turnId); return { value: undefined } })
  await start($)
  await $.turn.start({ text: 'run the tests', turnId: 't7' })
  await clock.advance(1000)
  expect(stopped).toEqual(['t7'])
})

test('Stop after the turn ended stops nothing', async ($, on) => {
  const { clock } = stubLuna($, on, lunaAsking({ kind: 'abort' }))
  const stopped: any[] = []
  on('turn.start', ($: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', () => ({ text: '' }))
  on('turn.abort', ($: any, e: any) => { stopped.push(e.turnId); return { value: undefined } })
  await start($)
  await $.turn.start({ text: 'run the tests', turnId: 't7' })
  await $.turn.complete({ turnId: 't7', answer: 'done', durationMs: 10, isAborted: false })
  await clock.advance(1000)
  expect(stopped).toEqual([])
})

test('a draft from the notch goes into the prompt box', async ($, on) => {
  const { clock } = stubLuna($, on, lunaAsking({ kind: 'fill', text: 'draft' }))
  const filled: string[] = []
  on('prompt.fill', ($: any, e: any) => { filled.push(e.text); return { isFilled: true } })
  await start($)
  await clock.advance(1000)
  expect(filled).toEqual(['draft'])
})

test('the mod backs off while Luna is not running', async ($, on) => {
  const { calls, clock } = stubLuna($, on, () => ({ deny: 'connect ENOENT' }))
  await start($)
  await clock.advance(1000)
  const polls = () => calls.filter(c => c.url.endsWith('/commands')).length
  expect(polls()).toBe(1)
  await clock.advance(9000)
  expect(polls()).toBe(1)
  // Ten seconds on it asks whether Luna is back, once, and does not poll one that is not.
  await clock.advance(1500)
  expect(polls()).toBe(1)
  expect(sent(calls, 'LunaHello').length).toBe(1)
})

/// A Luna from before the poll existed answers it 404, at once.
test('the poll backs off when Luna refuses it', async ($, on) => {
  const { calls, clock } = stubLuna($, on, c => c.url.endsWith('/commands') ? { status: 404, text: '{}' } : { text: '{}' })
  await start($)
  await clock.advance(1000)
  const polls = () => calls.filter(c => c.url.endsWith('/commands')).length
  expect(polls()).toBe(1)
  await clock.advance(9000)
  expect(polls()).toBe(1)
  await clock.advance(1500)
  expect(polls()).toBe(2)
})

test('after /clear the poll follows the new session', async ($, on) => {
  const { calls, clock } = stubLuna($, on, c => ({ text: c.method === 'GET' ? '[]' : '{}' }))
  on('classic.SessionStart', () => ({}))
  await start($)
  await $.classic.SessionStart({ hook_event_name: 'SessionStart', session_id: 'sess-2', source: 'clear', cwd: '/work/demo' })
  await clock.advance(1000)
  expect(events(calls).some(b => b.hook_event_name === 'SessionStart' && b.session_id === 'sess-2')).toBe(true)
  expect(calls.some(c => c.url === 'http://luna/v1/sessions/sess-2/commands')).toBe(true)
})

const APP_STORE_SOCKET = HOME + '/Library/Containers/dev.higoralves.LunaAppStore/Data/luna.sock'

test('the App Store build is found when the direct one is not running', async ($, on) => {
  const { calls } = stubLuna($, on, undefined, { sockets: [APP_STORE_SOCKET] })
  await start($)
  expect(calls[0].socketPath).toBe(APP_STORE_SOCKET)
})

test("Claude Code's own measure of the session reaches Luna", async ($, on) => {
  const { calls } = stubLuna($, on)
  on('session.measure', ($: any, e: any) => ({ changed: e.changed }))
  await start($)
  await $.session.measure({
    context: { tokens: 52708, window: 1000000, percent: 5 },
    rateLimits: [{ kind: 'five_hour', percentUsed: 34, resetsAt: '2026-10-02T17:20:00.000Z' }],
    cost: { usd: 0.29 }, changed: ['context', 'cost'],
  })
  expect(events(calls).find(b => b.hook_event_name === 'LunaMeasure')).toMatchObject({
    session_id: 'sess-1',
    context: { tokens: 52708, window: 1000000, percent: 5 },
    rateLimits: [{ kind: 'five_hour', percentUsed: 34 }],
    cost: { usd: 0.29 },
  })
})

test('a finished turn reports its model and duration', async ($, on) => {
  const { calls } = stubLuna($, on)
  on('turn.complete', () => ({ text: '' }))
  await start($)
  await $.turn.complete({ turnId: 't1', answer: 'done', durationMs: 5279, isAborted: false,
    usage: { model: 'claude-opus-5-5', input_tokens: 4, output_tokens: 233 } })
  expect(events(calls).find(b => b.hook_event_name === 'LunaTurn')).toEqual({
    hook_event_name: 'LunaTurn', session_id: 'sess-1', cwd: '/work/demo',
    durationMs: 5279, usage: { model: 'claude-opus-5-5' }, ...TERMINAL,
  })
})

test('Claude gets a notify tool that reaches the notch', async ($, on) => {
  const { calls, registered } = stubLuna($, on)
  await start($)
  expect(registered.tools.map(t => t.name)).toEqual(['notify'])

  const out = await $.tool.call({ tool: 'mcp__luna__notify', tool_use_id: 't9', message: 'Tests are green.' })
  expect(events(calls).find(b => b.hook_event_name === 'LunaNotify')).toMatchObject({
    session_id: 'sess-1', message: 'Tests are green.',
  })
  expect(out.result).toMatch(/notch/)
})

test('notify says so when Luna is not there to show it', async ($, on) => {
  stubLuna($, on, () => ({ deny: 'connect ENOENT' }))
  await start($)
  const out = await $.tool.call({ tool: 'mcp__luna__notify', tool_use_id: 't9', message: 'Hello' })
  expect(out.result).toMatch(/not running/)
})

test('/luna focus starts a focus session in Luna, even mid-turn', async ($, on) => {
  const { calls, registered } = stubLuna($, on)
  await start($)
  expect(registered.commands[0]).toMatchObject({ name: 'luna', immediate: true })

  const out = await $.command.run({ command: 'luna', args: 'focus' })
  expect(events(calls).find(b => b.hook_event_name === 'LunaAction')).toMatchObject({ session_id: 'sess-1', action: 'focus' })
  expect(out.text).toMatch(/[Ff]ocus/)
})

test('/luna stop and /luna show reach Luna too', async ($, on) => {
  const { calls } = stubLuna($, on)
  await start($)
  expect((await $.command.run({ command: 'luna', args: 'stop' })).text).toMatch(/[Ss]topped/)
  expect((await $.command.run({ command: 'luna', args: 'show' })).text).toMatch(/notch/)
  expect(sent(calls, 'LunaAction').map(b => b.action)).toEqual(['stop', 'show'])
})

test('/luna says so when Luna is not there', async ($, on) => {
  stubLuna($, on, () => ({ deny: 'connect ENOENT' }))
  await start($)
  expect((await $.command.run({ command: 'luna', args: 'focus' })).text).toMatch(/not running/)
})

test('/luna without a known action explains itself and sends nothing', async ($, on) => {
  const { calls } = stubLuna($, on)
  await start($)
  const out = await $.command.run({ command: 'luna', args: 'dance' })
  expect(events(calls).some(b => b.hook_event_name === 'LunaAction')).toBe(false)
  expect(out.text).toMatch(/focus/)
})

test('a Luna started after the session is found on the next retry', async ($, on) => {
  const sockets: string[] = []
  const { calls, clock } = stubLuna($, on, c => ({ text: c.method === 'GET' ? '[]' : '{}' }), { sockets })
  await start($)
  expect(calls.length).toBe(0)
  sockets.push(SOCKET)
  await clock.advance(10_500)
  expect(events(calls)[0]).toMatchObject({ hook_event_name: 'LunaHello', session_id: 'sess-1' })
})

/// A Luna on one socket, or on none, that writes down what it heard. The
/// socket files stay where they are: a Luna that quits leaves its own behind.
function liveLuna(socket: string | null) {
  const at = { socket }
  const heard: any[] = []
  const luna = (c: Call) => {
    if (c.socketPath !== at.socket) return { deny: 'connect ECONNREFUSED' }
    if (c.body) heard.push(c.body)
    return { text: c.method === 'GET' ? '[]' : '{}' }
  }
  return { at, heard, luna, hellos: () => heard.filter(b => b.hook_event_name === 'LunaHello') }
}
const BOTH = { sockets: [SOCKET, APP_STORE_SOCKET] }

/// Quit and relaunched, Luna has forgotten every session. One waiting at its
/// prompt would stay out of the notch until its next event. It is not a new
/// session, so it comes back without the sound Luna greets one with.
test('a session shows up again in a Luna that restarted, without starting over', async ($, on) => {
  const { at, heard, luna, hellos } = liveLuna(SOCKET)
  const { clock } = stubLuna($, on, luna)
  await start($)
  await clock.advance(1_000)
  at.socket = null
  await clock.advance(11_000)
  at.socket = SOCKET
  await clock.advance(11_000)
  expect(hellos().at(-1)).toMatchObject({ session_id: 'sess-1' })
  expect(heard.filter(b => b.hook_event_name === 'SessionStart').length).toBe(1)
})

test('the hello tells a restarted Luna what it forgot of the session', async ($, on) => {
  const { at, luna, hellos } = liveLuna(SOCKET)
  const { clock } = stubLuna($, on, luna)
  on('classic.Stop', () => ({}))
  await start($)
  await $.classic.Stop({ hook_event_name: 'Stop', ...BASE })
  at.socket = null
  await clock.advance(11_000)
  at.socket = SOCKET
  await clock.advance(11_000)
  expect(hellos().at(-1)).toMatchObject({ transcript_path: BASE.transcript_path, permission_mode: BASE.permission_mode })
})

test('after /clear the hello speaks for the new session only', async ($, on) => {
  const { at, luna, hellos } = liveLuna(SOCKET)
  const { clock } = stubLuna($, on, luna)
  on('classic.Stop', () => ({}))
  on('classic.SessionStart', () => ({}))
  await start($)
  await $.classic.Stop({ hook_event_name: 'Stop', ...BASE })
  await $.classic.SessionStart({ hook_event_name: 'SessionStart', session_id: 'sess-2', source: 'clear', cwd: '/work/demo' })
  at.socket = null
  await clock.advance(11_000)
  at.socket = SOCKET
  await clock.advance(11_000)
  expect(hellos().at(-1)).toMatchObject({ session_id: 'sess-2' })
  expect('transcript_path' in hellos().at(-1)).toBe(false)
})

/// Luna came up between the hello and the poll: the poll is answered, and
/// Luna still knows nothing of the session.
test('a hello Luna did not hear is said again', async ($, on) => {
  const { at, luna, hellos } = liveLuna(SOCKET)
  let refused = 0
  const { clock } = stubLuna($, on, c => {
    if (c.body?.hook_event_name === 'LunaHello' && refused++ === 0) return { deny: 'connect ECONNREFUSED' }
    return luna(c)
  })
  await start($)
  await clock.advance(1_000)
  at.socket = null
  await clock.advance(10_000)
  at.socket = SOCKET          // back, a moment before the first hello
  await clock.advance(22_000)
  expect(refused).toBeGreaterThan(1)
  expect(hellos().length).toBe(1)
})

test('one failed poll does not silence a session whose Luna is there', async ($, on) => {
  const { heard, luna } = liveLuna(SOCKET)
  let polls = 0
  const { clock } = stubLuna($, on, c => c.url.endsWith('/commands') && polls++ === 0 ? { deny: 'socket hang up' } : luna(c))
  on('classic.Stop', () => ({}))
  await start($)
  await clock.advance(1_000)
  await $.classic.Stop({ hook_event_name: 'Stop', session_id: 'sess-1', cwd: '/work/demo' })
  expect(heard.some(b => b.hook_event_name === 'Stop')).toBe(true)
})

test('a Luna that came back as the other build is found', async ($, on) => {
  const { at, luna, hellos } = liveLuna(SOCKET)
  const { calls, clock } = stubLuna($, on, luna, BOTH)
  await start($)
  await clock.advance(1_000)
  at.socket = APP_STORE_SOCKET
  await clock.advance(11_000)
  expect(hellos().length).toBe(1)
  expect(calls.at(-1)!.socketPath).toBe(APP_STORE_SOCKET)
})

test('a socket file left by a Luna that quit does not hide the other build', async ($, on) => {
  const { luna, hellos } = liveLuna(APP_STORE_SOCKET)
  const { calls, clock } = stubLuna($, on, luna, BOTH)
  await start($)
  await clock.advance(11_000)
  expect(hellos().length).toBe(1)
  expect(calls.at(-1)!.socketPath).toBe(APP_STORE_SOCKET)
})

/// A Luna that takes the connection and never answers `path`: stopped in a
/// debugger, or wedged. Everything else it answers at once.
function wedgedLuna($: any, on: any, path: string) {
  const clock = mock.clock(on)
  mock.env(on, { HOME })
  on('session.start', () => ({ cwd: '/work/demo' }))
  on('session.id', () => ({ value: 'sess-1' }))
  on('session.cwd', () => ({ value: '/work/demo' }))
  on('fs.exists', () => ({ value: true }))
  on('tool.register', () => ({ value: { tool: 'mcp__luna__notify' } }))
  on('command.register', () => ({ value: { command: 'luna' } }))
  on('http.fetch', async ($: any, e: any) => {
    if (e.url.endsWith(path)) await clock.sleep(10 * 60_000)
    return { value: { status: 200, ok: true, headers: {}, text: e.url.endsWith('/commands') ? '[]' : '{}' } }
  })
  return clock
}

/// luna-hook had two backstops (118 s socket, 120 s hook timeout); the mod's
/// fetch has none, so a wedged Luna would hold the session forever.
test('a permission Luna never answers falls through to the terminal', async ($, on) => {
  const clock = wedgedLuna($, on, '/v1/permission')
  on('classic.PermissionRequest', () => ({ decision: { behavior: 'deny', message: 'reached the terminal' } }))
  await start($)

  let out: any
  const pending = $.classic.PermissionRequest({ hook_event_name: 'PermissionRequest', session_id: 'sess-1', tool_name: 'Bash' })
    .then((r: any) => { out = r })
  await clock.advance(117_000)
  expect(out).toBeUndefined()
  await clock.advance(2_000)
  await pending
  expect(out).toEqual({ decision: { behavior: 'deny', message: 'reached the terminal' } })
})

/// The same wedge on the two calls that wait for Luna's answer. Claude's turn
/// waits on the notify tool, and the prompt on /luna.
test('notify gives up on a Luna that never answers', async ($, on) => {
  const clock = wedgedLuna($, on, '/v1/event')
  // The start waits a second at most for which session tools it has.
  const starting = start($)
  await clock.advance(1_000)
  await starting

  let out: any
  $.tool.call({ tool: 'mcp__luna__notify', tool_use_id: 't9', message: 'Hello' }).then((r: any) => { out = r })
  await clock.advance(2_000)
  expect(out).toBeUndefined()
  await clock.advance(2_000)
  expect(out?.result).toMatch(/not running/)
})

test('/luna gives up on a Luna that never answers', async ($, on) => {
  const clock = wedgedLuna($, on, '/v1/event')
  // The start waits a second at most for which session tools it has.
  const starting = start($)
  await clock.advance(1_000)
  await starting

  let out: any
  $.command.run({ command: 'luna', args: 'focus' }).then((r: any) => { out = r })
  await clock.advance(4_000)
  expect(out?.text).toMatch(/not running/)
})

test('a session that starts twice keeps one poll going', async ($, on) => {
  const { calls, clock } = stubLuna($, on, c => ({ text: c.method === 'GET' ? '[]' : '{}' }))
  await start($)
  await start($)
  await clock.advance(1_000)
  // One loop asks about ten times a second; two would ask twenty.
  expect(calls.filter(c => c.url.endsWith('/commands')).length).toBeLessThan(15)
})

/// The poll is the session's heartbeat; a long compaction must not stop it.
test('a compaction from the notch does not pause the poll', async ($, on) => {
  let served = false
  const { calls, clock } = stubLuna($, on, c => {
    if (!c.url.endsWith('/commands')) return { text: '{}' }
    if (served) return { text: '[]' }
    served = true
    return { text: JSON.stringify([{ id: '1', kind: 'compact' }]) }
  })
  on('session.compact', async () => { await clock.sleep(5 * 60_000); return {} })
  await start($)
  await clock.advance(1_000)
  expect(calls.filter(c => c.url.endsWith('/commands')).length).toBeGreaterThan(1)
})

// MARK: - A board ticket's run

const TICKET = { LUNA_TASK: 'b1e7c0de-0000-4000-8000-000000000001', LUNA_TASK_TOKEN: 'tok-1' }

test('a session Luna started for a ticket gets the ticket tools; any other does not', async ($, on) => {
  const { registered } = stubLuna($, on, () => ({ text: '{}' }), { env: TICKET })
  await start($)
  expect(registered.tools.map(t => t.name)).toEqual(['task_read', 'task_comment', 'task_status', 'task_check', 'notify'])
})

test('a plain session has notify and nothing of the board', async ($, on) => {
  const { registered } = stubLuna($, on)
  await start($)
  expect(registered.tools.map(t => t.name)).toEqual(['notify'])
})

test("a comment goes to the ticket's route with the run's token", async ($, on) => {
  const { calls } = stubLuna($, on, () => ({ text: '{}' }), { env: TICKET })
  await start($)
  const out = await $.tool.call({ tool: 'mcp__luna__task_comment', tool_use_id: 't1', body: 'Tests are green; next is QA.' })
  const call = calls.find(c => c.url.includes('/v1/tasks/'))!
  expect(call.url).toBe('http://luna/v1/tasks/' + TICKET.LUNA_TASK + '/comment')
  expect(call.method).toBe('POST')
  expect(call.headers['x-luna-token']).toBe('tok-1')
  expect(call.body).toEqual({ body: 'Tests are green; next is QA.' })
  expect(out.result).toBe('Posted on the ticket.')
})

test('a status carries the state, the reason and the phase, and nothing else', async ($, on) => {
  const { calls } = stubLuna($, on, () => ({ text: '{}' }), { env: TICKET })
  await start($)
  await $.tool.call({ tool: 'mcp__luna__task_status', tool_use_id: 't2', state: 'waitingOnYou', reason: 'Pick a height', phase: 'qa' })
  const call = calls.find(c => c.url.endsWith('/status'))!
  expect(call.body).toEqual({ state: 'waitingOnYou', reason: 'Pick a height', phase: 'qa' })
})

test('reading the ticket is a GET and returns what Luna said', async ($, on) => {
  const { calls } = stubLuna($, on, (c) => c.url.includes('/v1/tasks/') ? { text: '{"title":"Today tab"}' } : { text: '{}' }, { env: TICKET })
  await start($)
  const out = await $.tool.call({ tool: 'mcp__luna__task_read', tool_use_id: 't3' })
  expect(calls.find(c => c.url.includes('/v1/tasks/'))!.method).toBe('GET')
  expect(out.result).toContain('Today tab')
})

test('a refusal from Luna reaches the agent in its words', async ($, on) => {
  stubLuna($, on, (c) => c.url.includes('/v1/tasks/') ? { status: 403, text: '{"error":"This session wasn\'t started for a ticket."}' } : { text: '{}' }, { env: TICKET })
  await start($)
  const out = await $.tool.call({ tool: 'mcp__luna__task_comment', tool_use_id: 't4', body: 'hi' })
  expect(out.result).toBe("This session wasn't started for a ticket.")
})

test('a ticket tool fails open when Luna is gone', async ($, on) => {
  stubLuna($, on, (c) => c.url.includes('/v1/tasks/') ? { deny: 'ECONNREFUSED' } : { text: '{}' }, { env: TICKET })
  await start($)
  const out = await $.tool.call({ tool: 'mcp__luna__task_comment', tool_use_id: 't5', body: 'hi' })
  expect(out.result).toContain('the ticket was not updated')
})

// The session tools (Labs, with the Luna machine's tickets): Luna answers the
// session's start with them and this session's capability.

const TOOLS = {
  capability: 'cap-1',
  list: [
    { name: 'ticket_list', description: 'List', inputSchema: { type: 'object', properties: { project: { type: 'string' } } } },
    { name: 'ticket_propose', description: 'Propose', inputSchema: { type: 'object', properties: { tickets: { type: 'array' } } } },
    { name: 'merge_everything', description: 'No', inputSchema: { type: 'object', properties: {} } },
  ],
}

function lunaWithTools(tool: (call: Call) => any = () => ({ text: '{"text":"LUNA-14"}' })) {
  return (call: Call) => {
    if (call.url.startsWith('http://luna/v1/tools/')) return tool(call)
    const greets = ['SessionStart', 'LunaHello'].includes(call.body?.hook_event_name)
    return { text: greets ? JSON.stringify({ tools: { ...TOOLS, capability: 'cap-' + call.body.session_id } }) : '{}' }
  }
}

test('a Luna without session tools registers none, as before', async ($, on) => {
  const { registered } = stubLuna($, on)
  await start($)
  expect(registered.tools.map(t => t.name)).toEqual(['notify'])
})

test('the tools are the ones Luna listed that the mod knows', async ($, on) => {
  const { registered } = stubLuna($, on, lunaWithTools())
  await start($)
  expect(registered.tools.map(t => t.name)).toEqual(['ticket_list', 'ticket_propose', 'notify'])
})

test('a call carries the session, its capability and its own arguments only', async ($, on) => {
  const { calls } = stubLuna($, on, lunaWithTools())
  await start($)
  const out = await $.tool.call({ tool: 'mcp__luna__ticket_list', tool_use_id: 't1', project: 'Luna', secret: 'x' })
  expect(out.result).toBe('LUNA-14')
  const call = calls.find(c => c.url === 'http://luna/v1/tools/ticket_list')!
  expect(call.method).toBe('POST')
  expect(call.headers).toMatchObject({ 'x-luna-session': 'sess-1', 'x-luna-capability': 'cap-sess-1' })
  expect(call.body).toEqual({ project: 'Luna' })
  expect(call.socketPath).toBe(SOCKET)
})

test('the capability goes to /v1/tools alone', async ($, on) => {
  const { calls } = stubLuna($, on, lunaWithTools())
  on('classic.Stop', () => ({}))
  await start($)
  await $.classic.Stop({ hook_event_name: 'Stop', session_id: 'sess-1', cwd: '/work/demo' })
  expect(events(calls).every(b => !JSON.stringify(b).includes('cap-'))).toBe(true)
  expect(calls.filter(c => c.url === 'http://luna/v1/event').every(c => !c.headers?.['x-luna-capability'])).toBe(true)
})

test('Luna refusing, gone or silent never breaks the call', async ($, on) => {
  let mode = 'refuse'
  const { clock } = stubLuna($, on, lunaWithTools(() =>
    mode === 'refuse' ? { status: 403, text: '{"error":"Luna gave this session no tools."}' }
      : mode === 'gone' ? { deny: 'ECONNREFUSED' } : { held: new Promise(() => {}) }))
  await start($)
  expect((await $.tool.call({ tool: 'mcp__luna__ticket_list', tool_use_id: 't1' })).result).toBe('Luna gave this session no tools.')
  mode = 'gone'
  expect((await $.tool.call({ tool: 'mcp__luna__ticket_list', tool_use_id: 't2' })).result).toContain('not running')
  mode = 'silent'
  const waiting = $.tool.call({ tool: 'mcp__luna__ticket_list', tool_use_id: 't3' })
  await clock.advance(30_000)
  expect((await waiting).result).toContain('did not answer')
})

test('a proposal waits for the user longer than a read', async ($, on) => {
  let answer: (v: any) => void = () => {}
  const { clock } = stubLuna($, on, lunaWithTools(() => ({ held: new Promise(resolve => { answer = resolve }) })))
  await start($)
  const waiting = $.tool.call({ tool: 'mcp__luna__ticket_propose', tool_use_id: 't1', tickets: [] })
  await clock.advance(290_000)
  answer({ value: { status: 200, ok: true, headers: {}, text: '{"text":"Done: LUNA-61."}' } })
  expect((await waiting).result).toBe('Done: LUNA-61.')
})

test('a wedged Luna holds the start a second at most', async ($, on) => {
  const { clock, registered } = stubLuna($, on, (call) => call.body?.hook_event_name === 'SessionStart' ? { held: new Promise(() => {}) } : { text: '{}' })
  const starting = start($)
  await clock.advance(1_000)
  await starting
  expect(registered.tools.map(t => t.name)).toEqual(['notify'])
})

test('another session has its own capability', async ($, on) => {
  const { calls } = stubLuna($, on, lunaWithTools())
  on('classic.SessionStart', () => ({}))
  await start($)
  await $.classic.SessionStart({ hook_event_name: 'SessionStart', session_id: 'sess-2', cwd: '/work/demo' })
  await $.tool.call({ tool: 'mcp__luna__ticket_list', tool_use_id: 't1' })
  const call = calls.find(c => c.url === 'http://luna/v1/tools/ticket_list')!
  expect(call.headers).toMatchObject({ 'x-luna-session': 'sess-2', 'x-luna-capability': 'cap-sess-2' })
})
