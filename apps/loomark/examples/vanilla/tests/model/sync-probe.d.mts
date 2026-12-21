export const REPLICA_KEY_PREFIX: string
export const REPLICA_FRAME_PREFIX: string
export const SOURCE_KEY_PREFIX: string

export interface StoredReplica {
  key: string
  expectedKey: string
  keyMatchesHeader: boolean
  accountId: string
  documentId: string
  stateKind: string
  phaseKind: string | null
  baselineKind: string | null
  baselineRevision: number
  baselineText: string | null
  baselineChangedAt: number | null
  pendingOperationKind: string | null
  pendingOperationId: string | null
  pendingBaseRevision: number | null
  pendingOperationText: string | null
  pendingChangedAt: number | null
  currentText: string | null
}

export type LocalDocumentStorage =
  | { kind: "replica"; replica: StoredReplica }
  | { kind: "source"; texts: string[] }

export interface ObservedPut {
  documentId: string
  operationId: string
  baseRevision: number
  text: string
  changedAt: number
}

export interface WorkerStateSnapshot {
  accountId: string
  documents: Array<{ id: string; revision: number; text: string }>
  receipts: Array<{ operationId: string; documentId: string; revision: number }>
}

export interface StoreRecord {
  key: unknown
  value: unknown
}

export type ProjectedSyncState = {
  serverSaved: boolean
  serverRevision: number
  receiptCount: number
  clientAckRevision: number
  clientAcknowledged: boolean
  pendingOperation: boolean
  distinctOperationIds: number
}

export function expectedReplicaKey(accountId: string, documentId: string): string
export function decodeStoredReplica(key: string, value: unknown): StoredReplica | null
export function selectLocalDocument(
  records: readonly StoreRecord[],
  accountId: string,
  documentId?: string,
): LocalDocumentStorage

export function projectSyncState(input: {
  planName: string
  typedText: string
  expectedNetworkPutCount: number
  observedPuts: readonly ObservedPut[]
  d1: WorkerStateSnapshot
  records: readonly StoreRecord[]
}): ProjectedSyncState
