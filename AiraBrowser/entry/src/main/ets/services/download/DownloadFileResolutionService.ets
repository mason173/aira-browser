import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { DownloadLocationDirectoryService } from './DownloadLocationDirectoryService';
import { fileManagerService } from '@kit.FileManagerServiceKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';
import { resolveAppResourceText } from '../../core/resources/AppResourceText';
import { DownloadFileNameService } from './DownloadFileNameService';
import {
  DownloadFilenameConflictPlan,
  DownloadFilenameConflictService
} from './DownloadFilenameConflictService';

const DOWNLOAD_FILE_RESOLUTION_DOMAIN = 0x0000;
const DOWNLOAD_FILE_RESOLUTION_TAG = 'DownloadFileResolution';
const LOCAL_COPY_CHUNK_BYTES = 256 * 1024;
const USER_DOWNLOAD_DOCS_ROOT_URI = 'file://docs/storage/Users/currentUser/Download';
const USER_DOWNLOAD_DOCS_MARKER = '/storage/Users/currentUser/Download/';
const AIRA_DOWNLOAD_FOLDER_NAME = 'Aira';
const PUBLIC_DOWNLOAD_ROOT_LABEL = 'Download';

export type DownloadLocalDeleteResult =
  'deleted' |
  'missing';

export interface DownloadTemporaryTargetPlan {
  baseDir: string;
  targetPath: string;
  fileName: string;
}

export interface DownloadExportResolution {
  fileName: string;
  displayName: string;
  targetUri: string;
  conflictResolvedUri: string;
  conflictFileName: string;
  conflictAction: string;
}

interface DownloadCopyTargetResolution {
  targetUri: string;
  label: string;
}

export type DownloadExportTargetHandler =
  (targetUri: string, displayPath: string, sourceSize?: number) => Promise<void>;

/** The destination could not be opened and no payload has been written. */
class DownloadFolderUnavailableError extends Error {
  constructor(message: string) {
    super(message);
  }
}

export interface DownloadPersistResult {
  status: 'exported' | 'user_canceled' | 'failed';
  finalFileUri?: string;
  finalDisplayPath: string;
  destinationLabel?: string;
  isExported: boolean;
  /** A target was selected. A second export may duplicate the first one. */
  stopFallback?: boolean;
  /**
   * True when a configured custom download folder was skipped (probe or write
   * failed) and the file went to the system download location instead, so the
   * completion message should tell the user their folder choice needs a fix.
   */
  customDirectoryBypassed?: boolean;
}

export interface DownloadFileResolutionAdapter {
  resolveTemporaryTarget(
    suggestedFileName: string,
    now?: number
  ): Promise<DownloadTemporaryTargetPlan | undefined>;
  sanitizeFileName(fileName: string): string;
  resolveUriFromLocalPath(path: string): string;
  /** Metadata only. A negative value means no regular file could be verified. */
  getFileSize(path: string): Promise<number>;
  deleteLocalPath(path: string): Promise<DownloadLocalDeleteResult>;
  movePublicDocumentToTrash(uri: string): Promise<DownloadLocalDeleteResult>;
  isCompleteExport?(uri: string, expectedBytes: number): Promise<boolean>;
  resolveSystemDownloadFolder?(): Promise<string | undefined>;
  persistToSystemDownloads(
    localPath: string,
    suggestedFileName: string,
    onTarget?: DownloadExportTargetHandler
  ): Promise<DownloadPersistResult | undefined>;
  persistToDirectory(
    localPath: string,
    suggestedFileName: string,
    directoryUri: string,
    directoryLabel: string,
    onTarget?: DownloadExportTargetHandler
  ): Promise<DownloadPersistResult | undefined>;
}

export class DownloadFileResolutionService implements DownloadFileResolutionAdapter {
  private static reservedExportUris: Set<string> = new Set<string>();
  private fileNameService: DownloadFileNameService = new DownloadFileNameService();
  private filenameConflictService: DownloadFilenameConflictService = new DownloadFilenameConflictService();

