import { DownloadQueryGroup, getDownloadV2QueryGroup } from '../../domain/download/DownloadTypes';
import { resolveDownloadV2ExportState } from '../../domain/downloadv2/DownloadV2ExportState';
import { DownloadV2TaskEntity } from '../../domain/downloadv2/DownloadV2TaskEntity';
import { DownloadV2ExportState } from '../../domain/downloadv2/DownloadV2Types';
import { resolveAppResourceText } from '../resources/AppResourceText';

// A completed transfer can still have work left before its public file is ready.
export function resolveDownloadTaskGroup(task: DownloadV2TaskEntity): DownloadQueryGroup {
  const state = resolveDownloadV2ExportState(task);
  if (state === 'saving') {
    return 'in_progress';
  }
  if (state === 'failed') {
    return 'failed';
  }
  return getDownloadV2QueryGroup(task.status);
}

export function downloadExportDetail(state: DownloadV2ExportState | undefined, displayPath?: string): string {
  switch (state) {
    case 'saving':
      return resolveAppResourceText($r('app.string.download_export_saving'));
    case 'failed':
      return resolveAppResourceText($r('app.string.download_export_failed_short'));
    case 'local_only':
      return resolveAppResourceText($r('app.string.download_export_local_only'));
    case 'saved':
      return displayPath?.trim() ?? '';
    default:
      return '';
  }
}
