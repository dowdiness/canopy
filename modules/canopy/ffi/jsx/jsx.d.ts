/**
 * Hand-authored TypeScript declarations for `@moonbit/crdt-jsx`.
 *
 * Export parity with `#export_name(...)` in `modules/canopy/ffi/jsx/*.mbt`
 * is verified by `scripts/check-export-manifest.mjs`.
 */

export interface ApiError {
  readonly code: string;
  readonly message: string;
}

export type DiagnosticSeverity = "error" | "warning";

export interface JsxDiagnostic {
  readonly code: string;
  readonly severity: DiagnosticSeverity;
  readonly line: number;
  readonly column: number;
  readonly spanStart: number;
  readonly spanEnd: number;
  readonly message: string;
  readonly path: string;
  readonly hint?: string;
}

export type VerificationMode = "strict" | "delta" | "streaming";

export interface PolicyTable {
  readonly allowedTags: readonly string[];
  readonly allowedAttrs: readonly string[];
  readonly urlAttrs: readonly string[];
  readonly allowedUrlSchemes: readonly string[];
  readonly allowRelativeUrls: boolean;
  readonly allowProtocolRelativeUrls: boolean;
  readonly allowDataAttrs: boolean;
  readonly allowExprAttrs: boolean;
  readonly allowExprChildren: boolean;
}

export type JsxAttrValue =
  | string
  | { readonly type: "expr-span"; readonly raw: string }
  | { readonly type: "bare" };

export interface JsxAttr {
  readonly name: string;
  readonly value: JsxAttrValue;
}

interface JsxProjNodeBase {
  readonly nodeId: number;
  readonly children: readonly JsxProjNode[];
}

export type JsxProjNode =
  | (JsxProjNodeBase & {
      readonly kindTag: "Root";
      readonly kind: { readonly tag: "Root"; readonly childrenCount: number };
    })
  | (JsxProjNodeBase & {
      readonly kindTag: "Fragment";
      readonly kind: {
        readonly tag: "Fragment";
        readonly childrenCount: number;
      };
    })
  | (JsxProjNodeBase & {
      readonly kindTag: "Element";
      readonly kind: {
        readonly tag: string;
        readonly attrs: readonly JsxAttr[];
        readonly childrenCount: number;
      };
    })
  | (JsxProjNodeBase & {
      readonly kindTag: "Text";
      readonly kind: { readonly tag: "Text"; readonly value: string };
    })
  | (JsxProjNodeBase & {
      readonly kindTag: "ExprSpan";
      readonly kind: { readonly tag: "ExprSpan"; readonly value: string };
    })
  | (JsxProjNodeBase & {
      readonly kindTag: "Error";
      readonly kind: { readonly tag: "Error"; readonly value: string };
    });

export type JsxKindTag = JsxProjNode["kindTag"];

export type JsxNodeKind = JsxProjNode["kind"];

export interface JsxTreeAttr {
  readonly name: string;
  readonly value: string;
}

export type JsxTreeNode =
  | { readonly kind: "text"; readonly value: string }
  | {
      readonly kind: "element";
      readonly tag: string;
      readonly attrs?: readonly JsxTreeAttr[];
      readonly children?: readonly JsxTreeNode[];
    };

export type ParseJsxResult =
  | {
      readonly success: true;
      readonly root: JsxProjNode;
      readonly diagnostics: readonly JsxDiagnostic[];
    }
  | { readonly success: false; readonly error: ApiError };

export interface JsxSessionSuccess {
  readonly success: true;
  readonly revision: number;
  readonly mountedIds: readonly number[];
  readonly diagnostics: readonly JsxDiagnostic[];
}

export interface JsxSessionFailure {
  readonly success: false;
  readonly error: ApiError;
  readonly revision?: number;
  readonly mountedIds?: readonly number[];
  readonly diagnostics?: readonly JsxDiagnostic[];
}

export type JsxSessionResult = JsxSessionSuccess | JsxSessionFailure;

export type JsxSessionSnapshot =
  | {
      readonly closed: false;
      readonly revision: number;
      readonly mountedIds: readonly number[];
    }
  | { readonly closed: true };

export interface JsxSession {
  render(source: string): JsxSessionResult;
  commitTree(baseRevision: number, tree: JsxTreeNode): JsxSessionResult;
  inspect(): JsxSessionSnapshot;
  close(): void;
}

export interface CreateSessionOptions {
  readonly source: string;
  readonly container: Element;
  readonly policy?: Partial<PolicyTable>;
  readonly mode?: VerificationMode;
}

export type CreateSessionResult =
  | {
      readonly success: true;
      readonly session: JsxSession;
      readonly revision: number;
      readonly mountedIds: readonly number[];
      readonly diagnostics: readonly JsxDiagnostic[];
    }
  | {
      readonly success: false;
      readonly error: ApiError;
      readonly diagnostics?: readonly JsxDiagnostic[];
    };

export function parseJsx(source: string): ParseJsxResult;

export function createSession(
  options: CreateSessionOptions,
): CreateSessionResult;