  async resolveTemporaryTarget(suggestedFileName: string, now: number = Date.now()): Promise<DownloadTemporaryTargetPlan | undefined> {
    const baseDir = this.getDownloadsTempDir();
    if (baseDir.length === 0) {
      return undefined;
    }
    try {
      if (!await fileIo.access(baseDir)) {
        await fileIo.mkdir(baseDir, true);
      }
    } catch (_error) {
      try {
        await fileIo.mkdir(baseDir, true);
      } catch (_innerError) {
        return undefined;
      }
    }
    const fileName = this.buildTemporaryFileName(suggestedFileName, now);
    return {
      baseDir: baseDir,
      targetPath: `${baseDir}/${fileName}`,
      fileName: fileName
    };
  }

  buildExportResolution(
    suggestedFileName: string,
    targetBaseUri: string,
    now: number = Date.now()
  ): DownloadExportResolution {
    const fileName = this.sanitizeFileName(suggestedFileName);
    const normalizedTargetBaseUri = this.normalizeTargetBaseUri(targetBaseUri);
    const conflictPlan = this.filenameConflictService.buildUniquifyPlan(fileName);
    return {
      fileName: fileName,
      displayName: fileName,
      targetUri: this.appendFileNameToUri(normalizedTargetBaseUri, fileName),
      conflictResolvedUri: this.appendFileNameToUri(normalizedTargetBaseUri, conflictPlan.fileName),
      conflictFileName: conflictPlan.fileName,
      conflictAction: conflictPlan.conflictAction
    };
  }

  resolveUriFromLocalPath(path: string): string {
    return fileUri.getUriFromPath(path);
  }

  async deleteLocalPath(path: string): Promise<DownloadLocalDeleteResult> {
    const normalizedPath = path.trim();
    if (normalizedPath.length <= 0) {
      return 'missing';
    }
    const existed = await this.pathExists(normalizedPath);
    if (existed) {
      await fileIo.unlink(normalizedPath);
    }
    // A restored task may no longer have a native handle to cancel. Remove its
    // entity validator even when the partial file has already been deleted.
    const metadataPaths = [`${normalizedPath}.aira-resume`, `${normalizedPath}.aira-resume.tmp`];
    for (const metadataPath of metadataPaths) {
      if (await this.pathExists(metadataPath)) {
        await fileIo.unlink(metadataPath);
      }
    }
    return existed ? 'deleted' : 'missing';
  }

  async movePublicDocumentToTrash(uri: string): Promise<DownloadLocalDeleteResult> {
    const normalizedUri = uri.trim();
    if (normalizedUri.length <= 0) {
      return 'missing';
    }
    try {
      const trashUri = await fileManagerService.deleteToTrash(normalizedUri);
      hilog.info(
        DOWNLOAD_FILE_RESOLUTION_DOMAIN,
        DOWNLOAD_FILE_RESOLUTION_TAG,
        'move public document to trash uri=%{public}s trashUri=%{public}s',
        normalizedUri,
        trashUri
      );
      return 'deleted';
    } catch (error) {
      const businessError = error as BusinessError;
      if (businessError.code === 1014000002) {
        hilog.info(
          DOWNLOAD_FILE_RESOLUTION_DOMAIN,
          DOWNLOAD_FILE_RESOLUTION_TAG,
          'public document already missing uri=%{public}s',
          normalizedUri
        );
        return 'missing';
      }
      hilog.warn(
        DOWNLOAD_FILE_RESOLUTION_DOMAIN,
        DOWNLOAD_FILE_RESOLUTION_TAG,
        'move public document to trash failed uri=%{public}s code=%{public}d error=%{public}s',
        normalizedUri,
        businessError.code ?? 0,
        businessError.message ?? this.stringifyError(error)
      );
      const failureMessage: string =
        `delete_to_trash_failed code=${businessError.code ?? 0} message=${businessError.message ?? ''}`;
      throw new Error(failureMessage);
    }
  }

