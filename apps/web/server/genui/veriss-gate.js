import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { analyzeHTML } from 'veriss/html'
import { diffLayout } from 'veriss/diff'
import { loadTextMetrics } from 'veriss/text/node'
import { witnessWidths } from 'veriss/widths'

export const VERISS_GATE_VERSION = 'v2'

export const DEFAULT_GENUI_VIEWPORT = Object.freeze({
  min: 320,
  max: 1280,
  height: Object.freeze({ min: 480, max: 900 }),
})

export const DEFAULT_FONT_FAMILY = 'Roboto'

const DEFAULT_STYLES_URL = new URL('../../src/features/genui/browser/styles.css', import.meta.url)

// Standalone document container reset for veriss lowering.
// Kept out of browser/styles.css so Tailwind utilities on <main class="genui-surface">
// in genui-route.tsx remain untouched. Omits `overflow: hidden` on html/body so
// `veriss/diff` preserves exact symbolic border-box rectangles for every target.
const DOCUMENT_RESET_CSS = `
html, body { margin: 0; padding: 0; background: #1e222a; color: #c8d0dc; }
.genui-surface {
  display: flex;
  flex-direction: column;
  gap: 12px;
  padding: 12px;
  box-sizing: border-box;
  width: 100%;
  background: #1e222a;
  color: #c8d0dc;
  font-family: Roboto, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
}
.genui-surface h1,
.genui-surface h2,
.genui-surface p,
.genui-surface dl,
.genui-surface dt,
.genui-surface dd {
  margin: 0;
  padding: 0;
}
`.trim()

const HEADING_FONT_SPEC = Object.freeze({ size: 16, lineHeight: 24, weight: 700 })
const BODY_FONT_SPEC = Object.freeze({ size: 14, lineHeight: 20, weight: 400 })

let cachedStylesCss = null
const textMetricsCache = new Map()

/**
 * Resolve the bundled Roboto variable font fixture shipped inside `veriss`.
 */
export function resolveDefaultFontPath() {
  return fileURLToPath(
    import.meta.resolve('veriss/text-metrics/fixtures/roboto-variable.ttf'),
  )
}

/**
 * Load and cache a `veriss/text/node` TextMetrics instance for real glyph shaping.
 * Callers can pass a custom `.ttf` (e.g. Noto Sans JP) for non-Latin scripts.
 */
export async function loadGenUiTextMetrics({
  family = DEFAULT_FONT_FAMILY,
  fontFile = resolveDefaultFontPath(),
} = {}) {
  const cacheKey = `${family}::${fontFile}`
  if (!textMetricsCache.has(cacheKey)) {
    const promise = loadTextMetrics({
      fonts: {
        [family]: { file: fontFile },
      },
    })
    textMetricsCache.set(cacheKey, promise)
  }
  return textMetricsCache.get(cacheKey)
}

/**
 * Load the real production `src/features/genui/browser/styles.css` as single source of truth.
 */
export function loadProductionGenUiCss(stylesUrl = DEFAULT_STYLES_URL) {
  if (stylesUrl === DEFAULT_STYLES_URL && cachedStylesCss !== null) {
    return cachedStylesCss
  }
  const css = readFileSync(stylesUrl, 'utf8')
  if (stylesUrl === DEFAULT_STYLES_URL) {
    cachedStylesCss = css
  }
  return css
}

/**
 * Combine document reset + real `styles.css` (+ optional overrides for custom fonts or tests).
 */
export function composeVerissCss({
  productionCss,
  stylesUrl = DEFAULT_STYLES_URL,
  fontFamily,
  minColumnWidthPx,
} = {}) {
  const baseCss = productionCss ?? loadProductionGenUiCss(stylesUrl)
  const parts = [DOCUMENT_RESET_CSS, baseCss]
  if (fontFamily && fontFamily !== DEFAULT_FONT_FAMILY) {
    const quoted = JSON.stringify(fontFamily)
    parts.push(
      `.genui-surface, .genui-surface .g-heading, .genui-surface .g-text { font-family: ${quoted}, sans-serif; }`,
    )
  }
  if (minColumnWidthPx !== undefined) {
    if (!Number.isFinite(minColumnWidthPx) || minColumnWidthPx <= 0) {
      throw new TypeError('minColumnWidthPx must be a positive finite number')
    }
    const colMin = Math.round(minColumnWidthPx)
    parts.push(`.genui-surface .g-column { flex: 1 1 ${colMin}px; min-width: ${colMin}px; }`)
  }
  return parts.join('\n')
}

