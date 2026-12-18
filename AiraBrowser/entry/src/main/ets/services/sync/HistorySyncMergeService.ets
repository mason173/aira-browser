import {
  HISTORY_SYNC_MAX_VISITS,
  HistorySyncDeleteRange,
  HistorySyncExactTombstone,
  HistorySyncRetentionFrontier,
  HistorySyncVisit,
  HuaweiSpaceHistorySyncState
} from '../../common/models/HistorySyncModels';
import { AiraSyncCooperativeThrottle } from './AiraSyncWorkThrottleService';
import urlUtils from '@ohos.url';

const HISTORY_RETENTION_FRONTIER_GRANULARITY_MS: number = 24 * 60 * 60 * 1000;

export interface HistorySyncMergePlan {
  merged: HuaweiSpaceHistorySyncState;
  localApplyRequired: boolean;
  remoteWriteRequired: boolean;
}

export class HistorySyncMergeService {
  // A detached publication may contain a deletion we cannot see. The retention
  // frontier alone cannot establish causal order between different device clocks.
  // Allow deletions and new activity, but never reintroduce a missing historical
  // visit while its deletion evidence is unavailable. Do not drop it silently.
  assertNoDetachedReplay(
    merged: HuaweiSpaceHistorySyncState, local: HuaweiSpaceHistorySyncState, protectedThrough: number
  ): void {
    if (!(protectedThrough > 0)) {
      return;
    }
    const present = new Set<string>();
    for (const visit of local.visits) {
      present.add(visit.visitId);
    }
    for (const visit of merged.visits) {
      if (visit.visitedAt <= protectedThrough && !present.has(visit.visitId)) {
        throw new Error('华为云空间旧快照尚未恢复，已暂停导入无法确认删除状态的历史记录。');
      }
    }
  }

  emptyState(): HuaweiSpaceHistorySyncState {
    return {
      visits: [],
      tombstones: [],
      deleteRanges: [],
      clearBefore: 0,
      retentionFrontier: this.emptyRetentionFrontier()
    };
  }

  merge(
    preferred: HuaweiSpaceHistorySyncState,
    incoming: HuaweiSpaceHistorySyncState,
    now: number = Date.now()
  ): HuaweiSpaceHistorySyncState {
    const urls = new Map<string, string>();
    return this.mergeNormalized(this.normalizeInput(preferred, urls), this.normalizeInput(incoming, urls), now);
  }

  mergeKeepingPreferredVisits(
    preferred: HuaweiSpaceHistorySyncState,
    incoming: HuaweiSpaceHistorySyncState,
    now: number = Date.now()
  ): HuaweiSpaceHistorySyncState {
    const urls = new Map<string, string>();
    return this.mergeNormalized(this.normalizeInput(preferred, urls), this.normalizeInput(incoming, urls), now, true);
  }

  planMergeKeepingPreferredVisits(
    remote: HuaweiSpaceHistorySyncState,
    local: HuaweiSpaceHistorySyncState,
    now: number = Date.now()
  ): HistorySyncMergePlan {
    const urls = new Map<string, string>();
    const remoteState = this.normalizeInput(remote, urls);
    const localState = this.normalizeInput(local, urls);
    const merged = this.mergeNormalized(remoteState, localState, now, true);
    const comparable = this.orderDeletionFacts(merged);
    return {
      merged: merged,
      localApplyRequired: !this.sameNormalizedState(comparable, localState),
      remoteWriteRequired: !this.sameNormalizedState(comparable, remoteState)
    };
  }

  async mergeCooperatively(
    preferred: HuaweiSpaceHistorySyncState,
    incoming: HuaweiSpaceHistorySyncState,
    throttle: AiraSyncCooperativeThrottle,
    now: number = Date.now()
  ): Promise<HuaweiSpaceHistorySyncState> {
    return this.mergeInternalCooperatively(preferred, incoming, now, false, throttle);
  }

  async mergeKeepingPreferredVisitsCooperatively(
    preferred: HuaweiSpaceHistorySyncState,
    incoming: HuaweiSpaceHistorySyncState,
    throttle: AiraSyncCooperativeThrottle,
    now: number = Date.now()
  ): Promise<HuaweiSpaceHistorySyncState> {
    return this.mergeInternalCooperatively(preferred, incoming, now, true, throttle);
  }