  async persistToDirectory(
    localPath: string,
    suggestedFileName: string,
    directoryUri: string,
    directoryLabel: string,
    onTarget?: DownloadExportTargetHandler
  ): Promise<DownloadPersistResult | undefined> {
    const savedFileName = this.sanitizeFileName(suggestedFileName);
    const directoryService = new DownloadLocationDirectoryService();
    try {
      // Activation only refreshes a persisted grant. When it reports failure the
      // folder may still be writable through the live picker grant, so the write
      // below is what actually decides. Bailing out here is what silently threw
      // away the user's chosen folder and fell back to the system save dialog.
      const activation = await directoryService.activateDirectory(directoryUri);
      if (!activation.usable) {
        hilog.warn(
          DOWNLOAD_FILE_RESOLUTION_DOMAIN,
          DOWNLOAD_FILE_RESOLUTION_TAG,
          'directory activation unavailable, attempting write anyway uri=%{public}s detail=%{public}s',
          directoryUri,
          activation.diagnosticMessage
        );
      }
      // A dead grant (app update, reboot) can still let path-channel opens
      // "succeed" by creating 0-byte shells the file manager shows. Probing the
      // URI transports with real bytes decide before any download file name is
      // created. New-child open(URI, CREATE) can report ENOENT even though the
      // export's URI-copy transport works; the probe checks that path too.
      if (!await directoryService.verifyDirectoryWritable(directoryUri)) {
        hilog.warn(
          DOWNLOAD_FILE_RESOLUTION_DOMAIN,
          DOWNLOAD_FILE_RESOLUTION_TAG,
          'directory probe not writable, falling back to system downloads file=%{public}s uri=%{public}s',
          savedFileName,
          directoryUri
        );
        return {
          status: 'failed',
          finalDisplayPath: this.buildTemporaryDisplayPath(savedFileName),
          isExported: false
        };
      }
      const label = directoryLabel.trim().length > 0
        ? directoryLabel.trim()
        : directoryService.buildDirectoryLocationLabel(directoryUri);
      return await this.exportToFolder(localPath, savedFileName, directoryUri, label, onTarget);
    } catch (error) {
      const diagnosticMessage = this.stringifyError(error);
      hilog.error(
        DOWNLOAD_FILE_RESOLUTION_DOMAIN,
        DOWNLOAD_FILE_RESOLUTION_TAG,
        'persist directory failed file=%{public}s uri=%{public}s error=%{public}s',
        savedFileName,
        directoryUri,
        diagnosticMessage
      );
      return {
        status: 'failed',
        finalDisplayPath: this.buildTemporaryDisplayPath(savedFileName),
        isExported: false
      };
    }
  }

  async persistToSystemDownloads(
    localPath: string,
    suggestedFileName: string,
    onTarget?: DownloadExportTargetHandler
  ): Promise<DownloadPersistResult | undefined> {
    const directResult = await this.persistToAiraDownloadFolder(localPath, suggestedFileName, onTarget);
    if (directResult !== undefined) {
      return directResult;
    }
    return this.persistViaSystemDownloadPicker(localPath, suggestedFileName, onTarget);
  }

  /**
   * Tries to write straight into the user-visible `Download/Aira` folder.
   *
   * The system download picker (DOWNLOAD mode) names its own subfolder
   * `Download/<bundleName>` and some device file managers do not surface that
   * folder, while the in-app copy has always promised `Download/Aira`. Public
   * user directories are grant-scoped, so this is best-effort: when the folder
   * cannot be created or written the caller falls back to the system picker.
   */
  private async persistToAiraDownloadFolder(
    localPath: string,
    suggestedFileName: string,
    onTarget?: DownloadExportTargetHandler
  ): Promise<DownloadPersistResult | undefined> {
    const savedFileName = this.sanitizeFileName(suggestedFileName);
    const folderUri = `${USER_DOWNLOAD_DOCS_ROOT_URI}/${AIRA_DOWNLOAD_FOLDER_NAME}`;
    try {
      const folderPath = this.resolvePathFromUri(folderUri);
      if (!await this.pathExists(folderPath)) {
        await fileIo.mkdir(folderPath, true);
      }
      // Path access alone does not establish a grant for this public folder.
      const directoryService = new DownloadLocationDirectoryService();
      if (!await directoryService.verifyDirectoryWritable(folderUri)) {
        return undefined;
      }
      return await this.exportToFolder(localPath, savedFileName, folderUri,
        `${PUBLIC_DOWNLOAD_ROOT_LABEL}/${AIRA_DOWNLOAD_FOLDER_NAME}`, onTarget);
    } catch (error) {
      hilog.warn(
        DOWNLOAD_FILE_RESOLUTION_DOMAIN,
        DOWNLOAD_FILE_RESOLUTION_TAG,
        'direct folder unavailable, falling back to system download picker file=%{public}s uri=%{public}s error=%{public}s',
        savedFileName,
        folderUri,
        this.stringifyError(error)
      );
      return undefined;
    }
  }

