import { taskpool } from '@kit.ArkTS';
import { AiraSyncWorkThrottleService } from './AiraSyncWorkThrottleService';

export interface AiraSyncSnapshotTaskResult<T> {
  value?: T;
  errorMessage?: string;
  syntaxError?: boolean;
}

// Small, independent snapshot operations. Never retry a business/validation failure as
// main-thread work. A transport failure (including a transfer over budget) can fall back.
export class AiraSyncSnapshotTask {
  private readonly throttle: AiraSyncWorkThrottleService;

  constructor(throttle?: AiraSyncWorkThrottleService) {
    this.throttle = throttle ?? new AiraSyncWorkThrottleService();
  }

  async run<T>(createTask: () => taskpool.Task, fallback: () => T): Promise<T> {
    await this.throttle.afterBatchItem(1);
    let result: AiraSyncSnapshotTaskResult<T>;
    try {
      result = await taskpool.execute(createTask(), taskpool.Priority.LOW) as AiraSyncSnapshotTaskResult<T>;
    } catch (_error) {
      await this.throttle.afterStage();
      return fallback();
    }
    if (result.errorMessage !== undefined) {
      if (result.syntaxError) {
        throw new SyntaxError(result.errorMessage);
      }
      throw new Error(result.errorMessage);
    }
    if (result.value === undefined) {
      throw new Error('同步计算未返回结果。');
    }
    return result.value;
  }
}