/**
 * Extract the SHA-256 fingerprint of the shaped font from resolved `veriss/text/node` boxes.
 */
export function extractFontSha256(resolvedBoxes) {
  if (!resolvedBoxes || typeof resolvedBoxes !== 'object') return 'none'
  for (const box of Object.values(resolvedBoxes)) {
    const sha = box?.textMetrics?.font?.sha256
    if (typeof sha === 'string' && sha.length > 0) {
      return sha.slice(0, 16)
    }
  }
  return 'none'
}

/**
 * Deterministic cache key for verified proofs.
 * Invalidates whenever safeOutput, CSS, font binary, viewport, or gate version changes.
 */
export function buildProofCacheKey({
  safeOutputSha256,
  css,
  fontSha256 = 'none',
  viewport = DEFAULT_GENUI_VIEWPORT,
}) {
  const cssHash = createHash('sha256').update(css).digest('hex').slice(0, 16)
  const vp = `${viewport.min}-${viewport.max}x${viewport.height.min}-${viewport.height.max}`
  return `veriss:${VERISS_GATE_VERSION}:${safeOutputSha256}:${cssHash}:${fontSha256}:${vp}`
}

function escapeHtml(text) {
  return String(text)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
}

function assertSubjectName(name) {
  if (typeof name !== 'string' || !/^[A-Za-z][A-Za-z0-9_.-]{0,127}$/.test(name)) {
    throw new TypeError(
      'subjectName must start with a letter and contain only [A-Za-z0-9_.-] (max 128 chars)',
    )
  }
  return name
}

function wrapSurfaceDocument(title, bodyInnerHtml) {
  return (
    '<!doctype html>' +
    '<html lang="en">' +
    `<head><meta charset="utf-8"><title>${escapeHtml(title)}</title></head>` +
    `<body><main id="g-surface" class="genui-surface">${bodyInnerHtml}</main></body>` +
    '</html>'
  )
}

function createLoweringState(fontFamily) {
  return {
    nextId: 0,
    panelCount: 0,
    hasHeading: false,
    fontFamily,
    targetIds: ['g-surface'],
    textBoxSpecs: {},
  }
}

function allocateNodeId(state) {
  const id = `g-node-${state.nextId++}`
  state.targetIds.push(id)
  return id
}

function registerTextBox(state, id, content, fontSpec) {
  state.textBoxSpecs[`#${id}`] = {
    wrap: 'normal',
    text: {
      font: {
        family: state.fontFamily,
        size: fontSpec.size,
        lineHeight: fontSpec.lineHeight,
        weight: fontSpec.weight,
      },
      content,
      overflowWrap: 'break-word',
    },
  }
}

function lowerSafeNodeInner(node, state) {
  if (!node || typeof node !== 'object') {
    throw new TypeError('FeasibilitySafeNode must be a non-null object')
  }
  switch (node.type) {
    case 'stack': {
      if (!Array.isArray(node.children)) {
        throw new TypeError('stack node requires a children array')
      }
      const id = allocateNodeId(state)
      const inner = node.children.map((child) => lowerSafeNodeInner(child, state)).join('')
      return `<div id="${id}" class="g-stack">${inner}</div>`
    }
    case 'panel': {
      if (!Array.isArray(node.children)) {
        throw new TypeError('panel node requires a children array')
      }
      const id = allocateNodeId(state)
      const panelIndex = ++state.panelCount
      const inner = node.children.map((child) => lowerSafeNodeInner(child, state)).join('')
      return `<section id="${id}" class="g-panel" aria-label="Panel ${panelIndex}">${inner}</section>`
    }
    case 'text': {
      if (typeof node.value !== 'string') {
        throw new TypeError('text node requires a string value')
      }
      const id = allocateNodeId(state)
      if (!state.hasHeading) {
        state.hasHeading = true
        registerTextBox(state, id, node.value, HEADING_FONT_SPEC)
        return `<h1 id="${id}" class="g-heading">${escapeHtml(node.value)}</h1>`
      }
      registerTextBox(state, id, node.value, BODY_FONT_SPEC)
      return `<p id="${id}" class="g-text">${escapeHtml(node.value)}</p>`
    }
    default:
      throw new TypeError(`Unsupported FeasibilitySafeNode type: ${String(node.type)}`)
  }
}

