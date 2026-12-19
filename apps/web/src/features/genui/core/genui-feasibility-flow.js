function layoutGateError(layout) {
  if (layout?.error?.code && layout?.error?.message) {
    return layout.error
  }
  const firstDiag = layout?.diagnostics?.[0]
  if (firstDiag?.code && firstDiag?.message) {
    return { code: firstDiag.code, message: firstDiag.message }
  }
  return {
    code: layout?.classification === 'layout_violation' ? 'LayoutViolation' : 'LayoutUnknown',
    message:
      layout?.classification === 'layout_violation'
        ? 'Candidate failed static layout or accessibility verification'
        : 'Candidate layout could not be verified within the safe CSS subset',
  }
}

export async function runFeasibilityCandidate({
  mode,
  candidateJson,
  fixture,
  evaluateCandidate,
  commitCandidate,
  verifyLayout,
}) {
  if (mode !== 'evaluate' && mode !== 'commit') {
    throw new Error('mode must be "evaluate" or "commit"')
  }
  if (verifyLayout !== undefined && typeof verifyLayout !== 'function') {
    throw new TypeError('verifyLayout must be a function when provided')
  }

  if (mode === 'evaluate') {
    const evaluated = await evaluateCandidate(
      candidateJson,
      fixture.capabilities,
      fixture.dataset,
    )
    if (!verifyLayout || evaluated?.success !== true) {
      return evaluated
    }
    const layout = await verifyLayout(evaluated.safeOutput)
    if (layout?.success === true && layout.classification === 'verified') {
      return { ...evaluated, layout }
    }
    return {
      ...evaluated,
      success: false,
      classification: layout?.classification ?? 'layout_unknown',
      error: layoutGateError(layout),
      layout,
    }
  }

  if (!verifyLayout) {
    return await commitCandidate(
      candidateJson,
      fixture.capabilities,
      fixture.dataset,
    )
  }

  // Fail-closed gated commit: evaluate -> verifyLayout(safeOutput) -> commit.
  const evaluated = await evaluateCandidate(
    candidateJson,
    fixture.capabilities,
    fixture.dataset,
  )
  if (evaluated?.success !== true) {
    return evaluated
  }

  const layout = await verifyLayout(evaluated.safeOutput)
  if (layout?.success !== true || layout.classification !== 'verified') {
    return {
      ...evaluated,
      success: false,
      classification: layout?.classification ?? 'layout_unknown',
      error: layoutGateError(layout),
      layout,
    }
  }

  const committed = await commitCandidate(
    candidateJson,
    fixture.capabilities,
    fixture.dataset,
  )
  return { ...committed, layout }
}