  private buildPublicDownloadFolderLabel(folderUri: string): string {
    const baseUri = this.normalizeTargetBaseUri(folderUri);
    if (baseUri === USER_DOWNLOAD_DOCS_ROOT_URI) {
      return PUBLIC_DOWNLOAD_ROOT_LABEL;
    }
    const markerIndex = baseUri.indexOf(USER_DOWNLOAD_DOCS_MARKER);
    if (markerIndex < 0) {
      return resolveAppResourceText($r('app.string.download_system_downloads'));
    }
    const folderTail = baseUri.substring(markerIndex + USER_DOWNLOAD_DOCS_MARKER.length);
    if (folderTail.length <= 0) {
      return PUBLIC_DOWNLOAD_ROOT_LABEL;
    }
    try {
      return `${PUBLIC_DOWNLOAD_ROOT_LABEL}/${decodeURIComponent(folderTail)}`;
    } catch (_error) {
      return `${PUBLIC_DOWNLOAD_ROOT_LABEL}/${folderTail}`;
    }
  }

  async resolveSystemDownloadFolder(): Promise<string | undefined> {
    const documentPicker = AppRuntimeContext.hasUIAbilityContext()
      ? new picker.DocumentViewPicker(AppRuntimeContext.getUIAbilityContext())
      : new picker.DocumentViewPicker();
    const saveOptions = new picker.DocumentSaveOptions();
    saveOptions.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const result = await documentPicker.save(saveOptions);
    // DOWNLOAD returns a directory grant and ignores newFileNames.
    const folder = this.normalizeTargetBaseUri(result[0]?.trim() ?? '');
    return folder.length > 0 ? folder : undefined;
  }

  private async persistViaSystemDownloadPicker(
    localPath: string,
    suggestedFileName: string,
    onTarget?: DownloadExportTargetHandler
  ): Promise<DownloadPersistResult | undefined> {
    try {
      const savedFileName = this.sanitizeFileName(suggestedFileName);
      const folderUri = await this.resolveSystemDownloadFolder();
      if (folderUri === undefined) {
        hilog.info(DOWNLOAD_FILE_RESOLUTION_DOMAIN, DOWNLOAD_FILE_RESOLUTION_TAG, 'persist canceled file=%{public}s', savedFileName);
        return {
          status: 'user_canceled',
          finalDisplayPath: this.buildTemporaryDisplayPath(savedFileName),
          isExported: false
        };
      }
      hilog.info(
        DOWNLOAD_FILE_RESOLUTION_DOMAIN,
        DOWNLOAD_FILE_RESOLUTION_TAG,
        'persist picker file=%{public}s baseUri=%{public}s',
        savedFileName,
        folderUri
      );
      return await this.exportToFolder(localPath, savedFileName, folderUri,
        this.buildPublicDownloadFolderLabel(folderUri), onTarget);
    } catch (error) {
      hilog.error(
        DOWNLOAD_FILE_RESOLUTION_DOMAIN,
        DOWNLOAD_FILE_RESOLUTION_TAG,
        'persist failed file=%{public}s error=%{public}s',
        suggestedFileName,
        this.stringifyError(error)
      );
      return {
        status: 'failed',
        finalDisplayPath: this.buildTemporaryDisplayPath(suggestedFileName),
        isExported: false
      };
    }
  }

