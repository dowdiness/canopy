import { expect, test } from '@playwright/test';

const wakuRecoveryKey = 'waku:preload-error-build-id';

test('allows one build-scoped preload recovery reload and leaves stable route errors', async ({ page }) => {
  const documentRequests = new Map<string, number>();
  page.on('request', (request) => {
    const url = new URL(request.url());
    if (request.isNavigationRequest()) {
      documentRequests.set(
        url.pathname,
        (documentRequests.get(url.pathname) ?? 0) + 1,
      );
    }
  });
  await page.route(/\/assets\/(?:crdt-(?:json|lambda)|graphviz)-/, (route) =>
    route.abort('failed'));

  await page.goto('/ml');

  const errorHeading = page.getByRole('heading', {
    name: 'This demo could not be displayed',
  });
  await expect(errorHeading).toBeFocused({ timeout: 15_000 });
  expect(documentRequests.get('/ml')).toBe(2);
  await page.waitForTimeout(11_000);
  expect(documentRequests.get('/ml')).toBe(2);
  await expect(errorHeading).toBeFocused();
  await expect(page.locator('[data-imperative-demo-host="lambda"]')).toHaveCount(0);

  // Waku 1.0.0-rc.7 bounds preload recovery to once per build ID per session.
  await page.goto('/json');
  await expect(errorHeading).toBeFocused({ timeout: 15_000 });
  expect(documentRequests.get('/json')).toBe(1);
  await expect(page.locator('[data-imperative-demo-host="json"]')).toHaveCount(0);

  const buildId = await page.evaluate((key) => sessionStorage.getItem(key), wakuRecoveryKey);
  expect(typeof buildId === 'string' && buildId.length > 0).toBe(true);
});
