import assert from 'node:assert/strict'
import test from 'node:test'

import { runFeasibilityCandidate } from './genui-feasibility-flow.js'

const fixture = Object.freeze({
  capabilities: Object.freeze({ bindings: [] }),
  dataset: Object.freeze({ rows: [] }),
})

test('evaluate mode invokes only evaluate once with opaque candidate bytes', async () => {
  const calls = []
  const expected = {
    success: false,
    classification: 'candidate_decode_error',
    message: 'Candidate JSON could not be decoded',
    evidence: { matchedStableKeys: ['opaque'] },
    rubric: { passed: false, reasons: ['decode'] },
    safeOutputSha256: 'digest',
    session: null,
  }
  const result = await runFeasibilityCandidate({
    mode: 'evaluate',
    candidateJson: 'not candidate json',
    fixture,
    evaluateCandidate(candidateJson, capabilities, dataset) {
      calls.push({ candidateJson, capabilities, dataset })
      return expected
    },
    commitCandidate() {
      assert.fail('commit callback must not run in evaluate mode')
    },
  })

  assert.deepEqual(calls, [{
    candidateJson: 'not candidate json',
    capabilities: fixture.capabilities,
    dataset: fixture.dataset,
  }])
  assert.deepEqual(result, expected)
})

test('commit mode invokes only commit once with opaque candidate bytes', async () => {
  const calls = []
  const expected = {
    success: true,
    classification: 'success',
    evidence: { matchedStableKeys: ['ord-1002', 'ord-1006'] },
    rubric: { passed: true, reasons: [] },
    safeOutputSha256: 'digest',
    session: { success: true, revision: 2 },
  }
  const result = await runFeasibilityCandidate({
    mode: 'commit',
    candidateJson: '{opaque candidate bytes',
    fixture,
    evaluateCandidate() {
      assert.fail('evaluate callback must not run in commit mode')
    },
    commitCandidate(candidateJson, capabilities, dataset) {
      calls.push({ candidateJson, capabilities, dataset })
      return expected
    },
  })

  assert.deepEqual(calls, [{
    candidateJson: '{opaque candidate bytes',
    capabilities: fixture.capabilities,
    dataset: fixture.dataset,
  }])
  assert.deepEqual(result, expected)
})

test('invalid modes and non-function verifyLayout fail before callbacks run', async () => {
  let calls = 0
  await assert.rejects(
    runFeasibilityCandidate({
      mode: 'unknown',
      candidateJson: '{}',
      fixture,
      evaluateCandidate: () => { calls += 1 },
      commitCandidate: () => { calls += 1 },
    }),
    /mode must be "evaluate" or "commit"/,
  )
  await assert.rejects(
    runFeasibilityCandidate({
      mode: 'commit',
      candidateJson: '{}',
      fixture,
      evaluateCandidate: () => { calls += 1 },
      commitCandidate: () => { calls += 1 },
      verifyLayout: 'not-a-function',
    }),
    /verifyLayout must be a function/,
  )
  assert.equal(calls, 0)
})

test('gated commit runs evaluate -> verifyLayout -> commit when verified', async () => {
  const order = []
  const safeOutput = { type: 'panel', children: [{ type: 'text', value: 'Orders' }] }

  const result = await runFeasibilityCandidate({
    mode: 'commit',
    candidateJson: '{"ok":true}',
    fixture,
    evaluateCandidate() {
      order.push('evaluate')
      return { success: true, classification: 'feasible', safeOutputSha256: 'abc', safeOutput }
    },
    verifyLayout(node) {
      order.push('verifyLayout')
      assert.deepEqual(node, safeOutput)
      return { success: true, classification: 'verified', status: 'verified' }
    },
    commitCandidate() {
      order.push('commit')
      return { success: true, classification: 'success', session: { revision: 2 } }
    },
  })

  assert.deepEqual(order, ['evaluate', 'verifyLayout', 'commit'])
  assert.equal(result.success, true)
  assert.equal(result.layout.classification, 'verified')
})

test('gated commit fails closed and skips commit on violation or unknown', async () => {
  let commitCalls = 0
  const safeOutput = { type: 'panel', children: [{ type: 'text', value: 'Orders' }] }

  for (const classification of ['layout_violation', 'layout_unknown']) {
    const result = await runFeasibilityCandidate({
      mode: 'commit',
      candidateJson: '{"ok":true}',
      fixture,
      evaluateCandidate() {
        return { success: true, classification: 'feasible', safeOutputSha256: 'abc', safeOutput }
      },
      verifyLayout() {
        return {
          success: false,
          classification,
          diagnostics: [{ code: 'E_TEST', message: 'overflow at 320px' }],
        }
      },
      commitCandidate() {
        commitCalls += 1
        return { success: true, classification: 'success' }
      },
    })

    assert.equal(result.success, false)
    assert.equal(result.classification, classification)
    assert.equal(result.error.code, 'E_TEST')
  }

  assert.equal(commitCalls, 0)
})
