import { AbilityConstant, common } from '@kit.AbilityKit';
import httpTrace from 'libaira_http_trace.so';
import { installAiraHttpTrace, markAiraHttpVisibility } from '../network/AiraSystemHttpRequest';
import { taskpool } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hidebug, hilog } from '@kit.PerformanceAnalysisKit';
import {
  DownloadRuntimeDiagnosticEvent,
  DownloadRuntimeDiagnosticRecorder
} from '../../common/models/RuntimeDiagnosticModels';

@Concurrent
function configureGwpAsanSampling(): void {
  // Cover rare crashes on every eligible launch while sampling only 1 in 10,000 allocations.
  try {
    hidebug.enableGwpAsanGrayscale({
      alwaysEnabled: true,
      isRecover: true,
      sampleRate: 10000,
      maxSimutaneousAllocations: 256
    });
  } catch (error) {
    hilog.warn(0x0000, 'AppCrashDiagnostics', 'GWP-ASan configuration failed (code %{public}d)',
      (error as BusinessError)?.code ?? -1);
  }
}

/** Native crash reports can include the bounded, metadata-only system HTTP journal. */
export class AppCrashDiagnosticsService implements DownloadRuntimeDiagnosticRecorder {
  private gwpAsanConfigurationRequested: boolean = false;

  setCollectionEnabled(_enabled: boolean): void {
    // Reserved for a future explicit local-export flow.
  }

  initialize(context: common.UIAbilityContext, _launchParam?: AbilityConstant.LaunchParam): void {
    if (this.gwpAsanConfigurationRequested) {
      return;
    }
    this.gwpAsanConfigurationRequested = true;
    try {
      if (httpTrace.initialize(context.abilityInfo.bundleName)) {
        installAiraHttpTrace(httpTrace.record, httpTrace.clear);
      } else {
        hilog.warn(0x0000, 'AppCrashDiagnostics', 'System HTTP crash journal unavailable');
      }
    } catch (_error) {
      hilog.warn(0x0000, 'AppCrashDiagnostics', 'System HTTP crash journal initialization failed');
    }
    void this.scheduleGwpAsanConfiguration();
  }

  private async scheduleGwpAsanConfiguration(): Promise<void> {
    try {
      // The OS applies the configuration on the next cold start and clears it on device reboot.
      const task = new taskpool.Task(configureGwpAsanSampling);
      await taskpool.execute(task, taskpool.Priority.LOW);
    } catch (error) {
      hilog.warn(0x0000, 'AppCrashDiagnostics', 'GWP-ASan task failed (code %{public}d)',
        (error as BusinessError)?.code ?? -1);
    }
  }

  recordLifecycle(_context: common.Context, _source: string, _message: string = ''): void {
    // Intentionally empty.
  }

  recordDiagnostic(
    _context: common.Context,
    _module: string,
    _owner: string,
    _operation: string,
    _state: string,
    _result: string
  ): void {
    // Intentionally empty.
  }

  recordDiagnosticCheckpoint(
    _context: common.Context,
    _module: string,
    _owner: string,
    _operation: string,
    _state: string,
    _result: string
  ): void {
    // Intentionally empty.
  }

  recordDiagnosticAndWait(
    _context: common.Context,
    _module: string,
    _owner: string,
    _operation: string,
    _state: string,
    _result: string
  ): Promise<void> {
    return Promise.resolve();
  }

  recordDownloadRuntimeDiagnostic(_event: DownloadRuntimeDiagnosticEvent): void {
    // Intentionally empty.
  }

  recordDownloadRuntimeDiagnosticAndWait(_event: DownloadRuntimeDiagnosticEvent): Promise<void> {
    return Promise.resolve();
  }

  notifyBackground(): void {
    markAiraHttpVisibility(false);
  }

  notifyForeground(_context: common.Context): void {
    markAiraHttpVisibility(true);
  }

  handleDelayedFaultReports(_context: common.Context): void {
    // Intentionally empty; no platform fault extension is registered.
  }
}
