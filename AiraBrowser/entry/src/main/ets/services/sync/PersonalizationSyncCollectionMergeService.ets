import { PersonalizationSyncItemTombstone } from '../../common/models/PersonalizationSyncModels';

export type PersonalizationSyncCollectionItemIdResolver<T> = (item: T) => string;
export type PersonalizationSyncCollectionItemTimestampResolver<T> = (item: T) => number;

export interface PersonalizationSyncCollectionMergeResult<T> {
  items: T[];
  tombstones: PersonalizationSyncItemTombstone[];
}

export type PersonalizationSyncCollectionMergeIntent = 'ordinary' | 'provider-switch';

export class PersonalizationSyncCollectionMergeService {
  merge<T>(
    localItems: T[],
    remoteItems: T[],
    localTombstones: PersonalizationSyncItemTombstone[],
    remoteTombstones: PersonalizationSyncItemTombstone[],
    resolveId: PersonalizationSyncCollectionItemIdResolver<T>,
    resolveUpdatedAt: PersonalizationSyncCollectionItemTimestampResolver<T>,
    intent: PersonalizationSyncCollectionMergeIntent = 'ordinary'
  ): PersonalizationSyncCollectionMergeResult<T> {
    // Preserve first-seen order and the first matching item on each side. Repeated find()
    // and tombstone scans were quadratic, including when reapplying a merged search section.
    const ids = new Set<string>();
    const localById = this.indexItems(localItems, resolveId, ids);
    const remoteById = this.indexItems(remoteItems, resolveId, ids);
    const latestDeletion = new Map<string, number>();
    const collect = (value: PersonalizationSyncItemTombstone): void => {
      const id = value.id.trim();
      if (id.length > 0) {
        ids.add(id);
        latestDeletion.set(id, Math.max(latestDeletion.get(id) ?? 0, this.normalizeTimestamp(value.deletedAt)));
      }
    };
    localTombstones.forEach(collect);
    remoteTombstones.forEach(collect);
    const items: T[] = [];
    const tombstones: PersonalizationSyncItemTombstone[] = [];
    ids.forEach((id: string) => {
      const localItem = localById.get(id);
      const remoteItem = remoteById.get(id);
      const deletedAt = latestDeletion.get(id) ?? 0;
      const localUpdatedAt = localItem === undefined ? 0 : this.normalizeTimestamp(resolveUpdatedAt(localItem));
      const remoteUpdatedAt = remoteItem === undefined ? 0 : this.normalizeTimestamp(resolveUpdatedAt(remoteItem));
      const liveUpdatedAt = Math.max(localUpdatedAt, remoteUpdatedAt);
      const preservesLive = intent === 'provider-switch' && (localItem !== undefined || remoteItem !== undefined);
      if (deletedAt > 0 && deletedAt >= liveUpdatedAt && !preservesLive) {
        tombstones.push({ id: id, deletedAt: deletedAt });
        return;
      }
      if (localItem !== undefined) {
        items.push(localItem);
        return;
      }
      if (remoteItem !== undefined) {
        items.push(remoteItem);
      }
    });
    return {
      items: items,
      tombstones: tombstones
    };
  }

  private indexItems<T>(
    items: T[],
    resolveId: PersonalizationSyncCollectionItemIdResolver<T>,
    ids: Set<string>
  ): Map<string, T> {
    const byId = new Map<string, T>();
    items.forEach((item: T): void => {
      const id = resolveId(item).trim();
      if (id.length > 0 && !byId.has(id)) {
        ids.add(id);
        byId.set(id, item);
      }
    });
    return byId;
  }

  private normalizeTimestamp(value: number): number {
    const normalized = Number(value);
    if (!Number.isFinite(normalized) || normalized < 0) {
      return 0;
    }
    return Math.floor(normalized);
  }
}
