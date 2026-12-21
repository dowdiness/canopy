/**
 * Pure, browser-free IndexedDB replica decoder and model-state projection
 * shared between the Playwright E2E runner (`sync-model.ts`) and the
 * mutation test suite (`oracle-mutations.test.mjs`).
 */

export const REPLICA_KEY_PREFIX = "replica/"
export const REPLICA_FRAME_PREFIX = "loomark-replica\n"
export const SOURCE_KEY_PREFIX = "source/v1/"

export function expectedReplicaKey(accountId, documentId) {
  return `${REPLICA_KEY_PREFIX}${accountId.length}/${accountId}/${documentId}`
}

function isValidChangeTime(value) {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0
}

function resolveInternedText(index, texts) {
  if (!Number.isSafeInteger(index) || index < 0 || index >= texts.length) return null
  return texts[index]
}

/**
 * Decodes the length-prefixed replica format written by `internal/workspace/storage.mbt`:
 * `loomark-replica\n<headerLen>\n<JSON header><concatenated interned texts>`
 *
 * Enforces key-to-header identity parity (`replica/<len>/<account_id>/<document_id>`)
 * and structural layout matching production `internal/workspace/storage.mbt`.
 */
export function decodeStoredReplica(key, value) {
  if (typeof value !== "string" || !value.startsWith(REPLICA_FRAME_PREFIX)) return null
  const lengthStart = REPLICA_FRAME_PREFIX.length
  const lengthEnd = value.indexOf("\n", lengthStart)
  if (lengthEnd < 0) return null
  const headerLength = Number(value.slice(lengthStart, lengthEnd))
  if (!Number.isSafeInteger(headerLength) || headerLength < 0) return null
  const headerStart = lengthEnd + 1
  if (headerStart + headerLength > value.length) return null

  const header = JSON.parse(value.slice(headerStart, headerStart + headerLength))
  if (
    !header
    || typeof header.account_id !== "string"
    || header.account_id.length === 0
    || typeof header.document_id !== "string"
    || header.document_id.length === 0
    || !header.state
    || typeof header.state !== "object"
    || typeof header.state.kind !== "string"
    || !Array.isArray(header.text_lengths)
    || !header.text_lengths.every((length) => Number.isSafeInteger(length) && length >= 0)
  ) return null

  // Production `internal/workspace/storage.mbt` stores pending operations strictly under `state.phase.operation`,
  // never directly on `state.operation`.
  if ("operation" in header.state) return null

  const expectedKey = expectedReplicaKey(header.account_id, header.document_id)
  const keyMatchesHeader = key === expectedKey

  const texts = []
  let offset = headerStart + headerLength
  for (const length of header.text_lengths) {
    if (offset + length > value.length) return null
    texts.push(value.slice(offset, offset + length))
    offset += length
  }
  if (offset !== value.length) return null

  const currentText = header.state.kind === "live"
    ? resolveInternedText(header.state.current, texts)
    : null

  const baseline = header.state.baseline
  let baselineKind = null
  let baselineRevision = 0
  let baselineText = null
  let baselineChangedAt = null

  if (header.state.kind === "live" || header.state.kind === "deleting") {
    if (!baseline || typeof baseline !== "object" || typeof baseline.kind !== "string") {
      return null
    }
    if (baseline.kind === "missing") {
      if (Object.keys(baseline).length !== 1) return null
      baselineKind = "missing"
    } else if (baseline.kind === "present") {
      if (
        typeof baseline.revision !== "number"
        || !Number.isSafeInteger(baseline.revision)
        || baseline.revision < 1
        || !isValidChangeTime(baseline.changed_at)
      ) return null
      const resolvedBaselineText = resolveInternedText(baseline.text, texts)
      if (resolvedBaselineText === null) return null
      baselineKind = "present"
      baselineRevision = baseline.revision
      baselineText = resolvedBaselineText
      baselineChangedAt = baseline.changed_at
    } else {
      return null
    }
  }

  const phase = header.state.phase
  const phaseKind = typeof phase?.kind === "string" ? phase.kind : null
  const pendingOp = phase && typeof phase === "object" && "operation" in phase ? phase.operation : undefined
  const pendingOperationKind = typeof pendingOp?.kind === "string" ? pendingOp.kind : null
  const pendingOperationId =
    typeof pendingOp?.operation_id === "string" && pendingOp.operation_id.length > 0
      ? pendingOp.operation_id
      : null
  const pendingBaseRevision =
    typeof pendingOp?.base_revision === "number" && Number.isSafeInteger(pendingOp.base_revision)
      ? pendingOp.base_revision
      : null
  const pendingOperationText =
    pendingOperationKind === "save"
      ? resolveInternedText(pendingOp?.text, texts)
      : null
  const pendingChangedAt = isValidChangeTime(pendingOp?.changed_at) ? pendingOp.changed_at : null

  return {
    key,
    expectedKey,
    keyMatchesHeader,
    accountId: header.account_id,
    documentId: header.document_id,
    stateKind: header.state.kind,
    phaseKind,
    baselineKind,
    baselineRevision,
    baselineText,
    baselineChangedAt,
    pendingOperationKind,
    pendingOperationId,
    pendingBaseRevision,
    pendingOperationText,
    pendingChangedAt,
    currentText,
  }
}

