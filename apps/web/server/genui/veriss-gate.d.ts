import type { FeasibilitySafeNode } from '@moonbit/crdt-genui-harness';

export const VERISS_GATE_VERSION: string;
export const DEFAULT_FONT_FAMILY: string;

export interface VerissViewportSpec {
  readonly min: number;
  readonly max: number;
  readonly height: {
    readonly min: number;
    readonly max: number;
  };
}

export const DEFAULT_GENUI_VIEWPORT: VerissViewportSpec;

export interface CandidateAttribute {
  readonly name: string;
  readonly value: string;
}

export interface GenerativeUiCandidateNode {
  readonly type: 'component';
  readonly name: 'stack' | 'panel' | 'text' | 'table' | 'column' | 'filter' | 'summary';
  readonly attributes?: readonly CandidateAttribute[];
  readonly children?: readonly GenerativeUiCandidateNode[];
}

export interface LoweringOptions {
  readonly subjectName?: string;
  readonly title?: string;
  readonly fontFamily?: string;
  readonly productionCss?: string;
  readonly stylesUrl?: string | URL;
  readonly minColumnWidthPx?: number;
}

export interface LoweredVerissInput {
  readonly subjectName: string;
  readonly fontFamily: string;
  readonly html: string;
  readonly css: string;
  readonly boxes: Record<string, Record<string, unknown>>;
  readonly targetIds: readonly string[];
}

export interface VerissVerifyOptions extends LoweringOptions {
  readonly viewport?: VerissViewportSpec;
  readonly verifyWithZ3?: boolean;
  readonly textMetrics?: unknown;
  readonly fontFile?: string;
}

export interface VerissDiagnostic {
  readonly code: string;
  readonly severity?: string;
  readonly message: string;
  readonly box?: string;
  readonly range?: { readonly min: number; readonly max: number };
}

export interface VerissWarning {
  readonly rule: string;
  readonly message: string;
}

export interface VerissRepairFeedback {
  readonly classification: string;
  readonly issueCount: number;
  readonly issues: readonly string[];
  readonly promptInstruction: string;
}

export type VerissGateResult =
  | {
      readonly success: true;
      readonly classification: 'verified';
      readonly status: 'verified';
      readonly fontSha256: string;
      readonly diagnostics: readonly VerissDiagnostic[];
      readonly a11yWarnings: readonly VerissWarning[];
      readonly integrityWarnings: readonly VerissWarning[];
      readonly report: unknown;
      readonly z3: unknown | null;
    }
  | {
      readonly success: false;
      readonly classification: 'layout_violation' | 'layout_unknown';
      readonly status: string;
      readonly fontSha256: string;
      readonly diagnostics: readonly VerissDiagnostic[];
      readonly a11yWarnings: readonly VerissWarning[];
      readonly integrityWarnings: readonly VerissWarning[];
      readonly report: unknown | null;
      readonly z3: unknown | null;
    }
  | {
      readonly success: false;
      readonly classification: 'invalid_input';
      readonly error: {
        readonly code: 'InvalidVerissInput' | 'LoweringError';
        readonly message: string;
      };
    };

export function resolveDefaultFontPath(): string;
export function loadGenUiTextMetrics(options?: {
  readonly family?: string;
  readonly fontFile?: string;
}): Promise<unknown>;
export function loadProductionGenUiCss(stylesUrl?: string | URL): string;
export function composeVerissCss(options?: {
  readonly productionCss?: string;
  readonly stylesUrl?: string | URL;
  readonly fontFamily?: string;
  readonly minColumnWidthPx?: number;
}): string;
export function extractFontSha256(resolvedBoxes: Record<string, unknown> | null | undefined): string;
export function buildProofCacheKey(input: {
  readonly safeOutputSha256: string;
  readonly css: string;
  readonly fontSha256?: string;
  readonly viewport?: VerissViewportSpec;
}): string;
export function lowerSafeNodeToVerissInput(
  safeNode: FeasibilitySafeNode,
  options?: LoweringOptions,
): LoweredVerissInput;
export function lowerCandidateToVerissInput(
  candidate: GenerativeUiCandidateNode,
  options?: LoweringOptions,
): LoweredVerissInput;
export function formatVerissRepairFeedback(
  result: VerissGateResult | null | undefined,
): VerissRepairFeedback | null;
export function extractPlaywrightCheckWidths(
  report: unknown,
  diff?: { readonly shots?: readonly { readonly width: number; readonly height: number }[] } | null,
  options?: { readonly boundaryWidths?: readonly number[] },
): number[];
export function diffGenUiStyles(
  loweredInput: LoweredVerissInput,
  options?: {
    readonly beforeCss?: string;
    readonly afterCss?: string;
    readonly targets?: readonly string[];
    readonly viewport?: { readonly min: number; readonly max: number; readonly height: number };
    readonly textMetrics?: unknown;
    readonly fontFile?: string;
  },
): Promise<{
  readonly status: 'equal' | 'changed' | 'unknown';
  readonly changes: readonly unknown[];
  readonly shots: readonly { readonly width: number; readonly height: number }[];
  readonly reasons: readonly string[];
}>;
export function verifyGenUiLayout(
  loweredInput: LoweredVerissInput,
  options?: VerissVerifyOptions,
): Promise<VerissGateResult>;
export function verifySafeNodeLayout(
  safeNode: FeasibilitySafeNode,
  options?: VerissVerifyOptions,
): Promise<VerissGateResult>;
export function verifyCandidateLayout(
  candidate: GenerativeUiCandidateNode,
  options?: VerissVerifyOptions,
): Promise<VerissGateResult>;
