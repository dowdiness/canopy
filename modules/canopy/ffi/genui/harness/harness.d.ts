/**
 * Hand-authored TypeScript declarations for `@moonbit/crdt-genui-harness`.
 *
 * Export parity with `#export_name(...)` in
 * `modules/canopy/ffi/genui/harness/*.mbt` is verified by
 * `scripts/check-export-manifest.mjs`.
 */

import type {
  ApiError,
  JsxSession,
  JsxSessionFailure,
  JsxSessionResult,
  JsxSessionSuccess,
} from "../../jsx/jsx.d.ts";
import type { GenUiCapabilities } from "../genui.d.ts";

export type {
  ApiError,
  GenUiCapabilities,
  JsxSession,
  JsxSessionFailure,
  JsxSessionResult,
  JsxSessionSuccess,
};

export type ActionResult =
  | { readonly success: true }
  | { readonly success: false; readonly error: ApiError };

export type AsyncTransition =
  | { readonly kind: "started"; readonly generationId: number }
  | {
      readonly kind: "chunk_accepted" | "duplicate_chunk";
      readonly sequence: number;
    }
  | {
      readonly kind:
        | "finalized"
        | "dry_run_started"
        | "apply_started"
        | "cancelled"
        | "aborted";
    }
  | { readonly kind: "committed"; readonly revision: number }
  | {
      readonly kind: "rejected" | "failed" | "ignored";
      readonly reason: string;
    };

export type TransitionResult =
  | { readonly success: true; readonly transition: AsyncTransition }
  | { readonly success: false; readonly error: ApiError };

export type AsyncDriverStatsResult =
  | {
      readonly success: true;
      readonly abortObserved: boolean;
      readonly commitCount: number;
    }
  | { readonly success: false; readonly error: ApiError };

export interface QueueChunkOptions {
  readonly generationId: number;
  readonly baseRevision: number;
  readonly sequence: number;
  readonly payload: string;
}

export interface QueueFinalOptions {
  readonly generationId: number;
  readonly baseRevision: number;
  readonly sequence: number;
}

export interface QueueFailureOptions {
  readonly generationId: number;
  readonly baseRevision: number;
  readonly sequence: number;
  readonly code: string;
  readonly message: string;
}

export interface CreateProviderOptions {
  readonly generationId: number;
  readonly baseRevision: number;
  readonly sequence: number;
}

export interface AsyncProvider {
  wait(): Promise<TransitionResult>;
  resolve(payload: string): ActionResult;
  reject(code: string, message: string): ActionResult;
  abort(): ActionResult;
}

export type CreateProviderResult =
  | { readonly success: true; readonly provider: AsyncProvider }
  | { readonly success: false; readonly error: ApiError };

export interface AsyncDriver {
  queueChunk(options: QueueChunkOptions): ActionResult;
  queueFinal(options: QueueFinalOptions): ActionResult;
  queueFailure(options: QueueFailureOptions): ActionResult;
  waitNext(): Promise<TransitionResult>;
  resolveCurrent(): ActionResult;
  resolveNext(): Promise<TransitionResult>;
  cancel(): TransitionResult;
  restart(baseRevision: number): TransitionResult;
  commit(capabilities: GenUiCapabilities): JsxSessionResult;
  stats(): AsyncDriverStatsResult;
  close(): void;
  createProvider(options: CreateProviderOptions): CreateProviderResult;
}

export interface CreateAsyncDriverOptions {
  readonly session: JsxSession;
  readonly baseRevision: number;
}

export type CreateAsyncDriverResult =
  | {
      readonly success: true;
      readonly driver: AsyncDriver;
      readonly generationId: number;
      readonly revision: number;
    }
  | { readonly success: false; readonly error: ApiError };

export type FeasibilityScalar = string | number | boolean | null;

export interface FeasibilityDatasetRow {
  readonly stableKey: string;
  readonly values: readonly (readonly [string, FeasibilityScalar])[];
}

export type FeasibilitySourceFormat =
  | "json-array"
  | "json-nested-items"
  | "restricted-csv";

