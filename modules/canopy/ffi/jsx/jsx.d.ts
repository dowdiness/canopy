/**
 * Hand-authored TypeScript declarations for `@moonbit/crdt-jsx`.
 *
 * Keep exports aligned with `#export_name(...)` attributes in
 * `modules/canopy/ffi/jsx/*.mbt`.
 */

export interface ApiError {
  readonly code: string;
  readonly message: string;
}

export type JsxAttrValue =
  | string
  | { readonly type: "expr-span"; readonly raw: string }
  | { readonly type: "bare" };

export interface JsxAttr {
  readonly name: string;
  readonly value: JsxAttrValue;
}

export type JsxNodeKind =
  | { readonly tag: "Root" | "Fragment"; readonly childrenCount: number }
  | {
      readonly tag: string;
      readonly attrs: JsxAttr[];
      readonly childrenCount: number;
    }
  | { readonly tag: "Text" | "ExprSpan" | "Error"; readonly value: string };

export interface JsxProjNode {
  readonly nodeId: number;
  readonly kindTag: string;
  readonly kind: JsxNodeKind;
  readonly children: JsxProjNode[];
}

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
      readonly diagnostics: string[];
    }
  | { readonly success: false; readonly error: ApiError };

export type JsxSessionResult =
  | {
      readonly success: true;
      readonly revision: number;
      readonly mountedIds: number[];
      readonly diagnostics: string[];
    }
  | {
      readonly success: false;
      readonly error: ApiError;
      readonly revision?: number;
      readonly mountedIds?: number[];
      readonly diagnostics?: string[];
    };

export type JsxSessionSnapshot =
  | {
      readonly closed: false;
      readonly revision: number;
      readonly mountedIds: number[];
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
}

export type CreateSessionResult =
  | {
      readonly success: true;
      readonly session: JsxSession;
      readonly revision: number;
      readonly mountedIds: number[];
      readonly diagnostics: string[];
    }
  | {
      readonly success: false;
      readonly error: ApiError;
      readonly diagnostics?: string[];
    };

export function parseJsx(source: string): ParseJsxResult;

export function createSession(
  options: CreateSessionOptions,
): CreateSessionResult;
