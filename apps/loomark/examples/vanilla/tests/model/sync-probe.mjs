/**
 * Pure, browser-free IndexedDB replica decoder and model-state projection
 * shared between the Playwright E2E runner (`sync-model.ts`) and the
 * mutation test suite (`oracle-mutations.test.mjs`).
 */

export const REPLICA_KEY_PREFIX = "replica/"
export const SOURCE_KEY_PREFIX = "source/v1/"

export function expectedReplicaKey(accountId, documentId) {
  return `${REPLICA_KEY_PREFIX}${accountId.length}/${accountId}/${documentId}`
}

function resolveInternedText(index, texts) {
  if (!Number.isSafeInteger(index) || index < 0 || index >= texts.length) return null
  return texts[index]
}

/**
 * Decodes the length-prefixed replica format written by `sync_codec.mbt`:
 * `loomark-replica\n<headerLen>\n<JSON header><concatenated interned texts>`
 *
 * Enforces key-to-header identity parity (`replica/<len>/<account_id>/<document_id>`)
 * matching production `sync_codec.mbt`.
 */
export function decodeStoredReplica(key, value) {
  if (typeof value !== "string" || !value.startsWith("loomark-replica\n")) return null
  const lengthStart = "loomark-replica\n".length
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
    || typeof header.state?.kind !== "string"
    || !Array.isArray(header.text_lengths)
    || !header.text_lengths.every((length) => Number.isSafeInteger(length) && length >= 0)
  ) return null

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
  const baselineKind = typeof baseline?.kind === "string" ? baseline.kind : null
  const baselineRevision =
    baselineKind === "present" && typeof baseline?.revision === "number"
      ? baseline.revision
      : 0
  const baselineText =
    baselineKind === "present"
      ? resolveInternedText(baseline?.text, texts)
      : null

  const phaseKind = typeof header.state.phase?.kind === "string"
    ? header.state.phase.kind
    : null
  const pendingOp = header.state.phase?.operation ?? header.state.operation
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
    pendingOperationKind,
    pendingOperationId,
    pendingBaseRevision,
    pendingOperationText,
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
 * operationIds into the model's `expect.state` observables while enforcing
 * protocol-level structural and cross-layer identity invariants.
 */
export function projectSyncState({
  planName,
  typedText,
  observedDocumentId,
  expectedNetworkPutCount,
  wireOperationIds,
  d1,
  records,
}) {
  const local = selectLocalDocument(records, d1.accountId, observedDocumentId ?? d1.documents[0]?.id)
  const replica = local.kind === "replica" ? local.replica : undefined

  if (d1.documents.length > 1) {
    throw new Error(`plan "${planName}": expected at most 1 live D1 document, found ${d1.documents.length}`)
  }
  const serverDoc = d1.documents.length === 1 ? d1.documents[0] : undefined

  // Cross-layer document identity: PUT URL <-> IndexedDB Replica <-> D1 Document <-> D1 Receipt.
  if (observedDocumentId && serverDoc && serverDoc.id !== observedDocumentId) {
    throw new Error(
      `plan "${planName}": server document id "${serverDoc.id}" does not match PUT document id "${observedDocumentId}"`,
    )
  }
  if (observedDocumentId && replica && replica.documentId !== observedDocumentId) {
    throw new Error(
      `plan "${planName}": replica document id "${replica.documentId}" does not match PUT document id "${observedDocumentId}"`,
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

  // Validate `Sending` pending operation completeness (mirrors production decoder & retry requirements).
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
      pendingOperation = true
    } else if (replica.pendingOperationId !== null || replica.pendingOperationKind !== null) {
      throw new Error(
        `plan "${planName}": non-Sending replica (phase=${replica.phaseKind}) unexpectedly carries a pending operation`,
      )
    }
  }

  const serverSaved = serverDoc !== undefined && serverDoc.text === typedText
  const serverRevision = serverDoc?.revision ?? 0

  // Sync completion requires durable Ready phase, baseline revision > 0, AND baseline text matching current/typed text.
  const clientAckRevision = replica?.baselineKind === "present" ? replica.baselineRevision : 0
  const clientAcknowledged =
    replica !== undefined
    && replica.stateKind === "live"
    && replica.phaseKind === "ready"
    && replica.baselineKind === "present"
    && replica.baselineRevision > 0
    && replica.baselineText === typedText
    && replica.baselineText === replica.currentText
    && replica.pendingOperationId === null

  // Verify wire, IndexedDB pendingOperationId, and D1 receipt operationIds independently.
  if (wireOperationIds.length < expectedNetworkPutCount) {
    throw new Error(
      `plan "${planName}": expected at least ${expectedNetworkPutCount} wire PUT operationId(s), observed ${wireOperationIds.length}`,
    )
  }
  const wireDistinct = new Set(wireOperationIds)
  const receiptDistinct = new Set(d1.receipts.map((r) => r.operationId))
  const crossLayerIds = new Set([...wireDistinct, ...receiptDistinct])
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