export interface FeasibilityDataset {
  readonly schemaVersion: 1;
  readonly caseId: string;
  readonly sourceFormat: FeasibilitySourceFormat;
  readonly binding: string;
  readonly selectionKey: string;
  readonly fields: readonly string[];
  readonly rows: readonly FeasibilityDatasetRow[];
  readonly taskValue: FeasibilityScalar;
}

export type FeasibilityFilterOperator =
  | "equals"
  | "not_equals"
  | "contains"
  | "greater_than"
  | "less_than";

export type FeasibilityAggregation =
  | "count"
  | "sum"
  | "average"
  | "minimum"
  | "maximum";

export interface FeasibilitySummary {
  readonly field: string;
  readonly aggregation: FeasibilityAggregation;
  readonly value: number | null;
}

export type FeasibilitySafeNode =
  | { readonly type: "stack"; readonly children: readonly FeasibilitySafeNode[] }
  | { readonly type: "panel"; readonly children: readonly FeasibilitySafeNode[] }
  | { readonly type: "text"; readonly value: string };

export interface FeasibilityEvidence {
  readonly schemaVersion: 1;
  readonly caseId: string;
  readonly sourceFormat: FeasibilitySourceFormat;
  readonly binding: string;
  readonly filter: {
    readonly field: string;
    readonly operator: FeasibilityFilterOperator;
    readonly value: FeasibilityScalar;
  };
  readonly projectedFields: readonly string[];
  readonly matchedStableKeys: readonly string[];
  readonly summary: FeasibilitySummary;
  readonly safeOutputSha256: string;
}

export interface FeasibilityRubricResult {
  readonly passed: boolean;
  readonly reasons: readonly string[];
}

export type FeasibilityPreparationErrorClassification =
  | "invalid_options"
  | "candidate_decode_error"
  | "capability_decode_error"
  | "candidate_validation_error"
  | "dataset_decode_error"
  | "materialization_error";

export interface EvaluateFeasibilityOptions {
  readonly rawCandidate: string;
  readonly capabilities: GenUiCapabilities;
  readonly dataset: FeasibilityDataset;
}

export interface CommitFeasibilityOptions extends EvaluateFeasibilityOptions {
  readonly session: JsxSession;
  readonly baseRevision: number;
}

interface FeasibilityPreparedPayload {
  readonly evidence: FeasibilityEvidence;
  readonly rubric: FeasibilityRubricResult;
  readonly safeOutput: FeasibilitySafeNode;
  readonly safeOutputSha256: string;
}

export type FeasibilityResult =
  | (FeasibilityPreparedPayload & {
      readonly success: true;
      readonly classification: "success";
    })
  | (FeasibilityPreparedPayload & {
      readonly success: false;
      readonly classification: "rubric_failure";
      readonly error: ApiError;
    })
  | {
      readonly success: false;
      readonly classification: FeasibilityPreparationErrorClassification;
      readonly error: ApiError;
    };

export type FeasibilityCommitResult =
  | (FeasibilityPreparedPayload & {
      readonly success: true;
      readonly classification: "success";
      readonly session: JsxSessionSuccess;
    })
  | (FeasibilityPreparedPayload & {
      readonly success: false;
      readonly classification: "replay_mismatch" | "commit_failure";
      readonly error: ApiError;
      readonly session: JsxSessionFailure;
    })
  | (FeasibilityPreparedPayload & {
      readonly success: false;
      readonly classification: "rubric_failure";
      readonly error: ApiError;
    })
  | {
      readonly success: false;
      readonly classification: FeasibilityPreparationErrorClassification;
      readonly error: ApiError;
    };

export function createAsyncDriver(
  options: CreateAsyncDriverOptions,
): CreateAsyncDriverResult;

export function evaluateFeasibility(
  options: EvaluateFeasibilityOptions,
): FeasibilityResult;

export function commitFeasibility(
  options: CommitFeasibilityOptions,
): FeasibilityCommitResult;
