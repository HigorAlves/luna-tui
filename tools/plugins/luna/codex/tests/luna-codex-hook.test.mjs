// node --test tools/plugins/luna/codex/tests — the bridge's pure parts, no socket.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import vm from 'node:vm'

// Loaded as osascript reads it: a plain script, not a module.
const source = readFileSync(new URL('../luna-codex-hook.js', import.meta.url), 'utf8')
const module = { exports: {} }
vm.runInNewContext(source, { module })
const hook = module.exports
// The script's objects come from its own context: compared as JSON.
const plain = (o) => JSON.parse(JSON.stringify(o))
const env = { TERM_PROGRAM: 'ghostty', __CFBundleIdentifier: 'com.mitchellh.ghostty', SECRET: 'x' }

test('an event carries only what Luna reads', () => {
  const r = hook.request({ hook_event_name: 'UserPromptSubmit', session_id: 's', cwd: '/w', prompt: 'go', model: 'gpt-6', turn_id: 't' }, env, 'id')
  assert.equal(r.path, '/v1/event')
  assert.equal(r.timeout, 3)
  assert.deepEqual(plain(r.body), { agent: 'codex-terminal', hook_event_name: 'UserPromptSubmit', session_id: 's', cwd: '/w', prompt: 'go',
                             term_program: 'ghostty', bundle_id: 'com.mitchellh.ghostty' })
})

test('a tool call is cut to what the step shows', () => {
  const r = hook.request({ hook_event_name: 'PreToolUse', session_id: 's', tool_name: 'Bash',
                           tool_input: { command: 'pnpm test', env: { TOKEN: 'secret' } } }, {}, 'id')
  assert.deepEqual(plain(r.body.tool_input), { command: 'pnpm test' })
  assert.equal(hook.toolInput({ command: ['git', 'status'] }).command, 'git status')
  assert.equal(hook.request({ hook_event_name: 'Stop', last_assistant_message: 'x'.repeat(5000) }, {}, 'id').body.last_assistant_message.length, 2000)
})

test('a tool\'s output is never sent', () => {
  assert.equal(hook.request({ hook_event_name: 'PostToolUse', tool_response: 'secret' }, env, 'id'), null)
  assert.equal(hook.request({ hook_event_name: 'SubagentStop' }, env, 'id'), null)
  assert.equal(hook.request(null, env, 'id'), null)
})

test('a permission goes whole and waits 118 s at most', () => {
  const e = { hook_event_name: 'PermissionRequest', session_id: 's', tool_name: 'Bash', tool_input: { command: 'pnpm test:release' } }
  const r = hook.request(e, env, 's:1')
  assert.equal(r.path, '/v1/permission')
  assert.equal(r.timeout, 118)
  assert.deepEqual(plain(r.body.tool_input), e.tool_input)
  assert.equal(r.body.luna_request, 's:1')
  assert.equal(r.body.agent, 'codex-terminal')
})

test('Codex hears a decision only for allow or deny', () => {
  const e = { hook_event_name: 'PermissionRequest' }
  assert.deepEqual(JSON.parse(hook.output(e, '{"decision":{"behavior":"allow"}}')),
                   { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'allow' } } })
  assert.deepEqual(JSON.parse(hook.output(e, '{"decision":{"behavior":"deny","message":"Not now"}}')).hookSpecificOutput.decision,
                   { behavior: 'deny', message: 'Not now' })
  assert.equal(JSON.parse(hook.output(e, '{"decision":{"behavior":"allow","updatedPermissions":[1]}}')).hookSpecificOutput.decision.updatedPermissions,
               undefined, 'Codex fails closed on it')
  assert.equal(hook.output(e, '{}'), '', 'no decision: Codex asks in the terminal')
  assert.equal(hook.output(e, ''), '', 'Luna gone')
  assert.equal(hook.output(e, 'not json'), '')
  assert.equal(hook.output({ hook_event_name: 'Stop' }, '{"decision":{"behavior":"allow"}}'), '')
})
