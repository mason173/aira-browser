import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import { DownloadV2PersistenceSnapshot } from '../../domain/downloadv2/DownloadV2Types';
import {
  DownloadFileResolutionAdapter, DownloadExportTargetHandler, DownloadLocalDeleteResult, DownloadPersistResult
} from './DownloadFileResolutionService';
import { DownloadFilenameConflictService } from './DownloadFilenameConflictService';
import {
  buildDownloadDirectoryLocationLabel,
  DownloadCustomDirectory,
  DownloadLocationDirectoryService
} from './DownloadLocationDirectoryService';

const AIRA_FOLDER = 'file://docs/storage/Users/currentUser/Download/Aira';
const NO_OVERWRITE: number = 1;

export interface DownloadDirectTarget {
  path: string;
  folderUri: string;
  displayPath: string;
}

/** ArkWeb writes the current request directly into an authorized local directory.
 * The unfinished file has its own random name. Only the final move claims a user filename. */
export class DownloadDirectTargetService {
  async restoreAccess(files: DownloadFileResolutionAdapter, folder: string): Promise<void> {
    const grant = await new DownloadLocationDirectoryService().activateDirectory(folder);
    if (!grant.usable && AppRuntimeContext.hasApplicationContext()) {
      const ownDirectory = 'file://docs/storage/Users/currentUser/Download/' +
        AppRuntimeContext.getApplicationContext().applicationInfo.name;
      if (folder === ownDirectory) {
        // DOWNLOAD mode can renew only our own directory. Never rebase an
        // interrupted task onto a different folder or open a location dialog.
        try {
          await files.resolveSystemDownloadFolder?.();
        } catch (_error) {
          // A live grant may still work. Let the actual file operation decide.
        }
      }
    }
  }

  async removePart(files: DownloadFileResolutionAdapter, folder: string, source: string): Promise<DownloadLocalDeleteResult> {
    if (!this.isStagingPath(source, new fileUri.FileUri(folder).path)) {
      throw new Error('invalid_download_staging_path');
    }
    await this.restoreAccess(files, folder);
    try {
      // No resume metadata is created next to a public ArkWeb download.
      await fileIo.unlink(source);
      return 'deleted';
    } catch (error) {
      if ((error as BusinessError).code === 13900002) {
        return 'missing';
      }
      throw error instanceof Error ? error : new Error('download_part_delete_failed');
    }
  }

  async prepare(files: DownloadFileResolutionAdapter, name: string,
    custom?: DownloadCustomDirectory): Promise<DownloadDirectTarget | undefined> {
    try {
      if (custom !== undefined) {
        await new DownloadLocationDirectoryService().activateDirectory(custom.uri);
        return await this.tryFolder(custom.uri, name);
      }
      const existing = await this.tryFolder(AIRA_FOLDER, name);
      if (existing !== undefined) {
        return existing;
      }
      const folder = await files.resolveSystemDownloadFolder?.();
      return folder === undefined ? undefined : await this.tryFolder(folder, name);
    } catch (_error) {
      // A provider may allow URI copies but not direct path access.
      return undefined;
    }
  }

  private async tryFolder(uri: string, name: string): Promise<DownloadDirectTarget | undefined> {
    const folder = uri.endsWith('/') ? uri.slice(0, -1) : uri;
    if (!folder.startsWith('file://docs/') || !this.isFileName(name)) {
      return undefined;
    }
    const part = 'aira-' + util.generateRandomUUID() + '.part';
    const path = new fileUri.FileUri(folder + '/' + part).path;
    if (!path.startsWith('/') || path.includes('/../') || path.includes('/distributedfiles/') ||
      encodeURIComponent(path).replace(/%[0-9a-fA-F]{2}/g, '_').length > 255) {
      return undefined;
    }
    // Exercise both the path used by ArkWeb and the URI seen by Files. A grant
    // that supports only URI copy must use the protected export path instead.
    if (!await this.canPublishInFolder(folder, path)) {
      return undefined;
    }
    return { path: path, folderUri: folder, displayPath: buildDownloadDirectoryLocationLabel(folder) + '/' + name };
  }

