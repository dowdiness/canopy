import type { VerissRepairFeedback, VerissVerifyOptions } from './veriss-gate.d.ts';

export interface VerissProofWitness {
  readonly code: string;
  readonly box: string | null;
  readonly range: { readonly min: number; readonly max: number } | null;
  readonly message: string;
}

export interface VerissLayoutProofCertificate {
  readonly status: string;
  readonly solver: string;
  readonly viewport: string;
  readonly cacheHit: boolean;
  readonly proofKey: string | null;
  readonly fontSha256: string;
  readonly attempts?: number;
  readonly repairedViolations?: number;
  readonly checkWidths: readonly number[];
  readonly witnesses: readonly VerissProofWitness[];
}

export interface VerissProofCache {
  get(key: string): VerissLayoutProofCertificate | undefined;
  set(key: string, certificate: VerissLayoutProofCertificate): void;
  has(key: string): boolean;
  clear(): void;
  stats(): { readonly hits: number; readonly misses: number; readonly size: number };
}

export interface CegisHistoryEntry {
  readonly attempt: number;
  readonly classification: string;
  readonly cacheHit: boolean;
  readonly proofKey: string | null;
  readonly witnessCount: number;
  readonly witnesses: readonly VerissProofWitness[];
}

export function createVerissProofCache(): VerissProofCache;

export function buildVerissRepairPrompt(input: {
  readonly fixture: Record<string, unknown>;
  readonly previousCandidateJson: string;
  readonly feedback: VerissRepairFeedback;
  readonly attempt: number;
}): string;

export function deterministicRepairCandidate<T extends Record<string, unknown>>(
  candidate: T,
  options?: { readonly selectionKey?: string },
): T | null;

export function verifyCandidateJsonWithCache(
  candidateJson: string,
  options?: {
    readonly proofCache?: VerissProofCache;
    readonly verissOptions?: VerissVerifyOptions;
    readonly subjectName?: string;
  },
): Promise<{
  readonly success: boolean;
  readonly classification: string;
  readonly layoutProof: VerissLayoutProofCertificate;
  readonly feedback: VerissRepairFeedback | null;
}>;

export function synthesizeVerifiedCandidate(options: {
  readonly fixture: Record<string, unknown>;
  readonly generateCandidate: (input: {
    readonly attempt: number;
    readonly prompt: string;
    readonly feedback: VerissRepairFeedback | null;
    readonly previousCandidateJson: string | null;
  }) => Promise<string | Record<string, unknown>> | string | Record<string, unknown>;
  readonly maxAttempts?: number;
  readonly proofCache?: VerissProofCache;
  readonly verissOptions?: VerissVerifyOptions;
  readonly allowDeterministicRepair?: boolean;
}): Promise<{
  readonly classification: string;
  readonly candidateJson?: string;
  readonly message?: string;
  readonly layoutProof: VerissLayoutProofCertificate | null;
  readonly repairHistory: readonly CegisHistoryEntry[];
  readonly [key: string]: unknown;
}>;
