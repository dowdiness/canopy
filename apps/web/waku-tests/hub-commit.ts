import { expect, type Page } from '@playwright/test';

export async function waitForHubCommit(page: Page): Promise<void> {
  await expect(page).toHaveURL(/\/$/);
  await expect(
    page.getByRole('heading', { level: 1, name: 'Canopy demos', exact: true }),
  ).toBeVisible();
}