export function lowerSafeNodeToVerissInput(
  safeNode,
  {
    subjectName = 'CanopySafeNode',
    title = 'Canopy GenUI',
    fontFamily = DEFAULT_FONT_FAMILY,
    productionCss,
    stylesUrl,
    minColumnWidthPx,
  } = {},
) {
  const validName = assertSubjectName(subjectName)
  const state = createLoweringState(fontFamily)
  const bodyInner = lowerSafeNodeInner(safeNode, state)
  return {
    subjectName: validName,
    fontFamily,
    html: wrapSurfaceDocument(title, bodyInner),
    css: composeVerissCss({ productionCss, stylesUrl, fontFamily, minColumnWidthPx }),
    boxes: state.textBoxSpecs,
    targetIds: state.targetIds,
  }
}

function readAttr(attrs, name) {
  if (!Array.isArray(attrs)) return undefined
  const found = attrs.find((a) => a && a.name === name)
  return found ? found.value : undefined
}

function lowerCandidateInner(node, state) {
  if (!node || typeof node !== 'object' || node.type !== 'component') {
    throw new TypeError('Candidate node must have type: "component"')
  }
  const { name, attributes = [], children = [] } = node
  if (!Array.isArray(attributes) || !Array.isArray(children)) {
    throw new TypeError(`Component "${String(name)}" requires array attributes and children`)
  }

  switch (name) {
    case 'stack': {
      const id = allocateNodeId(state)
      const inner = children.map((child) => lowerCandidateInner(child, state)).join('')
      return `<div id="${id}" class="g-stack">${inner}</div>`
    }
    case 'panel': {
      const id = allocateNodeId(state)
      const panelIndex = ++state.panelCount
      const inner = children.map((child) => lowerCandidateInner(child, state)).join('')
      return `<section id="${id}" class="g-panel" aria-label="Panel ${panelIndex}">${inner}</section>`
    }
    case 'text': {
      const value = readAttr(attributes, 'value')
      if (typeof value !== 'string' || value.length === 0) {
        throw new TypeError('text component requires a non-empty string "value" attribute')
      }
      const id = allocateNodeId(state)
      if (!state.hasHeading) {
        state.hasHeading = true
        registerTextBox(state, id, value, HEADING_FONT_SPEC)
        return `<h1 id="${id}" class="g-heading">${escapeHtml(value)}</h1>`
      }
      registerTextBox(state, id, value, BODY_FONT_SPEC)
      return `<p id="${id}" class="g-text">${escapeHtml(value)}</p>`
    }
    case 'table': {
      const binding = readAttr(attributes, 'data')
      if (typeof binding !== 'string' || binding.length === 0) {
        throw new TypeError('table component requires a non-empty string "data" attribute')
      }
      const tableId = allocateNodeId(state)
      const columns = []
      const meta = []
      for (const child of children) {
        if (!child || child.type !== 'component') {
          throw new TypeError('table children must be component nodes')
        }
        if (child.name === 'column') {
          const field = readAttr(child.attributes, 'field')
          const label = readAttr(child.attributes, 'label') ?? field
          if (typeof field !== 'string' || field.length === 0) {
            throw new TypeError('column component requires a non-empty "field" attribute')
          }
          const colId = allocateNodeId(state)
          const textId = allocateNodeId(state)
          registerTextBox(state, textId, label, BODY_FONT_SPEC)
          columns.push(
            `<div id="${colId}" class="g-column"><div id="${textId}" class="g-text">${escapeHtml(label)}</div></div>`,
          )
        } else if (child.name === 'filter') {
          const field = readAttr(child.attributes, 'field')
          const operator = readAttr(child.attributes, 'operator')
          if (typeof field !== 'string' || typeof operator !== 'string') {
            throw new TypeError('filter component requires "field" and "operator" attributes')
          }
          const chipId = allocateNodeId(state)
          const textId = allocateNodeId(state)
          const text = `Filter: ${field} ${operator}`
          registerTextBox(state, textId, text, BODY_FONT_SPEC)
          meta.push(
            `<div id="${chipId}" class="g-meta-chip"><div id="${textId}" class="g-text">${escapeHtml(text)}</div></div>`,
          )
        } else if (child.name === 'summary') {
          const field = readAttr(child.attributes, 'field')
          const aggregation = readAttr(child.attributes, 'aggregation')
          if (typeof field !== 'string' || typeof aggregation !== 'string') {
            throw new TypeError('summary component requires "field" and "aggregation" attributes')
          }
          const chipId = allocateNodeId(state)
          const textId = allocateNodeId(state)
          const text = `${aggregation}(${field})`
          registerTextBox(state, textId, text, BODY_FONT_SPEC)
          meta.push(
            `<div id="${chipId}" class="g-meta-chip"><div id="${textId}" class="g-text">${escapeHtml(text)}</div></div>`,
          )
        } else {
          throw new TypeError(`Unsupported table child component: ${String(child.name)}`)
        }
      }
      const colsHtml = columns.length > 0 ? `<div class="g-columns">${columns.join('')}</div>` : ''
      const metaHtml = meta.length > 0 ? `<div class="g-meta-row">${meta.join('')}</div>` : ''
      return `<section id="${tableId}" class="g-table" aria-label="Table ${escapeHtml(binding)}">${colsHtml}${metaHtml}</section>`
    }
    default:
      throw new TypeError(`Unsupported GenerativeUiCandidate component: ${String(name)}`)
  }
}