  private async canPublishInFolder(folder: string, path: string): Promise<boolean> {
    const probeName = '.aira-' + util.generateRandomUUID();
    const uri = folder + '/' + probeName;
    const probe = new fileUri.FileUri(uri).path;
    let owned = '';
    try {
      if (await fileIo.access(path) || await fileIo.access(probe)) {
        return false;
      }
      const handle = await fileIo.open(probe, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
      owned = probe;
      try {
        await fileIo.write(handle.fd, 'aira');
      } finally {
        await fileIo.close(handle);
      }
      if ((await fileIo.stat(probe)).size !== 4 || (await fileIo.stat(uri)).size !== 4) {
        return false;
      }
      await fileIo.moveFile(probe, probe + '.moved', NO_OVERWRITE);
      owned = probe + '.moved';
      return (await fileIo.stat(uri + '.moved')).size === 4;
    } catch (_error) {
      return false;
    } finally {
      if (owned.length > 0) {
        try {
          await fileIo.unlink(owned);
        } catch (_error) {
          // A lost permission must never cause a directory-wide cleanup.
        }
      }
    }
  }

  // An unavailable directory may cause ArkWeb to finish in its own cache.
  // Only adopt that known cache path, never an arbitrary path from an event.
  adoptWebCacheFallback(files: DownloadV2PersistenceSnapshot, actual?: string): void {
    const path = actual?.trim() ?? '';
    if (path.length === 0 || path === files.tempFilePath || !AppRuntimeContext.hasApplicationContext()) {
      return;
    }
    const prefix = AppRuntimeContext.getApplicationContext().cacheDir + '/web/';
    if (path.startsWith(prefix) && !path.includes('\u0000') &&
      path.slice(prefix.length).split('/').every((piece: string): boolean =>
        piece.length > 0 && piece !== '.' && piece !== '..')) {
      files.directFolderUri = undefined;
      files.tempFilePath = path;
      files.partialFilePath = path;
    }
  }

  async wasMoved(source: string, folder: string, targetUri: string): Promise<boolean> {
    try {
      const leaf = decodeURIComponent(targetUri.slice(folder.length + 1));
      if (!targetUri.startsWith(folder + '/') || !this.isFileName(leaf) ||
        !this.isStagingPath(source, new fileUri.FileUri(folder).path)) {
        return false;
      }
    } catch (_error) {
      return false;
    }
    try {
      await fileIo.stat(source);
      return false;
    } catch (error) {
      // A permission error cannot prove the staging file was moved.
      return (error as BusinessError).code === 13900002;
    }
  }

  async publish(files: DownloadFileResolutionAdapter, source: string, folder: string, suggested: string,
    expected: number, checkpoint: DownloadExportTargetHandler): Promise<DownloadPersistResult | undefined> {
    const name = files.sanitizeFileName(suggested);
    const folderPath = new fileUri.FileUri(folder).path;
    const part = source.slice(source.lastIndexOf('/') + 1);
    if (!this.isFileName(name) || !this.isStagingPath(source, folderPath) || files.isCompleteExport === undefined) {
      return undefined;
    }
    const actual = (await fileIo.stat(source)).size;
    if (actual <= 0 || (expected > 0 && actual !== expected) ||
      !await files.isCompleteExport(folder + '/' + part, actual)) {
      return undefined;
    }
    const names = new DownloadFilenameConflictService();
    const label = buildDownloadDirectoryLocationLabel(folder);
    for (let index = 0; index < 1000; index++) {
      const candidate = index === 0 ? name : names.buildUniquifiedFileName(name, index);
      const uri = folder + '/' + encodeURIComponent(candidate);
      const target = folderPath + '/' + candidate;
      if (await fileIo.access(target)) {
        continue;
      }
      const display = label + '/' + candidate;
      await checkpoint(uri, display, actual);
      try {
        await fileIo.moveFile(source, target, NO_OVERWRITE);
      } catch (error) {
        if (await fileIo.access(source) && await fileIo.access(target)) {
          continue;
        }
        throw error instanceof Error ? error : new Error('download_publish_move_failed');
      }
      if (!await files.isCompleteExport(uri, actual)) {
        return undefined;
      }
      return { status: 'exported', isExported: true, finalFileUri: uri, finalDisplayPath: display, destinationLabel: label };
    }
    return undefined;
  }

  private isStagingPath(source: string, folderPath: string): boolean {
    const part = source.slice(source.lastIndexOf('/') + 1);
    return source === folderPath + '/' + part && /^aira-[a-fA-F0-9-]+\.part$/.test(part);
  }

  private isFileName(name: string): boolean {
    return name.length > 0 && name !== '.' && name !== '..' && !name.includes('/') &&
      !name.includes('\\') && !name.includes('\u0000');
  }
}
