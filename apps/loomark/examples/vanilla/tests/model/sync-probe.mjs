/**
 * Pure, browser-free IndexedDB replica decoder and model-state projection
 * shared between the Playwright E2E runner (`sync-model.ts`) and the
 * mutation test suite (`oracle-mutations.test.mjs`).
 */

export const REPLICA_KEY_PREFIX = "replica/"
export const SOURCE_KEY_PREFIX = "doc/"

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
 * Decodes the MoonBit `#derive(ToJson, FromJson)` `StoredDoc::Synced` record:
 * `["Synced", { id, text, changed_at, deleting, replica: { account, baseline, pending? } }]`
 *
 * Enforces key-to-record identity parity (`replica/<len>/<account>/<id>`)
 * and rejects legacy or malformed structures.
 */
export function decodeStoredReplica(key, value) {
  if (typeof value !== "string") return null
  let envelope
  try {
    envelope = JSON.parse(value)
  } catch {
    return null
  }
  if (!Array.isArray(envelope) || envelope.length !== 2 || envelope[0] !== "Synced") return null
  const parsed = envelope[1]
  if (
    !parsed
    || typeof parsed !== "object"
    || Array.isArray(parsed)
    || typeof parsed.id !== "string"
    || parsed.id.length === 0
    || typeof parsed.text !== "string"
    || !isValidChangeTime(parsed.changed_at)
    || typeof parsed.deleting !== "boolean"
    || !parsed.replica
    || typeof parsed.replica !== "object"
    || Array.isArray(parsed.replica)
    || typeof parsed.replica.account !== "string"
    || parsed.replica.account.length === 0
  ) return null
  if ("operation" in parsed || "operation" in parsed.replica) return null

  const expectedKey = expectedReplicaKey(parsed.replica.account, parsed.id)
  const keyMatchesHeader = key === expectedKey

  let baselineKind = null
  let baselineRevision = 0
  let baselineText = null
  let baselineChangedAt = null
  const baseline = parsed.replica.baseline
  if (baseline === "Missing") {
    baselineKind = "missing"
  } else if (
    Array.isArray(baseline)
    && baseline.length === 4
    && baseline[0] === "Present"
    && typeof baseline[1] === "number"
    && Number.isSafeInteger(baseline[1])
    && baseline[1] >= 1
    && typeof baseline[2] === "string"
    && isValidChangeTime(baseline[3])
  ) {
    baselineKind = "present"
    baselineRevision = baseline[1]
    baselineText = baseline[2]
    baselineChangedAt = baseline[3]
  } else {
    return null
  }

  let phaseKind = "ready"
  let pendingOperationKind = null
  let pendingOperationId = null
  let pendingBaseRevision = null
  let pendingOperationText = null
  let pendingChangedAt = null
  const pending = parsed.replica.pending
  if (pending === undefined || pending === null) {
    phaseKind = "ready"
  } else if (
    pending
    && typeof pending === "object"
    && !Array.isArray(pending)
    && typeof pending.id === "string"
    && pending.id.length > 0
    && typeof pending.base_revision === "number"
    && Number.isSafeInteger(pending.base_revision)
    && pending.base_revision >= 0
  ) {
    phaseKind = "pending"
    pendingOperationId = pending.id
    pendingBaseRevision = pending.base_revision
    if (pending.content === "Delete") {
      pendingOperationKind = "delete"
    } else if (
      Array.isArray(pending.content)
      && pending.content.length === 3
      && pending.content[0] === "Save"
      && typeof pending.content[1] === "string"
      && isValidChangeTime(pending.content[2])
    ) {
      pendingOperationKind = "save"
      pendingOperationText = pending.content[1]
      pendingChangedAt = pending.content[2]
    } else {
      return null
    }
  } else {
    return null
  }

  return {
    key,
    expectedKey,
    keyMatchesHeader,
    accountId: parsed.replica.account,
    documentId: parsed.id,
    stateKind: parsed.deleting ? "deleting" : "live",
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
    currentText: parsed.deleting ? null : parsed.text,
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
      if (Array.isArray(parsed) && parsed[0] === "Local" && typeof parsed[1]?.text === "string") {
        sourceTexts.push(parsed[1].text)
      }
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
  // (mirrors `sync_codec.mbt` and server request_hash `[id, base_revision, text, changed_at]`).
  let pendingOperation = false
  if (replica) {
    if (replica.phaseKind === "pending") {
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
