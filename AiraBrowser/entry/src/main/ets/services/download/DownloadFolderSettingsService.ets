import { common } from '@kit.AbilityKit';
import { BrowserDownloadSettings } from '../../common/models/BrowserModels';
import { DownloadSettingsViewModel } from '../../core/download/DownloadSettingsViewModel';
import { DownloadTaskBoundary } from '../../domain/download/DownloadTypes';
import { DownloadLocationDirectorySelection, DownloadLocationDirectoryService } from './DownloadLocationDirectoryService';
import { DownloadPolicyService } from './DownloadPolicyService';

export type DownloadFolderAction = 'choose' | 'reset';

export interface DownloadFolderSettingsResult {
  saved: boolean;
  settings?: BrowserDownloadSettings;
  message?: Resource;
}

export class DownloadFolderSettingsService {
  // The picker belongs to one window. The destination preference is shared by all windows.
  private static readonly pendingWindows: Map<string, string> = new Map<string, string>();
  private static writes: Promise<void> = Promise.resolve();
  private policy: DownloadPolicyService;
  private directories: DownloadLocationDirectoryService = new DownloadLocationDirectoryService();

  constructor(policy: DownloadPolicyService) {
    this.policy = policy;
  }

  async change(boundary: DownloadTaskBoundary, action: DownloadFolderAction,
    context: () => common.UIAbilityContext, isCurrent: () => boolean): Promise<DownloadFolderSettingsResult> {
    const key = boundary.windowId ?? '';
    if (!isCurrent() || DownloadFolderSettingsService.pendingWindows.has(key)) {
      return { saved: false };
    }
    DownloadFolderSettingsService.pendingWindows.set(key, '');
    try {
      this.policy.readSettings(boundary);
      let selection: DownloadLocationDirectorySelection | undefined = undefined;
      let message: Resource | undefined = undefined;
      if (action === 'choose') {
        if (!this.directories.isFolderSelectionSupported()) {
          return { saved: false, message: $r('app.string.settings_web_download_folder_unsupported') };
        }
        const result = await this.directories.selectDirectory(context());
        if (result.status === 'cancelled') {
          return { saved: false };
        }
        if (result.status !== 'selected' || result.selection === undefined) {
          return { saved: false, message: $r('app.string.settings_web_download_folder_unavailable') };
        }
        selection = result.selection;
        DownloadFolderSettingsService.pendingWindows.set(key, selection.uri);
        // A provider may support export even if the small write probe fails.
        if (!await this.directories.verifyDirectoryWritable(selection.uri)) {
          message = $r('app.string.settings_web_download_folder_selected_fallback');
        } else if (!result.isPersisted) {
          message = $r('app.string.settings_web_download_folder_selected_reauth');
        }
      }
      const saving = DownloadFolderSettingsService.writes.then(() =>
        this.commit(boundary, selection, message, isCurrent));
      DownloadFolderSettingsService.writes = saving.then((): void => {}, (): void => {});
      return await saving;
    } catch (_error) {
      return { saved: false, message: $r('app.string.settings_web_download_folder_failed') };
    } finally {
      DownloadFolderSettingsService.pendingWindows.delete(key);
    }
  }

  // A second picker can acquire the same grant while the first write is pending.
  // The last window committing that URI decides whether to keep it.
  private async releaseUnused(uri: string): Promise<void> {
    for (const pending of DownloadFolderSettingsService.pendingWindows.values()) {
      if (pending === uri) {
        return;
      }
    }
    await this.directories.releaseDirectory(uri);
  }

  private async commit(boundary: DownloadTaskBoundary, selection: DownloadLocationDirectorySelection | undefined,
    message: Resource | undefined, isCurrent: () => boolean): Promise<DownloadFolderSettingsResult> {
    DownloadFolderSettingsService.pendingWindows.set(boundary.windowId ?? '', '');
    const current = this.policy.readSettings(boundary);
    const previousUri = current.customLocationUri;
    const nextUri = selection?.uri ?? '';
    if (!isCurrent()) {
      if (nextUri.length > 0 && nextUri !== previousUri) {
        await this.releaseUnused(nextUri);
      }
      return { saved: false };
    }
    const next = new DownloadSettingsViewModel().buildSettingsPatch(current, {
      defaultLocation: selection === undefined ? 'system_downloads' : 'custom',
      customLocationUri: nextUri,
      customLocationLabel: selection?.label ?? ''
    });
    if (current.defaultLocation === next.defaultLocation && previousUri === nextUri &&
      current.customLocationLabel === next.customLocationLabel) {
      return { saved: true, settings: current, message: message };
    }
    let saved: BrowserDownloadSettings;
    try {
      saved = await this.policy.updateSettings(boundary, next);
    } catch (_error) {
      if (nextUri.length > 0 && nextUri !== previousUri) {
        await this.releaseUnused(nextUri);
      }
      return { saved: false, settings: current, message: $r('app.string.settings_web_download_save_location_failed') };
    }
    if (previousUri.length > 0 && previousUri !== saved.customLocationUri) {
      await this.releaseUnused(previousUri);
    }
    return { saved: true, settings: saved, message: message };
  }
}
