// Soft limits for reproducible Aira files only. Never count a live session or
// ArkWeb's own storage as space we can reclaim by evicting a tab.
const MIB: number = 1024 * 1024;
export const BROWSER_CACHE_BUDGET_BYTES: number = 256 * MIB;
export const BROWSER_READER_BUDGET_BYTES: number = 128 * MIB;
export const BROWSER_ACTION_BUDGET_BYTES: number = 64 * MIB;
export const BROWSER_ICON_BUDGET_BYTES: number = 24 * MIB;
export const BROWSER_PREVIEW_BUDGET_BYTES: number = BROWSER_CACHE_BUDGET_BYTES -
  BROWSER_READER_BUDGET_BYTES - BROWSER_ACTION_BUDGET_BYTES - BROWSER_ICON_BUDGET_BYTES;