  private async exportToFolder(
    localPath: string,
    savedFileName: string,
    directoryUri: string,
    label: string,
    onTarget?: DownloadExportTargetHandler
  ): Promise<DownloadPersistResult> {
    const plan = this.buildExportResolution(savedFileName, directoryUri);
    let targetSelected = false;
    try {
      const targetUri = await this.copyLocalPathWithoutOverwrite(
        localPath,
        plan.targetUri,
        plan.conflictResolvedUri,
        async (uri: string, sourceSize: number): Promise<void> => {
          targetSelected = true;
          await onTarget?.(uri, `${label}/${this.resolveFileNameFromUri(uri)}`, sourceSize);
        }
      );
      return {
        status: 'exported',
        finalFileUri: targetUri,
        finalDisplayPath: `${label}/${this.resolveFileNameFromUri(targetUri)}`,
        destinationLabel: label,
        isExported: true
      };
    } catch (error) {
      if (!targetSelected || error instanceof DownloadFolderUnavailableError) {
        throw error instanceof Error ? error : new Error(this.stringifyError(error));
      }
      // The journal update, write, flush or verification failed. Never start
      // another full copy at a different destination after this point.
      hilog.error(DOWNLOAD_FILE_RESOLUTION_DOMAIN, DOWNLOAD_FILE_RESOLUTION_TAG,
        'export failed after selecting destination error=%{public}s', this.stringifyError(error));
      return {
        status: 'failed',
        finalDisplayPath: this.buildTemporaryDisplayPath(savedFileName),
        isExported: false,
        stopFallback: true
      };
    }
  }

  sanitizeFileName(fileName: string): string {
    return this.fileNameService.sanitizeFileName(fileName);
  }

  buildTemporaryDisplayPath(fileName: string): string {
    return resolveAppResourceText($r('app.string.download_temp_dir')) + '/' + this.sanitizeFileName(fileName);
  }

  private getDownloadsTempDir(): string {
    try {
      return `${AppRuntimeContext.getApplicationContext().filesDir}/downloads/incomplete`;
    } catch (_error) {
      return '';
    }
  }

  private buildTemporaryFileName(suggestedFileName: string, now: number): string {
    const extension = this.sanitizeFileName(suggestedFileName).match(/\.[a-zA-Z0-9]{1,12}$/)?.[0] ?? '.part';
    return `${now}-${util.generateRandomUUID()}${extension}`;
  }

  private normalizeTargetBaseUri(targetBaseUri: string): string {
    return targetBaseUri.replace(/\/+$/, '');
  }

  private appendFileNameToUri(baseUri: string, fileName: string): string {
    return `${baseUri}/${encodeURIComponent(fileName)}`;
  }

  private async uriExists(uri: string): Promise<boolean> {
    try {
      await fileIo.stat(uri);
      return true;
    } catch (error) {
      // A failed permission or I/O check is not evidence that a name is free.
      if ((error as BusinessError).code !== 13900002) {
        throw new DownloadFolderUnavailableError(this.stringifyError(error));
      }
      return this.pathExists(this.resolvePathFromUri(uri));
    }
  }

  async copyLocalPathWithoutOverwrite(
    sourcePath: string,
    targetUri: string,
    conflictResolvedUri: string,
    beforeCopy?: (targetUri: string, sourceSize: number) => Promise<void>
  ): Promise<string> {
    const sourceSize = await this.getFileSize(sourcePath);
    if (sourceSize < 0) {
      throw new Error('copy_source_unreadable');
    }
    hilog.info(
      DOWNLOAD_FILE_RESOLUTION_DOMAIN,
      DOWNLOAD_FILE_RESOLUTION_TAG,
      'copy begin sourceSize=%{public}s targetUri=%{public}s conflictUri=%{public}s',
      String(sourceSize),
      targetUri,
      conflictResolvedUri
    );
    const resolvedTarget = await this.resolveAvailableCopyTarget(targetUri, conflictResolvedUri);
    try {
      // Persist the actual conflict-resolved URI while holding the reservation.
      // A rejected journal update must abort before creating the destination.
      await beforeCopy?.(resolvedTarget.targetUri, sourceSize);
      await this.copyLocalPathToUri(sourcePath, resolvedTarget.targetUri, sourceSize, resolvedTarget.label);
      return resolvedTarget.targetUri;
    } finally {
      DownloadFileResolutionService.reservedExportUris.delete(resolvedTarget.targetUri);
    }
  }

