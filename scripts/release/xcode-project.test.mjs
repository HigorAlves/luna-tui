// apple/project.yml, read line by line (no YAML dependency): every script
// phase keeps its environment out of the build log. Xcode prints a phase's
// whole environment by default (XcodeGen's showEnvVars), so a secret in a
// release step's env would land in the Actions log, escaped past GitHub's
// masking (security-review S1).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const yml = readFileSync(new URL('../../apple/project.yml', import.meta.url), 'utf8')

/** Every entry of every `*Scripts:` list: { list, lines }. */
function scriptPhases(text) {
  const all = text.split('\n')
  const out = []
  all.forEach((line, i) => {
    const m = line.match(/^(\s*)(preBuildScripts|postCompileScripts|postBuildScripts|buildToolScripts):\s*$/)
    if (!m) return
    const indent = m[1].length
    let entry = null, entryIndent = null
    for (const next of all.slice(i + 1)) {
      if (!next.trim() || /^\s*#/.test(next)) continue
      const at = next.search(/\S/)
      if (at <= indent && !next.slice(at).startsWith('- ')) break
      if (next.slice(at).startsWith('- ') && (entryIndent === null || at === entryIndent)) {
        if (at < indent) break
        entryIndent = at
        out.push((entry = { list: m[2], lines: [next] }))
      } else if (entry && at > entryIndent) entry.lines.push(next)
      else break
    }
  })
  return out
}

test('every script phase hides its environment from the build log', () => {
  const phases = scriptPhases(yml)
  assert.ok(phases.length >= 1, 'the luna mod bundling phase, at least')
  for (const phase of phases) {
    assert.ok(phase.lines.some((l) => /^\s*showEnvVars: false\s*$/.test(l)), `${phase.list}: ${phase.lines[0].trim()} needs showEnvVars: false`)
  }
})

test('the scanner finds each phase of each list', () => {
  const sample = [
    'targetTemplates:', '  A:', '    preBuildScripts:', '      - name: one', '        script: x', '      - name: two',
    '        showEnvVars: false', '    postBuildScripts:', '      # a comment', '      - name: three', '        inputFiles:',
    '          - a', '    settings:', '      base: {}',
  ].join('\n')
  assert.deepEqual(scriptPhases(sample).map((p) => [p.list, p.lines[0].trim()]),
    [['preBuildScripts', '- name: one'], ['preBuildScripts', '- name: two'], ['postBuildScripts', '- name: three']])
  assert.equal(scriptPhases(sample)[2].lines.length, 3)
})
