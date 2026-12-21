import assert from 'node:assert/strict'
import test from 'node:test'

import { runFeasibilityCandidate } from '../../src/features/genui/core/genui-feasibility-flow.js'
import {
  buildProofCacheKey,
  composeVerissCss,
  diffGenUiStyles,
  extractPlaywrightCheckWidths,
  formatVerissRepairFeedback,
  lowerSafeNodeToVerissInput,
  verifyCandidateLayout,
  verifyGenUiLayout,
  verifySafeNodeLayout,
} from './veriss-gate.js'

test('verifies FeasibilitySafeNode with real Roboto font metrics + Z3 SMT', async () => {
  const safeNode = {
    type: 'stack',
    children: [
      {
        type: 'panel',
        children: [
          { type: 'text', value: 'Orders Overview' },
          { type: 'text', value: 'Total active orders for Q4 2026 across all regions.' },
        ],
      },
    ],
  }

  const result = await verifySafeNodeLayout(safeNode, {
    subjectName: 'SafeNodeRealFontZ3',
    verifyWithZ3: true,
  })

  assert.equal(result.success, true)
  assert.equal(result.classification, 'verified')
  assert.equal(result.a11yWarnings.length, 0)
  assert.equal(result.integrityWarnings.length, 0)
  assert.notEqual(result.fontSha256, 'none')
  assert.equal(result.z3?.status, 'verified')
  assert.equal(result.z3?.complete, true)
})

test('verifies GenerativeUiCandidate table with real font shaping + Z3', async () => {
  const candidate = {
    type: 'component',
    name: 'stack',
    children: [
      {
        type: 'component',
        name: 'panel',
        children: [
          { type: 'component', name: 'text', attributes: [{ name: 'value', value: 'Revenue Table' }] },
          {
            type: 'component',
            name: 'table',
            attributes: [{ name: 'data', value: 'orders' }],
            children: [
              { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'id' }, { name: 'label', value: 'ID' }] },
              { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'status' }, { name: 'label', value: 'Status' }] },
              { type: 'component', name: 'filter', attributes: [{ name: 'field', value: 'status' }, { name: 'operator', value: 'eq' }] },
              { type: 'component', name: 'summary', attributes: [{ name: 'field', value: 'amount' }, { name: 'aggregation', value: 'sum' }] },
            ],
          },
        ],
      },
    ],
  }

  const result = await verifyCandidateLayout(candidate, {
    subjectName: 'CandidateTableRealFontZ3',
    verifyWithZ3: true,
  })

  assert.equal(result.success, true)
  assert.equal(result.classification, 'verified')
  assert.equal(result.z3?.status, 'verified')
})

test('rejects overflowing 4-column table and emits structured LLM repair feedback', async () => {
  const wideCandidate = {
    type: 'component',
    name: 'panel',
    children: [
      { type: 'component', name: 'text', attributes: [{ name: 'value', value: 'Wide Table' }] },
      {
        type: 'component',
        name: 'table',
        attributes: [{ name: 'data', value: 'orders' }],
        children: [
          { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'c1' }, { name: 'label', value: 'Order ID' }] },
          { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'c2' }, { name: 'label', value: 'Customer' }] },
          { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'c3' }, { name: 'label', value: 'Status' }] },
          { type: 'component', name: 'column', attributes: [{ name: 'field', value: 'c4' }, { name: 'label', value: 'Amount' }] },
        ],
      },
    ],
  }

  const result = await verifyCandidateLayout(wideCandidate, {
    subjectName: 'WideTableOverflow',
    minColumnWidthPx: 120,
  })

  assert.equal(result.success, false)
  assert.equal(result.classification, 'layout_violation')

  const feedback = formatVerissRepairFeedback(result)
  assert.ok(feedback !== null)
  assert.ok(feedback.issueCount >= 1)
  assert.match(feedback.promptInstruction, /viewport width/i)
})

test('fails closed with layout_unknown when text contains unmodeled glyphs', async () => {
  const jpNode = {
    type: 'panel',
    children: [{ type: 'text', value: '注文一覧サマリー' }],
  }

  const result = await verifySafeNodeLayout(jpNode, {
    subjectName: 'UnmodeledGlyphFailClosed',
  })

  assert.equal(result.success, false)
  assert.equal(result.classification, 'layout_unknown')
  assert.equal(result.diagnostics[0]?.code, 'U_LAYOUT_TEXT_METRICS')
})