export function lowerCandidateToVerissInput(
  candidate,
  {
    subjectName = 'CanopyCandidate',
    title = 'Canopy GenUI',
    fontFamily = DEFAULT_FONT_FAMILY,
    productionCss,
    stylesUrl,
    minColumnWidthPx,
  } = {},
) {
  const validName = assertSubjectName(subjectName)
  const state = createLoweringState(fontFamily)
  const bodyInner = lowerCandidateInner(candidate, state)
  return {
    subjectName: validName,
    fontFamily,
    html: wrapSurfaceDocument(title, bodyInner),
    css: composeVerissCss({ productionCss, stylesUrl, fontFamily, minColumnWidthPx }),
    boxes: state.textBoxSpecs,
    targetIds: state.targetIds,
  }
}

async function resolveLoweredBoxes(loweredInput, { textMetrics, fontFile } = {}) {
  const rawBoxes = loweredInput.boxes ?? {}
  const needsShaping = Object.values(rawBoxes).some((box) => box && typeof box === 'object' && 'text' in box)
  if (!needsShaping) {
    return { boxes: rawBoxes, fontSha256: 'none' }
  }
  const metrics =
    textMetrics ??
    (await loadGenUiTextMetrics({
      family: loweredInput.fontFamily ?? DEFAULT_FONT_FAMILY,
      ...(fontFile ? { fontFile } : {}),
    }))
  const resolved = metrics.resolveBoxes(rawBoxes)
  return {
    boxes: resolved,
    fontSha256: extractFontSha256(resolved),
  }
}

/**
 * Format counterexamples from a failed `verifyGenUiLayout` result into structured
 * repair instructions suitable for feeding back to an LLM generator.
 */
export function formatVerissRepairFeedback(result) {
  if (!result || result.success) {
    return null
  }
  const issues = []
  for (const d of result.diagnostics ?? []) {
    const range = d.range ? ` (viewport width ${d.range.min}px..${d.range.max}px)` : ''
    const box = d.box ? ` at ${d.box}` : ''
    issues.push(`[${d.code}]${box} ${d.message}${range}`)
  }
  for (const w of result.a11yWarnings ?? []) {
    issues.push(`[a11y:${w.rule}] ${w.message}`)
  }
  for (const w of result.integrityWarnings ?? []) {
    issues.push(`[integrity:${w.rule}] ${w.message}`)
  }
  if (result.error?.message && issues.length === 0) {
    issues.push(`[${result.error.code ?? 'Error'}] ${result.error.message}`)
  }
  return {
    classification: result.classification,
    issueCount: issues.length,
    issues,
    promptInstruction:
      'Regenerate the GenUI candidate to resolve all static layout/accessibility violations:\n' +
      issues.map((line) => `- ${line}`).join('\n'),
  }
}

/**
 * Extract the minimal set of Playwright viewport widths to verify in Chromium,
 * combining veriss symbolic witness widths, CSS diff shot widths, and boundary widths.
 */
export function extractPlaywrightCheckWidths(
  report,
  diff = null,
  { boundaryWidths = [320, 768, 1280] } = {},
) {
  const widths = new Set(boundaryWidths.filter((w) => Number.isFinite(w) && w > 0).map(Math.round))
  if (report) {
    const ww = witnessWidths(report)
    for (const w of ww?.widths ?? []) {
      if (Number.isFinite(w) && w > 0) widths.add(Math.round(w))
    }
  }
  if (diff?.shots) {
    for (const shot of diff.shots) {
      if (Number.isFinite(shot?.width) && shot.width > 0) widths.add(Math.round(shot.width))
    }
  }
  return [...widths].sort((a, b) => a - b)
}

/**
 * Compare two CSS revisions on a lowered GenUI document using `veriss/diff`.
 * Returns exact changed rectangles, witness widths, and minimal Playwright screenshot widths.
 */
