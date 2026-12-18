import { relationalStore } from '@kit.ArkData';
import { AppRuntimeContext } from '../../app/runtime/AppRuntimeContext';

export type SyncRecoveryStage =
  'reading' | 'remote_write' | 'remote_confirmed' | 'local_apply' | 'checkpoint' | 'bookshelf';

export interface SyncRecoveryRecord {
  stage: SyncRecoveryStage;
  detail: string;
}

// A checkpoint must survive rollback of the very browser transaction it protects.
// Keep these small records out of both BrowserDatabase and the distributed replica.
export class SyncRecoveryStore {
  private opening?: Promise<relationalStore.RdbStore>;

  private async openDatabase(): Promise<relationalStore.RdbStore> {
    const store = await relationalStore.getRdbStore(AppRuntimeContext.getApplicationContext(), {
      name: 'aira_sync_recovery.db',
      securityLevel: relationalStore.SecurityLevel.S1
    });
    try {
      await store.executeSql(
        'CREATE TABLE IF NOT EXISTS sync_recovery_v1 (scope TEXT PRIMARY KEY NOT NULL, ' +
        'stage TEXT NOT NULL, detail TEXT NOT NULL)'
      );
      return store;
    } catch (error) {
      store.close();
      throw error as Error;
    }
  }

  private database(): Promise<relationalStore.RdbStore> {
    if (!this.opening) {
      this.opening = this.openDatabase().catch((error: Error): relationalStore.RdbStore => {
        this.opening = undefined;
        throw error;
      });
    }
    return this.opening;
  }

  async pendingScopes(): Promise<Set<string>> {
    const store = await this.database();
    const rows = await store.querySql('SELECT scope FROM sync_recovery_v1');
    try {
      const scopes = new Set<string>();
      while (rows.goToNextRow()) {
        scopes.add(rows.getString(0));
      }
      return scopes;
    } finally {
      rows.close();
    }
  }

  async read(scope: string): Promise<SyncRecoveryRecord | undefined> {
    const store = await this.database();
    const rows = await store.querySql('SELECT stage, detail FROM sync_recovery_v1 WHERE scope = ?', [scope]);
    try {
      if (!rows.goToNextRow()) {
        return undefined;
      }
      const stage = rows.getString(0);
      if (stage !== 'reading' && stage !== 'remote_write' && stage !== 'remote_confirmed' &&
        stage !== 'local_apply' && stage !== 'checkpoint' && stage !== 'bookshelf') {
        throw new Error('Unknown sync recovery stage');
      }
      return { stage: stage as SyncRecoveryStage, detail: rows.getString(1) };
    } finally {
      rows.close();
    }
  }

  async write(scope: string, stage: SyncRecoveryStage, detail: string): Promise<void> {
    const store = await this.database();
    await store.executeSql(
      'INSERT OR REPLACE INTO sync_recovery_v1 (scope, stage, detail) VALUES (?, ?, ?)', [scope, stage, detail]
    );
  }

  async remove(scope: string): Promise<void> {
    const store = await this.database();
    await store.executeSql('DELETE FROM sync_recovery_v1 WHERE scope = ?', [scope]);
  }
}
