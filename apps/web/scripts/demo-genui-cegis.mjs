#!/usr/bin/env node
/**
 * Interactive demonstration of Proof-Carrying Generative UI (CEGIS):
 *   1. Starts with a 4-column GenUI candidate that overflows on mobile (320px).
 *   2. `veriss` + real Roboto font shaping + Z3 SMT finds the exact counterexample.
 *   3. Counterexample-guided repair prunes overflowing columns (preserving selectionKey + summary).
 *   4. Z3 proves the repaired AST across all viewport widths 320px..1280px (`unsat`).
 *   5. Replaying the verified candidate hits the proof cache in <1ms.
 */
import { performance } from 'node:perf_hooks'
import { getFeasibilityFixture } from '../src/features/genui/core/genui-feasibility-fixtures.js'
import {
  createVerissProofCache,
  synthesizeVerifiedCandidate,
  verifyCandidateJsonWithCache,
} from '../server/genui/veriss-cegis.js'

const fixture = getFeasibilityFixture('orders-pending-attention')
const proofCache = createVerissProofCache()

const initialCandidate = {
  type: 'component',
  name: 'panel',
  children: [
    { type: 'component', name: 'text', attributes: [{ name: 'value', value: 'Pending Orders Requiring Attention' }] },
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

console.log('=== Canopy Proof-Carrying GenUI (veriss + Z3 CEGIS Demo) ===')
console.log(`Fixture: ${fixture.caseId} (selectionKey: ${fixture.selectionKey})`)
console.log('Initial candidate: 4-column table (minColumnWidthPx = 120)\n')

const t0 = performance.now()
const result = await synthesizeVerifiedCandidate({
  fixture,
  maxAttempts: 4,
  proofCache,
  allowDeterministicRepair: true,
  verissOptions: { minColumnWidthPx: 120, verifyWithZ3: true },
  generateCandidate: async () => JSON.stringify(initialCandidate),
})
const elapsedMs = Math.round(performance.now() - t0)

for (const step of result.repairHistory) {
  console.log(`Attempt #${step.attempt}: ${step.classification} (witnesses: ${step.witnessCount})`)
  for (const w of step.witnesses.slice(0, 2)) {
    const range = w.range ? ` [${w.range.min}px..${w.range.max}px]` : ''
    console.log(`  - [${w.code}]${range} ${w.message}`)
  }
}

console.log('\n--- Final Proof Certificate ---')
console.log(JSON.stringify(result.layoutProof, null, 2))
console.log(`Total CEGIS synthesis + Z3 proof time: ${elapsedMs}ms`)

const t1 = performance.now()
const replay = await verifyCandidateJsonWithCache(result.candidateJson, {
  proofCache,
  verissOptions: { minColumnWidthPx: 120, verifyWithZ3: true },
})
const replayMs = (performance.now() - t1).toFixed(2)
console.log(`\nReplay with proof cache: cacheHit=${replay.layoutProof.cacheHit} in ${replayMs}ms`)
