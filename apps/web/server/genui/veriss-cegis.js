import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'

import { buildFeasibilityPrompt } from './feasibility-provider.js'
import {
  DEFAULT_FONT_FAMILY,
  DEFAULT_GENUI_VIEWPORT,
  buildProofCacheKey,
  composeVerissCss,
  extractPlaywrightCheckWidths,
  formatVerissRepairFeedback,
  lowerCandidateToVerissInput,
  resolveDefaultFontPath,
  verifyGenUiLayout,
} from './veriss-gate.js'

const fontBinaryHashCache = new Map()

function hashFontFile(fontFile) {
  if (!fontBinaryHashCache.has(fontFile)) {
    const hash = createHash('sha256').update(readFileSync(fontFile)).digest('hex').slice(0, 16)
    fontBinaryHashCache.set(fontFile, hash)
  }
  return fontBinaryHashCache.get(fontFile)
}

function sha256Hex(value) {
  return createHash('sha256').update(value).digest('hex')
}

function formatViewportLabel(viewport) {
  return `${viewport.min}px–${viewport.max}px`
}

function summarizeWitnesses(result) {
  const witnesses = []
  for (const d of result.diagnostics ?? []) {
    witnesses.push({
      code: d.code,
      box: d.box ?? null,
      range: d.range ? { min: d.range.min, max: d.range.max } : null,
      message: d.message,
    })
  }
  for (const w of result.a11yWarnings ?? []) {
    witnesses.push({ code: `a11y:${w.rule}`, box: null, range: null, message: w.message })
  }
  for (const w of result.integrityWarnings ?? []) {
    witnesses.push({ code: `integrity:${w.rule}`, box: null, range: null, message: w.message })
  }
  return witnesses
}

/**
 * In-memory proof cache keyed by `(candidateSha256, cssHash, fontSha256, viewport)`.
 * Eliminates redundant Z3 invocations for already-proven GenUI candidate ASTs.
 */
export function createVerissProofCache() {
  const store = new Map()
  let hits = 0
  let misses = 0

  return {
    get(key) {
      if (store.has(key)) {
        hits += 1
        return store.get(key)
      }
      misses += 1
      return undefined
    },
    set(key, certificate) {
      store.set(key, certificate)
    },
    has(key) {
      return store.has(key)
    },
    clear() {
      store.clear()
      hits = 0
      misses = 0
    },
    stats() {
      return Object.freeze({ hits, misses, size: store.size })
    },
  }
}

/**
 * Build a Counterexample-Guided Synthesis (CEGIS) repair prompt by appending exact
 * `veriss` / Z3 viewport counterexamples to the base Canopy feasibility prompt.
 */
export function buildVerissRepairPrompt({ fixture, previousCandidateJson, feedback, attempt }) {
  const basePrompt = buildFeasibilityPrompt(fixture)
  return [
    basePrompt,
    '',
    `Previous attempt #${attempt} failed static layout/accessibility verification (veriss + Z3):`,
    feedback.promptInstruction,
    'Adjust the component structure (for example, reduce table column count while keeping the selectionKey column, filter, and summary) so the layout fits every viewport width from 320px to 1280px with zero overflow or accessibility violations.',
    `Previous candidate JSON: ${previousCandidateJson}`,
  ].join('\n')
}

function readAttr(attrs, name) {
  if (!Array.isArray(attrs)) return undefined
  const found = attrs.find((a) => a && a.name === name)
  return found ? found.value : undefined
}

/**
 * Deterministic counterexample-guided AST shrinker for table overflow.
 * Prunes the rightmost non-selectionKey column from the widest table in the tree
 * while preserving `selectionKey`, `filter`, and `summary` nodes.
 * Returns a new candidate object, or `null` if no further safe reduction is possible.
 */
export function deterministicRepairCandidate(candidate, { selectionKey } = {}) {
  const cloned = structuredClone(candidate)
  let widestTable = null
  let widestColumnCount = 0

  function visit(node) {
    if (!node || typeof node !== 'object') return
    if (node.type === 'component' && node.name === 'table' && Array.isArray(node.children)) {
      const cols = node.children.filter((c) => c && c.type === 'component' && c.name === 'column')
      if (cols.length > widestColumnCount) {
        widestColumnCount = cols.length
        widestTable = node
      }
    }
    if (Array.isArray(node.children)) {
      for (const child of node.children) visit(child)
    }
  }

  visit(cloned)
  if (!widestTable || widestColumnCount <= 1) {
    return null
  }

  // Drop the rightmost column that is not the selectionKey.
  for (let i = widestTable.children.length - 1; i >= 0; i -= 1) {
    const child = widestTable.children[i]
    if (child && child.type === 'component' && child.name === 'column') {
      const field = readAttr(child.attributes, 'field')
      if (selectionKey && field === selectionKey) {
        continue
      }
      widestTable.children.splice(i, 1)
      return cloned
    }
  }
  return null
}

