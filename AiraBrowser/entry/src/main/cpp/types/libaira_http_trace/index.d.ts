export const initialize: (bundleName: string, cacheDir: string, lastCrashPid: number, lastCrashTime: number) => boolean;
export const record: (requestId: number, source: string, phase: string, active: number) => void;
export const clear: () => void;
export const snapshot: () => string;