export function selectLocalDocument(records, accountId, documentId) {
  const replicas = []
  const sourceTexts = []

  for (const record of records) {
    if (typeof record.key !== "string" || typeof record.value !== "string") continue
    if (record.key.startsWith(REPLICA_KEY_PREFIX)) {
      const replica = decodeStoredReplica(record.key, record.value)
      if (!replica) {
        throw new Error(`Malformed replica record at key "${record.key}"`)
      }
      if (!replica.keyMatchesHeader) {
        throw new Error(
          `IndexedDB replica key "${replica.key}" does not match header identity "${replica.expectedKey}"`,
        )
      }
      if (replica.accountId !== accountId) continue
      if (documentId && replica.documentId !== documentId) continue
      replicas.push(replica)
    } else if (record.key.startsWith(SOURCE_KEY_PREFIX)) {
      const parsed = JSON.parse(record.value)
      if (typeof parsed.text === "string") sourceTexts.push(parsed.text)
    }
  }

  if (replicas.length > 1) {
    throw new Error(`Expected at most 1 replica for account=${accountId}, found ${replicas.length}`)
  }
  if (replicas.length === 1) {
    return { kind: "replica", replica: replicas[0] }
  }
  return { kind: "source", texts: sourceTexts }
}

/**
 * Projects raw IndexedDB records, D1 worker state, and wire-captured PUT
 * requests into the model's `expect.state` observables while enforcing
 * protocol-level structural, retry-identity, and cross-layer invariants.
 */
