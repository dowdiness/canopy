import assert from 'node:assert/strict'
import test from 'node:test'

import { getFeasibilityFixture } from '../../src/features/genui/core/genui-feasibility-fixtures.js'
import {
  createVerissProofCache,
  deterministicRepairCandidate,
  synthesizeVerifiedCandidate,
  verifyCandidateJsonWithCache,
} from './veriss-cegis.js'

const ORDERS_FIXTURE = getFeasibilityFixture('orders-pending-attention')

const OVERFLOWING_4COL_CANDIDATE = {
  type: 'component',
  name: 'panel',
  children: [
    { type: 'component', name: 'text', attributes: [{ name: 'value', value: 'Pending Orders' }] },
    {
      type: 'component',
      name: 'table',
      attributes: [{ name: 'data', value: 'orders' }],
      children: [
        { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'id' }, { name: 'label', value: 'Order ID' }] },
        { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'name' }, { name: 'label', value: 'Customer' }] },
        { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'status' }, { name: 'label', value: 'Status' }] },
        { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'amount' }, { name: 'label', value: 'Amount' }] },
        { type: 'component', name: 'summary', attributes: [{ name: 'field', value: 'amount' }, { name: 'aggregation', value: 'sum' }] },
      ],
    },
  ],
}

const COMPACT_2COL_CANDIDATE = {
  type: 'component',
  name: 'panel',
  children: [
    { type: 'component', name: 'text', attributes: [{ name: 'value', value: 'Pending Orders' }] },
    {
      type: 'component',
      name: 'table',
      attributes: [{ name: 'data', value: 'orders' }],
      children: [
        { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'id' }, { name: 'label', value: 'Order ID' }] },
        { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'amount' }, { name: 'label', value: 'Amount' }] },
        { type: 'component', name: 'summary', attributes: [{ name: 'field', value: 'amount' }, { name: 'aggregation', value: 'sum' }] },
      ],
    },
  ],
}

test('verifyCandidateJsonWithCache proves with Z3 and serves 0ms proof cache hit on replay', async () => {
  const proofCache = createVerissProofCache()
  const json = JSON.stringify(COMPACT_2COL_CANDIDATE)

  const first = await verifyCandidateJsonWithCache(json, { proofCache })
  assert.equal(first.success, true)
  assert.equal(first.layoutProof.status, 'verified')
  assert.equal(first.layoutProof.solver, 'z3-wasm')
  assert.equal(first.layoutProof.cacheHit, false)
  assert.equal(proofCache.stats().misses, 1)

  const second = await verifyCandidateJsonWithCache(json, { proofCache })
  assert.equal(second.success, true)
  assert.equal(second.layoutProof.cacheHit, true)
  assert.equal(second.layoutProof.proofKey, first.layoutProof.proofKey)
  assert.equal(proofCache.stats().hits, 1)
})

test('CEGIS loop feeds Z3 counterexample prompt to LLM generator and commits on repaired proof', async () => {
  const seenPrompts = []
  const result = await synthesizeVerifiedCandidate({
    fixture: ORDERS_FIXTURE,
    maxAttempts: 3,
    verissOptions: { minColumnWidthPx: 120, verifyWithZ3: true },
    generateCandidate: async ({ attempt, prompt, feedback }) => {
      seenPrompts.push(prompt)
      if (attempt === 1) {
        assert.equal(feedback, null)
        return JSON.stringify(OVERFLOWING_4COL_CANDIDATE)
      }
      assert.equal(attempt, 2)
      assert.ok(feedback !== null)
      assert.match(prompt, /viewport width 320px/i)
      return JSON.stringify(COMPACT_2COL_CANDIDATE)
    },
  })

  assert.equal(result.classification, 'success')
  assert.equal(result.layoutProof?.status, 'verified')
  assert.equal(result.layoutProof?.attempts, 2)
  assert.ok((result.layoutProof?.repairedViolations ?? 0) >= 1)
  assert.equal(result.repairHistory.length, 2)
  assert.equal(result.repairHistory[0].classification, 'layout_violation')
  assert.equal(result.repairHistory[1].classification, 'verified')
  assert.equal(seenPrompts.length, 2)
})

test('deterministic CEGIS repair prunes overflowing columns while preserving selectionKey + summary', async () => {
  const prunedOnce = deterministicRepairCandidate(OVERFLOWING_4COL_CANDIDATE, { selectionKey: 'id' })
  assert.ok(prunedOnce !== null)
  const remainingFields = prunedOnce.children[1].children
    .filter((c) => c.name === 'column')
    .map((c) => c.attributes.find((a) => a.name === 'field').value)
  assert.deepEqual(remainingFields, ['id', 'name', 'status'])

  let generatorCalls = 0
  const result = await synthesizeVerifiedCandidate({
    fixture: ORDERS_FIXTURE,
    maxAttempts: 4,
    allowDeterministicRepair: true,
    verissOptions: { minColumnWidthPx: 120, verifyWithZ3: true },
    generateCandidate: async () => {
      generatorCalls += 1
      return JSON.stringify(OVERFLOWING_4COL_CANDIDATE)
    },
  })

  assert.equal(generatorCalls, 1)
  assert.equal(result.classification, 'success')
  assert.equal(result.layoutProof?.status, 'verified')
  assert.equal(result.layoutProof?.solver, 'z3-wasm')
  assert.ok((result.layoutProof?.attempts ?? 0) >= 2)

  const finalAst = JSON.parse(result.candidateJson)
  const finalCols = finalAst.children[1].children
    .filter((c) => c.name === 'column')
    .map((c) => c.attributes.find((a) => a.name === 'field').value)
  assert.ok(finalCols.includes('id'), 'selectionKey column must be preserved')
  assert.ok(
    finalAst.children[1].children.some((c) => c.name === 'summary'),
    'summary node must be preserved',
  )
})

test('fails closed immediately on layout_unknown (unmodeled glyphs) without retrying', async () => {
  let calls = 0
  const result = await synthesizeVerifiedCandidate({
    fixture: ORDERS_FIXTURE,
    maxAttempts: 3,
    generateCandidate: async () => {
      calls += 1
      return JSON.stringify({
        type: 'component',
        name: 'panel',
        children: [{ type: 'component', name: 'text', attributes: [{ name: 'value', value: '未対応フォント' }] }],
      })
    },
  })

  assert.equal(calls, 1)
  assert.equal(result.classification, 'layout_unverified')
  assert.equal(result.layoutProof?.status, 'unknown')
})
