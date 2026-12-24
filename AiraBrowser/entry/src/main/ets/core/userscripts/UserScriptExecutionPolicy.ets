import { InstalledUserScriptState } from '../../features/userscripts/UserScriptMetadataModels';
import { UserScriptExecutionReport } from '../../features/userscripts/UserScriptRuntimeModels';

interface UserScriptExecutionHistory {
  verified: boolean;
  missingReports: number;
  retryAfter: number;
}

export interface UserScriptFallbackPlan {
  runnable: InstalledUserScriptState[];
  paused: InstalledUserScriptState[];
}

const MAX_INDEPENDENT_MISSES: number = 2;
const RETRY_DELAY_MS: number = 30000;

// Scheduling belongs to this process and this installed revision. A persisted
// diagnostic, a bridge rejection or a script's own error text cannot disable it.
export class UserScriptExecutionPolicy {
  private history: Map<string, UserScriptExecutionHistory> = new Map<string, UserScriptExecutionHistory>();

  planFallbacks(
    scripts: InstalledUserScriptState[],
    reports: UserScriptExecutionReport[]
  ): UserScriptFallbackPlan {
    const plan: UserScriptFallbackPlan = { runnable: [], paused: [] };
    const now = Date.now();
    scripts.forEach((script: InstalledUserScriptState): void => {
      if (reports.some((report: UserScriptExecutionReport): boolean => report.scriptId === script.id)) {
        return;
      }
      const state = this.history.get(this.revision(script));
      // A wall clock adjustment must never extend the pause past its original duration.
      if (state !== undefined && state.retryAfter > now && state.retryAfter - now <= RETRY_DELAY_MS) {
        plan.paused.push(script);
      } else {
        plan.runnable.push(script);
      }
    });
    return plan;
  }

  canBatch(script: InstalledUserScriptState): boolean {
    return this.history.get(this.revision(script))?.verified === true;
  }

  observe(script: InstalledUserScriptState, report: UserScriptExecutionReport): void {
    const key = this.revision(script);
    // A missing batch reply identifies no culprit. Probe each script on the
    // next document without replaying any of this document's side effects.
    const misses = report.submissionFailure === 'independent_no_report' ?
      (this.history.get(key)?.missingReports ?? 0) + 1 : 0;
    this.history.set(key, {
      verified: report.submissionFailure === undefined,
      missingReports: misses,
      retryAfter: misses >= MAX_INDEPENDENT_MISSES ? Date.now() + RETRY_DELAY_MS : 0
    });
  }

  retainInstalled(scripts: InstalledUserScriptState[]): void {
    if (this.history.size === 0) {
      return;
    }
    const current = new Set<string>();
    scripts.forEach((script: InstalledUserScriptState): void => {
      if (script.enabled) {
        current.add(this.revision(script));
      }
    });
    this.history.forEach((_state: UserScriptExecutionHistory, key: string): void => {
      if (!current.has(key)) {
        this.history.delete(key);
      }
    });
  }

  private revision(script: InstalledUserScriptState): string {
    return `${script.id}|${script.createdAt}|${script.updatedAt}|${script.version}`;
  }
}
