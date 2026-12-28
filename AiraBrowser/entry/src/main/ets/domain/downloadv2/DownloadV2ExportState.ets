import { DownloadV2TaskEntity } from './DownloadV2TaskEntity';
import { DownloadV2ExportState } from './DownloadV2Types';

/** The transport's finish event alone does not prove a public file exists. */
export function resolveDownloadV2ExportState(task: DownloadV2TaskEntity): DownloadV2ExportState | undefined {
  if (task.status !== 'completed') {
    return undefined;
  }
  const files = task.persistence;
  if ((files.finalFileUri?.trim().length ?? 0) > 0) {
    return 'saved';
  }
  if (files.exportState === 'saving' || files.exportState === 'failed' || files.exportState === 'local_only') {
    return files.exportState;
  }
  // Older builds did not record whether an export was interrupted or declined.
  // Leave private files private and offer a local retry for ordinary downloads.
  if (task.privacyMode === 'private' || task.dataScope === 'session_ephemeral') {
    return 'local_only';
  }
  return 'failed';
}