  private async reserveCopyTarget(uri: string, label: string): Promise<DownloadCopyTargetResolution | undefined> {
    if (DownloadFileResolutionService.reservedExportUris.has(uri) || await this.uriExists(uri)) return undefined;
    // Recheck after the asynchronous provider query. All app instances share the
    // reservation so two completed downloads cannot both select an absent name.
    if (DownloadFileResolutionService.reservedExportUris.has(uri)) return undefined;
    DownloadFileResolutionService.reservedExportUris.add(uri);
    return { targetUri: uri, label: label };
  }

  private async resolveAvailableCopyTarget(
    targetUri: string,
    conflictResolvedUri: string
  ): Promise<DownloadCopyTargetResolution> {
    const original = await this.reserveCopyTarget(targetUri, 'target');
    if (original !== undefined) return original;
    const conflict = await this.reserveCopyTarget(conflictResolvedUri, 'conflict');
    if (conflict !== undefined) return conflict;
    return this.resolveAvailableConflictTarget(targetUri, 2);
  }

  private async resolveAvailableConflictTarget(
    targetUri: string,
    startIndex: number
  ): Promise<DownloadCopyTargetResolution> {
    const normalizedStartIndex = Math.max(1, Math.floor(startIndex));
    for (let index = normalizedStartIndex; index <= 999; index += 1) {
      const candidateUri = this.buildConflictCandidateUri(targetUri, index);
      const candidate = await this.reserveCopyTarget(candidateUri, 'conflict');
      if (candidate !== undefined) return candidate;
    }
    const timestampPlan: DownloadFilenameConflictPlan = this.filenameConflictService.buildUniquifyPlan(
      `${util.generateRandomUUID()}-${this.resolveFileNameFromUri(targetUri)}`,
      1
    );
    const uniqueUri = this.appendFileNameToUri(this.resolveBaseUriFromUri(targetUri), timestampPlan.fileName);
    const unique = await this.reserveCopyTarget(uniqueUri, 'conflict');
    if (unique === undefined) throw new Error('copy_destination_unavailable');
    return unique;
  }

  private buildConflictCandidateUri(targetUri: string, conflictIndex: number): string {
    const fileName = this.resolveFileNameFromUri(targetUri);
    const conflictFileName = this.filenameConflictService.buildUniquifiedFileName(fileName, conflictIndex);
    return this.appendFileNameToUri(this.resolveBaseUriFromUri(targetUri), conflictFileName);
  }

  private resolveBaseUriFromUri(uri: string): string {
    const slashIndex = uri.lastIndexOf('/');
    return slashIndex >= 0 ? uri.substring(0, slashIndex) : '';
  }

  private resolveFileNameFromUri(uri: string): string {
    const slashIndex = uri.lastIndexOf('/');
    const encodedName = slashIndex >= 0 ? uri.substring(slashIndex + 1) : uri;
    try {
      const decodedName = decodeURIComponent(encodedName);
      return decodedName.trim().length > 0 ? decodedName : 'download.bin';
    } catch (_error) {
      return encodedName.trim().length > 0 ? encodedName : 'download.bin';
    }
  }

  private resolvePathFromUri(uri: string): string {
    return new fileUri.FileUri(uri).path;
  }

  /**
   * Open the public URI without TRUNC. A different process may have created
   * the name while the journal was being flushed. Never write through the
   * converted path, which can leave an empty entry visible in File Manager.
   */
  private async copyLocalPathToUri(sourcePath: string, targetUri: string, sourceSize: number, label: string): Promise<void> {
    if (await this.uriExists(targetUri)) {
      throw new Error('copy_destination_changed');
    }
    const output = await this.openExportDestination(targetUri);
    if (output === undefined) {
      // Some Documents providers support URI copy but return ENOENT on
      // open(CREATE) for a new child. No bytes have been copied yet.
      await this.copyToNewDocument(sourcePath, targetUri);
    } else {
      try {
        await this.copyByFileDescriptor(sourcePath, output);
      } catch (error) {
        await this.deleteZeroByteExport(targetUri);
        throw error instanceof Error ? error : new Error(this.stringifyError(error));
      }
    }
    await this.assertExportedSize(targetUri, sourceSize, label, output === undefined ? 'uri_copy' : 'fd_copy');
  }

