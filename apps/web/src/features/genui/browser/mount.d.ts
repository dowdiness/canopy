import type * as CrdtGenui from '@moonbit/crdt-genui';
import type * as CrdtGenuiHarness from '@moonbit/crdt-genui-harness';
import type * as CrdtJsx from '@moonbit/crdt-jsx';
import type { MountedImperativeSession } from '../../../shared/route-lifecycle/browser/imperative-session';

export interface GenuiMountRuntime {
  loadJsx(): Promise<typeof CrdtJsx>;
  loadGenui(): Promise<typeof CrdtGenui>;
  loadGenuiHarness(): Promise<typeof CrdtGenuiHarness>;
  reportError?(error: unknown): void;
}

export function mountGenui(
  root?: Document | HTMLElement,
  restoredSnapshot?: unknown,
  runtime?: GenuiMountRuntime,
): MountedImperativeSession;
