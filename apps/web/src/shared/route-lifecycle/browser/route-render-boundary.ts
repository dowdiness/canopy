'use client';

import { Component, createElement, type ErrorInfo, type ReactNode } from 'react';
import { PostCommitRouteError } from './common-states.ts';

interface RouteRenderBoundaryProps {
  readonly children: ReactNode;
  readonly message: string;
  readonly onError: () => void;
  readonly onRetry: () => void;
  readonly resetKey?: unknown;
}

const UNSET = Symbol('unset');

interface RouteRenderBoundaryState {
  readonly failed: boolean;
  readonly failedResetKey: unknown;
}

export class RouteRenderBoundary extends Component<
  RouteRenderBoundaryProps,
  RouteRenderBoundaryState
> {
  state: RouteRenderBoundaryState = {
    failed: false,
    failedResetKey: UNSET,
  };

  static getDerivedStateFromError(): RouteRenderBoundaryState {
    return { failed: true, failedResetKey: UNSET };
  }

  static getDerivedStateFromProps(
    props: RouteRenderBoundaryProps,
    state: RouteRenderBoundaryState,
  ): RouteRenderBoundaryState | null {
    if (!state.failed) return null;
    if (state.failedResetKey === UNSET) {
      return { failed: true, failedResetKey: props.resetKey };
    }
    if (!Object.is(props.resetKey, state.failedResetKey)) {
      return { failed: false, failedResetKey: UNSET };
    }
    return null;
  }

  componentDidCatch(_error: unknown, _errorInfo: ErrorInfo): void {
    this.props.onError();
    requestAnimationFrame(() => {
      document.querySelector<HTMLElement>('[data-route-error-heading]')
        ?.focus({ preventScroll: true });
    });
  }

  render(): ReactNode {
    if (!this.state.failed) return this.props.children;
    return createElement(PostCommitRouteError, {
      message: this.props.message,
      onRetry: this.props.onRetry,
    });
  }
}