  private async copyToNewDocument(sourcePath: string, targetUri: string): Promise<void> {
    // fileIo.copy overwrites existing names. Check both views again after
    // open(CREATE) failed, before starting this one permitted URI transfer.
    if (await this.uriExists(targetUri)) {
      throw new Error('copy_destination_changed');
    }
    try {
      await fileIo.copy(this.resolveUriFromLocalPath(sourcePath), targetUri);
    } catch (error) {
      await this.deleteZeroByteExport(targetUri);
      if (this.isFolderError(error)) {
        let missing = false;
        try {
          missing = !await this.uriExists(targetUri);
        } catch (_statError) {
          // A revoked grant may hide a partially written file.
        }
        if (missing) throw new DownloadFolderUnavailableError(this.stringifyError(error));
      }
      throw error instanceof Error ? error : new Error(this.stringifyError(error));
    }
  }

  private async copyByFileDescriptor(sourcePath: string, output: fileIo.File): Promise<void> {
    try {
      const input = await fileIo.open(sourcePath, fileIo.OpenMode.READ_ONLY);
      try {
        await this.transferFileDescriptors(input.fd, output.fd);
        await fileIo.fsync(output.fd);
      } finally {
        await fileIo.close(input);
      }
    } finally {
      // Close the output even on a failed input close. Both close failures and
      // deferred write errors from fsync prevent the source being discarded.
      await fileIo.close(output);
    }
  }

  private async transferFileDescriptors(inputFd: number, outputFd: number): Promise<void> {
    try {
      await fileIo.copyFile(inputFd, outputFd);
    } catch (error) {
      // Only a provider that lacks descriptor copy can switch to streaming.
      // Never restart a partially written, out-of-space or oversized file.
      const code = (error as BusinessError).code;
      if ((code !== 13900031 && code !== 13900016 && code !== 801) ||
        (await fileIo.stat(outputFd)).size !== 0) {
        throw error instanceof Error ? error : new Error(this.stringifyError(error));
      }
      await this.rewriteFileDescriptors(inputFd, outputFd);
    }
  }

  private async openExportDestination(targetUri: string): Promise<fileIo.File | undefined> {
    const mode = fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE;
    let output: fileIo.File;
    try {
      output = await fileIo.open(targetUri, mode);
    } catch (error) {
      if ((error as BusinessError).code === 13900002) {
        return undefined;
      }
      if (this.isFolderError(error)) {
        throw new DownloadFolderUnavailableError(this.stringifyError(error));
      }
      throw error instanceof Error ? error : new Error(this.stringifyError(error));
    }
    try {
      const stat = await fileIo.stat(output.fd);
      if (!stat.isFile() || stat.size !== 0) throw new Error('copy_destination_not_empty');
      return output;
    } catch (error) {
      // Never clean up a destination that was already populated at open.
      await fileIo.close(output);
      throw error instanceof Error ? error : new Error(this.stringifyError(error));
    }
  }

  private isFolderError(error: Object | Error): boolean {
    const code = (error as BusinessError).code;
    return code === 13900001 || code === 13900012 || code === 13900002 ||
      code === 13900018 || code === 13900027;
  }

  private async rewriteFileDescriptors(inputFd: number, outputFd: number): Promise<void> {
    let inputOffset = 0;
    const chunk = new ArrayBuffer(LOCAL_COPY_CHUNK_BYTES);
    while (true) {
      const bytesRead = await fileIo.read(inputFd, chunk, {
        offset: inputOffset,
        length: LOCAL_COPY_CHUNK_BYTES
      });
      if (bytesRead === 0) {
        return;
      }
      if (bytesRead < 0 || bytesRead > chunk.byteLength) throw new Error('copy_read_failed');
      const payload = bytesRead === chunk.byteLength ? chunk : chunk.slice(0, bytesRead);
      // read() offset is the file position. write() does not take that same
      // number: the official copy sample only passes the buffer length and lets
      // the destination descriptor advance. Passing the file position here drops
      // everything after the first chunk.
      let written = 0;
      while (written < payload.byteLength) {
        const remaining = written === 0 ? payload : payload.slice(written);
        const bytesWritten = await fileIo.write(outputFd, remaining, { length: remaining.byteLength });
        if (bytesWritten <= 0 || bytesWritten > remaining.byteLength) throw new Error('copy_write_stalled');
        written += bytesWritten;
      }
      inputOffset += bytesRead;
    }
  }