/**
 * Verify a raw `GenerativeUiCandidate` JSON string against production `styles.css`
 * using real font shaping (`veriss/text/node`) and Z3 SMT (`veriss/z3/node`),
 * backed by an optional proof cache.
 */
export async function verifyCandidateJsonWithCache(
  candidateJson,
  {
    proofCache = createVerissProofCache(),
    verissOptions = {},
    subjectName = 'CanopyCegisCandidate',
  } = {},
) {
  let candidate
  try {
    candidate = JSON.parse(candidateJson)
  } catch (error) {
    return {
      success: false,
      classification: 'invalid_input',
      layoutProof: {
        status: 'invalid_input',
        solver: 'none',
        viewport: formatViewportLabel(verissOptions.viewport ?? DEFAULT_GENUI_VIEWPORT),
        cacheHit: false,
        proofKey: null,
        fontSha256: 'none',
        checkWidths: [],
        witnesses: [
          {
            code: 'CandidateJsonParseError',
            box: null,
            range: null,
            message: error instanceof Error ? error.message : String(error),
          },
        ],
      },
      feedback: {
        classification: 'invalid_input',
        issueCount: 1,
        issues: ['[CandidateJsonParseError] Candidate JSON could not be parsed'],
        promptInstruction: 'Return valid JSON matching the GenUI candidate schema.',
      },
    }
  }

  const viewport = verissOptions.viewport ?? DEFAULT_GENUI_VIEWPORT
  const fontFile = verissOptions.fontFile ?? resolveDefaultFontPath()
  const fontSha256 = hashFontFile(fontFile)
  const css = composeVerissCss({
    productionCss: verissOptions.productionCss,
    stylesUrl: verissOptions.stylesUrl,
    fontFamily: verissOptions.fontFamily ?? DEFAULT_FONT_FAMILY,
    minColumnWidthPx: verissOptions.minColumnWidthPx,
  })
  const candidateSha256 = sha256Hex(candidateJson)
  const proofKey = buildProofCacheKey({
    safeOutputSha256: candidateSha256,
    css,
    fontSha256,
    viewport,
  })

  const cached = proofCache.get(proofKey)
  if (cached) {
    return {
      success: true,
      classification: 'verified',
      layoutProof: { ...cached, cacheHit: true },
      feedback: null,
    }
  }

  let lowered
  try {
    lowered = lowerCandidateToVerissInput(candidate, {
      ...verissOptions,
      subjectName,
    })
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    return {
      success: false,
      classification: 'invalid_input',
      layoutProof: {
        status: 'invalid_input',
        solver: 'none',
        viewport: formatViewportLabel(viewport),
        cacheHit: false,
        proofKey,
        fontSha256,
        checkWidths: [],
        witnesses: [{ code: 'LoweringError', box: null, range: null, message }],
      },
      feedback: {
        classification: 'invalid_input',
        issueCount: 1,
        issues: [`[LoweringError] ${message}`],
        promptInstruction: `Fix schema/lowering error: ${message}`,
      },
    }
  }

  const verifyWithZ3 = verissOptions.verifyWithZ3 ?? true
  const verified = await verifyGenUiLayout(lowered, {
    ...verissOptions,
    viewport,
    fontFile,
    verifyWithZ3,
  })

  const checkWidths = verified.report
    ? extractPlaywrightCheckWidths(verified.report, null)
    : []
  const solver = verifyWithZ3 && verified.z3 ? (verified.z3.solver?.engine ?? 'z3-wasm') : 'veriss-symbolic'
  const certificate = {
    status: verified.status ?? verified.classification,
    solver,
    viewport: formatViewportLabel(viewport),
    cacheHit: false,
    proofKey,
    fontSha256: verified.fontSha256 ?? fontSha256,
    checkWidths,
    witnesses: summarizeWitnesses(verified),
  }

  if (verified.success) {
    proofCache.set(proofKey, certificate)
    return {
      success: true,
      classification: 'verified',
      layoutProof: certificate,
      feedback: null,
    }
  }

  return {
    success: false,
    classification: verified.classification,
    layoutProof: certificate,
    feedback: formatVerissRepairFeedback(verified),
  }
}

