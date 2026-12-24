'use client';

import {
  createContext,
  type ReactNode,
  startTransition,
  useCallback,
  useContext,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import { useRouter } from 'waku/router/client';
import { demoIdForPath, type DemoId } from '../../catalog/demo-catalog';
import {
  createLifecycleState,
  type LifecycleDecision,
  type LifecycleEvent,
  type LifecycleHref,
  reduceLifecycle,
  type RouteFailure,
} from '../core/reducer';
import { NavigationFailureAlert } from './common-states';
import { applyFocusDecision } from './focus-manager';
import type { MountedImperativeSession } from './imperative-session';
import { recoverPreCommitNavigation } from './navigation-recovery';
import { RouteRenderBoundary } from './route-render-boundary';

interface RouteLocation {
  readonly path: string;
  readonly query: string;
  readonly hash: string;
}

interface RegisteredSurface {
  readonly container: HTMLElement;
  readonly session: MountedImperativeSession;
}

interface RegisteredReactRoute {
  snapshot(): unknown;
  restoreFocus(token: string): boolean;
}

interface RouteLifecycleContextValue {
  readonly registerSurface: (
    demoId: DemoId,
    surface: RegisteredSurface,
  ) => () => void;
  readonly snapshotForMount: (demoId: DemoId) => unknown;
  readonly registerReactRoute: (
    demoId: DemoId,
    route: RegisteredReactRoute,
  ) => () => void;
  readonly mountRevision: number;
  readonly forget: (demoId: DemoId) => void;
  readonly navigate: (to: LifecycleHref) => void;
  readonly back: () => void;
  readonly forward: () => void;
}

const RouteLifecycleContext = createContext<RouteLifecycleContextValue | null>(null);
const DEFAULT_ROUTE_ERROR_MESSAGE = 'This demo could not be displayed.';
const PRE_COMMIT_ERROR_MESSAGE = 'The demo could not be loaded.';
const SCROLL_STATE_KEY = '__canopyScrollY';

function safeFocusToken(surface: RegisteredSurface | undefined): string | null {
  if (surface === undefined) return null;
  const active = document.activeElement;
  if (!(active instanceof HTMLElement) || !surface.container.contains(active)) return null;
  return active.closest<HTMLElement>('[data-route-focus]')?.dataset.routeFocus ?? null;
}

function routeFromUrl(url: URL): RouteLocation {
  return {
    path: url.pathname,
    query: new URLSearchParams(url.search).toString(),
    hash: url.hash,
  };
}

function routeFromHref(href: string): RouteLocation {
  return routeFromUrl(new URL(href, window.location.href));
}

function isSameRoute(a: RouteLocation, b: RouteLocation): boolean {
  return a.path === b.path && a.query === b.query && a.hash === b.hash;
}

function saveCurrentScrollPosition(): void {
  const state = window.history.state;
  const nextState = typeof state === 'object' && state !== null
    ? { ...state, [SCROLL_STATE_KEY]: window.scrollY }
    : { [SCROLL_STATE_KEY]: window.scrollY };
  window.history.replaceState(nextState, '', window.location.href);
}

function readSavedScrollPosition(): number | null {
  const state: unknown = window.history.state;
  if (typeof state !== 'object' || state === null || !(SCROLL_STATE_KEY in state)) {
    return null;
  }
  const value = (state as Record<string, unknown>)[SCROLL_STATE_KEY];
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

export function RouteLifecycleProvider({ children }: { readonly children: ReactNode }) {
  const router = useRouter();
  const routerRef = useRef(router);
  routerRef.current = router;
  const disposedRef = useRef(false);
  const lifecycle = useRef(createLifecycleState(demoIdForPath(router.path)));
  const surfaces = useRef(new Map<DemoId, RegisteredSurface>());
  const reactRoutes = useRef(new Map<DemoId, RegisteredReactRoute>());
  const nextMode = useRef<'push' | 'pop'>('push');
  const headingBeforeNavigation = useRef<HTMLElement | null>(null);
  const pendingPreCommitFailure = useRef<LifecycleHref | null>(null);
  const committedRoute = useRef<RouteLocation | null>(null);
  const pendingRestoreScroll = useRef<number | null>(null);
  const [preCommitError, setPreCommitError] = useState<RouteFailure | null>(null);
  const [ready, setReady] = useState(false);
  const [mountRevision, setMountRevision] = useState(0);
  const [boundaryRevision, setBoundaryRevision] = useState(0);
  const [recoveryTick, setRecoveryTick] = useState(0);
  const [routeErrorMessage, setRouteErrorMessage] = useState(DEFAULT_ROUTE_ERROR_MESSAGE);

  function executeDecisions(decisions: readonly LifecycleDecision[]): void {
    for (const decision of decisions) {
      if (decision.type === 'dispose-surface') {
        surfaces.current.get(decision.demoId)?.session.dispose();
      } else if (decision.type === 'show-route-error') {
        setRouteErrorMessage(decision.message);
      } else if (decision.type === 'navigate') {
        if (decision.mode === 'push') {
          pendingRestoreScroll.current = null;
          saveCurrentScrollPosition();
          const targetRoute = routeFromHref(decision.to);
          handleStart(targetRoute);
          void routerRef.current.push(decision.to).then(
            () => {
              if (disposedRef.current) return;
              const current: RouteLocation = {
                path: routerRef.current.path,
                query: routerRef.current.query,
                hash: routerRef.current.hash,
              };
              if (lifecycle.current.pending !== null && isSameRoute(current, targetRoute)) {
                commitRoute(current);
              }
            },
            () => {
              if (disposedRef.current) return;
              recoverPreCommitNavigation(routerRef.current, () => {
                pendingPreCommitFailure.current = decision.to;
              });
            },
          );
        } else if (decision.mode === 'back') {
          routerRef.current.back();
        } else {
          routerRef.current.forward();
        }
      } else if (decision.type === 'focus-route') {
        let attempts = 0;
        const focusCommittedRoute = () => {
          const heading = document.querySelector<HTMLElement>('[data-route-heading]');
          if (heading === headingBeforeNavigation.current && attempts < 60) {
            attempts += 1;
            requestAnimationFrame(focusCommittedRoute);
            return;
          }
          const activeDemo = lifecycle.current.activeDemo;
          const session = activeDemo === null
            ? undefined
            : surfaces.current.get(activeDemo)?.session ?? reactRoutes.current.get(activeDemo);
          if (pendingRestoreScroll.current !== null) {
            const top = pendingRestoreScroll.current;
            pendingRestoreScroll.current = null;
            window.scrollTo({ left: 0, top, behavior: 'instant' });
          }
          applyFocusDecision(decision, {
            document,
            ...(session === undefined ? {} : { session }),
          });
          headingBeforeNavigation.current = null;
        };
        requestAnimationFrame(focusCommittedRoute);
      } else if (decision.type === 'announce-navigation-error') {
        setPreCommitError({
          phase: 'pre-commit',
          message: decision.message,
          retryHref: decision.retryHref,
        });
      } else if (decision.type === 'mount-surface') {
        setMountRevision((revision) => revision + 1);
      }
    }
  }

  function dispatch(event: LifecycleEvent): void {
    const result = reduceLifecycle(lifecycle.current, event);
    lifecycle.current = result.state;
    if (result.state.error?.phase !== 'pre-commit') setPreCommitError(null);
    executeDecisions(result.decisions);
  }

  function handleStart(route: RouteLocation): void {
    headingBeforeNavigation.current = document.querySelector<HTMLElement>('[data-route-heading]');
    const sourceDemo = lifecycle.current.activeDemo;
    const surface = sourceDemo === null ? undefined : surfaces.current.get(sourceDemo);
    let source: Extract<LifecycleEvent, { type: 'navigation-started' }>['source'];
    if (sourceDemo !== null && surface !== undefined) {
      source = {
        demoId: sourceDemo,
        snapshot: surface.session.snapshot(),
        focusToken: safeFocusToken(surface),
      };
    } else if (sourceDemo !== null) {
      const reactRoute = reactRoutes.current.get(sourceDemo);
      if (reactRoute !== undefined) {
        const active = document.activeElement;
        source = {
          demoId: sourceDemo,
          snapshot: reactRoute.snapshot(),
          focusToken: active instanceof HTMLElement
            ? active.closest<HTMLElement>('[data-route-focus]')?.dataset.routeFocus ?? null
            : null,
        };
      }
    }
    dispatch({
      type: 'navigation-started',
      mode: nextMode.current,
      to: route.path,
      destination: demoIdForPath(route.path),
      ...(source === undefined ? {} : { source }),
    });
    nextMode.current = 'push';
  }

  function commitRoute(route: RouteLocation): void {
    dispatch({
      type: 'navigation-committed',
      destination: demoIdForPath(route.path),
      fragment: route.hash.startsWith('#') ? route.hash.slice(1) : null,
    });
    const failedTarget = pendingPreCommitFailure.current;
    if (failedTarget !== null) {
      pendingPreCommitFailure.current = null;
      dispatch({
        type: 'navigation-failed',
        message: PRE_COMMIT_ERROR_MESSAGE,
        retryHref: failedTarget,
      });
      setBoundaryRevision((revision) => revision + 1);
    }
  }

  const handlersRef = useRef({ handleStart, commitRoute });
  handlersRef.current = { handleStart, commitRoute };

  useLayoutEffect(() => {
    disposedRef.current = false;

    const handlePopState = () => {
      nextMode.current = 'pop';
      const nextRoute = routeFromUrl(new URL(window.location.href));
      pendingRestoreScroll.current = nextRoute.hash === ''
        ? readSavedScrollPosition()
        : null;
      handlersRef.current.handleStart(nextRoute);
      if (
        pendingPreCommitFailure.current !== null &&
        committedRoute.current !== null &&
        isSameRoute(committedRoute.current, nextRoute)
      ) {
        startTransition(() => {
          setRecoveryTick((tick) => tick + 1);
        });
      }
    };

    window.addEventListener('popstate', handlePopState);
    setReady(true);
    return () => {
      disposedRef.current = true;
      window.removeEventListener('popstate', handlePopState);
      for (const surface of surfaces.current.values()) surface.session.dispose();
      surfaces.current.clear();
      reactRoutes.current.clear();
    };
  }, []);

  useLayoutEffect(() => {
    const current: RouteLocation = {
      path: router.path,
      query: router.query,
      hash: router.hash,
    };
    if (committedRoute.current === null) {
      committedRoute.current = current;
      return;
    }
    if (isSameRoute(committedRoute.current, current)) return;
    committedRoute.current = current;
    if (
      pendingPreCommitFailure.current !== null &&
      routeFromHref(pendingPreCommitFailure.current).path === current.path
    ) {
      return;
    }
    handlersRef.current.commitRoute(current);
  }, [router.path, router.query, router.hash]);

  useLayoutEffect(() => {
    if (recoveryTick === 0 || disposedRef.current || pendingPreCommitFailure.current === null) {
      return;
    }
    const restored = routeFromUrl(new URL(window.location.href));
    // React can show the failed destination in the same commit as this tick.
    // Remounting then would fail again, so leave it to the return's own commit.
    if (committedRoute.current === null || !isSameRoute(committedRoute.current, restored)) return;
    handlersRef.current.commitRoute(restored);
  }, [recoveryTick]);

  const registerSurface = useCallback((demoId: DemoId, surface: RegisteredSurface) => {
    surfaces.current.get(demoId)?.session.dispose();
    surfaces.current.set(demoId, surface);
    return () => {
      if (surfaces.current.get(demoId) !== surface) return;
      surface.session.dispose();
      surfaces.current.delete(demoId);
    };
  }, []);

  const snapshotForMount = useCallback((demoId: DemoId) => {
    const snapshot = lifecycle.current.snapshots[demoId];
    return snapshot === undefined ? undefined : structuredClone(snapshot.value);
  }, []);

  const registerReactRoute = useCallback((demoId: DemoId, route: RegisteredReactRoute) => {
    reactRoutes.current.set(demoId, route);
    return () => {
      if (reactRoutes.current.get(demoId) === route) reactRoutes.current.delete(demoId);
    };
  }, []);

  const actions = useMemo<RouteLifecycleContextValue>(() => ({
    registerSurface,
    snapshotForMount,
    registerReactRoute,
    mountRevision,
    forget: (demoId) => dispatch({ type: 'forget', demoId }),
    navigate: (to) => dispatch({ type: 'navigation-requested', mode: 'push', to }),
    back: () => dispatch({ type: 'navigation-requested', mode: 'back' }),
    forward: () => dispatch({ type: 'navigation-requested', mode: 'forward' }),
  // `dispatch` is a ref-backed command boundary and intentionally not memoized.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }), [mountRevision, registerReactRoute, registerSurface, snapshotForMount]);

  const reportRenderFailure = useCallback(() => {
    if (lifecycle.current.pending !== null) return;
    const demoId = lifecycle.current.activeDemo;
    if (demoId === null) return;
    dispatch({
      type: 'render-failed',
      demoId,
      message: DEFAULT_ROUTE_ERROR_MESSAGE,
    });
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const retryRender = useCallback(() => {
    dispatch({ type: 'retry' });
    setRouteErrorMessage(DEFAULT_ROUTE_ERROR_MESSAGE);
    setBoundaryRevision((revision) => revision + 1);
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  return (
    <RouteLifecycleContext.Provider value={actions}>
      <div data-route-lifecycle-ready={ready ? 'true' : 'false'}>
        {preCommitError?.phase === 'pre-commit' ? (
          <NavigationFailureAlert
            message={preCommitError.message}
            retryHref={preCommitError.retryHref}
            onRetry={() => dispatch({ type: 'retry' })}
          />
        ) : null}
        <RouteRenderBoundary
          key={boundaryRevision}
          message={routeErrorMessage}
          onError={reportRenderFailure}
          onRetry={retryRender}
        >
          {children}
        </RouteRenderBoundary>
      </div>
    </RouteLifecycleContext.Provider>
  );
}

export function useRouteLifecycle(): RouteLifecycleContextValue {
  const value = useContext(RouteLifecycleContext);
  if (value === null) throw new Error('Route lifecycle context is unavailable');
  return value;
}

export function useRouteSnapshot<Snapshot>(
  demoId: DemoId,
  adapter: {
    readonly snapshot: () => Snapshot;
    readonly restoreFocus: (token: string) => boolean;
  },
): Snapshot | undefined {
  const lifecycle = useRouteLifecycle();
  const adapterRef = useRef(adapter);
  adapterRef.current = adapter;
  const restored = useRef<Snapshot | undefined>(
    lifecycle.snapshotForMount(demoId) as Snapshot | undefined,
  );

  useLayoutEffect(
    () => lifecycle.registerReactRoute(demoId, {
      snapshot: () => adapterRef.current.snapshot(),
      restoreFocus: (token) => adapterRef.current.restoreFocus(token),
    }),
    [demoId, lifecycle.registerReactRoute],
  );
  return restored.current;
}