test('diffGenUiStyles detects CSS layout regressions and derives Playwright check widths', async () => {
  const safeNode = {
    type: 'panel',
    children: [
      { type: 'text', value: 'Diff Target' },
      { type: 'text', value: 'Checking CSS layout stability across breakpoints.' },
    ],
  }
  const lowered = lowerSafeNodeToVerissInput(safeNode, {
    subjectName: 'CssDiffCheck',
  })

  const equalDiff = await diffGenUiStyles(lowered, {
    beforeCss: lowered.css,
    afterCss: lowered.css,
  })
  assert.equal(equalDiff.status, 'equal')
  assert.equal(equalDiff.changes.length, 0)

  const changedCss = lowered.css.replace('padding: 12px;', 'padding: 24px;')
  const changedDiff = await diffGenUiStyles(lowered, {
    beforeCss: lowered.css,
    afterCss: changedCss,
  })
  assert.equal(changedDiff.status, 'changed')
  assert.ok(changedDiff.changes.length > 0)
  assert.ok(changedDiff.shots.length > 0)

  const widths = extractPlaywrightCheckWidths(null, changedDiff)
  assert.ok(widths.includes(320))
  assert.ok(widths.includes(1280))
})

test('production interactive controls pass WCAG AA contrast + SC 2.5.8 + SC 1.4.12 + Z3', async () => {
  const css = composeVerissCss()
  const html =
    '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Controls</title></head>' +
    '<body><main id="g-surface" class="genui-surface">' +
    '<h1 id="ctrl-title" class="g-heading">GenUI Controls</h1>' +
    '<div class="g-toolbar">' +
    '<button id="btn-stream" type="button" class="btn-primary">Stream</button>' +
    '<button id="btn-clear" type="button" class="btn">Clear</button>' +
    '<button id="btn-tree" type="button" class="view-tab active">Tree</button>' +
    '</div>' +
    '<div class="g-cards">' +
    '<dl class="summary-card"><dt id="ctrl-dt">Total</dt><dd id="ctrl-val">$1,240</dd></dl>' +
    '</div>' +
    '</main></body></html>'

  const result = await verifyGenUiLayout(
    {
      subjectName: 'ProductionControls',
      fontFamily: 'Roboto',
      html,
      css,
      boxes: {
        '#ctrl-title': {
          wrap: 'normal',
          text: {
            font: { family: 'Roboto', size: 16, lineHeight: 24, weight: 700 },
            content: 'GenUI Controls',
            overflowWrap: 'break-word',
          },
        },
        '#btn-stream': {
          wrap: 'normal',
          overflowBlock: 'clip',
          text: { font: { family: 'Roboto', size: 12, lineHeight: 18, weight: 400 }, content: 'Stream' },
        },
        '#btn-clear': {
          wrap: 'normal',
          overflowBlock: 'clip',
          text: { font: { family: 'Roboto', size: 12, lineHeight: 18, weight: 400 }, content: 'Clear' },
        },
        '#btn-tree': {
          wrap: 'normal',
          overflowBlock: 'clip',
          text: { font: { family: 'Roboto', size: 12, lineHeight: 18, weight: 400 }, content: 'Tree' },
        },
        '#ctrl-dt': { minInlineSize: 32, maxInlineSize: 120, intrinsicBlockSize: 16, overflowBlock: 'clip' },
        '#ctrl-val': { minInlineSize: 32, maxInlineSize: 120, intrinsicBlockSize: 18, overflowBlock: 'clip' },
      },
    },
    { verifyWithZ3: true },
  )

  assert.equal(result.success, true)
  assert.equal(result.a11yWarnings.length, 0)
  assert.equal(result.integrityWarnings.length, 0)
  assert.equal(result.z3?.status, 'verified')

  const key1 = buildProofCacheKey({ safeOutputSha256: 'abc', css, fontSha256: 'f1' })
  const key2 = buildProofCacheKey({ safeOutputSha256: 'abc', css, fontSha256: 'f2' })
  assert.notEqual(key1, key2)
})

test('integrates runFeasibilityCandidate with verifySafeNodeLayout end-to-end', async () => {
  const order = []
  const safeOutput = {
    type: 'panel',
    children: [
      { type: 'text', value: 'Orders Summary' },
      { type: 'text', value: 'Verified before DOM commit.' },
    ],
  }

  const result = await runFeasibilityCandidate({
    mode: 'commit',
    candidateJson: '{"ok":true}',
    fixture: { capabilities: {}, dataset: {} },
    evaluateCandidate() {
      order.push('evaluate')
      return { success: true, classification: 'feasible', safeOutputSha256: 'sha-1', safeOutput }
    },
    verifyLayout(node) {
      order.push('verifyLayout')
      return verifySafeNodeLayout(node, { subjectName: 'GatedFlowE2E' })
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