  private async assertExportedSize(
    targetUri: string,
    sourceSize: number,
    label: string,
    stage: string
  ): Promise<void> {
    const exportedSize = await this.readCommittedExportSize(targetUri);
    hilog.info(
      DOWNLOAD_FILE_RESOLUTION_DOMAIN,
      DOWNLOAD_FILE_RESOLUTION_TAG,
      'copy size label=%{public}s stage=%{public}s sourceSize=%{public}s targetSize=%{public}s',
      label,
      stage,
      String(sourceSize),
      String(exportedSize)
    );
    if (exportedSize !== sourceSize) {
      if (exportedSize === 0) await this.deleteZeroByteExport(targetUri);
      throw new Error(`copy_size_mismatch source=${sourceSize} target=${exportedSize}`);
    }
  }

  async isCompleteExport(uri: string, expectedBytes: number): Promise<boolean> {
    const targetUri = uri.trim();
    if (!targetUri.startsWith('file://') || !Number.isSafeInteger(expectedBytes) || expectedBytes <= 0) {
      return false;
    }
    return await this.readCommittedExportSize(targetUri) === expectedBytes;
  }

  // File Manager sees the URI. A converted path can contradict its size,
  // but can never establish that an unreadable URI is a complete export.
  private async readCommittedExportSize(targetUri: string): Promise<number> {
    const uriSize = await this.getFileSize(targetUri);
    if (uriSize < 0) return -1;
    try {
      const pathSize = await this.getFileSize(this.resolvePathFromUri(targetUri));
      if (pathSize >= 0 && uriSize !== pathSize) return -1;
    } catch (_error) {
      // A provider may expose its file only through the URI.
    }
    return uriSize;
  }

  private async deleteZeroByteExport(targetUri: string): Promise<void> {
    const visibleSize = await this.readCommittedExportSize(targetUri);
    if (visibleSize !== 0) {
      return;
    }
    // A failed stat can mean revoked access to a nonempty public document.
    // Refuse to delete on ambiguous size or via an unverified alternate path.
    try {
      await fileIo.unlink(targetUri);
    } catch (_error) {
      try {
        const path = this.resolvePathFromUri(targetUri);
        if (await this.getFileSize(path) === 0 && await this.getFileSize(targetUri) === 0) {
          await fileIo.unlink(path);
        }
      } catch (_pathError) {
      }
    }
  }

  async getFileSize(path: string): Promise<number> {
    const normalizedPath = path.trim();
    if (normalizedPath.length <= 0) {
      return -1;
    }
    try {
      const stat = await fileIo.stat(normalizedPath);
      return stat.isFile() && Number.isSafeInteger(stat.size) && stat.size >= 0 ? stat.size : -1;
    } catch (_error) {
      return -1;
    }
  }

  private async pathExists(path: string): Promise<boolean> {
    try {
      return await fileIo.access(path);
    } catch (_error) {
      return false;
    }
  }

  private stringifyError(error: Object | Error | undefined | null): string {
    if (error === undefined || error === null) {
      return 'unknown';
    }
    const record = error as Record<string, Object | string | number | boolean | undefined>;
    const code = record['code'];
    const message = record['message'];
    if (code !== undefined && code !== null && message !== undefined && message !== null) {
      return 'code=' + String(code) + ' message=' + String(message);
    }
    if (code !== undefined && code !== null) {
      return 'code=' + String(code);
    }
    if (message !== undefined && message !== null) {
      return 'message=' + String(message);
    }
    try {
      return JSON.stringify(error);
    } catch (_jsonError) {
      return String(error);
    }
  }
}