export function projectSyncState({
  planName,
  typedText,
  expectedNetworkPutCount,
  observedPuts,
  d1,
  records,
}) {
  if (observedPuts.length < expectedNetworkPutCount) {
    throw new Error(
      `plan "${planName}": expected at least ${expectedNetworkPutCount} wire PUT request(s), observed ${observedPuts.length}`,
    )
  }

  // Validate every observed wire PUT and enforce full single-operation retry identity
  // (documentId, baseRevision, text, changedAt must remain identical across all attempts).
  for (let i = 0; i < observedPuts.length; i += 1) {
    const put = observedPuts[i]
    if (typeof put.documentId !== "string" || put.documentId.length === 0) {
      throw new Error(`plan "${planName}": wire PUT #${i} is missing documentId`)
    }
    if (typeof put.operationId !== "string" || put.operationId.length === 0) {
      throw new Error(`plan "${planName}": wire PUT #${i} is missing operationId`)
    }
    if (put.baseRevision !== 0) {
      throw new Error(
        `plan "${planName}": wire PUT #${i} baseRevision (${put.baseRevision}) does not match expected 0`,
      )
    }
    if (put.text !== typedText) {
      throw new Error(`plan "${planName}": wire PUT #${i} text does not match typedText`)
    }
    if (!isValidChangeTime(put.changedAt)) {
      throw new Error(`plan "${planName}": wire PUT #${i} has invalid changedAt (${put.changedAt})`)
    }
    if (i > 0) {
      const first = observedPuts[0]
      if (put.documentId !== first.documentId) {
        throw new Error(
          `plan "${planName}": wire PUT #${i} documentId "${put.documentId}" does not match initial PUT documentId "${first.documentId}"`,
        )
      }
      if (put.changedAt !== first.changedAt) {
        throw new Error(
          `plan "${planName}": wire PUT #${i} changedAt (${put.changedAt}) does not match initial PUT changedAt (${first.changedAt})`,
        )
      }
    }
  }

  const wirePut = observedPuts[0]
  const local = selectLocalDocument(records, d1.accountId)
  const replica = local.kind === "replica" ? local.replica : undefined

  if (d1.documents.length > 1) {
    throw new Error(`plan "${planName}": expected at most 1 live D1 document, found ${d1.documents.length}`)
  }
  const serverDoc = d1.documents.length === 1 ? d1.documents[0] : undefined

  // Cross-layer document identity: PUT URL <-> IndexedDB Replica <-> D1 Document <-> D1 Receipt.
  if (wirePut && serverDoc && serverDoc.id !== wirePut.documentId) {
    throw new Error(
      `plan "${planName}": server document id "${serverDoc.id}" does not match PUT document id "${wirePut.documentId}"`,
    )
  }
  if (wirePut && replica && replica.documentId !== wirePut.documentId) {
    throw new Error(
      `plan "${planName}": replica document id "${replica.documentId}" does not match PUT document id "${wirePut.documentId}"`,
    )
  }
  if (serverDoc && replica && serverDoc.id !== replica.documentId) {
    throw new Error(
      `plan "${planName}": server document id "${serverDoc.id}" does not match replica document id "${replica.documentId}"`,
    )
  }
  for (const receipt of d1.receipts) {
    if (!serverDoc || receipt.documentId !== serverDoc.id || receipt.revision !== serverDoc.revision) {
      throw new Error(
        `plan "${planName}": receipt (${receipt.operationId}, doc=${receipt.documentId}, rev=${receipt.revision}) ` +
        `does not match server document (${serverDoc?.id ?? "none"}, rev=${serverDoc?.revision ?? 0})`,
      )
    }
  }

  // Validate `Sending` pending operation completeness and wire-payload parity
  // (mirrors `internal/workspace/storage.mbt` and server request_hash `[id, base_revision, text, changed_at]`).
  let pendingOperation = false
  if (replica) {
    if (replica.phaseKind === "sending") {
      if (replica.pendingOperationId === null) {
        throw new Error(`plan "${planName}": Sending replica is missing pending operationId`)
      }
      if (replica.pendingOperationKind !== "save") {
        throw new Error(
          `plan "${planName}": Sending replica has invalid operation kind ${JSON.stringify(replica.pendingOperationKind)}`,
        )
      }
      if (replica.pendingBaseRevision !== replica.baselineRevision || replica.pendingBaseRevision !== 0) {
        throw new Error(
          `plan "${planName}": Sending replica base_revision (${replica.pendingBaseRevision}) does not match baseline (${replica.baselineRevision})`,
        )
      }
      if (replica.pendingOperationText !== typedText) {
        throw new Error(
          `plan "${planName}": Sending replica pending operation text does not match typedText`,
        )
      }
      if (replica.pendingChangedAt === null) {
        throw new Error(`plan "${planName}": Sending replica is missing valid pending changed_at`)
      }
      if (wirePut && replica.pendingChangedAt !== wirePut.changedAt) {
        throw new Error(
          `plan "${planName}": Sending replica pending changed_at (${replica.pendingChangedAt}) does not match wire PUT changedAt (${wirePut.changedAt})`,
        )
      }
      pendingOperation = true
    } else if (
      replica.pendingOperationId !== null
      || replica.pendingOperationKind !== null
      || replica.pendingChangedAt !== null
    ) {
      throw new Error(
        `plan "${planName}": non-Sending replica (phase=${replica.phaseKind}) unexpectedly carries a pending operation`,
      )
    }
  }

  const serverSaved = serverDoc !== undefined && serverDoc.text === typedText
  const serverRevision = serverDoc?.revision ?? 0

  // Sync completion requires durable Ready phase, baseline revision > 0, baseline text matching
  // current/typed text, and baseline changed_at matching the acknowledged PUT.
  const clientAckRevision = replica?.baselineKind === "present" ? replica.baselineRevision : 0
  const clientAcknowledged =
    replica !== undefined
    && replica.stateKind === "live"
    && replica.phaseKind === "ready"
    && replica.baselineKind === "present"
    && replica.baselineRevision > 0
    && replica.baselineText === typedText
    && replica.baselineText === replica.currentText
    && replica.baselineChangedAt !== null
    && (wirePut === undefined || replica.baselineChangedAt === wirePut.changedAt)
    && replica.pendingOperationId === null

  // Verify wire, IndexedDB pendingOperationId, and D1 receipt operationIds independently.
  const crossLayerIds = new Set([
    ...observedPuts.map((p) => p.operationId),
    ...d1.receipts.map((r) => r.operationId),
  ])
  if (replica?.pendingOperationId) crossLayerIds.add(replica.pendingOperationId)

  return {
    serverSaved,
    serverRevision,
    receiptCount: d1.receipts.length,
    clientAckRevision,
    clientAcknowledged,
    pendingOperation,
    distinctOperationIds: crossLayerIds.size,
  }
}
