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
  type CompatibilityRedirectDecision,
  type CompatibilityRedirectEvent,
  type CompatibilityRoute,
  createCompatibilityRedirectState,
  reduceCompatibilityRedirect,
} from '../core/compatibility-redirect';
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

function safeFocusToken(surface: RegisteredSurface | undefined): string | null {
  if (surface === undefined) return null;
  const active = document.activeElement;
  if (!(active instanceof HTMLElement) || !surface.container.contains(active)) return null;
  return active.closest<HTMLElement>('[data-route-focus]')?.dataset.routeFocus ?? null;
}

function routeFromUrl(url: URL): CompatibilityRoute {
  return {
    path: url.pathname,
    query: new URLSearchParams(url.search).toString(),
    hash: url.hash,
  };
}

function routeFromHref(href: string): CompatibilityRoute {
  return routeFromUrl(new URL(href, window.location.href));
}

function isSameRoute(a: CompatibilityRoute, b: CompatibilityRoute): boolean {
  return a.path === b.path && a.query === b.query && a.hash === b.hash;
}

function routeKey(route: CompatibilityRoute): string {
  return `${route.path}?${route.query}#${route.hash}`;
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
  const compatibilityRedirect = useRef(createCompatibilityRedirectState());
  const committedRoute = useRef<CompatibilityRoute | null>(null);
  const scrollPositions = useRef(new Map<string, number>());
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
          const targetRoute = routeFromHref(decision.to);
          handleStart(targetRoute);
          void routerRef.current.push(decision.to).then(
            () => {
              if (disposedRef.current) return;
              const current: CompatibilityRoute = {
                path: routerRef.current.path,
                query: routerRef.current.query,
                hash: routerRef.current.hash,
              };
              if (lifecycle.current.pending !== null && isSameRoute(current, targetRoute)) {
                handleComplete(current);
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
          if (
            heading === headingBeforeNavigation.current &&
            attempts < 60
          ) {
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

  function transitionCompatibility(
    event: CompatibilityRedirectEvent,
  ): CompatibilityRedirectDecision {
    const result = reduceCompatibilityRedirect(compatibilityRedirect.current, event);
    compatibilityRedirect.current = result.state;
    return result.decision;
  }

  function observeCompatibilityHistory(repairId: number, attempt: number): void {
    if (disposedRef.current) return;
    const currentUrl = new URL(window.location.href);
    executeCompatibilityDecision(transitionCompatibility({
      type: 'history-observed',
      repairId,
      attempt,
      pathname: currentUrl.pathname,
      search: currentUrl.search,
    }));
  }

  function executeCompatibilityDecision(
    decision: CompatibilityRedirectDecision,
  ): void {
    if (decision.type === 'observe-history') {
      requestAnimationFrame(() => {
        observeCompatibilityHistory(decision.repairId, decision.attempt);
      });
    } else if (decision.type === 'replace-history') {
      const targetRoute = routeFromHref(decision.href);
      handleStart(targetRoute);
      void routerRef.current.replace(decision.href).catch(() => {
        if (disposedRef.current) return;
        executeCompatibilityDecision(transitionCompatibility({
          type: 'replace-rejected',
          repairId: decision.repairId,
        }));
      });
    } else if (decision.type === 'recover-navigation') {
      recoverPreCommitNavigation(routerRef.current, () => {
        pendingPreCommitFailure.current = decision.href;
      });
    } else if (decision.type === 'commit-navigation') {
      dispatch({
        type: 'navigation-committed',
        destination: demoIdForPath(decision.path),
        fragment: decision.fragment,
      });
      if (!decision.reportPendingFailure) return;
      const failedTarget = pendingPreCommitFailure.current;
      if (failedTarget !== null) {
        pendingPreCommitFailure.current = null;
        dispatch({
          type: 'navigation-failed',
          message: 'The demo could not be loaded.',
          retryHref: failedTarget,
        });
        setBoundaryRevision((revision) => revision + 1);
      }
    }
  }

  function handleStart(route: CompatibilityRoute): void {
    const compatibilityDecision = transitionCompatibility({
      type: 'navigation-started',
      route,
    });
    if (compatibilityDecision.type === 'suppress-navigation-start') {
      nextMode.current = 'push';
      return;
    }
    if (committedRoute.current !== null) {
      scrollPositions.current.set(routeKey(committedRoute.current), window.scrollY);
    }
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

  function handleComplete(route: CompatibilityRoute): void {
    executeCompatibilityDecision(transitionCompatibility({
      type: 'navigation-completed',
      route,
    }));
  }

  const handlersRef = useRef({ handleStart, handleComplete, transitionCompatibility });
  handlersRef.current = { handleStart, handleComplete, transitionCompatibility };

  useLayoutEffect(() => {
    disposedRef.current = false;
    compatibilityRedirect.current = createCompatibilityRedirectState();

    const handlePopState = () => {
      nextMode.current = 'pop';
      const nextRoute = routeFromUrl(new URL(window.location.href));
      const savedScroll = nextRoute.hash === ''
        ? scrollPositions.current.get(routeKey(nextRoute))
        : undefined;
      pendingRestoreScroll.current = savedScroll ?? null;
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
      handlersRef.current.transitionCompatibility({ type: 'disposed' });
      for (const surface of surfaces.current.values()) surface.session.dispose();
      surfaces.current.clear();
      reactRoutes.current.clear();
    };
  }, []);

  useLayoutEffect(() => {
    const current: CompatibilityRoute = {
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
    handlersRef.current.handleComplete(current);
  }, [router.path, router.query, router.hash]);

  useLayoutEffect(() => {
    if (recoveryTick === 0 || disposedRef.current || pendingPreCommitFailure.current === null) {
      return;
    }
    handlersRef.current.handleComplete(routeFromUrl(new URL(window.location.href)));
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
