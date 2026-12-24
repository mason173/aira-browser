import { Want } from '@kit.AbilityKit';
import {
  UserScriptInstallSessionCoordinator,
  UserScriptInstallSourceResult
} from './UserScriptInstallSessionCoordinator';
import { UserScriptExternalImportService } from '../../services/userscripts/UserScriptExternalImportService';
import {
  UserScriptExternalImportEnvelope,
  UserScriptExternalImportRuntime
} from './UserScriptExternalImportRuntime';
import { resolveAppResourceText } from '../resources/AppResourceText';

export interface UserScriptExternalImportLaunchHost {
  waitForContentReady: () => Promise<void>;
  openUserScripts: (source: string) => Promise<boolean>;
}

export class UserScriptExternalImportCoordinator {
  private readonly installSession: UserScriptInstallSessionCoordinator;
  private readonly externalImportService: UserScriptExternalImportService;
  private static requestSequence: number = 0;
  private latestRequestId: string = '';
  private importToken: string = '';
  private ingressDestroyed: boolean = false;

  constructor(
    installSession: UserScriptInstallSessionCoordinator,
    externalImportService: UserScriptExternalImportService = new UserScriptExternalImportService()
  ) {
    this.installSession = installSession;
    this.externalImportService = externalImportService;
  }

  handleExternalImportWant(
    want: Want,
    source: string,
    host: UserScriptExternalImportLaunchHost
  ): boolean {
    if (this.ingressDestroyed || !this.externalImportService.isCandidate(want)) {
      return false;
    }
    const requestId = `external_user_script_${Date.now()}_${++UserScriptExternalImportCoordinator.requestSequence}`;
    this.releasePendingImport();
    this.latestRequestId = requestId;
    void this.prepareAndStage(want, requestId, source, host);
    return true;
  }

  destroyExternalImportIngress(): void {
    this.ingressDestroyed = true;
    this.releasePendingImport();
  }

  private releasePendingImport(): void {
    this.installSession.releaseSourceImport(this.importToken);
    this.importToken = '';
    if (this.latestRequestId.length > 0) {
      UserScriptExternalImportRuntime.consume(this.latestRequestId);
    }
  }

  private async prepareAndStage(
    want: Want,
    requestId: string,
    source: string,
    host: UserScriptExternalImportLaunchHost
  ): Promise<void> {
    let envelope: UserScriptExternalImportEnvelope;
    let token: string = '';
    try {
      const uri = this.externalImportService.resolveSourceUri(want);
      token = this.installSession.beginSourceImport();
      this.importToken = token;
      const result: UserScriptInstallSourceResult = token.length === 0 ? {
        status: 'failed',
        errorMessage: resolveAppResourceText($r('app.string.user_script_busy_another_window_install'))
      } : await this.installSession.loadSource({ type: 'file_uri', uri: uri }, undefined, token);
      envelope = this.buildEnvelope(requestId, token, result);
    } catch (error) {
      envelope = {
        requestId: requestId,
        importToken: '',
        status: 'failed',
        errorMessage: this.externalImportService.buildUserFacingError(error)
      };
    }
    if (this.ingressDestroyed || requestId !== this.latestRequestId ||
      (token.length > 0 && !this.installSession.isCurrentSourceImport(undefined, token))) {
      return;
    }
    if (envelope.status === 'failed') {
      this.installSession.releaseSourceImport(token);
    }
    UserScriptExternalImportRuntime.stage(envelope);
    if (!UserScriptExternalImportRuntime.isPending(requestId)) {
      return;
    }
    let handled = false;
    try {
      await host.waitForContentReady();
      if (this.ingressDestroyed || !UserScriptExternalImportRuntime.isPending(requestId)) {
        return;
      }
      if (envelope.status === 'prepared' && !this.installSession.isCurrentSourceImport(undefined, token)) {
        UserScriptExternalImportRuntime.consume(requestId);
        return;
      }
      handled = await host.openUserScripts(source);
    } catch (_error) {
    }
    if (!handled) {
      UserScriptExternalImportRuntime.consume(requestId);
      this.installSession.releaseSourceImport(token);
    }
  }

  private buildEnvelope(
    requestId: string,
    token: string,
    result: UserScriptInstallSourceResult
  ): UserScriptExternalImportEnvelope {
    switch (result.status) {
      case 'loaded':
        return {
          requestId: requestId,
          importToken: token,
          status: 'prepared',
          errorMessage: ''
        };
      case 'failed':
        return {
          requestId: requestId,
          importToken: '',
          status: 'failed',
          errorMessage: result.errorMessage
        };
      case 'cancelled':
        return {
          requestId: requestId,
          importToken: '',
          status: 'failed',
          errorMessage: resolveAppResourceText($r('app.string.user_script_import_cancelled'))
        };
    }
  }
}
