/**
 * Hand-authored TypeScript declarations for `@moonbit/crdt-genui`.
 *
 * Export parity with `#export_name(...)` in `modules/canopy/ffi/genui/*.mbt`
 * is verified by `scripts/check-export-manifest.mjs`.
 */

import type {
  ApiError,
  JsxSession,
  JsxSessionFailure,
  JsxSessionResult,
  JsxSessionSuccess,
} from "../jsx/jsx.d.ts";

export type {
  ApiError,
  JsxSession,
  JsxSessionFailure,
  JsxSessionResult,
  JsxSessionSuccess,
};

export type GenUiFilterOperator = "eq" | "neq" | "contains" | "gt" | "lt";

export type GenUiAggregation = "count" | "sum" | "average" | "min" | "max";

export interface GenUiBindingCapability {
  readonly name: string;
  readonly fields: readonly string[];
  readonly selectionKeys: readonly string[];
}

export interface GenUiCapabilities {
  readonly bindings: readonly GenUiBindingCapability[];
  readonly filterOperators: readonly GenUiFilterOperator[];
  readonly aggregations: readonly GenUiAggregation[];
}

export interface ReplayCandidateOptions {
  readonly session: JsxSession;
  readonly baseRevision: number;
  readonly chunks: readonly string[];
  readonly capabilities: GenUiCapabilities;
}

export function replayCandidate(
  options: ReplayCandidateOptions,
): JsxSessionResult;