  async sameStateCooperatively(
    left: HuaweiSpaceHistorySyncState,
    right: HuaweiSpaceHistorySyncState,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<boolean> {
    const normalizedLeft = await this.normalizeCooperatively(left, throttle);
    await throttle.afterStage();
    const normalizedRight = await this.normalizeCooperatively(right, throttle);
    if (normalizedLeft.clearBefore !== normalizedRight.clearBefore ||
      JSON.stringify(normalizedLeft.retentionFrontier) !== JSON.stringify(normalizedRight.retentionFrontier) ||
      normalizedLeft.visits.length !== normalizedRight.visits.length ||
      normalizedLeft.tombstones.length !== normalizedRight.tombstones.length ||
      normalizedLeft.deleteRanges.length !== normalizedRight.deleteRanges.length) {
      return false;
    }
    for (let index = 0; index < normalizedLeft.visits.length; index += 1) {
      if (JSON.stringify(normalizedLeft.visits[index]) !== JSON.stringify(normalizedRight.visits[index])) {
        return false;
      }
      await throttle.afterBatchItem(index + 1);
    }
    for (let index = 0; index < normalizedLeft.tombstones.length; index += 1) {
      if (JSON.stringify(normalizedLeft.tombstones[index]) !== JSON.stringify(normalizedRight.tombstones[index])) {
        return false;
      }
      await throttle.afterBatchItem(index + 1);
    }
    for (let index = 0; index < normalizedLeft.deleteRanges.length; index += 1) {
      if (JSON.stringify(normalizedLeft.deleteRanges[index]) !== JSON.stringify(normalizedRight.deleteRanges[index])) {
        return false;
      }
      await throttle.afterBatchItem(index + 1);
    }
    return true;
  }

  async normalizeCooperatively(
    value: HuaweiSpaceHistorySyncState,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistorySyncState> {
    const visits = await this.mergeVisitsCooperatively(
      [],
      Array.isArray(value?.visits) ? value.visits : [],
      false,
      throttle
    );
    const tombstones = await this.mergeTombstonesCooperatively(
      [],
      Array.isArray(value?.tombstones) ? value.tombstones : [],
      throttle
    );
    const deleteRanges = await this.mergeDeleteRangesCooperatively(
      [],
      Array.isArray(value?.deleteRanges) ? value.deleteRanges : [],
      throttle
    );
    const sortedVisits = await this.sortVisitsCooperatively(visits, throttle);
    const sortedTombstones = await this.sortTombstonesCooperatively(tombstones, throttle);
    const sortedDeleteRanges = await this.sortDeleteRangesCooperatively(deleteRanges, throttle);
    return {
      visits: sortedVisits,
      tombstones: sortedTombstones,
      deleteRanges: sortedDeleteRanges,
      clearBefore: this.normalizeTimestamp(value?.clearBefore),
      retentionFrontier: this.normalizeRetentionFrontier(value?.retentionFrontier)
    };
  }

  private async mergeInternalCooperatively(
    preferred: HuaweiSpaceHistorySyncState,
    incoming: HuaweiSpaceHistorySyncState,
    now: number,
    keepPreferredVisitConflicts: boolean,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistorySyncState> {
    const preferredState = await this.normalizeCooperatively(preferred, throttle);
    await throttle.afterStage();
    const incomingState = await this.normalizeCooperatively(incoming, throttle);
    await throttle.afterStage();
    const tombstones = await this.mergeTombstonesCooperatively(
      preferredState.tombstones,
      incomingState.tombstones,
      throttle
    );
    const deleteRanges = await this.mergeDeleteRangesCooperatively(
      preferredState.deleteRanges,
      incomingState.deleteRanges,
      throttle
    );
    const clearBefore = Math.max(preferredState.clearBefore, incomingState.clearBefore);
    let retentionFrontier = this.mergeRetentionFrontiers(
      preferredState.retentionFrontier,
      incomingState.retentionFrontier
    );
    const retentionCutoff = this.resolveRetentionCutoff();
    const durableCutoff = this.resolveDurableRetentionCutoff(retentionCutoff);
    if (durableCutoff > retentionFrontier.cutoffAt) {
      retentionFrontier = {
        cutoffAt: durableCutoff,
        boundaryVisitedAt: retentionFrontier.boundaryVisitedAt,
        boundaryVisitId: retentionFrontier.boundaryVisitId,
        updatedAt: Math.max(retentionFrontier.updatedAt, Math.max(0, Math.floor(now)))
      };
    }
    const mergedVisits = await this.mergeVisitsCooperatively(
      preferredState.visits,
      incomingState.visits,
      keepPreferredVisitConflicts,
      throttle
    );
    const tombstoneIds = new Set<string>();
    for (let index = 0; index < tombstones.length; index += 1) {
      tombstoneIds.add(tombstones[index].visitId);
      await throttle.afterBatchItem(index + 1);
    }
    const rangesByUrl = new Map<string, HistorySyncDeleteRange[]>();
    for (let index = 0; index < deleteRanges.length; index += 1) {
      const range = deleteRanges[index];
      const ranges = rangesByUrl.get(range.url) ?? [];
      ranges.push(range);
      rangesByUrl.set(range.url, ranges);
      await throttle.afterBatchItem(index + 1);
    }
    const visits: HistorySyncVisit[] = [];
    for (let index = 0; index < mergedVisits.length; index += 1) {
      const visit = mergedVisits[index];
      const ranges = rangesByUrl.get(visit.url) ?? [];
      const deletedByRange = ranges.some((range: HistorySyncDeleteRange): boolean => {
        return visit.visitedAt >= range.startedAt && visit.visitedAt <= range.endedAt;
      });
      if (visit.visitedAt >= retentionCutoff && visit.visitedAt > clearBefore &&
        !this.isBehindRetentionFrontier(visit, retentionFrontier) &&
        !tombstoneIds.has(visit.visitId) && !deletedByRange) {
        visits.push(visit);
      }
      await throttle.afterBatchItem(index + 1);
    }
    const sortedVisits = await this.sortVisitsCooperatively(visits, throttle);
    if (sortedVisits.length > HISTORY_SYNC_MAX_VISITS) {
      const boundary = sortedVisits[HISTORY_SYNC_MAX_VISITS - 1];
      const boundaryAdvances = boundary.visitedAt > retentionFrontier.boundaryVisitedAt ||
        (boundary.visitedAt === retentionFrontier.boundaryVisitedAt &&
          boundary.visitId.localeCompare(retentionFrontier.boundaryVisitId) > 0);
      if (boundaryAdvances) {
        retentionFrontier = {
          cutoffAt: retentionFrontier.cutoffAt,
          boundaryVisitedAt: boundary.visitedAt,
          boundaryVisitId: boundary.visitId,
          updatedAt: Math.max(retentionFrontier.updatedAt, Math.max(0, Math.floor(now)))
        };
      }
    }
    const retainedVisits: HistorySyncVisit[] = [];
    for (let index = 0;
      index < sortedVisits.length && retainedVisits.length < HISTORY_SYNC_MAX_VISITS;
      index += 1) {
      if (!this.isBehindRetentionFrontier(sortedVisits[index], retentionFrontier)) {
        retainedVisits.push(sortedVisits[index]);
      }
      await throttle.afterBatchItem(index + 1);
    }
    const retainedTombstones: HistorySyncExactTombstone[] = [];
    for (let index = 0; index < tombstones.length; index += 1) {
      if (tombstones[index].deletedAt >= retentionCutoff) {
        retainedTombstones.push(tombstones[index]);
      }
      await throttle.afterBatchItem(index + 1);
    }
    const retainedRanges: HistorySyncDeleteRange[] = [];
    for (let index = 0; index < deleteRanges.length; index += 1) {
      if (deleteRanges[index].endedAt >= retentionCutoff) {
        retainedRanges.push(deleteRanges[index]);
      }
      await throttle.afterBatchItem(index + 1);
    }
    return {
      visits: retainedVisits,
      tombstones: retainedTombstones,
      deleteRanges: retainedRanges,
      clearBefore,
      retentionFrontier
    };
  }

  private async sortVisitsCooperatively(
    values: HistorySyncVisit[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HistorySyncVisit[]> {
    if (values.length <= 1) {
      return values.slice();
    }
    let source = values.slice();
    let target = values.slice();
    let width = 1;
    let processed = 0;
    while (width < source.length) {
      for (let start = 0; start < source.length; start += width * 2) {
        let left = start;
        const leftEnd = Math.min(start + width, source.length);
        let right = leftEnd;
        const rightEnd = Math.min(start + width * 2, source.length);
        let output = start;
        while (left < leftEnd || right < rightEnd) {
          if (right >= rightEnd ||
            (left < leftEnd && this.compareVisits(source[left], source[right]) <= 0)) {
            target[output] = source[left];
            left += 1;
          } else {
            target[output] = source[right];
            right += 1;
          }
          output += 1;
          processed += 1;
        }
      }
      const swap = source;
      source = target;
      target = swap;
      width *= 2;
      // Yield once per completed pass, not once per element moved. Awaiting inside the move loop
      // dominated oversized merges: a 1575-visit state is ~17k element moves per sort and the merge
      // runs six normalizations, so per-element awaits cost ~113k awaits in one initial merge, which
      // device logs measured at ~137 s. A pass is already a consistent intermediate state, so
      // yielding at its boundary is both correct and ~1.5k-times cheaper.
      await throttle.afterBatchItem(processed);
    }
    return source;
  }

  private async sortTombstonesCooperatively(
    values: HistorySyncExactTombstone[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HistorySyncExactTombstone[]> {
    if (values.length <= 1) {
      return values.slice();
    }
    let source = values.slice();
    let target = values.slice();
    let width = 1;
    let processed = 0;
    while (width < source.length) {
      for (let start = 0; start < source.length; start += width * 2) {
        let left = start;
        const leftEnd = Math.min(start + width, source.length);
        let right = leftEnd;
        const rightEnd = Math.min(start + width * 2, source.length);
        let output = start;
        while (left < leftEnd || right < rightEnd) {
          if (right >= rightEnd ||
            (left < leftEnd && source[left].visitId.localeCompare(source[right].visitId) <= 0)) {
            target[output] = source[left];
            left += 1;
          } else {
            target[output] = source[right];
            right += 1;
          }
          output += 1;
          processed += 1;
        }
      }
      const swap = source;
      source = target;
      target = swap;
      width *= 2;
      await throttle.afterBatchItem(processed);
    }
    return source;
  }

  private async sortDeleteRangesCooperatively(
    values: HistorySyncDeleteRange[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HistorySyncDeleteRange[]> {
    if (values.length <= 1) {
      return values.slice();
    }
    let source = values.slice();
    let target = values.slice();
    let width = 1;
    let processed = 0;
    while (width < source.length) {
      for (let start = 0; start < source.length; start += width * 2) {
        let left = start;
        const leftEnd = Math.min(start + width, source.length);
        let right = leftEnd;
        const rightEnd = Math.min(start + width * 2, source.length);
        let output = start;
        while (left < leftEnd || right < rightEnd) {
          if (right >= rightEnd ||
            (left < leftEnd && source[left].rangeId.localeCompare(source[right].rangeId) <= 0)) {
            target[output] = source[left];
            left += 1;
          } else {
            target[output] = source[right];
            right += 1;
          }
          output += 1;
          processed += 1;
        }
      }
      const swap = source;
      source = target;
      target = swap;
      width *= 2;
      await throttle.afterBatchItem(processed);
    }
    return source;
  }

  // Only for states returned by normalize or a previous merge. Visits are
  // already unique, validated and sorted. Deletion facts keep left-first wire
  // order in a merged result, so restore canonical order before folding it again.
  mergeNormalized(
    preferred: HuaweiSpaceHistorySyncState,
    incoming: HuaweiSpaceHistorySyncState,
    now: number = Date.now(),
    keepPreferredVisitConflicts: boolean = false
  ): HuaweiSpaceHistorySyncState {
    const preferredState = this.orderDeletionFacts(preferred);
    const incomingState = this.orderDeletionFacts(incoming);
    const tombstones = this.mergeTombstones(preferredState.tombstones, incomingState.tombstones);
    const deleteRanges = this.mergeNormalizedRanges(preferredState.deleteRanges, incomingState.deleteRanges);
    const clearBefore = Math.max(preferredState.clearBefore, incomingState.clearBefore);
    let retentionFrontier = this.mergeRetentionFrontiers(
      preferredState.retentionFrontier,
      incomingState.retentionFrontier
    );
    const retentionCutoff = this.resolveRetentionCutoff();
    const durableCutoff = this.resolveDurableRetentionCutoff(retentionCutoff);
    if (durableCutoff > retentionFrontier.cutoffAt) {
      retentionFrontier = {
        cutoffAt: durableCutoff,
        boundaryVisitedAt: retentionFrontier.boundaryVisitedAt,
        boundaryVisitId: retentionFrontier.boundaryVisitId,
        updatedAt: Math.max(retentionFrontier.updatedAt, Math.max(0, Math.floor(now)))
      };
    }
    // Match the cooperative path: index deletion facts once, instead of scanning
    // all tombstones/ranges for every visit in a worker merge.
    const tombstoneIds = new Set<string>();
    for (let index = 0; index < tombstones.length; index += 1) {
      tombstoneIds.add(tombstones[index].visitId);
    }
    const rangesByUrl = new Map<string, HistorySyncDeleteRange[]>();
    for (let index = 0; index < deleteRanges.length; index += 1) {
      const range = deleteRanges[index];
      const ranges = rangesByUrl.get(range.url) ?? [];
      ranges.push(range);
      rangesByUrl.set(range.url, ranges);
    }
    const visits = this.mergeSortedVisits(
      preferredState.visits,
      incomingState.visits,
      keepPreferredVisitConflicts
    )
      .filter((visit: HistorySyncVisit): boolean => {
        return visit.visitedAt >= retentionCutoff &&
          !this.isDeleted(visit, tombstoneIds, rangesByUrl, clearBefore, retentionFrontier);
      });
    if (visits.length > HISTORY_SYNC_MAX_VISITS) {
      const boundary = visits[HISTORY_SYNC_MAX_VISITS - 1];
      const boundaryAdvances = boundary.visitedAt > retentionFrontier.boundaryVisitedAt ||
        (boundary.visitedAt === retentionFrontier.boundaryVisitedAt &&
          boundary.visitId.localeCompare(retentionFrontier.boundaryVisitId) > 0);
      if (boundaryAdvances) {
        retentionFrontier = {
          cutoffAt: retentionFrontier.cutoffAt,
          boundaryVisitedAt: boundary.visitedAt,
          boundaryVisitId: boundary.visitId,
          updatedAt: Math.max(retentionFrontier.updatedAt, Math.max(0, Math.floor(now)))
        };
      }
    }
    const retainedVisits = visits
      .filter((visit: HistorySyncVisit): boolean => !this.isBehindRetentionFrontier(visit, retentionFrontier))
      .slice(0, HISTORY_SYNC_MAX_VISITS);
    const retainedTombstones = tombstones.filter((value: HistorySyncExactTombstone): boolean => {
      return value.deletedAt >= retentionCutoff;
    });
    const retainedRanges = deleteRanges.filter((value: HistorySyncDeleteRange): boolean => {
      return value.endedAt >= retentionCutoff;
    });
    return {
      visits: retainedVisits,
      tombstones: retainedTombstones,
      deleteRanges: retainedRanges,
      clearBefore,
      retentionFrontier
    };
  }

  sameState(left: HuaweiSpaceHistorySyncState, right: HuaweiSpaceHistorySyncState): boolean {
    const urls = new Map<string, string>();
    return this.sameNormalizedState(this.normalizeInput(left, urls), this.normalizeInput(right, urls));
  }

  normalize(value: HuaweiSpaceHistorySyncState): HuaweiSpaceHistorySyncState {
    return this.normalizeInput(value, new Map<string, string>());
  }

  // Only for fully validated compact records. The codec checks canonical fields,
  // unique ordered keys and deterministic bucket membership before this call.
  orderValidatedSnapshot(value: HuaweiSpaceHistorySyncState): HuaweiSpaceHistorySyncState {
    return this.orderDeletionFacts({
      visits: this.sortedIfNeeded(value.visits, (a: HistorySyncVisit, b: HistorySyncVisit): number =>
        this.compareVisits(a, b)),
      tombstones: value.tombstones,
      deleteRanges: value.deleteRanges,
      clearBefore: value.clearBefore,
      retentionFrontier: value.retentionFrontier
    });
  }

  private normalizeInput(value: HuaweiSpaceHistorySyncState, urls: Map<string, string>): HuaweiSpaceHistorySyncState {
    const visits = this.mergeVisits([], Array.isArray(value?.visits) ? value.visits : [], urls);
    const tombstones = this.mergeTombstones([], Array.isArray(value?.tombstones) ? value.tombstones : []);
    const deleteRanges = this.normalizeRanges(Array.isArray(value?.deleteRanges) ? value.deleteRanges : [], urls);
    return this.orderDeletionFacts({
      visits: this.sortedIfNeeded(visits, (a: HistorySyncVisit, b: HistorySyncVisit): number => this.compareVisits(a, b)),
      tombstones: tombstones,
      deleteRanges: deleteRanges,
      clearBefore: this.normalizeTimestamp(value?.clearBefore),
      retentionFrontier: this.normalizeRetentionFrontier(value?.retentionFrontier)
    });
  }

  private sortedIfNeeded<T>(values: T[], compare: (left: T, right: T) => number): T[] {
    for (let index = 1; index < values.length; index++) {
      if (compare(values[index - 1], values[index]) > 0) {
        return values.slice().sort(compare);
      }
    }
    return values;
  }

  private orderDeletionFacts(value: HuaweiSpaceHistorySyncState): HuaweiSpaceHistorySyncState {
    return {
      visits: value.visits,
      tombstones: this.sortedIfNeeded(value.tombstones, (a: HistorySyncExactTombstone, b: HistorySyncExactTombstone): number =>
        a.visitId.localeCompare(b.visitId)),
      deleteRanges: this.sortedIfNeeded(value.deleteRanges, (a: HistorySyncDeleteRange, b: HistorySyncDeleteRange): number =>
        a.rangeId.localeCompare(b.rangeId)),
      clearBefore: value.clearBefore,
      retentionFrontier: value.retentionFrontier
    };
  }

  private sameNormalizedState(left: HuaweiSpaceHistorySyncState, right: HuaweiSpaceHistorySyncState): boolean {
    if (left.clearBefore !== right.clearBefore || left.visits.length !== right.visits.length ||
      left.tombstones.length !== right.tombstones.length || left.deleteRanges.length !== right.deleteRanges.length ||
      JSON.stringify(left.retentionFrontier) !== JSON.stringify(right.retentionFrontier)) {
      return false;
    }
    for (let index = 0; index < left.visits.length; index++) {
      if (!this.sameVisit(left.visits[index], right.visits[index])) {
        return false;
      }
    }
    for (let index = 0; index < left.tombstones.length; index++) {
      const a = left.tombstones[index];
      const b = right.tombstones[index];
      if (a.visitId !== b.visitId || a.deletedAt !== b.deletedAt) {
        return false;
      }
    }
    for (let index = 0; index < left.deleteRanges.length; index++) {
      if (!this.sameRange(left.deleteRanges[index], right.deleteRanges[index])) {
        return false;
      }
    }
    return true;
  }

  private sameVisit(a: HistorySyncVisit, b: HistorySyncVisit): boolean {
    if (a === b) {
      return true;
    }
    if (a.visitId !== b.visitId || a.visitedAt !== b.visitedAt || a.url !== b.url ||
      a.clientId !== b.clientId || a.nativeVisitId !== b.nativeVisitId) {
      return false;
    }
    return (a.title === b.title && a.transition === b.transition && a.referrer === b.referrer &&
      a.deviceName === b.deviceName && a.source === b.source) || JSON.stringify(a) === JSON.stringify(b);
  }

  private mergeSortedVisits(
    preferred: HistorySyncVisit[],
    incoming: HistorySyncVisit[],
    keepPreferredConflicts: boolean
  ): HistorySyncVisit[] {
    if (preferred.length === 0 || incoming.length === 0) {
      return preferred.length === 0 ? incoming : preferred;
    }
    const byId = new Map<string, HistorySyncVisit>();
    for (const visit of preferred) {
      byId.set(visit.visitId, visit);
    }
    const result: HistorySyncVisit[] = [];
    let left = 0;
    for (const visit of incoming) {
      const existing = byId.get(visit.visitId);
      if (existing !== undefined) {
        if (!keepPreferredConflicts && !this.sameVisit(existing, visit)) {
          throw new Error('华为云空间存在内容不一致的历史访问标识，已停止同步。');
        }
        continue;
      }
      while (left < preferred.length && this.compareVisits(preferred[left], visit) <= 0) {
        result.push(preferred[left++]);
      }
      result.push(visit);
    }
    while (left < preferred.length) {
      result.push(preferred[left++]);
    }
    return result;
  }

  private mergeVisits(
    preferred: HistorySyncVisit[],
    incoming: HistorySyncVisit[],
    urls: Map<string, string>
  ): HistorySyncVisit[] {
    const visits = new Map<string, HistorySyncVisit>();
    preferred.concat(incoming).forEach((visit: HistorySyncVisit): void => {
      const normalized = this.normalizeVisitWithCache(visit, urls);
      if (normalized === undefined) {
        return;
      }
      const existing = visits.get(normalized.visitId);
      if (existing === undefined) {
        visits.set(normalized.visitId, normalized);
        return;
      }
      if (this.sameVisit(existing, normalized)) {
        return;
      }
      throw new Error('华为云空间存在内容不一致的历史访问标识，已停止同步。');
    });
    return Array.from(visits.values());
  }

  private async mergeVisitsCooperatively(
    preferred: HistorySyncVisit[],
    incoming: HistorySyncVisit[],
    keepPreferredConflicts: boolean,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HistorySyncVisit[]> {
    const visits = new Map<string, HistorySyncVisit>();
    const values = preferred.concat(incoming);
    for (let index = 0; index < values.length; index += 1) {
      const normalized = this.normalizeVisit(values[index]);
      if (normalized !== undefined) {
        const existing = visits.get(normalized.visitId);
        if (existing === undefined) {
          visits.set(normalized.visitId, normalized);
        } else if (JSON.stringify(existing) !== JSON.stringify(normalized) && !keepPreferredConflicts) {
          throw new Error('华为云空间存在内容不一致的历史访问标识，已停止同步。');
        }
      }
      await throttle.afterBatchItem(index + 1);
    }
    return Array.from(visits.values());
  }

  private mergeTombstones(
    left: HistorySyncExactTombstone[],
    right: HistorySyncExactTombstone[]
  ): HistorySyncExactTombstone[] {
    const values = new Map<string, HistorySyncExactTombstone>();
    left.concat(right).forEach((value: HistorySyncExactTombstone): void => {
      const visitId = (value?.visitId ?? '').trim();
      const deletedAt = this.normalizeTimestamp(value?.deletedAt);
      if (visitId.length <= 0 || deletedAt <= 0) {
        return;
      }
      const existing = values.get(visitId);
      if (existing === undefined || deletedAt > existing.deletedAt) {
        values.set(visitId, { visitId, deletedAt });
      }
    });
    return Array.from(values.values());
  }

  private async mergeTombstonesCooperatively(
    left: HistorySyncExactTombstone[],
    right: HistorySyncExactTombstone[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HistorySyncExactTombstone[]> {
    const values = new Map<string, HistorySyncExactTombstone>();
    const candidates = left.concat(right);
    for (let index = 0; index < candidates.length; index += 1) {
      const value = candidates[index];
      const visitId = (value?.visitId ?? '').trim();
      const deletedAt = this.normalizeTimestamp(value?.deletedAt);
      const existing = values.get(visitId);
      if (visitId.length > 0 && deletedAt > 0 && (existing === undefined || deletedAt > existing.deletedAt)) {
        values.set(visitId, { visitId, deletedAt });
      }
      await throttle.afterBatchItem(index + 1);
    }
    return Array.from(values.values());
  }

  private sameRange(a: HistorySyncDeleteRange, b: HistorySyncDeleteRange): boolean {
    return a === b || (a.rangeId === b.rangeId && a.url === b.url &&
      a.startedAt === b.startedAt && a.endedAt === b.endedAt && a.seq === b.seq);
  }

  private mergeNormalizedRanges(left: HistorySyncDeleteRange[], right: HistorySyncDeleteRange[]): HistorySyncDeleteRange[] {
    const values = new Map<string, HistorySyncDeleteRange>();
    for (const range of left) {
      values.set(range.rangeId, range);
    }
    for (const range of right) {
      this.addRange(values, range);
    }
    return Array.from(values.values());
  }

  private addRange(values: Map<string, HistorySyncDeleteRange>, candidate: HistorySyncDeleteRange): void {
    const existing = values.get(candidate.rangeId);
    if (existing === undefined) {
      values.set(candidate.rangeId, candidate);
    } else if (!this.sameRange(existing, candidate)) {
      throw new Error('华为云空间存在内容不一致的历史删除范围，已停止同步。');
    }
  }

  private normalizeRanges(input: HistorySyncDeleteRange[], urls: Map<string, string>): HistorySyncDeleteRange[] {
    const values = new Map<string, HistorySyncDeleteRange>();
    input.forEach((value: HistorySyncDeleteRange): void => {
      const rangeId = (value?.rangeId ?? '').trim();
      const url = this.normalizeUrl(value?.url ?? '', urls);
      const startedAt = this.normalizeTimestamp(value?.startedAt);
      const endedAt = this.normalizeTimestamp(value?.endedAt);
      const seq = this.normalizeTimestamp(value?.seq);
      if (rangeId.length <= 0 || url.length <= 0 || endedAt < startedAt) {
        return;
      }
      this.addRange(values, { rangeId, url, startedAt, endedAt, seq });
    });
    return Array.from(values.values());
  }

  private async mergeDeleteRangesCooperatively(
    left: HistorySyncDeleteRange[],
    right: HistorySyncDeleteRange[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HistorySyncDeleteRange[]> {
    const values = new Map<string, HistorySyncDeleteRange>();
    const candidates = left.concat(right);
    for (let index = 0; index < candidates.length; index += 1) {
      const value = candidates[index];
      const rangeId = (value?.rangeId ?? '').trim();
      const url = this.normalizeUrl(value?.url ?? '');
      const startedAt = this.normalizeTimestamp(value?.startedAt);
      const endedAt = this.normalizeTimestamp(value?.endedAt);
      const seq = this.normalizeTimestamp(value?.seq);
      if (rangeId.length > 0 && url.length > 0 && endedAt >= startedAt) {
        const candidate: HistorySyncDeleteRange = { rangeId, url, startedAt, endedAt, seq };
        const existing = values.get(rangeId);
        if (existing === undefined) {
          values.set(rangeId, candidate);
        } else if (JSON.stringify(existing) !== JSON.stringify(candidate)) {
          throw new Error('华为云空间存在内容不一致的历史删除范围，已停止同步。');
        }
      }
      await throttle.afterBatchItem(index + 1);
    }
    return Array.from(values.values());
  }

  mergeRetentionFrontiers(
    left: HistorySyncRetentionFrontier,
    right: HistorySyncRetentionFrontier
  ): HistorySyncRetentionFrontier {
    const normalizedLeft = this.normalizeRetentionFrontier(left);
    const normalizedRight = this.normalizeRetentionFrontier(right);
    const boundary = this.compareBoundary(normalizedLeft, normalizedRight) >= 0
      ? normalizedLeft
      : normalizedRight;
    return {
      cutoffAt: Math.max(normalizedLeft.cutoffAt, normalizedRight.cutoffAt),
      boundaryVisitedAt: boundary.boundaryVisitedAt,
      boundaryVisitId: boundary.boundaryVisitId,
      updatedAt: Math.max(normalizedLeft.updatedAt, normalizedRight.updatedAt)
    };
  }

  private isDeleted(
    visit: HistorySyncVisit,
    tombstoneIds: Set<string>,
    rangesByUrl: Map<string, HistorySyncDeleteRange[]>,
    clearBefore: number,
    retentionFrontier: HistorySyncRetentionFrontier
  ): boolean {
    if (visit.visitedAt <= clearBefore || this.isBehindRetentionFrontier(visit, retentionFrontier)) {
      return true;
    }
    if (tombstoneIds.has(visit.visitId)) {
      return true;
    }
    const ranges = rangesByUrl.get(visit.url);
    return ranges !== undefined && ranges.some((range: HistorySyncDeleteRange): boolean => {
      return visit.visitedAt >= range.startedAt && visit.visitedAt <= range.endedAt;
    });
  }

  private isBehindRetentionFrontier(
    visit: HistorySyncVisit,
    frontier: HistorySyncRetentionFrontier
  ): boolean {
    if (visit.visitedAt < frontier.cutoffAt) {
      return true;
    }
    if (frontier.boundaryVisitedAt <= 0) {
      return false;
    }
    if (visit.visitedAt !== frontier.boundaryVisitedAt) {
      return visit.visitedAt < frontier.boundaryVisitedAt;
    }
    return visit.visitId.localeCompare(frontier.boundaryVisitId) < 0;
  }

  // The snapshot codec also validates individual records. Reuse the visit policy
  // without allocating maps, arrays and a retention frontier for a one-item state.
  normalizeVisit(value: HistorySyncVisit): HistorySyncVisit | undefined {
    return this.normalizeVisitWithCache(value);
  }

  private normalizeVisitWithCache(value: HistorySyncVisit, urls?: Map<string, string>): HistorySyncVisit | undefined {
    const visitId = (value?.visitId ?? '').trim();
    const clientId = (value?.clientId ?? '').trim();
    const nativeVisitId = (value?.nativeVisitId ?? '').trim();
    const url = this.normalizeUrl(value?.url ?? '', urls);
    const visitedAt = this.normalizeTimestamp(value?.visitedAt);
    if (visitId.length <= 0 || clientId.length <= 0 || nativeVisitId.length <= 0 ||
      url.length <= 0 || visitedAt <= 0 || visitId !== `h1:${clientId}:${nativeVisitId}`) {
      return undefined;
    }
    return {
      visitId,
      clientId,
      nativeVisitId,
      url,
      title: value.title ?? '',
      visitedAt,
      transition: value.transition ?? 'link',
      referrer: value.referrer ?? '',
      deviceName: value.deviceName ?? '',
      source: value.source ?? ''
    };
  }

  private normalizeRetentionFrontier(value: HistorySyncRetentionFrontier): HistorySyncRetentionFrontier {
    return {
      cutoffAt: this.normalizeTimestamp(value?.cutoffAt),
      boundaryVisitedAt: this.normalizeTimestamp(value?.boundaryVisitedAt),
      boundaryVisitId: (value?.boundaryVisitId ?? '').trim(),
      updatedAt: this.normalizeTimestamp(value?.updatedAt)
    };
  }

  private emptyRetentionFrontier(): HistorySyncRetentionFrontier {
    return { cutoffAt: 0, boundaryVisitedAt: 0, boundaryVisitId: '', updatedAt: 0 };
  }

  private resolveRetentionCutoff(): number {
    // Count-only retention: no age window, so the merged view keeps every visit
    // within the newest-visit budget regardless of age.
    return 0;
  }

  private resolveDurableRetentionCutoff(cutoff: number): number {
    return Math.floor(Math.max(0, cutoff) / HISTORY_RETENTION_FRONTIER_GRANULARITY_MS) *
      HISTORY_RETENTION_FRONTIER_GRANULARITY_MS;
  }

  private compareVisits(left: HistorySyncVisit, right: HistorySyncVisit): number {
    if (left.visitedAt !== right.visitedAt) {
      return right.visitedAt - left.visitedAt;
    }
    return right.visitId.localeCompare(left.visitId);
  }

  private compareBoundary(left: HistorySyncRetentionFrontier, right: HistorySyncRetentionFrontier): number {
    if (left.boundaryVisitedAt !== right.boundaryVisitedAt) {
      return left.boundaryVisitedAt - right.boundaryVisitedAt;
    }
    return left.boundaryVisitId.localeCompare(right.boundaryVisitId);
  }

  private normalizeTimestamp(value: number | undefined): number {
    const candidate = Number(value ?? 0);
    return Number.isFinite(candidate) && candidate > 0 ? Math.floor(candidate) : 0;
  }

  private normalizeUrl(value: string, urls?: Map<string, string>): string {
    const cached = urls?.get(value);
    if (cached !== undefined) {
      return cached;
    }
    const normalized = this.parseUrl(value);
    // Bounded to this operation only. Never reuse a caller's mutable state or
    // retain browsing URLs on a long-lived service.
    if (urls !== undefined && urls.size < HISTORY_SYNC_MAX_VISITS * 2) {
      urls.set(value, normalized);
    }
    return normalized;
  }

  private parseUrl(value: string): string {
    try {
      const parsed = urlUtils.URL.parseURL(value.trim());
      const protocol = parsed.protocol.trim().toLowerCase();
      if ((protocol !== 'http:' && protocol !== 'https:') || parsed.hostname.trim().length <= 0) {
        return '';
      }
      return parsed.href;
    } catch (_error) {
      return '';
    }
  }
}
