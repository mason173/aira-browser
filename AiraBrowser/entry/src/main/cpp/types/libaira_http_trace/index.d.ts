export const initialize: (bundleName: string) => boolean;
export const record: (requestId: number, source: string, phase: string, active: number) => void;
export const clear: () => void;