export async function diffGenUiStyles(
  loweredInput,
  {
    beforeCss,
    afterCss,
    targets = loweredInput?.targetIds ?? ['g-surface'],
    viewport = { min: DEFAULT_GENUI_VIEWPORT.min, max: DEFAULT_GENUI_VIEWPORT.max, height: 720 },
    textMetrics,
    fontFile,
  } = {},
) {
  const { boxes } = await resolveLoweredBoxes(loweredInput, { textMetrics, fontFile })
  return diffLayout(loweredInput.html, {
    before: beforeCss ?? loweredInput.css,
    after: afterCss ?? loweredInput.css,
    targets,
    viewport,
    boxes,
  })
}

export async function verifyGenUiLayout(
  loweredInput,
  {
    viewport = DEFAULT_GENUI_VIEWPORT,
    verifyWithZ3 = false,
    textMetrics,
    fontFile,
  } = {},
) {
  if (
    !loweredInput ||
    typeof loweredInput.html !== 'string' ||
    typeof loweredInput.css !== 'string' ||
    typeof loweredInput.subjectName !== 'string'
  ) {
    return {
      success: false,
      classification: 'invalid_input',
      error: {
        code: 'InvalidVerissInput',
        message: 'loweredInput must provide string subjectName, html, and css',
      },
    }
  }

  let resolvedBoxes
  let fontSha256 = 'none'
  try {
    const resolved = await resolveLoweredBoxes(loweredInput, { textMetrics, fontFile })
    resolvedBoxes = resolved.boxes
    fontSha256 = resolved.fontSha256
  } catch (err) {
    const code = err && typeof err === 'object' && 'code' in err ? String(err.code) : 'U_LAYOUT_TEXT_METRICS'
    return {
      success: false,
      classification: 'layout_unknown',
      status: 'unknown',
      fontSha256: 'none',
      diagnostics: [
        {
          code,
          severity: 'unknown',
          message: err instanceof Error ? err.message : String(err),
        },
      ],
      a11yWarnings: [],
      integrityWarnings: [],
      report: null,
      z3: null,
    }
  }

  const report = analyzeHTML(loweredInput.html, {
    name: loweredInput.subjectName,
    css: loweredInput.css,
    viewport,
    boxes: resolvedBoxes,
    integrity: true,
    accessibility: true,
  })

  let z3 = null
  if (verifyWithZ3 && (report.status === 'verified' || report.status === 'violated')) {
    const { verifyLayoutReport } = await import('veriss/z3/node')
    z3 = await verifyLayoutReport(report)
  }

  const a11yWarnings = report.accessibility?.warnings ?? []
  const integrityWarnings = report.integrity?.warnings ?? []

  if (report.status === 'unknown') {
    return {
      success: false,
      classification: 'layout_unknown',
      status: 'unknown',
      fontSha256,
      diagnostics: report.diagnostics ?? [],
      a11yWarnings,
      integrityWarnings,
      report,
      z3,
    }
  }

  const z3Failed =
    z3 !== null &&
    (z3.status !== 'verified' || z3.complete !== true || (z3.mismatches?.length ?? 0) > 0)

  if (
    report.status !== 'verified' ||
    a11yWarnings.length > 0 ||
    integrityWarnings.length > 0 ||
    z3Failed
  ) {
    return {
      success: false,
      classification: 'layout_violation',
      status: report.status,
      fontSha256,
      diagnostics: report.diagnostics ?? [],
      a11yWarnings,
      integrityWarnings,
      report,
      z3,
    }
  }

  return {
    success: true,
    classification: 'verified',
    status: 'verified',
    fontSha256,
    diagnostics: report.diagnostics ?? [],
    a11yWarnings,
    integrityWarnings,
    report,
    z3,
  }
}

export async function verifySafeNodeLayout(safeNode, options = {}) {
  let lowered
  try {
    lowered = lowerSafeNodeToVerissInput(safeNode, options)
  } catch (err) {
    return {
      success: false,
      classification: 'invalid_input',
      error: {
        code: 'LoweringError',
        message: err instanceof Error ? err.message : String(err),
      },
    }
  }
  return verifyGenUiLayout(lowered, options)
}

export async function verifyCandidateLayout(candidate, options = {}) {
  let lowered
  try {
    lowered = lowerCandidateToVerissInput(candidate, options)
  } catch (err) {
    return {
      success: false,
      classification: 'invalid_input',
      error: {
        code: 'LoweringError',
        message: err instanceof Error ? err.message : String(err),
      },
    }
  }
  return verifyGenUiLayout(lowered, options)
}
