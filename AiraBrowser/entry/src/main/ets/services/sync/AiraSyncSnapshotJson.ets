import { taskpool } from '@kit.ArkTS';
import { AiraSyncSnapshotTask, AiraSyncSnapshotTaskResult } from './AiraSyncSnapshotTask';
import { AiraSyncWorkThrottleService } from './AiraSyncWorkThrottleService';

// Pass only JSON data. Request adapters, credentials and RDB cursors stay with the caller.
const SMALL_RESPONSE_CHARS: number = 32 * 1024;
const MAX_WORKER_RESPONSE_CHARS: number = 6 * 1024 * 1024;

@Concurrent
function encodeSyncDocument(value: Object): AiraSyncSnapshotTaskResult<string> {
  try {
    return { value: JSON.stringify(value) };
  } catch (error) {
    return { errorMessage: (error as Error).message };
  }
}

@Concurrent
function decodeSyncDocument(text: string): AiraSyncSnapshotTaskResult<Object> {
  try {
    return { value: JSON.parse(text) as Object };
  } catch (error) {
    return { errorMessage: (error as Error).message, syntaxError: error instanceof SyntaxError };
  }
}

export class AiraSyncSnapshotJson {
  private static readonly tasks: AiraSyncSnapshotTask = new AiraSyncSnapshotTask();

  static stringify(value: Object): Promise<string> {
    return AiraSyncSnapshotJson.tasks.run<string>(
      () => new taskpool.Task('aira-sync-json-encode', encodeSyncDocument, value),
      () => JSON.stringify(value)
    );
  }

  static async parse<T extends Object>(text: string): Promise<T> {
    if (text.length < SMALL_RESPONSE_CHARS) {
      return JSON.parse(text) as T;
    }
    if (text.length > MAX_WORKER_RESPONSE_CHARS) {
      await new AiraSyncWorkThrottleService().afterStage();
      return JSON.parse(text) as T;
    }
    return AiraSyncSnapshotJson.tasks.run<T>(
      () => new taskpool.Task('aira-sync-json-decode', decodeSyncDocument, text),
      () => JSON.parse(text) as T
    );
  }
}