/**
 * Counterexample-Guided Generative UI Synthesis (CEGIS) loop:
 *   1. Generate candidate JSON via `generateCandidate`.
 *   2. Verify statically across all viewports (320px–1280px) with `veriss` + real font metrics + Z3.
 *   3. On `verified`: return candidate + proof certificate (cached for 0ms replay).
 *   4. On `layout_violation`: feed exact Z3 counterexample range back into the next attempt
 *      (or apply deterministic AST column pruning if `allowDeterministicRepair` is enabled).
 *   5. On `layout_unknown` or exhausted attempts: fail closed without releasing unverified UI.
 */
export async function synthesizeVerifiedCandidate({
  fixture,
  generateCandidate,
  maxAttempts = 3,
  proofCache = createVerissProofCache(),
  verissOptions = {},
  allowDeterministicRepair = false,
} = {}) {
  if (!Number.isInteger(maxAttempts) || maxAttempts < 1) {
    throw new TypeError('maxAttempts must be a positive integer')
  }
  if (typeof generateCandidate !== 'function') {
    throw new TypeError('generateCandidate must be a function')
  }

  const repairHistory = []
  let previousCandidateJson = null
  let feedback = null
  let totalViolationsRepaired = 0
  let deterministicOverrideJson = null

  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    let candidateJson
    let providerMeta = null

    if (deterministicOverrideJson !== null) {
      candidateJson = deterministicOverrideJson
      deterministicOverrideJson = null
    } else {
      const prompt =
        attempt === 1
          ? buildFeasibilityPrompt(fixture)
          : buildVerissRepairPrompt({ fixture, previousCandidateJson, feedback, attempt: attempt - 1 })
      const generated = await generateCandidate({
        attempt,
        prompt,
        feedback,
        previousCandidateJson,
      })
      if (typeof generated === 'string') {
        candidateJson = generated
      } else if (generated && typeof generated === 'object') {
        providerMeta = generated
        if (generated.classification && generated.classification !== 'success') {
          return {
            ...generated,
            layoutProof: null,
            repairHistory,
          }
        }
        candidateJson = generated.candidateJson
      }
    }

    if (typeof candidateJson !== 'string' || candidateJson.length === 0) {
      return {
        classification: 'provider_envelope_error',
        message: 'Generator returned an empty candidate.',
        layoutProof: null,
        repairHistory,
      }
    }

    const verification = await verifyCandidateJsonWithCache(candidateJson, {
      proofCache,
      verissOptions,
      subjectName: `CegisAttempt${attempt}`,
    })

    repairHistory.push({
      attempt,
      classification: verification.classification,
      cacheHit: verification.layoutProof.cacheHit,
      proofKey: verification.layoutProof.proofKey,
      witnessCount: verification.layoutProof.witnesses.length,
      witnesses: verification.layoutProof.witnesses,
    })

    if (verification.success) {
      return {
        ...(providerMeta ?? {}),
        classification: 'success',
        candidateJson,
        layoutProof: {
          ...verification.layoutProof,
          attempts: attempt,
          repairedViolations: totalViolationsRepaired,
        },
        repairHistory,
      }
    }

    // Fail closed immediately on unmodeled constructs or invalid inputs.
    if (verification.classification !== 'layout_violation') {
      return {
        ...(providerMeta ?? {}),
        classification: 'layout_unverified',
        message: verification.feedback?.issues?.[0] ?? `Candidate failed with ${verification.classification}`,
        layoutProof: {
          ...verification.layoutProof,
          attempts: attempt,
          repairedViolations: totalViolationsRepaired,
        },
        repairHistory,
      }
    }

    totalViolationsRepaired += verification.layoutProof.witnesses.length
    previousCandidateJson = candidateJson
    feedback = verification.feedback

    if (attempt < maxAttempts && allowDeterministicRepair) {
      try {
        const repaired = deterministicRepairCandidate(JSON.parse(candidateJson), {
          selectionKey: fixture?.selectionKey,
        })
        if (repaired !== null) {
          deterministicOverrideJson = JSON.stringify(repaired)
        }
      } catch {
        deterministicOverrideJson = null
      }
    }
  }

  const last = repairHistory[repairHistory.length - 1]
  return {
    classification: 'layout_unverified',
    message:
      feedback?.issues?.[0] ??
      `Candidate still violates layout/a11y constraints after ${maxAttempts} attempts.`,
    layoutProof: {
      status: 'violated',
      solver: (verissOptions.verifyWithZ3 ?? true) ? 'z3-wasm' : 'veriss-symbolic',
      viewport: formatViewportLabel(verissOptions.viewport ?? DEFAULT_GENUI_VIEWPORT),
      cacheHit: false,
      proofKey: last?.proofKey ?? null,
      fontSha256: 'none',
      attempts: maxAttempts,
      repairedViolations: totalViolationsRepaired,
      checkWidths: [],
      witnesses: last?.witnesses ?? [],
    },
    repairHistory,
  }
}
