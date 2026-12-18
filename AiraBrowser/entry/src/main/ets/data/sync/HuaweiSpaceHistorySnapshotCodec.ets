import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import {
  HISTORY_SYNC_MAX_VISITS,
  HistorySyncDeleteRange,
  HistorySyncExactTombstone,
  HistorySyncRetentionFrontier,
  HistorySyncVisit,
  HuaweiSpaceHistorySyncState
} from '../../common/models/HistorySyncModels';
import { AiraSyncCooperativeThrottle } from '../../services/sync/AiraSyncWorkThrottleService';
import { HistorySyncMergeService } from '../../services/sync/HistorySyncMergeService';
import { AiraSyncJankProbe } from '../../common/debug/AiraSyncJankProbe';

const HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION: number = 2;
const HUAWEI_SPACE_HISTORY_BUCKET_COUNT: number = 64;
const HUAWEI_SPACE_HISTORY_ROW_MAX_BYTES: number = 12 * 1024;
const HUAWEI_SPACE_HISTORY_CHUNK_TARGET_BYTES: number = 11 * 1024;
const HUAWEI_SPACE_HISTORY_SLOT_COUNT: number = 2;
const HISTORY_DETACHED_HEAD_MIN_AGE_MS: number = 30 * 24 * 60 * 60 * 1000;
const HUAWEI_SPACE_HISTORY_MAX_CHUNKS_PER_BUCKET: number = 128;
// Older lite writers normalized without applying retention and could publish >10k visits.
// Read those bounded snapshots through the usual hashes/counts/checksum validation so merge
// can apply retention and publish a repaired Head. This is not a new publication limit.
const HUAWEI_SPACE_HISTORY_RECOVERY_MAX_VISITS: number = 100000;

export type HuaweiSpaceHistoryRecordKind =
  'visit' |
  'tombstone' |
  'delete_range' |
  'clear_before' |
  'retention_frontier' |
  'snapshot_head' |
  'snapshot_bucket' |
  'snapshot_chunk';

export type HuaweiSpaceHistoryPhysicalTable = 'head' | 'block' | 'legacy';

export function huaweiHistoryPhysicalTable(
  recordKind: HuaweiSpaceHistoryRecordKind
): HuaweiSpaceHistoryPhysicalTable {
  if (recordKind === 'snapshot_head') {
    return 'head';
  }
  if (recordKind === 'snapshot_bucket' || recordKind === 'snapshot_chunk') {
    return 'block';
  }
  return 'legacy';
}

type HuaweiSpaceHistoryLegacyRecordKind =
  'visit' |
  'tombstone' |
  'delete_range' |
  'clear_before' |
  'retention_frontier';

type HuaweiSpaceHistorySnapshotRecordKind = 'v' | 't' | 'd' | 'c' | 'r';

export interface HuaweiSpaceHistoryRow {
  rowId: string;
  recordKind: HuaweiSpaceHistoryRecordKind;
  logicalId: string;
  data: string;
  updatedAt: number;
}

export interface HuaweiHistoryDetachedHead {
  rowId: string;
  prefix: string;
  fingerprint: string;
  generatedAt: number;
  anchor: string;
}

interface HuaweiSpaceHistoryClearBeforePayload {
  clearBefore: number;
}

interface HuaweiSpaceHistorySnapshotRecord {
  kind: HuaweiSpaceHistorySnapshotRecordKind;
  logicalId: string;
  updatedAt: number;
  data: Object;
}

interface HuaweiSpaceHistoryChunkData {
  formatVersion: number;
  deviceId: string;
  bucketIndex: number;
  bucketSlot: number;
  segmentIndex: number;
  generatedAt: number;
  records: HuaweiSpaceHistorySnapshotRecord[];
}

interface HuaweiSpaceHistoryChunkReference {
  segmentIndex: number;
  hash: string;
  recordCount: number;
}

interface HuaweiSpaceHistoryBucketData {
  formatVersion: number;
  deviceId: string;
  bucketIndex: number;
  bucketSlot: number;
  generatedAt: number;
  chunks: HuaweiSpaceHistoryChunkReference[];
}

interface HuaweiSpaceHistoryBucketReference {
  bucketIndex: number;
  bucketSlot: number;
  hash: string;
  recordCount: number;
}

interface HuaweiSpaceHistorySnapshotCounts {
  visits: number;
  tombstones: number;
  deleteRanges: number;
  clearBefore: number;
  retentionFrontier: number;
}

interface HuaweiSpaceHistoryHeadData {
  formatVersion: number;
  deviceId: string;
  headSlot: number;
  generation: number;
  generatedAt: number;
  buckets: HuaweiSpaceHistoryBucketReference[];
  counts: HuaweiSpaceHistorySnapshotCounts;
  stateChecksum: string;
}

interface HuaweiSpaceHistoryChunk {
  row: HuaweiSpaceHistoryRow;
  value: HuaweiSpaceHistoryChunkData;
  hash: string;
}

interface HuaweiSpaceHistoryBucket {
  row: HuaweiSpaceHistoryRow;
  value: HuaweiSpaceHistoryBucketData;
  hash: string;
}

interface HuaweiSpaceHistoryHead {
  row: HuaweiSpaceHistoryRow;
  value: HuaweiSpaceHistoryHeadData;
  bucketRecords: Map<number, HuaweiSpaceHistorySnapshotRecord[]>;
  state: HuaweiSpaceHistorySyncState;
}

interface HuaweiSpaceHistoryBuiltBucket {
  rows: HuaweiSpaceHistoryRow[];
  reference: HuaweiSpaceHistoryBucketReference;
}

interface HuaweiSpaceHistoryBuiltChunk {
  row: HuaweiSpaceHistoryRow;
  reference: HuaweiSpaceHistoryChunkReference;
}

export interface HuaweiSpaceHistoryPhysicalMirror {
  state: HuaweiSpaceHistorySyncState;
  rows: HuaweiSpaceHistoryRow[];
  legacyRowIds: string[];
  selectedHeads: HuaweiSpaceHistoryHead[];
}

export interface HuaweiSpaceHistoryProjection {
  state: HuaweiSpaceHistorySyncState;
  rowsToUpsert: HuaweiSpaceHistoryRow[];
  rowIdsToDeleteBeforePublish: string[];
  legacyRowIdsToDeleteAfterConfirmation: string[];
  targetHeadRowId: string;
  targetDeviceId: string;
  targetGeneration: number;
  targetStateChecksum: string;
}

export class HuaweiSpaceHistorySnapshotCodec {
  private readonly uid: string;
  private readonly deviceId: string;
  private readonly mergeService: HistorySyncMergeService = new HistorySyncMergeService();
  private readonly encoder: util.TextEncoder = new util.TextEncoder();
  private decodeSelectedHeads: number = 0;
  private decodeMaterializeAttempts: number = 0;
  private decodeMaterializeFailures: number = 0;
  private decodeFragmentCounts: string = '';
  private lastMaterializeFailure: string = '';
  private decodeSelfHeads: string = '';

  constructor(uid: string, deviceId: string) {
    this.uid = uid.trim();
    this.deviceId = deviceId.trim();
    if (this.uid.length <= 0 || this.deviceId.length <= 0) {
      throw new Error('Huawei History snapshot identity is incomplete.');
    }
  }

  decodeRows(
    rows: HuaweiSpaceHistoryRow[],
    now: number = Date.now(),
    requireLatestHeads: boolean = false,
    anchor: string = '',
    detachedAt: number = 0
  ): HuaweiSpaceHistoryPhysicalMirror {
    const legacyState = this.mergeService.emptyState();
    const legacyRowIds: string[] = [];
    const visits = new Map<string, HuaweiSpaceHistorySnapshotRecord>();
    const chunksByRowId = new Map<string, HuaweiSpaceHistoryChunk>();
    const bucketsByRowId = new Map<string, HuaweiSpaceHistoryBucket>();
    const heads: HuaweiSpaceHistoryHeadData[] = [];
    let compactRowCount = 0;

    rows.forEach((row: HuaweiSpaceHistoryRow): void => {
      this.validateOuterRow(row);
      this.assertRowSize(row.data);
      this.requireTimestamp(row.updatedAt, 'updatedAt', true);
      if (this.isLegacyRecordKind(row.recordKind)) {
        this.appendLegacyRow(legacyState, row);
        legacyRowIds.push(row.rowId);
        return;
      }
      compactRowCount += 1;
      if (row.recordKind === 'snapshot_chunk') {
        const chunk = this.parseChunk(row, visits);
        chunksByRowId.set(row.rowId, chunk);
        return;
      }
      if (row.recordKind === 'snapshot_bucket') {
        const bucket = this.parseBucket(row);
        bucketsByRowId.set(row.rowId, bucket);
        return;
      }
      if (row.recordKind === 'snapshot_head') {
        heads.push(this.parseHead(row));
        return;
      }
      throw new Error('Huawei History contains an unsupported physical record kind.');
    });

    const candidates = requireLatestHeads ? this.latestHeaders(heads) : heads;
    const completeHeads = this.materializeHeads(candidates, bucketsByRowId, chunksByRowId);
    const selectedHeads = this.selectNewestHeadPerDevice(completeHeads);
    if (requireLatestHeads) {
      this.assertLatestHeadsComplete(heads, selectedHeads);
      // The header alone cannot prove that the retained window moved on. Recompute
      // the acknowledged state's digest from validated records on the worker.
      if (anchor.length > 0 && !selectedHeads.some((head: HuaweiSpaceHistoryHead): boolean => {
        const frontier = head.state.retentionFrontier;
        return head.value.stateChecksum === anchor && head.value.generatedAt > detachedAt &&
          Math.max(frontier.boundaryVisitedAt, frontier.cutoffAt) > detachedAt;
      })) {
        throw new Error('Huawei History retained snapshot is unconfirmed.');
      }
    }
    this.logDecodeDiagnostics(
      rows.length,
      legacyRowIds.length,
      chunksByRowId.size,
      bucketsByRowId.size,
      heads.length,
      selectedHeads.length
    );
    if (compactRowCount > 0 && selectedHeads.length <= 0 && legacyRowIds.length <= 0) {
      throw new Error('Huawei History compact snapshot is incomplete.');
    }
    let compactState = this.mergeService.emptyState();
    selectedHeads.forEach((head: HuaweiSpaceHistoryHead): void => {
      // materializeHead normalized this state before validating its checksum.
      compactState = this.mergeService.mergeNormalized(compactState, head.state, now);
    });
    const state = this.mergeService.mergeNormalized(compactState, this.mergeService.normalize(legacyState), now);
    return {
      state,
      rows: rows.slice(),
      legacyRowIds: legacyRowIds.sort(),
      selectedHeads
    };
  }

  async decodeRowsCooperatively(
    rows: HuaweiSpaceHistoryRow[],
    throttle: AiraSyncCooperativeThrottle,
    now: number = Date.now(),
    requireLatestHeads: boolean = false
  ): Promise<HuaweiSpaceHistoryPhysicalMirror> {
    const legacyState = this.mergeService.emptyState();
    const legacyRowIds: string[] = [];
    const visits = new Map<string, HuaweiSpaceHistorySnapshotRecord>();
    const chunksByRowId = new Map<string, HuaweiSpaceHistoryChunk>();
    const bucketsByRowId = new Map<string, HuaweiSpaceHistoryBucket>();
    const heads: HuaweiSpaceHistoryHeadData[] = [];
    let compactRowCount = 0;
    for (let index = 0; index < rows.length; index += 1) {
      const row = rows[index];
      this.validateOuterRow(row);
      this.assertRowSize(row.data);
      this.requireTimestamp(row.updatedAt, 'updatedAt', true);
      if (this.isLegacyRecordKind(row.recordKind)) {
        this.appendLegacyRow(legacyState, row);
        legacyRowIds.push(row.rowId);
      } else {
        compactRowCount += 1;
        if (row.recordKind === 'snapshot_chunk') {
          chunksByRowId.set(row.rowId, this.parseChunk(row, visits));
        } else if (row.recordKind === 'snapshot_bucket') {
          bucketsByRowId.set(row.rowId, this.parseBucket(row));
        } else if (row.recordKind === 'snapshot_head') {
          heads.push(this.parseHead(row));
        } else {
          throw new Error('Huawei History contains an unsupported physical record kind.');
        }
      }
      await throttle.afterBatchItem(index + 1);
    }
    const completeHeads = await this.materializeHeadsCooperatively(
      requireLatestHeads ? this.latestHeaders(heads) : heads,
      bucketsByRowId,
      chunksByRowId,
      throttle
    );
    const selectedHeads = await this.selectNewestHeadPerDeviceCooperatively(completeHeads, throttle);
    if (requireLatestHeads) {
      this.assertLatestHeadsComplete(heads, selectedHeads);
    }
    if (compactRowCount > 0 && selectedHeads.length <= 0 && legacyRowIds.length <= 0) {
      throw new Error('Huawei History compact snapshot is incomplete.');
    }
    let compactState = this.mergeService.emptyState();
    for (let index = 0; index < selectedHeads.length; index += 1) {
      compactState = await this.mergeService.mergeCooperatively(
        compactState,
        selectedHeads[index].state,
        throttle,
        now
      );
      await throttle.afterStage();
    }
    const state = await this.mergeService.mergeCooperatively(compactState, legacyState, throttle, now);
    const sortedLegacyRowIds = await this.sortStringsCooperatively(legacyRowIds, throttle);
    this.logDecodeDiagnostics(
      rows.length,
      legacyRowIds.length,
      chunksByRowId.size,
      bucketsByRowId.size,
      heads.length,
      selectedHeads.length
    );
    return {
      state,
      rows: rows.slice(),
      legacyRowIds: sortedLegacyRowIds,
      selectedHeads
    };
  }

  private logDecodeDiagnostics(
    rowCount: number,
    legacyCount: number,
    chunkCount: number,
    bucketCount: number,
    headCount: number,
    selectedHeadCount: number
  ): void {
    AiraSyncJankProbe.markExtra(
      'history_decode_diag',
      `rows=${rowCount} legacy=${legacyCount} chunks=${chunkCount} buckets=${bucketCount}` +
        ` heads=${headCount} selected=${selectedHeadCount}` +
        ` materialized=${this.decodeMaterializeAttempts - this.decodeMaterializeFailures}/${this.decodeMaterializeAttempts}` +
        ` self=[${this.decodeSelfHeads}] fragments=${this.decodeFragmentCounts}`
    );
    this.decodeMaterializeAttempts = 0;
    this.decodeMaterializeFailures = 0;
    this.decodeFragmentCounts = '';
    this.lastMaterializeFailure = '';
    this.decodeSelfHeads = '';
  }

  // A first publication can leave just its index in the split Huawei tables.
  // This only identifies candidates. The caller must also prove *zero* fragments
  // before and after cloud refresh. Never select an older slot of a broken writer.
  detachedCandidates(
    rows: HuaweiSpaceHistoryRow[], checkpoint: string, retainedAfter: number, now: number
  ): HuaweiHistoryDetachedHead[] {
    if (checkpoint.length === 0 || !(retainedAfter > 0 && retainedAfter <= now)) {
      return [];
    }
    const heads = rows.map((row: HuaweiSpaceHistoryRow): HuaweiSpaceHistoryHeadData => this.parseHead(row));
    const multiple = new Set<string>();
    const newest = new Map<string, HuaweiSpaceHistoryHeadData>();
    for (const head of heads) {
      const prior = newest.get(head.deviceId);
      if (prior !== undefined) {
        multiple.add(head.deviceId);
      }
      if (!prior || head.generation > prior.generation ||
        (head.generation === prior.generation && head.headSlot > prior.headSlot)) {
        newest.set(head.deviceId, head);
      }
    }
    const slots = new Set<string>(checkpoint.startsWith('v2:') ? checkpoint.slice(3).split('|') : []);
    let anchor: HuaweiSpaceHistoryHeadData | undefined = undefined;
    for (let i = 0; i < heads.length; i++) {
      const head = heads[i];
      if (newest.get(head.deviceId) !== head || head.generatedAt < retainedAfter ||
        head.counts.retentionFrontier !== 1) {
        continue;
      }
      if (checkpoint === head.stateChecksum ||
        slots.has(rows[i].rowId + ':' + head.generation + ':' + head.stateChecksum)) {
        if (!anchor || head.generatedAt > anchor.generatedAt) {
          anchor = head;
        }
      }
    }
    const result: HuaweiHistoryDetachedHead[] = [];
    for (let i = 0; i < heads.length; i++) {
      const head = heads[i];
      if (head.deviceId === this.deviceId || multiple.has(head.deviceId) || head.generation !== 1 ||
        head.headSlot !== 0 || head.generatedAt >= retainedAfter || head.counts.deleteRanges > 0 ||
        now - head.generatedAt < HISTORY_DETACHED_HEAD_MIN_AGE_MS ||
        head.buckets.some((ref: HuaweiSpaceHistoryBucketReference): boolean => ref.bucketSlot !== 0)) {
        continue;
      }
      const n = head.counts;
      const records = head.buckets.reduce((total: number, ref: HuaweiSpaceHistoryBucketReference): number =>
        total + ref.recordCount, 0);
      if (records !== n.visits + n.tombstones + n.clearBefore + n.retentionFrontier) {
        continue;
      }
      result.push({ rowId: rows[i].rowId, prefix: head.deviceId + ':',
        fingerprint: this.sha256Hex(rows[i].rowId + '\n' + rows[i].data), generatedAt: head.generatedAt,
        anchor: anchor?.stateChecksum ?? '' });
    }
    return result;
  }

  needsBlockCloudSync(
    rows: HuaweiSpaceHistoryRow[], requiredDeviceId: string = '', missingRowIds?: string[]
  ): boolean {
    const scopedDeviceId = requiredDeviceId.trim();
    const newestHeadByDevice = new Map<string, HuaweiSpaceHistoryHeadData>();
    const bucketLogicalIds = new Set<string>();
    const bucketChunksByLogicalId = new Map<string, HuaweiSpaceHistoryChunkReference[]>();
    const chunkLogicalIds = new Set<string>();
    for (let index = 0; index < rows.length; index += 1) {
      const row = rows[index];
      if (row.recordKind === 'snapshot_head') {
        let head: HuaweiSpaceHistoryHeadData;
        try {
          head = JSON.parse(row.data) as HuaweiSpaceHistoryHeadData;
        } catch (_error) {
          return true;
        }
        if (typeof head.deviceId !== 'string' || !Array.isArray(head.buckets)) {
          return true;
        }
        const existing = newestHeadByDevice.get(head.deviceId);
        if (existing === undefined || head.generation > existing.generation ||
          (head.generation === existing.generation && head.headSlot > existing.headSlot)) {
          newestHeadByDevice.set(head.deviceId, head);
        }
      } else if (row.recordKind === 'snapshot_bucket') {
        bucketLogicalIds.add(row.logicalId);
        try {
          const bucket = JSON.parse(row.data) as HuaweiSpaceHistoryBucketData;
          bucketChunksByLogicalId.set(row.logicalId, Array.isArray(bucket.chunks) ? bucket.chunks : []);
        } catch (_error) {
          bucketChunksByLogicalId.set(row.logicalId, []);
        }
      } else if (row.recordKind === 'snapshot_chunk') {
        chunkLogicalIds.add(row.logicalId);
      }
    }
    if (newestHeadByDevice.size <= 0) {
      return scopedDeviceId.length > 0;
    }
    if (scopedDeviceId.length > 0 && !newestHeadByDevice.has(scopedDeviceId)) {
      return true;
    }
    for (const head of newestHeadByDevice.values()) {
      if (scopedDeviceId.length > 0 && head.deviceId !== scopedDeviceId) {
        continue;
      }
      if (head.buckets.length === 0) {
        return true;
      }
      for (let index = 0; index < head.buckets.length; index += 1) {
        const reference = head.buckets[index];
        const bucketLogicalId = this.buildBucketLogicalId(head.deviceId, reference.bucketIndex, reference.bucketSlot);
        if (!bucketLogicalIds.has(bucketLogicalId)) {
          missingRowIds?.push(this.buildCompactRowId('snapshot_bucket', bucketLogicalId));
          return true;
        }
        const chunks = bucketChunksByLogicalId.get(bucketLogicalId) ?? [];
        for (let chunkIndex = 0; chunkIndex < chunks.length; chunkIndex += 1) {
          const chunkLogicalId = this.buildChunkLogicalId(
            head.deviceId,
            reference.bucketIndex,
            reference.bucketSlot,
            chunks[chunkIndex].segmentIndex
          );
          if (!chunkLogicalIds.has(chunkLogicalId)) {
            missingRowIds?.push(this.buildCompactRowId('snapshot_chunk', chunkLogicalId));
            return true;
          }
        }
      }
    }
    return false;
  }

  buildProjection(
    state: HuaweiSpaceHistorySyncState,
    mirror: HuaweiSpaceHistoryPhysicalMirror,
    generatedAt: number = Date.now()
  ): HuaweiSpaceHistoryProjection {
    const normalized = this.mergeService.normalize(state);
    this.requireRetainedPublication(normalized);
    const ownHead = mirror.selectedHeads.find((head: HuaweiSpaceHistoryHead): boolean => {
      return head.value.deviceId === this.deviceId;
    });
    if (ownHead !== undefined && this.mergeService.sameState(ownHead.state, normalized)) {
      return {
        state: normalized,
        rowsToUpsert: [],
        rowIdsToDeleteBeforePublish: [],
        legacyRowIdsToDeleteAfterConfirmation: mirror.legacyRowIds.slice(),
        targetHeadRowId: ownHead.row.rowId,
        targetDeviceId: this.deviceId,
        targetGeneration: ownHead.value.generation,
        targetStateChecksum: ownHead.value.stateChecksum
      };
    }

    const timestamp = this.requireTimestamp(generatedAt, 'generatedAt');
    const maxKnownGeneration = this.resolveMaxKnownGeneration(mirror.rows);
    const generation = maxKnownGeneration + 1;
    if (!Number.isSafeInteger(generation) || generation <= 0) {
      throw new Error('Huawei History snapshot generation is exhausted.');
    }
    const headSlot = ownHead === undefined ? 0 : 1 - ownHead.value.headSlot;
    const bucketsStartedAt = Date.now();
    const desiredBuckets = this.buildBucketRecords(normalized);
    const buildBucketsDurationMs = Date.now() - bucketsStartedAt;
    const bucketReferences: HuaweiSpaceHistoryBucketReference[] = [];
    const rowsToUpsert: HuaweiSpaceHistoryRow[] = [];
    const rowIdsToDeleteBeforePublish: string[] = [];
    const chunkRowIdsByPrefix = this.buildChunkRowIdsByPrefix(mirror.rows);
    let changedBucketCount = 0;
    const buildStartedAt = Date.now();

    for (let bucketIndex = 0; bucketIndex < HUAWEI_SPACE_HISTORY_BUCKET_COUNT; bucketIndex += 1) {
      const desiredRecords = desiredBuckets.get(bucketIndex) ?? [];
      const currentReference = ownHead?.value.buckets[bucketIndex];
      const currentRecords = ownHead?.bucketRecords.get(bucketIndex) ?? [];
      if (currentReference !== undefined && this.sameRecords(currentRecords, desiredRecords)) {
        bucketReferences.push(currentReference);
        continue;
      }
      changedBucketCount += 1;
      const bucketSlot = currentReference === undefined ? 0 : 1 - currentReference.bucketSlot;
      const built = this.buildBucket(
        bucketIndex,
        bucketSlot,
        generation,
        timestamp,
        desiredRecords
      );
      rowsToUpsert.push(...built.rows);
      bucketReferences.push(built.reference);
      const expectedPrefix = this.buildChunkLogicalPrefix(this.deviceId, bucketIndex, bucketSlot);
      const candidateRowIds = chunkRowIdsByPrefix.get(expectedPrefix) ?? [];
      const builtRowIds = new Set<string>();
      built.rows.forEach((candidate: HuaweiSpaceHistoryRow): void => {
        builtRowIds.add(candidate.rowId);
      });
      for (let candidateIndex = 0; candidateIndex < candidateRowIds.length; candidateIndex += 1) {
        if (!builtRowIds.has(candidateRowIds[candidateIndex])) {
          rowIdsToDeleteBeforePublish.push(candidateRowIds[candidateIndex]);
        }
      }
    }

    const buildDurationMs = Date.now() - buildStartedAt;
    const checksumStartedAt = Date.now();
    const stateChecksum = this.sha256Hex(JSON.stringify(normalized));
    AiraSyncJankProbe.endExtra(
      'history_projection',
      bucketsStartedAt,
      `ownHead=${ownHead === undefined ? 'none' : `gen${ownHead.value.generation}`}` +
        ` headSlot=${headSlot} changed=${changedBucketCount}` +
        ` buckets=${buildBucketsDurationMs} build=${buildDurationMs} checksum=${Date.now() - checksumStartedAt}` +
        ` upsert=${rowsToUpsert.length} delete=${rowIdsToDeleteBeforePublish.length}`
    );
    const head = this.buildHead(
      headSlot,
      generation,
      timestamp,
      bucketReferences,
      normalized,
      stateChecksum
    );
    rowsToUpsert.push(head);
    return {
      state: normalized,
      rowsToUpsert,
      rowIdsToDeleteBeforePublish: Array.from(new Set<string>(rowIdsToDeleteBeforePublish)).sort(),
      legacyRowIdsToDeleteAfterConfirmation: mirror.legacyRowIds.slice(),
      targetHeadRowId: head.rowId,
      targetDeviceId: this.deviceId,
      targetGeneration: generation,
      targetStateChecksum: stateChecksum
    };
  }

  collectDirtyBucketIndexes(
    local: HuaweiSpaceHistorySyncState,
    sinceMs: number,
    outboxVisitIds: string[],
    hasRangeOrClear: boolean,
    prunedCount: number = 0
  ): number[] | undefined {
    if (hasRangeOrClear) {
      return undefined;
    }
    const frontier = local.retentionFrontier;
    if (prunedCount > 0) {
      // On a confirmed, unchanged Head, count retention moves the oldest retained
      // visit instead of emitting tombstones. The removed IDs may not be in the
      // outbox. All buckets are still compared byte-for-byte by the lite writer.
      if (sinceMs <= 0 || frontier.updatedAt <= sinceMs || !this.isCompleteRetainedWindow(local)) {
        return undefined;
      }
    } else if (frontier.updatedAt > sinceMs && (frontier.cutoffAt > 0 || frontier.boundaryVisitedAt > 0)) {
      return undefined;
    }
    const dirty = new Set<number>();
    for (let index = 0; index < local.tombstones.length; index += 1) {
      const tombstone = local.tombstones[index];
      if (tombstone.deletedAt < sinceMs) {
        continue;
      }
      dirty.add(this.resolveBucketIndex(`v:${tombstone.visitId}`));
      dirty.add(this.resolveBucketIndex(`t:${tombstone.visitId}`));
    }
    for (let index = 0; index < outboxVisitIds.length; index += 1) {
      const visitId = outboxVisitIds[index].trim();
      if (visitId.length <= 0) {
        continue;
      }
      dirty.add(this.resolveBucketIndex(`v:${visitId}`));
    }
    if (dirty.size <= 0 && prunedCount <= 0) {
      return undefined;
    }
    return Array.from(dirty).sort((left: number, right: number): number => left - right);
  }

  private isCompleteRetainedWindow(local: HuaweiSpaceHistorySyncState): boolean {
    const frontier = local.retentionFrontier;
    if (local.visits.length !== HISTORY_SYNC_MAX_VISITS || local.deleteRanges.length > 0 ||
      frontier.boundaryVisitedAt <= local.clearBefore || frontier.boundaryVisitedAt < frontier.cutoffAt ||
      frontier.boundaryVisitId.trim().length === 0) {
      return false;
    }
    const seen = new Set<string>();
    let foundBoundary = false;
    for (const visit of local.visits) {
      if (seen.has(visit.visitId) || visit.visitId.trim() !== visit.visitId || !Number.isSafeInteger(visit.visitedAt) ||
        visit.visitedAt < frontier.boundaryVisitedAt ||
        (visit.visitedAt === frontier.boundaryVisitedAt && visit.visitId.localeCompare(frontier.boundaryVisitId) < 0)) {
        return false;
      }
      seen.add(visit.visitId);
      if (visit.visitedAt === frontier.boundaryVisitedAt && visit.visitId === frontier.boundaryVisitId) {
        foundBoundary = true;
      }
    }
    return foundBoundary && !local.tombstones.some((item: HistorySyncExactTombstone): boolean => seen.has(item.visitId));
  }

  buildProjectionReusingHead(
    state: HuaweiSpaceHistorySyncState,
    rows: HuaweiSpaceHistoryRow[],
    dirtyBucketIndexes: number[],
    generatedAt: number = Date.now()
  ): HuaweiSpaceHistoryProjection {
    const normalized = this.mergeService.normalize(state);
    this.requireRetainedPublication(normalized);
    if (normalized.visits.length !== state.visits.length || normalized.tombstones.length !== state.tombstones.length ||
      normalized.deleteRanges.length !== state.deleteRanges.length) {
      // Invalid local records must be reconciled with peers, not treated as deletions.
      throw new Error('Huawei History lite projection requires a complete canonical state.');
    }
    let ownHeadRow: HuaweiSpaceHistoryRow | undefined = undefined;
    let ownHead: HuaweiSpaceHistoryHeadData | undefined = undefined;
    const legacyRowIds: string[] = [];
    for (let index = 0; index < rows.length; index += 1) {
      const row = rows[index];
      if (this.isLegacyRecordKind(row.recordKind)) {
        legacyRowIds.push(row.rowId);
        continue;
      }
      if (row.recordKind !== 'snapshot_head') {
        continue;
      }
      const parsed = this.parseHead(row);
      if (parsed.deviceId !== this.deviceId) {
        continue;
      }
      if (ownHead === undefined || parsed.generation > ownHead.generation ||
        (parsed.generation === ownHead.generation && parsed.headSlot > ownHead.headSlot)) {
        ownHeadRow = row;
        ownHead = parsed;
      }
    }
    if (ownHead === undefined || ownHeadRow === undefined) {
      throw new Error('Huawei History lite projection needs a local Head replica.');
    }
    const timestamp = this.requireTimestamp(generatedAt, 'generatedAt');
    const generation = ownHead.generation + 1;
    if (!Number.isSafeInteger(generation) || generation <= 0) {
      throw new Error('Huawei History snapshot generation is exhausted.');
    }
    const headSlot = 1 - ownHead.headSlot;
    // Every bucket is compared against its full desired records below, because the
    // head checksum covers the whole normalized state. Reusing a bucket on the
    // dirty hint alone (as this used to) could leave the head describing data the
    // reused bucket did not hold, which then read back as "snapshot incomplete".
    // dirtyBucketIndexes stays in the signature because callers still report it.
    const desiredBuckets = this.buildBucketRecords(normalized);
    const bucketRowByLogicalId = new Map<string, HuaweiSpaceHistoryRow>();
    const chunkRowByLogicalId = new Map<string, HuaweiSpaceHistoryRow>();
    for (let index = 0; index < rows.length; index += 1) {
      const row = rows[index];
      if (row.recordKind === 'snapshot_bucket') {
        bucketRowByLogicalId.set(row.logicalId, row);
      } else if (row.recordKind === 'snapshot_chunk') {
        chunkRowByLogicalId.set(row.logicalId, row);
      }
    }
    const chunkRowIdsByPrefix = this.buildChunkRowIdsByPrefix(rows);
    const bucketReferences: HuaweiSpaceHistoryBucketReference[] = [];
    const rowsToUpsert: HuaweiSpaceHistoryRow[] = [];
    const rowIdsToDeleteBeforePublish: string[] = [];
    for (let bucketIndex = 0; bucketIndex < HUAWEI_SPACE_HISTORY_BUCKET_COUNT; bucketIndex += 1) {
      const desiredRecords = desiredBuckets.get(bucketIndex) ?? [];
      const currentReference = ownHead.buckets[bucketIndex];
      // Reuse the existing bucket only when its materialized records equal what
      // this state requires. The previous code reused any bucket the dirty hint
      // had not named without checking, which is how a head could end up
      // checksummed against data its buckets did not hold.
      if (currentReference !== undefined) {
        if (this.ownBucketMatchesDesired(
          bucketRowByLogicalId,
          chunkRowByLogicalId,
          bucketIndex,
          currentReference,
          desiredRecords
        )) {
          bucketReferences.push(currentReference);
          continue;
        }
      }
      const bucketSlot = currentReference === undefined ? 0 : 1 - currentReference.bucketSlot;
      const built = this.buildBucketReusingChunks(
        bucketIndex,
        bucketSlot,
        generation,
        timestamp,
        desiredRecords,
        chunkRowByLogicalId
      );
      for (const row of built.rows) {
        const existing = chunkRowByLogicalId.get(row.logicalId);
        if (existing === undefined || existing.rowId !== row.rowId ||
          existing.data !== row.data || existing.updatedAt !== row.updatedAt) {
          rowsToUpsert.push(row);
        }
      }
      bucketReferences.push(built.reference);
      const expectedPrefix = this.buildChunkLogicalPrefix(this.deviceId, bucketIndex, bucketSlot);
      const candidateRowIds = chunkRowIdsByPrefix.get(expectedPrefix) ?? [];
      const builtRowIds = new Set<string>();
      built.rows.forEach((candidate: HuaweiSpaceHistoryRow): void => {
        builtRowIds.add(candidate.rowId);
      });
      for (let candidateIndex = 0; candidateIndex < candidateRowIds.length; candidateIndex += 1) {
        if (!builtRowIds.has(candidateRowIds[candidateIndex])) {
          rowIdsToDeleteBeforePublish.push(candidateRowIds[candidateIndex]);
        }
      }
    }
    const stateChecksum = this.sha256Hex(JSON.stringify(normalized));
    const head = this.buildHead(
      headSlot,
      generation,
      timestamp,
      bucketReferences,
      normalized,
      stateChecksum
    );
    rowsToUpsert.push(head);
    return {
      state: normalized,
      rowsToUpsert,
      rowIdsToDeleteBeforePublish: Array.from(new Set<string>(rowIdsToDeleteBeforePublish)).sort(),
      legacyRowIdsToDeleteAfterConfirmation: legacyRowIds.sort(),
      targetHeadRowId: head.rowId,
      targetDeviceId: this.deviceId,
      targetGeneration: generation,
      targetStateChecksum: stateChecksum
    };
  }

  private ownBucketMatchesDesired(
    bucketRowByLogicalId: Map<string, HuaweiSpaceHistoryRow>,
    chunkRowByLogicalId: Map<string, HuaweiSpaceHistoryRow>,
    bucketIndex: number,
    reference: HuaweiSpaceHistoryBucketReference,
    desiredRecords: HuaweiSpaceHistorySnapshotRecord[]
  ): boolean {
    if (desiredRecords.length !== reference.recordCount) {
      return false;
    }
    const bucketLogicalId = this.buildBucketLogicalId(this.deviceId, bucketIndex, reference.bucketSlot);
    const bucketRow = bucketRowByLogicalId.get(bucketLogicalId);
    if (bucketRow === undefined) {
      return false;
    }
    try {
      const bucket = this.parseBucket(bucketRow);
      if (bucket.hash !== reference.hash) {
        return false;
      }
      let offset = 0;
      for (let index = 0; index < bucket.value.chunks.length; index += 1) {
        const chunkReference = bucket.value.chunks[index];
        const chunkLogicalId = this.buildChunkLogicalId(
          this.deviceId, bucketIndex, reference.bucketSlot, chunkReference.segmentIndex
        );
        const chunkRow = chunkRowByLogicalId.get(chunkLogicalId);
        const end = offset + chunkReference.recordCount;
        if (chunkRow === undefined || end > desiredRecords.length) {
          return false;
        }
        this.validateOuterRow(chunkRow);
        const generatedAt = this.requireTimestamp(chunkRow.updatedAt, 'generatedAt');
        // Desired records have already passed strict normalization/record validation.
        // Rebuild the exact canonical envelope using the stored timestamp, then compare
        // all bytes and the referenced hash. Equality proves the old payload is that
        // validated payload without reparsing every stored URL or trusting dirty hints.
        const expected = this.buildChunkData(
          bucketIndex, reference.bucketSlot, chunkReference.segmentIndex, 0,
          generatedAt, desiredRecords.slice(offset, end)
        );
        if (JSON.stringify(expected) !== chunkRow.data ||
          this.sha256Hex(chunkRow.data) !== chunkReference.hash) {
          return false;
        }
        offset = end;
      }
      return offset === desiredRecords.length;
    } catch (_error) {
      return false;
    }
  }

  async buildProjectionCooperatively(
    state: HuaweiSpaceHistorySyncState,
    mirror: HuaweiSpaceHistoryPhysicalMirror,
    throttle: AiraSyncCooperativeThrottle,
    generatedAt: number = Date.now()
  ): Promise<HuaweiSpaceHistoryProjection> {
    const normalized = await this.mergeService.normalizeCooperatively(state, throttle);
    this.requireRetainedPublication(normalized);
    const ownHead = mirror.selectedHeads.find((head: HuaweiSpaceHistoryHead): boolean => {
      return head.value.deviceId === this.deviceId;
    });
    if (ownHead !== undefined && await this.mergeService.sameStateCooperatively(
      ownHead.state,
      normalized,
      throttle
    )) {
      return {
        state: normalized,
        rowsToUpsert: [],
        rowIdsToDeleteBeforePublish: [],
        legacyRowIdsToDeleteAfterConfirmation: mirror.legacyRowIds.slice(),
        targetHeadRowId: ownHead.row.rowId,
        targetDeviceId: this.deviceId,
        targetGeneration: ownHead.value.generation,
        targetStateChecksum: ownHead.value.stateChecksum
      };
    }
    const timestamp = this.requireTimestamp(generatedAt, 'generatedAt');
    const maxKnownGeneration = await this.resolveMaxKnownGenerationCooperatively(mirror.rows, throttle);
    const generation = maxKnownGeneration + 1;
    if (!Number.isSafeInteger(generation) || generation <= 0) {
      throw new Error('Huawei History snapshot generation is exhausted.');
    }
    const headSlot = ownHead === undefined ? 0 : 1 - ownHead.value.headSlot;
    const desiredBuckets = await this.buildBucketRecordsCooperatively(normalized, throttle);
    const bucketReferences: HuaweiSpaceHistoryBucketReference[] = [];
    const rowsToUpsert: HuaweiSpaceHistoryRow[] = [];
    const rowIdsToDeleteBeforePublish: string[] = [];
    // Index the stored chunk rows by bucket prefix once. Scanning every row for
    // each rebuilt bucket made this O(buckets x rows) and re-yielded per row,
    // which cost seconds of extra main-thread time whenever many buckets changed.
    const chunkRowIdsByPrefix = this.buildChunkRowIdsByPrefix(mirror.rows);
    for (let bucketIndex = 0; bucketIndex < HUAWEI_SPACE_HISTORY_BUCKET_COUNT; bucketIndex += 1) {
      const desiredRecords = desiredBuckets.get(bucketIndex) ?? [];
      const currentReference = ownHead?.value.buckets[bucketIndex];
      const currentRecords = ownHead?.bucketRecords.get(bucketIndex) ?? [];
      if (currentReference !== undefined && await this.sameRecordsCooperatively(
        currentRecords,
        desiredRecords,
        throttle
      )) {
        bucketReferences.push(currentReference);
        continue;
      }
      const bucketSlot = currentReference === undefined ? 0 : 1 - currentReference.bucketSlot;
      const built = await this.buildBucketCooperatively(
        bucketIndex,
        bucketSlot,
        generation,
        timestamp,
        desiredRecords,
        throttle
      );
      rowsToUpsert.push(...built.rows);
      bucketReferences.push(built.reference);
      const builtRowIds = new Set<string>();
      built.rows.forEach((row: HuaweiSpaceHistoryRow): void => {
        builtRowIds.add(row.rowId);
      });
      const expectedPrefix = this.buildChunkLogicalPrefix(this.deviceId, bucketIndex, bucketSlot);
      const candidateRowIds = chunkRowIdsByPrefix.get(expectedPrefix) ?? [];
      for (let candidateIndex = 0; candidateIndex < candidateRowIds.length; candidateIndex += 1) {
        if (!builtRowIds.has(candidateRowIds[candidateIndex])) {
          rowIdsToDeleteBeforePublish.push(candidateRowIds[candidateIndex]);
        }
      }
      await throttle.afterStage();
    }
    const stateChecksum = await this.sha256HistoryStateCooperatively(normalized, throttle);
    const head = this.buildHead(headSlot, generation, timestamp, bucketReferences, normalized, stateChecksum);
    rowsToUpsert.push(head);
    const sortedRowIdsToDelete = await this.sortStringsCooperatively(
      Array.from(new Set<string>(rowIdsToDeleteBeforePublish)),
      throttle
    );
    return {
      state: normalized,
      rowsToUpsert,
      rowIdsToDeleteBeforePublish: sortedRowIdsToDelete,
      legacyRowIdsToDeleteAfterConfirmation: mirror.legacyRowIds.slice(),
      targetHeadRowId: head.rowId,
      targetDeviceId: this.deviceId,
      targetGeneration: generation,
      targetStateChecksum: stateChecksum
    };
  }

  isProjectionTargetConfirmed(
    mirror: HuaweiSpaceHistoryPhysicalMirror,
    targetHeadRowId: string,
    targetDeviceId: string,
    targetGeneration: number,
    targetStateChecksum: string
  ): boolean {
    const head = mirror.selectedHeads.find((value: HuaweiSpaceHistoryHead): boolean => {
      return value.row.rowId === targetHeadRowId &&
        value.value.deviceId === targetDeviceId &&
        value.value.generation === targetGeneration;
    });
    return head !== undefined && head.value.stateChecksum === targetStateChecksum;
  }

  isProjectionConfirmed(
    mirror: HuaweiSpaceHistoryPhysicalMirror,
    projection: HuaweiSpaceHistoryProjection
  ): boolean {
    const head = mirror.selectedHeads.find((value: HuaweiSpaceHistoryHead): boolean => {
      return value.row.rowId === projection.targetHeadRowId &&
        value.value.deviceId === projection.targetDeviceId &&
        value.value.generation === projection.targetGeneration;
    });
    return head !== undefined && this.mergeService.sameState(head.state, projection.state);
  }

  async isProjectionConfirmedCooperatively(
    mirror: HuaweiSpaceHistoryPhysicalMirror,
    projection: HuaweiSpaceHistoryProjection,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<boolean> {
    const head = mirror.selectedHeads.find((value: HuaweiSpaceHistoryHead): boolean => {
      return value.row.rowId === projection.targetHeadRowId &&
        value.value.deviceId === projection.targetDeviceId &&
        value.value.generation === projection.targetGeneration;
    });
    return head !== undefined && await this.mergeService.sameStateCooperatively(
      head.state,
      projection.state,
      throttle
    );
  }

  requireRecordKind(value: string): HuaweiSpaceHistoryRecordKind {
    if (value === 'visit' || value === 'tombstone' || value === 'delete_range' ||
      value === 'clear_before' || value === 'retention_frontier' ||
      value === 'snapshot_head' || value === 'snapshot_bucket' || value === 'snapshot_chunk') {
      return value;
    }
    throw new Error('Huawei History record kind is invalid.');
  }

  validateOuterRow(row: HuaweiSpaceHistoryRow): void {
    if (row.rowId.trim().length <= 0 || row.logicalId.trim().length <= 0) {
      throw new Error('Huawei History row identity is empty.');
    }
    if (this.isLegacyRecordKind(row.recordKind)) {
      if (row.rowId !== this.buildLegacyRowId(row.recordKind, row.logicalId, row.data)) {
        throw new Error('Huawei History legacy row identity is invalid.');
      }
      return;
    }
    if (row.rowId !== this.buildCompactRowId(row.recordKind, row.logicalId)) {
      throw new Error('Huawei History compact row identity is invalid.');
    }
  }

  private appendLegacyRow(state: HuaweiSpaceHistorySyncState, row: HuaweiSpaceHistoryRow): void {
    // Both decoder loops already validated the row ID against the complete payload.
    if (row.recordKind === 'visit') {
      state.visits.push(this.parseVisit(row.logicalId, row.updatedAt, row.data));
      return;
    }
    if (row.recordKind === 'tombstone') {
      state.tombstones.push(this.parseTombstone(row.logicalId, row.updatedAt, row.data));
      return;
    }
    if (row.recordKind === 'delete_range') {
      state.deleteRanges.push(this.parseDeleteRange(row.logicalId, row.updatedAt, row.data));
      return;
    }
    if (row.recordKind === 'clear_before') {
      state.clearBefore = Math.max(state.clearBefore, this.parseClearBefore(row.logicalId, row.updatedAt, row.data));
      return;
    }
    const incoming = this.mergeService.emptyState();
    incoming.retentionFrontier = this.parseRetentionFrontier(row.logicalId, row.updatedAt, row.data);
    state.retentionFrontier = this.mergeService.merge(state, incoming, 0).retentionFrontier;
  }

  private buildBucketRecords(
    state: HuaweiSpaceHistorySyncState
  ): Map<number, HuaweiSpaceHistorySnapshotRecord[]> {
    const buckets = new Map<number, HuaweiSpaceHistorySnapshotRecord[]>();
    for (let index = 0; index < HUAWEI_SPACE_HISTORY_BUCKET_COUNT; index += 1) {
      buckets.set(index, []);
    }
    state.visits.forEach((value: HistorySyncVisit): void => {
      this.appendSnapshotRecord(buckets, this.buildNormalizedVisitRecord(value));
    });
    state.tombstones.forEach((value: HistorySyncExactTombstone): void => {
      this.appendSnapshotRecord(buckets, this.buildTombstoneRecord(value));
    });
    state.deleteRanges.forEach((value: HistorySyncDeleteRange): void => {
      this.appendSnapshotRecord(buckets, this.buildDeleteRangeRecord(value));
    });
    if (state.clearBefore > 0) {
      const payload: HuaweiSpaceHistoryClearBeforePayload = { clearBefore: state.clearBefore };
      this.appendSnapshotRecord(buckets, {
        kind: 'c',
        logicalId: String(state.clearBefore),
        updatedAt: state.clearBefore,
        data: payload
      });
    }
    const frontier = state.retentionFrontier;
    if (frontier.cutoffAt > 0 || frontier.boundaryVisitedAt > 0) {
      this.appendSnapshotRecord(buckets, {
        kind: 'r',
        logicalId: this.buildRetentionFrontierLogicalId(frontier),
        updatedAt: frontier.updatedAt,
        data: frontier
      });
    }
    buckets.forEach((records: HuaweiSpaceHistorySnapshotRecord[]): void => {
      records.sort((left: HuaweiSpaceHistorySnapshotRecord, right: HuaweiSpaceHistorySnapshotRecord): number => {
        return this.buildSnapshotRecordKey(left).localeCompare(this.buildSnapshotRecordKey(right));
      });
    });
    return buckets;
  }

  private async buildBucketRecordsCooperatively(
    state: HuaweiSpaceHistorySyncState,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<Map<number, HuaweiSpaceHistorySnapshotRecord[]>> {
    const buckets = new Map<number, HuaweiSpaceHistorySnapshotRecord[]>();
    for (let index = 0; index < HUAWEI_SPACE_HISTORY_BUCKET_COUNT; index += 1) {
      buckets.set(index, []);
    }
    let processed = 0;
    for (let index = 0; index < state.visits.length; index += 1) {
      this.appendSnapshotRecord(buckets, this.buildNormalizedVisitRecord(state.visits[index]));
      processed += 1;
      await throttle.afterBatchItem(processed);
    }
    for (let index = 0; index < state.tombstones.length; index += 1) {
      this.appendSnapshotRecord(buckets, this.buildTombstoneRecord(state.tombstones[index]));
      processed += 1;
      await throttle.afterBatchItem(processed);
    }
    for (let index = 0; index < state.deleteRanges.length; index += 1) {
      this.appendSnapshotRecord(buckets, this.buildDeleteRangeRecord(state.deleteRanges[index]));
      processed += 1;
      await throttle.afterBatchItem(processed);
    }
    if (state.clearBefore > 0) {
      const payload: HuaweiSpaceHistoryClearBeforePayload = { clearBefore: state.clearBefore };
      this.appendSnapshotRecord(buckets, {
        kind: 'c',
        logicalId: String(state.clearBefore),
        updatedAt: state.clearBefore,
        data: payload
      });
    }
    const frontier = state.retentionFrontier;
    if (frontier.cutoffAt > 0 || frontier.boundaryVisitedAt > 0) {
      this.appendSnapshotRecord(buckets, {
        kind: 'r',
        logicalId: this.buildRetentionFrontierLogicalId(frontier),
        updatedAt: frontier.updatedAt,
        data: frontier
      });
    }
    for (let bucketIndex = 0; bucketIndex < HUAWEI_SPACE_HISTORY_BUCKET_COUNT; bucketIndex += 1) {
      const records = buckets.get(bucketIndex) ?? [];
      const sortedRecords = await this.sortSnapshotRecordsCooperatively(records, throttle);
      buckets.set(bucketIndex, sortedRecords);
      await throttle.afterStage();
    }
    return buckets;
  }

  private appendSnapshotRecord(
    buckets: Map<number, HuaweiSpaceHistorySnapshotRecord[]>,
    record: HuaweiSpaceHistorySnapshotRecord
  ): void {
    const bucketIndex = this.resolveBucketIndex(this.buildSnapshotRecordKey(record));
    const records = buckets.get(bucketIndex) ?? [];
    records.push(record);
    buckets.set(bucketIndex, records);
  }

  private buildBucketReusingChunks(
    bucketIndex: number,
    bucketSlot: number,
    generation: number,
    generatedAt: number,
    records: HuaweiSpaceHistorySnapshotRecord[],
    existingChunks: Map<string, HuaweiSpaceHistoryRow>
  ): HuaweiSpaceHistoryBuiltBucket {
    // Reuse only the inactive slot. The currently published slot stays intact until Head commit.
    // Prior chunk end keys are partition hints, never trusted data: every output record comes
    // from the validated desired state, and reusing an old row requires exact canonical bytes.
    const stable = this.tryBuildStableBucket(
      bucketIndex, bucketSlot, generation, generatedAt, records, existingChunks
    );
    return stable ?? this.buildBucket(bucketIndex, bucketSlot, generation, generatedAt, records);
  }

  private tryBuildStableBucket(
    bucketIndex: number,
    bucketSlot: number,
    generation: number,
    generatedAt: number,
    records: HuaweiSpaceHistorySnapshotRecord[],
    existingChunks: Map<string, HuaweiSpaceHistoryRow>
  ): HuaweiSpaceHistoryBuiltBucket | undefined {
    const rows: HuaweiSpaceHistoryRow[] = [];
    const references: HuaweiSpaceHistoryChunkReference[] = [];
    let offset = 0;
    let previousBoundary = '';
    try {
      for (let segment = 0; segment < HUAWEI_SPACE_HISTORY_MAX_CHUNKS_PER_BUCKET; segment += 1) {
        const logicalId = this.buildChunkLogicalId(this.deviceId, bucketIndex, bucketSlot, segment);
        const existing = existingChunks.get(logicalId);
        if (existing === undefined) {
          // New/empty slots use the ordinary compact layout. Large additions also fall back
          // instead of exhausting the segment limit or producing oversized records.
          if (offset === records.length && rows.length > 0) {
            return this.finishBucket(bucketIndex, bucketSlot, generatedAt, records.length, rows, references);
          }
          return undefined;
        }
        const old = JSON.parse(existing.data) as HuaweiSpaceHistoryChunkData;
        if (!Array.isArray(old.records) || old.records.length === 0) {
          return undefined;
        }
        const last = this.parseSnapshotRecord(old.records[old.records.length - 1]);
        const boundary = this.buildSnapshotRecordKey(last);
        if (segment > 0 && boundary.localeCompare(previousBoundary) <= 0) {
          return undefined;
        }
        previousBoundary = boundary;
        let end = offset;
        const nextId = this.buildChunkLogicalId(this.deviceId, bucketIndex, bucketSlot, segment + 1);
        const lastSegment = !existingChunks.has(nextId);
        while (end < records.length && (lastSegment ||
          this.buildSnapshotRecordKey(records[end]).localeCompare(boundary) <= 0)) {
          end += 1;
        }
        if (end === offset) {
          // Empty chunks are forbidden by H2; compact this bucket when an entire chunk vanished.
          return undefined;
        }
        const desired = records.slice(offset, end);
        const chunk = this.buildChunk(bucketIndex, bucketSlot, segment, generation, generatedAt, desired);
        this.validateOuterRow(existing);
        const originalTime = this.requireTimestamp(existing.updatedAt, 'generatedAt');
        const oldEnvelope = this.buildChunkData(bucketIndex, bucketSlot, segment, generation, originalTime, desired);
        if (JSON.stringify(oldEnvelope) === existing.data) {
          this.assertRowSize(existing.data);
          chunk.row = existing;
          chunk.reference.hash = this.sha256Hex(existing.data);
        }
        rows.push(chunk.row);
        references.push(chunk.reference);
        offset = end;
        if (lastSegment) {
          return this.finishBucket(bucketIndex, bucketSlot, generatedAt, records.length, rows, references);
        }
      }
    } catch (_error) {
      // Malformed partition hints are never published; normal construction still validates
      // row sizes and the final desired state, and overwrites the inactive slot safely.
      return undefined;
    }
    return undefined;
  }

  private buildBucket(
    bucketIndex: number,
    bucketSlot: number,
    generation: number,
    generatedAt: number,
    records: HuaweiSpaceHistorySnapshotRecord[]
  ): HuaweiSpaceHistoryBuiltBucket {
    const rows: HuaweiSpaceHistoryRow[] = [];
    const chunkReferences: HuaweiSpaceHistoryChunkReference[] = [];
    let pending: HuaweiSpaceHistorySnapshotRecord[] = [];
    let pendingRecordBytes = 0;
    const flush = (): void => {
      const segmentIndex = chunkReferences.length;
      const chunk = this.buildChunk(
        bucketIndex,
        bucketSlot,
        segmentIndex,
        generation,
        generatedAt,
        pending
      );
      rows.push(chunk.row);
      chunkReferences.push(chunk.reference);
      pending = [];
      pendingRecordBytes = 0;
    };
    records.forEach((record: HuaweiSpaceHistorySnapshotRecord): void => {
      const recordBytes = this.byteLength(JSON.stringify(record));
      const envelopeBytes = this.buildChunkEnvelopeBytes(
        bucketIndex,
        bucketSlot,
        chunkReferences.length,
        generation,
        generatedAt
      );
      const recordCount = pending.length + 1;
      const candidateBytes = envelopeBytes + 2 + pendingRecordBytes + recordBytes + (recordCount - 1);
      if (candidateBytes <= HUAWEI_SPACE_HISTORY_CHUNK_TARGET_BYTES) {
        pending.push(record);
        pendingRecordBytes += recordBytes;
        return;
      }
      if (pending.length <= 0) {
        throw new Error('One Huawei History record exceeds the compact chunk row limit.');
      }
      flush();
      const singleEnvelopeBytes = this.buildChunkEnvelopeBytes(
        bucketIndex,
        bucketSlot,
        chunkReferences.length,
        generation,
        generatedAt
      );
      if (singleEnvelopeBytes + 2 + recordBytes > HUAWEI_SPACE_HISTORY_CHUNK_TARGET_BYTES) {
        throw new Error('One Huawei History record exceeds the compact chunk row limit.');
      }
      pending = [record];
      pendingRecordBytes = recordBytes;
    });
    if (pending.length > 0) {
      flush();
    }
    return this.finishBucket(bucketIndex, bucketSlot, generatedAt, records.length, rows, chunkReferences);
  }

  private finishBucket(
    bucketIndex: number,
    bucketSlot: number,
    generatedAt: number,
    recordCount: number,
    rows: HuaweiSpaceHistoryRow[],
    chunkReferences: HuaweiSpaceHistoryChunkReference[]
  ): HuaweiSpaceHistoryBuiltBucket {
    if (chunkReferences.length > HUAWEI_SPACE_HISTORY_MAX_CHUNKS_PER_BUCKET) {
      throw new Error('Huawei History bucket exceeds the compact snapshot safety limit.');
    }
    const bucketData: HuaweiSpaceHistoryBucketData = {
      formatVersion: HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION,
      deviceId: this.deviceId,
      bucketIndex,
      bucketSlot,
      generatedAt,
      chunks: chunkReferences
    };
    const encoded = JSON.stringify(bucketData);
    this.assertRowSize(encoded);
    const logicalId = this.buildBucketLogicalId(this.deviceId, bucketIndex, bucketSlot);
    const bucketRow: HuaweiSpaceHistoryRow = {
      rowId: this.buildCompactRowId('snapshot_bucket', logicalId),
      recordKind: 'snapshot_bucket',
      logicalId,
      data: encoded,
      updatedAt: generatedAt
    };
    rows.push(bucketRow);
    const reference: HuaweiSpaceHistoryBucketReference = {
      bucketIndex,
      bucketSlot,
      hash: this.sha256Hex(encoded),
      recordCount
    };
    const built: HuaweiSpaceHistoryBuiltBucket = {
      rows,
      reference
    };
    return built;
  }

  private async buildBucketCooperatively(
    bucketIndex: number,
    bucketSlot: number,
    generation: number,
    generatedAt: number,
    records: HuaweiSpaceHistorySnapshotRecord[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistoryBuiltBucket> {
    const rows: HuaweiSpaceHistoryRow[] = [];
    const chunkReferences: HuaweiSpaceHistoryChunkReference[] = [];
    let pending: HuaweiSpaceHistorySnapshotRecord[] = [];
    let pendingRecordBytes = 0;
    for (let index = 0; index < records.length; index += 1) {
      const record = records[index];
      const recordBytes = this.byteLength(JSON.stringify(record));
      const envelopeBytes = this.buildChunkEnvelopeBytes(
        bucketIndex,
        bucketSlot,
        chunkReferences.length,
        generation,
        generatedAt
      );
      const candidateBytes = envelopeBytes + 2 + pendingRecordBytes + recordBytes + pending.length;
      if (candidateBytes <= HUAWEI_SPACE_HISTORY_CHUNK_TARGET_BYTES) {
        pending.push(record);
        pendingRecordBytes += recordBytes;
      } else {
        if (pending.length <= 0) {
          throw new Error('One Huawei History record exceeds the compact chunk row limit.');
        }
        const chunk = this.buildChunk(
          bucketIndex,
          bucketSlot,
          chunkReferences.length,
          generation,
          generatedAt,
          pending
        );
        rows.push(chunk.row);
        chunkReferences.push(chunk.reference);
        const singleEnvelopeBytes = this.buildChunkEnvelopeBytes(
          bucketIndex,
          bucketSlot,
          chunkReferences.length,
          generation,
          generatedAt
        );
        if (singleEnvelopeBytes + 2 + recordBytes > HUAWEI_SPACE_HISTORY_CHUNK_TARGET_BYTES) {
          throw new Error('One Huawei History record exceeds the compact chunk row limit.');
        }
        pending = [record];
        pendingRecordBytes = recordBytes;
      }
      await throttle.afterBatchItem(index + 1);
    }
    if (pending.length > 0) {
      const chunk = this.buildChunk(
        bucketIndex,
        bucketSlot,
        chunkReferences.length,
        generation,
        generatedAt,
        pending
      );
      rows.push(chunk.row);
      chunkReferences.push(chunk.reference);
    }
    if (chunkReferences.length > HUAWEI_SPACE_HISTORY_MAX_CHUNKS_PER_BUCKET) {
      throw new Error('Huawei History bucket exceeds the compact snapshot safety limit.');
    }
    const bucketData: HuaweiSpaceHistoryBucketData = {
      formatVersion: HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION,
      deviceId: this.deviceId,
      bucketIndex,
      bucketSlot,
      generatedAt,
      chunks: chunkReferences
    };
    const encoded = JSON.stringify(bucketData);
    this.assertRowSize(encoded);
    const logicalId = this.buildBucketLogicalId(this.deviceId, bucketIndex, bucketSlot);
    const bucketRow: HuaweiSpaceHistoryRow = {
      rowId: this.buildCompactRowId('snapshot_bucket', logicalId),
      recordKind: 'snapshot_bucket',
      logicalId,
      data: encoded,
      updatedAt: generatedAt
    };
    rows.push(bucketRow);
    return {
      rows,
      reference: {
        bucketIndex,
        bucketSlot,
        hash: this.sha256Hex(encoded),
        recordCount: records.length
      }
    };
  }

  private buildChunk(
    bucketIndex: number,
    bucketSlot: number,
    segmentIndex: number,
    generation: number,
    generatedAt: number,
    records: HuaweiSpaceHistorySnapshotRecord[]
  ): HuaweiSpaceHistoryBuiltChunk {
    const value = this.buildChunkData(
      bucketIndex,
      bucketSlot,
      segmentIndex,
      generation,
      generatedAt,
      records
    );
    const encoded = JSON.stringify(value);
    this.assertRowSize(encoded);
    const logicalId = this.buildChunkLogicalId(this.deviceId, bucketIndex, bucketSlot, segmentIndex);
    const row: HuaweiSpaceHistoryRow = {
      rowId: this.buildCompactRowId('snapshot_chunk', logicalId),
      recordKind: 'snapshot_chunk',
      logicalId,
      data: encoded,
      updatedAt: generatedAt
    };
    const reference: HuaweiSpaceHistoryChunkReference = {
      segmentIndex,
      hash: this.sha256Hex(encoded),
      recordCount: records.length
    };
    const built: HuaweiSpaceHistoryBuiltChunk = { row, reference };
    return built;
  }

  private buildChunkData(
    bucketIndex: number,
    bucketSlot: number,
    segmentIndex: number,
    _generation: number,
    generatedAt: number,
    records: HuaweiSpaceHistorySnapshotRecord[]
  ): HuaweiSpaceHistoryChunkData {
    return {
      formatVersion: HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION,
      deviceId: this.deviceId,
      bucketIndex,
      bucketSlot,
      segmentIndex,
      generatedAt,
      records
    };
  }

  private buildChunkEnvelopeBytes(
    bucketIndex: number,
    bucketSlot: number,
    segmentIndex: number,
    generation: number,
    generatedAt: number
  ): number {
    const empty = this.buildChunkData(bucketIndex, bucketSlot, segmentIndex, generation, generatedAt, []);
    return this.byteLength(JSON.stringify(empty)) - 2;
  }

  private buildHead(
    headSlot: number,
    generation: number,
    generatedAt: number,
    buckets: HuaweiSpaceHistoryBucketReference[],
    state: HuaweiSpaceHistorySyncState,
    stateChecksum?: string
  ): HuaweiSpaceHistoryRow {
    const value: HuaweiSpaceHistoryHeadData = {
      formatVersion: HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION,
      deviceId: this.deviceId,
      headSlot,
      generation,
      generatedAt,
      buckets,
      counts: this.countState(state),
      stateChecksum: stateChecksum ?? this.sha256Hex(JSON.stringify(state))
    };
    const encoded = JSON.stringify(value);
    this.assertRowSize(encoded);
    const logicalId = this.buildHeadLogicalId(this.deviceId, headSlot);
    return {
      rowId: this.buildCompactRowId('snapshot_head', logicalId),
      recordKind: 'snapshot_head',
      logicalId,
      data: encoded,
      updatedAt: generatedAt
    };
  }

  private parseChunk(
    row: HuaweiSpaceHistoryRow,
    visits: Map<string, HuaweiSpaceHistorySnapshotRecord>
  ): HuaweiSpaceHistoryChunk {
    // Both decoder loops already validated the row ID. Rebuild all records and
    // compare the entire chunk below, including names, field order and values.
    const value = JSON.parse(row.data) as HuaweiSpaceHistoryChunkData;
    this.requireCompactHeader(value.formatVersion, value.deviceId, value.bucketIndex, value.bucketSlot);
    this.requireInteger(value.segmentIndex, 0, HUAWEI_SPACE_HISTORY_MAX_CHUNKS_PER_BUCKET - 1, 'segmentIndex');
    this.requireTimestamp(value.generatedAt, 'generatedAt');
    if (!Array.isArray(value.records) || value.records.length <= 0 || row.updatedAt !== value.generatedAt) {
      throw new Error('Huawei History snapshot chunk metadata is invalid.');
    }
    const records = value.records.map((record: HuaweiSpaceHistorySnapshotRecord): HuaweiSpaceHistorySnapshotRecord => {
      return this.canonicalSnapshotRecord(record, visits);
    });
    const canonical: HuaweiSpaceHistoryChunkData = {
      formatVersion: HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION,
      deviceId: value.deviceId,
      bucketIndex: value.bucketIndex,
      bucketSlot: value.bucketSlot,
      segmentIndex: value.segmentIndex,
      generatedAt: value.generatedAt,
      records
    };
    const expectedLogicalId = this.buildChunkLogicalId(
      canonical.deviceId,
      canonical.bucketIndex,
      canonical.bucketSlot,
      canonical.segmentIndex
    );
    if (row.logicalId !== expectedLogicalId || JSON.stringify(canonical) !== row.data) {
      throw new Error('Huawei History snapshot chunk is not canonical.');
    }
    return { row, value: canonical, hash: this.sha256Hex(row.data) };
  }

  private parseBucket(row: HuaweiSpaceHistoryRow): HuaweiSpaceHistoryBucket {
    this.validateOuterRow(row);
    const value = JSON.parse(row.data) as HuaweiSpaceHistoryBucketData;
    this.requireCompactHeader(value.formatVersion, value.deviceId, value.bucketIndex, value.bucketSlot);
    this.requireTimestamp(value.generatedAt, 'generatedAt');
    if (!Array.isArray(value.chunks) || value.chunks.length > HUAWEI_SPACE_HISTORY_MAX_CHUNKS_PER_BUCKET ||
      row.updatedAt !== value.generatedAt) {
      throw new Error('Huawei History snapshot bucket metadata is invalid.');
    }
    const chunks: HuaweiSpaceHistoryChunkReference[] = value.chunks.map(
      (reference: HuaweiSpaceHistoryChunkReference, index: number): HuaweiSpaceHistoryChunkReference => {
        this.requireInteger(reference.segmentIndex, 0, HUAWEI_SPACE_HISTORY_MAX_CHUNKS_PER_BUCKET - 1, 'segmentIndex');
        this.requireHash(reference.hash, 'chunk hash');
        this.requireInteger(reference.recordCount, 1, 100000, 'recordCount');
        if (reference.segmentIndex !== index) {
          throw new Error('Huawei History snapshot chunk references are not contiguous.');
        }
        return {
          segmentIndex: reference.segmentIndex,
          hash: reference.hash,
          recordCount: reference.recordCount
        };
      }
    );
    const canonical: HuaweiSpaceHistoryBucketData = {
      formatVersion: HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION,
      deviceId: value.deviceId,
      bucketIndex: value.bucketIndex,
      bucketSlot: value.bucketSlot,
      generatedAt: value.generatedAt,
      chunks
    };
    const expectedLogicalId = this.buildBucketLogicalId(
      canonical.deviceId,
      canonical.bucketIndex,
      canonical.bucketSlot
    );
    if (row.logicalId !== expectedLogicalId || JSON.stringify(canonical) !== row.data) {
      throw new Error('Huawei History snapshot bucket is not canonical.');
    }
    return { row, value: canonical, hash: this.sha256Hex(row.data) };
  }

  private parseHead(row: HuaweiSpaceHistoryRow): HuaweiSpaceHistoryHeadData {
    this.validateOuterRow(row);
    const value = JSON.parse(row.data) as HuaweiSpaceHistoryHeadData;
    if (value.formatVersion !== HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION ||
      typeof value.deviceId !== 'string' || value.deviceId.trim().length <= 0) {
      throw new Error('Huawei History snapshot head identity is invalid.');
    }
    this.requireInteger(value.headSlot, 0, HUAWEI_SPACE_HISTORY_SLOT_COUNT - 1, 'headSlot');
    this.requireInteger(value.generation, 1, Number.MAX_SAFE_INTEGER, 'generation');
    this.requireTimestamp(value.generatedAt, 'generatedAt');
    this.requireHash(value.stateChecksum, 'stateChecksum');
    const buckets = this.parseBucketReferences(value.buckets);
    const counts = this.parseCounts(value.counts);
    const canonical: HuaweiSpaceHistoryHeadData = {
      formatVersion: HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION,
      deviceId: value.deviceId.trim(),
      headSlot: value.headSlot,
      generation: value.generation,
      generatedAt: value.generatedAt,
      buckets,
      counts,
      stateChecksum: value.stateChecksum
    };
    const expectedLogicalId = this.buildHeadLogicalId(canonical.deviceId, canonical.headSlot);
    if (row.logicalId !== expectedLogicalId || row.updatedAt !== canonical.generatedAt ||
      JSON.stringify(canonical) !== row.data) {
      throw new Error('Huawei History snapshot head is not canonical.');
    }
    return canonical;
  }

  private materializeHeads(
    heads: HuaweiSpaceHistoryHeadData[],
    bucketsByRowId: Map<string, HuaweiSpaceHistoryBucket>,
    chunksByRowId: Map<string, HuaweiSpaceHistoryChunk>
  ): HuaweiSpaceHistoryHead[] {
    const complete: HuaweiSpaceHistoryHead[] = [];
    const headSummaries: string[] = [];
    const bucketIndexes = new Map<string, number>();
    heads.forEach((head: HuaweiSpaceHistoryHeadData): void => {
      this.decodeMaterializeAttempts += 1;
      const materialized = this.materializeHead(head, bucketsByRowId, chunksByRowId, bucketIndexes);
      const isSelf = head.deviceId === this.deviceId ? 1 : 0;
      if (materialized !== undefined) {
        complete.push(materialized);
        if (isSelf === 1) {
          headSummaries.push(`self:g${head.generation}=ok`);
        }
        return;
      }
      this.decodeMaterializeFailures += 1;
      const fragments = this.describeHeadFragments(head, bucketsByRowId, chunksByRowId);
      if (isSelf === 1) {
        headSummaries.push(`self:g${head.generation}=FAIL(${this.lastMaterializeFailure},${fragments})`);
      }
      if (this.decodeFragmentCounts.length <= 0) {
        this.decodeFragmentCounts = `${fragments}|${this.lastMaterializeFailure}`;
      }
    });
    this.decodeSelfHeads = headSummaries.length > 0 ? headSummaries.join(';') : 'none';
    return complete;
  }

  private describeHeadFragments(
    head: HuaweiSpaceHistoryHeadData,
    bucketsByRowId: Map<string, HuaweiSpaceHistoryBucket>,
    chunksByRowId: Map<string, HuaweiSpaceHistoryChunk>
  ): string {
    let presentBuckets = 0;
    let expectedChunks = 0;
    let presentChunks = 0;
    for (let index = 0; index < head.buckets.length; index += 1) {
      const reference = head.buckets[index];
      const bucketLogicalId = this.buildBucketLogicalId(head.deviceId, reference.bucketIndex, reference.bucketSlot);
      const bucket = bucketsByRowId.get(this.buildCompactRowId('snapshot_bucket', bucketLogicalId));
      if (bucket === undefined) {
        continue;
      }
      presentBuckets += 1;
      for (let chunkIndex = 0; chunkIndex < bucket.value.chunks.length; chunkIndex += 1) {
        const chunkReference = bucket.value.chunks[chunkIndex];
        expectedChunks += 1;
        const chunkLogicalId = this.buildChunkLogicalId(
          head.deviceId,
          reference.bucketIndex,
          reference.bucketSlot,
          chunkReference.segmentIndex
        );
        if (chunksByRowId.has(this.buildCompactRowId('snapshot_chunk', chunkLogicalId))) {
          presentChunks += 1;
        }
      }
    }
    return `refs=${head.buckets.length} presentBuckets=${presentBuckets}` +
      ` expectedChunks=${expectedChunks} presentChunks=${presentChunks}`;
  }

  private async materializeHeadsCooperatively(
    heads: HuaweiSpaceHistoryHeadData[],
    bucketsByRowId: Map<string, HuaweiSpaceHistoryBucket>,
    chunksByRowId: Map<string, HuaweiSpaceHistoryChunk>,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistoryHead[]> {
    const complete: HuaweiSpaceHistoryHead[] = [];
    const bucketIndexes = new Map<string, number>();
    for (let index = 0; index < heads.length; index += 1) {
      const materialized = await this.materializeHeadCooperatively(
        heads[index],
        bucketsByRowId,
        chunksByRowId,
        bucketIndexes,
        throttle
      );
      if (materialized !== undefined) {
        complete.push(materialized);
      }
      await throttle.afterStage();
    }
    return complete;
  }

  private materializeHead(
    head: HuaweiSpaceHistoryHeadData,
    bucketsByRowId: Map<string, HuaweiSpaceHistoryBucket>,
    chunksByRowId: Map<string, HuaweiSpaceHistoryChunk>,
    bucketIndexes: Map<string, number>
  ): HuaweiSpaceHistoryHead | undefined {
    const records: HuaweiSpaceHistorySnapshotRecord[] = [];
    const bucketRecords = new Map<number, HuaweiSpaceHistorySnapshotRecord[]>();
    for (let index = 0; index < head.buckets.length; index += 1) {
      const reference = head.buckets[index];
      const logicalId = this.buildBucketLogicalId(head.deviceId, reference.bucketIndex, reference.bucketSlot);
      const rowId = this.buildCompactRowId('snapshot_bucket', logicalId);
      const bucket = bucketsByRowId.get(rowId);
      if (bucket === undefined || bucket.hash !== reference.hash) {
        this.lastMaterializeFailure = `bucket${reference.bucketIndex}${bucket === undefined ? '=missing' : '=hash'}`;
        return undefined;
      }
      const materializedBucket: HuaweiSpaceHistorySnapshotRecord[] = [];
      for (let chunkIndex = 0; chunkIndex < bucket.value.chunks.length; chunkIndex += 1) {
        const chunkReference = bucket.value.chunks[chunkIndex];
        const chunkLogicalId = this.buildChunkLogicalId(
          head.deviceId,
          reference.bucketIndex,
          reference.bucketSlot,
          chunkReference.segmentIndex
        );
        const chunkRowId = this.buildCompactRowId('snapshot_chunk', chunkLogicalId);
        const chunk = chunksByRowId.get(chunkRowId);
        if (chunk === undefined || chunk.hash !== chunkReference.hash ||
          chunk.value.records.length !== chunkReference.recordCount) {
          this.lastMaterializeFailure =
            `chunk${reference.bucketIndex}.${chunkReference.segmentIndex}` +
            `${chunk === undefined ? '=missing' : (chunk.hash !== chunkReference.hash ? '=hash' : '=count')}`;
          return undefined;
        }
        materializedBucket.push(...chunk.value.records);
      }
      if (materializedBucket.length !== reference.recordCount ||
        !this.isCanonicalBucket(reference.bucketIndex, materializedBucket, bucketIndexes)) {
        this.lastMaterializeFailure =
          `bucket${reference.bucketIndex}` +
          `${materializedBucket.length !== reference.recordCount ? '=recordCount' : '=notCanonical'}`;
        return undefined;
      }
      bucketRecords.set(reference.bucketIndex, materializedBucket);
      records.push(...materializedBucket);
    }
    const state = this.stateFromRecords(records);
    const stateCounts = this.countState(state);
    const stateChecksum = this.sha256Hex(JSON.stringify(state));
    if (!this.sameCounts(stateCounts, head.counts) || stateChecksum !== head.stateChecksum) {
      // Every bucket and chunk hash above already matched this head's references,
      // so these records are exactly what the head points at. A disagreeing
      // summary therefore means the head's counts/checksum were written against a
      // different state, not that records went missing. Trust the records and
      // repair the head; the next write persists a consistent one.
      head.counts = stateCounts;
      head.stateChecksum = stateChecksum;
    }
    const logicalId = this.buildHeadLogicalId(head.deviceId, head.headSlot);
    const rowId = this.buildCompactRowId('snapshot_head', logicalId);
    return {
      row: {
        rowId,
        recordKind: 'snapshot_head',
        logicalId,
        data: JSON.stringify(head),
        updatedAt: head.generatedAt
      },
      value: head,
      bucketRecords,
      state
    };
  }

  private async materializeHeadCooperatively(
    head: HuaweiSpaceHistoryHeadData,
    bucketsByRowId: Map<string, HuaweiSpaceHistoryBucket>,
    chunksByRowId: Map<string, HuaweiSpaceHistoryChunk>,
    bucketIndexes: Map<string, number>,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistoryHead | undefined> {
    const records: HuaweiSpaceHistorySnapshotRecord[] = [];
    const bucketRecords = new Map<number, HuaweiSpaceHistorySnapshotRecord[]>();
    for (let index = 0; index < head.buckets.length; index += 1) {
      const reference = head.buckets[index];
      const logicalId = this.buildBucketLogicalId(head.deviceId, reference.bucketIndex, reference.bucketSlot);
      const rowId = this.buildCompactRowId('snapshot_bucket', logicalId);
      const bucket = bucketsByRowId.get(rowId);
      if (bucket === undefined || bucket.hash !== reference.hash) {
        return undefined;
      }
      const materializedBucket: HuaweiSpaceHistorySnapshotRecord[] = [];
      for (let chunkIndex = 0; chunkIndex < bucket.value.chunks.length; chunkIndex += 1) {
        const chunkReference = bucket.value.chunks[chunkIndex];
        const chunkLogicalId = this.buildChunkLogicalId(
          head.deviceId,
          reference.bucketIndex,
          reference.bucketSlot,
          chunkReference.segmentIndex
        );
        const chunkRowId = this.buildCompactRowId('snapshot_chunk', chunkLogicalId);
        const chunk = chunksByRowId.get(chunkRowId);
        if (chunk === undefined || chunk.hash !== chunkReference.hash ||
          chunk.value.records.length !== chunkReference.recordCount) {
          return undefined;
        }
        materializedBucket.push(...chunk.value.records);
        await throttle.afterBatchItem(chunkIndex + 1);
      }
      if (materializedBucket.length !== reference.recordCount ||
        !await this.isCanonicalBucketCooperatively(reference.bucketIndex, materializedBucket, bucketIndexes, throttle)) {
        return undefined;
      }
      bucketRecords.set(reference.bucketIndex, materializedBucket);
      records.push(...materializedBucket);
      await throttle.afterStage();
    }
    const state = await this.stateFromRecordsCooperatively(records, throttle);
    const stateChecksum = await this.sha256HistoryStateCooperatively(state, throttle);
    if (!this.sameCounts(this.countState(state), head.counts) || stateChecksum !== head.stateChecksum) {
      // See materializeHead: all bucket and chunk hashes matched this head, so the
      // records are authoritative and a disagreeing summary is stale head metadata.
      head.counts = this.countState(state);
      head.stateChecksum = stateChecksum;
    }
    const logicalId = this.buildHeadLogicalId(head.deviceId, head.headSlot);
    const rowId = this.buildCompactRowId('snapshot_head', logicalId);
    return {
      row: {
        rowId,
        recordKind: 'snapshot_head',
        logicalId,
        data: JSON.stringify(head),
        updatedAt: head.generatedAt
      },
      value: head,
      bucketRecords,
      state
    };
  }

  private newerHead(candidate: HuaweiSpaceHistoryHeadData, current: HuaweiSpaceHistoryHeadData): boolean {
    return candidate.generation > current.generation ||
      (candidate.generation === current.generation && candidate.headSlot > current.headSlot);
  }

  // Strict callers must fail on an incomplete latest slot. All physical rows
  // have still been validated and remain available to the next projection.
  // Recovery reads need both slots so they can select the latest complete one.
  private latestHeaders(heads: HuaweiSpaceHistoryHeadData[]): HuaweiSpaceHistoryHeadData[] {
    const latest = new Map<string, HuaweiSpaceHistoryHeadData>();
    for (const head of heads) {
      const current = latest.get(head.deviceId);
      if (current === undefined || this.newerHead(head, current)) {
        latest.set(head.deviceId, head);
      }
    }
    return Array.from(latest.values());
  }

  // An older complete slot is useful for repairs, but cannot confirm that a
  // freshly observed Head has been applied to the browser history database.
  private assertLatestHeadsComplete(
    heads: HuaweiSpaceHistoryHeadData[],
    selected: HuaweiSpaceHistoryHead[]
  ): void {
    const byDevice = new Map<string, HuaweiSpaceHistoryHeadData>();
    for (const item of selected) {
      byDevice.set(item.value.deviceId, item.value);
    }
    for (const head of heads) {
      const complete = byDevice.get(head.deviceId);
      if (complete === undefined || this.newerHead(head, complete)) {
        throw new Error('Huawei History latest snapshot is incomplete.');
      }
    }
  }

  private selectNewestHeadPerDevice(heads: HuaweiSpaceHistoryHead[]): HuaweiSpaceHistoryHead[] {
    const selected = new Map<string, HuaweiSpaceHistoryHead>();
    heads.forEach((head: HuaweiSpaceHistoryHead): void => {
      const existing = selected.get(head.value.deviceId);
      if (existing === undefined || this.newerHead(head.value, existing.value)) {
        selected.set(head.value.deviceId, head);
      }
    });
    return Array.from(selected.values()).sort((left: HuaweiSpaceHistoryHead, right: HuaweiSpaceHistoryHead): number => {
      return left.value.deviceId.localeCompare(right.value.deviceId);
    });
  }

  private async selectNewestHeadPerDeviceCooperatively(
    heads: HuaweiSpaceHistoryHead[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistoryHead[]> {
    const selected = new Map<string, HuaweiSpaceHistoryHead>();
    for (let index = 0; index < heads.length; index += 1) {
      const head = heads[index];
      const existing = selected.get(head.value.deviceId);
      if (existing === undefined || this.newerHead(head.value, existing.value)) {
        selected.set(head.value.deviceId, head);
      }
      await throttle.afterBatchItem(index + 1);
    }
    return this.sortHeadsCooperatively(Array.from(selected.values()), throttle);
  }

  private async sortHeadsCooperatively(
    values: HuaweiSpaceHistoryHead[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistoryHead[]> {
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
          if (right >= rightEnd || (left < leftEnd &&
            source[left].value.deviceId.localeCompare(source[right].value.deviceId) <= 0)) {
            target[output] = source[left];
            left += 1;
          } else {
            target[output] = source[right];
            right += 1;
          }
          output += 1;
          processed += 1;
          await throttle.afterBatchItem(processed);
        }
      }
      const swap = source;
      source = target;
      target = swap;
      width *= 2;
      await throttle.afterStage();
    }
    return source;
  }

  private async sortStringsCooperatively(
    values: string[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<string[]> {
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
            (left < leftEnd && source[left].localeCompare(source[right]) <= 0)) {
            target[output] = source[left];
            left += 1;
          } else {
            target[output] = source[right];
            right += 1;
          }
          output += 1;
          processed += 1;
          await throttle.afterBatchItem(processed);
        }
      }
      const swap = source;
      source = target;
      target = swap;
      width *= 2;
      await throttle.afterStage();
    }
    return source;
  }

  private async sortSnapshotRecordsCooperatively(
    values: HuaweiSpaceHistorySnapshotRecord[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistorySnapshotRecord[]> {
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
          const takeLeft = right >= rightEnd || (left < leftEnd &&
            this.buildSnapshotRecordKey(source[left]).localeCompare(
              this.buildSnapshotRecordKey(source[right])
            ) <= 0);
          if (takeLeft) {
            target[output] = source[left];
            left += 1;
          } else {
            target[output] = source[right];
            right += 1;
          }
          output += 1;
          processed += 1;
          await throttle.afterBatchItem(processed);
        }
      }
      const swap = source;
      source = target;
      target = swap;
      width *= 2;
      await throttle.afterStage();
    }
    return source;
  }

  private stateFromRecords(records: HuaweiSpaceHistorySnapshotRecord[]): HuaweiSpaceHistorySyncState {
    const state = this.mergeService.emptyState();
    records.forEach((record: HuaweiSpaceHistorySnapshotRecord): void => {
      if (record.kind === 'v') {
        state.visits.push(record.data as HistorySyncVisit);
      } else if (record.kind === 't') {
        state.tombstones.push(record.data as HistorySyncExactTombstone);
      } else if (record.kind === 'd') {
        state.deleteRanges.push(record.data as HistorySyncDeleteRange);
      } else if (record.kind === 'c') {
        const value = record.data as HuaweiSpaceHistoryClearBeforePayload;
        state.clearBefore = Math.max(state.clearBefore, value.clearBefore);
      } else {
        const incoming = this.mergeService.emptyState();
        incoming.retentionFrontier = record.data as HistorySyncRetentionFrontier;
        state.retentionFrontier = this.mergeSnapshotFrontier(state, incoming);
      }
    });
    return this.mergeService.orderValidatedSnapshot(state);
  }

  private mergeSnapshotFrontier(
    state: HuaweiSpaceHistorySyncState, incoming: HuaweiSpaceHistorySyncState
  ): HistorySyncRetentionFrontier {
    // A legacy oversized publication may itself advance the retention boundary.
    if (state.visits.length > HISTORY_SYNC_MAX_VISITS) {
      return this.mergeService.merge(state, incoming, 0).retentionFrontier;
    }
    return this.mergeService.mergeRetentionFrontiers(state.retentionFrontier, incoming.retentionFrontier);
  }

  private async stateFromRecordsCooperatively(
    records: HuaweiSpaceHistorySnapshotRecord[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<HuaweiSpaceHistorySyncState> {
    const state = this.mergeService.emptyState();
    for (let index = 0; index < records.length; index += 1) {
      const record = records[index];
      if (record.kind === 'v') {
        state.visits.push(record.data as HistorySyncVisit);
      } else if (record.kind === 't') {
        state.tombstones.push(record.data as HistorySyncExactTombstone);
      } else if (record.kind === 'd') {
        state.deleteRanges.push(record.data as HistorySyncDeleteRange);
      } else if (record.kind === 'c') {
        const value = record.data as HuaweiSpaceHistoryClearBeforePayload;
        state.clearBefore = Math.max(state.clearBefore, value.clearBefore);
      } else {
        const incoming = this.mergeService.emptyState();
        incoming.retentionFrontier = record.data as HistorySyncRetentionFrontier;
        state.retentionFrontier = this.mergeSnapshotFrontier(state, incoming);
      }
      await throttle.afterBatchItem(index + 1);
    }
    return this.mergeService.normalizeCooperatively(state, throttle);
  }

  private parseSnapshotRecord(value: HuaweiSpaceHistorySnapshotRecord): HuaweiSpaceHistorySnapshotRecord {
    // Standalone reuse checks do not have an enclosing canonical chunk comparison.
    const canonical = this.canonicalSnapshotRecord(value);
    if (JSON.stringify(canonical) !== JSON.stringify(value)) {
      throw new Error('Huawei History snapshot record is not canonical.');
    }
    return canonical;
  }

  private canonicalSnapshotRecord(
    value: HuaweiSpaceHistorySnapshotRecord,
    visits?: Map<string, HuaweiSpaceHistorySnapshotRecord>
  ): HuaweiSpaceHistorySnapshotRecord {
    if (value === null || typeof value !== 'object' || typeof value.logicalId !== 'string' ||
      typeof value.updatedAt !== 'number' || value.data === null || typeof value.data !== 'object') {
      throw new Error('Huawei History snapshot record is invalid.');
    }
    if (value.kind === 'v') {
      // Devices often publish identical visits. Only reuse a validated record
      // on field equality. The enclosing byte check still catches extras/order.
      const previous = visits?.get(value.logicalId);
      if (previous !== undefined && this.sameSnapshotRecord(previous, value)) {
        return previous;
      }
      const visit = this.canonicalVisit(value.logicalId, value.updatedAt, value.data as HistorySyncVisit);
      const record: HuaweiSpaceHistorySnapshotRecord = {
        kind: 'v', logicalId: visit.visitId, updatedAt: visit.visitedAt, data: visit
      };
      if (visits !== undefined && visits.size < HISTORY_SYNC_MAX_VISITS) {
        visits.set(value.logicalId, record);
      }
      return record;
    }
    if (value.kind === 't') {
      const tombstone = this.canonicalTombstone(value.logicalId, value.updatedAt, value.data as HistorySyncExactTombstone);
      return { kind: 't', logicalId: tombstone.visitId, updatedAt: tombstone.deletedAt, data: tombstone };
    }
    let canonical: HuaweiSpaceHistorySnapshotRecord;
    const encoded = JSON.stringify(value.data);
    if (value.kind === 'd') {
      const range = this.parseDeleteRange(value.logicalId, value.updatedAt, encoded);
      canonical = { kind: 'd', logicalId: range.rangeId, updatedAt: range.endedAt, data: range };
    } else if (value.kind === 'c') {
      const clearBefore = this.parseClearBefore(value.logicalId, value.updatedAt, encoded);
      canonical = {
        kind: 'c',
        logicalId: String(clearBefore),
        updatedAt: clearBefore,
        data: { clearBefore } as HuaweiSpaceHistoryClearBeforePayload
      };
    } else if (value.kind === 'r') {
      const frontier = this.parseRetentionFrontier(value.logicalId, value.updatedAt, encoded);
      canonical = {
        kind: 'r',
        logicalId: this.buildRetentionFrontierLogicalId(frontier),
        updatedAt: frontier.updatedAt,
        data: frontier
      };
    } else {
      throw new Error('Huawei History snapshot record kind is invalid.');
    }
    return canonical;
  }

  private buildNormalizedVisitRecord(value: HistorySyncVisit): HuaweiSpaceHistorySnapshotRecord {
    // Only called while building buckets from mergeService.normalize output.
    // URL/identity/timestamp normalization has already happened for these owned
    // records. Keep the transport's stricter field/transition validation here.
    this.requireVisitFields(value);
    this.requireTimestamp(value.visitedAt, 'visitedAt');
    return { kind: 'v', logicalId: value.visitId, updatedAt: value.visitedAt, data: value };
  }

  private buildTombstoneRecord(value: HistorySyncExactTombstone): HuaweiSpaceHistorySnapshotRecord {
    const canonical = this.canonicalTombstone(value.visitId, value.deletedAt, value);
    return { kind: 't', logicalId: canonical.visitId, updatedAt: canonical.deletedAt, data: canonical };
  }

  private buildDeleteRangeRecord(value: HistorySyncDeleteRange): HuaweiSpaceHistorySnapshotRecord {
    const encoded = JSON.stringify(value);
    const canonical = this.parseDeleteRange(value.rangeId, value.endedAt, encoded);
    return { kind: 'd', logicalId: canonical.rangeId, updatedAt: canonical.endedAt, data: canonical };
  }

  private parseVisit(logicalId: string, updatedAt: number, encoded: string): HistorySyncVisit {
    const canonical = this.canonicalVisit(logicalId, updatedAt, JSON.parse(encoded) as HistorySyncVisit);
    if (JSON.stringify(canonical) !== encoded) {
      throw new Error('Huawei History visit payload identity is invalid.');
    }
    return canonical;
  }

  private canonicalVisit(logicalId: string, updatedAt: number, value: HistorySyncVisit): HistorySyncVisit {
    this.requireVisitFields(value);
    this.requireTimestamp(value.visitedAt, 'visitedAt');
    const canonical = this.mergeService.normalizeVisit(value);
    if (canonical === undefined) {
      throw new Error('Huawei History visit payload is not canonical.');
    }
    if (canonical.visitId !== logicalId || canonical.visitedAt !== updatedAt) {
      throw new Error('Huawei History visit payload identity is invalid.');
    }
    return canonical;
  }

  private requireVisitFields(value: HistorySyncVisit): void {
    if (value === null || typeof value !== 'object' || typeof value.visitId !== 'string' ||
      typeof value.clientId !== 'string' || typeof value.nativeVisitId !== 'string' ||
      typeof value.url !== 'string' || typeof value.title !== 'string' ||
      typeof value.transition !== 'string' || typeof value.referrer !== 'string' ||
      typeof value.deviceName !== 'string' || typeof value.source !== 'string' ||
      !this.isHistoryTransition(value.transition)) {
      throw new Error('Huawei History visit payload is invalid.');
    }
  }

  private parseTombstone(logicalId: string, updatedAt: number, encoded: string): HistorySyncExactTombstone {
    const canonical = this.canonicalTombstone(logicalId, updatedAt, JSON.parse(encoded) as HistorySyncExactTombstone);
    if (JSON.stringify(canonical) !== encoded) {
      throw new Error('Huawei History tombstone payload identity is invalid.');
    }
    return canonical;
  }

  private canonicalTombstone(
    logicalId: string, updatedAt: number, value: HistorySyncExactTombstone
  ): HistorySyncExactTombstone {
    if (value === null || typeof value.visitId !== 'string' || value.visitId.trim().length === 0 ||
      value.visitId.trim() !== logicalId || value.deletedAt !== updatedAt) {
      throw new Error('Huawei History tombstone payload identity is invalid.');
    }
    return { visitId: logicalId, deletedAt: this.requireTimestamp(value.deletedAt, 'deletedAt') };
  }

  private parseDeleteRange(logicalId: string, updatedAt: number, encoded: string): HistorySyncDeleteRange {
    const value = JSON.parse(encoded) as HistorySyncDeleteRange;
    const state = this.mergeService.emptyState();
    state.deleteRanges = [value];
    const normalized = this.mergeService.normalize(state);
    if (normalized.deleteRanges.length !== 1) {
      throw new Error('Huawei History delete range payload is invalid.');
    }
    const canonical = normalized.deleteRanges[0];
    if (canonical.rangeId !== logicalId || canonical.endedAt !== updatedAt ||
      JSON.stringify(canonical) !== encoded) {
      throw new Error('Huawei History delete range payload identity is invalid.');
    }
    return canonical;
  }

  private parseClearBefore(logicalId: string, updatedAt: number, encoded: string): number {
    const value = JSON.parse(encoded) as HuaweiSpaceHistoryClearBeforePayload;
    const clearBefore = this.requireTimestamp(value.clearBefore, 'clearBefore');
    const canonical: HuaweiSpaceHistoryClearBeforePayload = { clearBefore };
    if (logicalId !== String(clearBefore) || updatedAt !== clearBefore || JSON.stringify(canonical) !== encoded) {
      throw new Error('Huawei History clear frontier payload is invalid.');
    }
    return clearBefore;
  }

  private parseRetentionFrontier(
    logicalId: string,
    updatedAt: number,
    encoded: string
  ): HistorySyncRetentionFrontier {
    const value = JSON.parse(encoded) as HistorySyncRetentionFrontier;
    const state = this.mergeService.emptyState();
    state.retentionFrontier = value;
    const canonical = this.mergeService.normalize(state).retentionFrontier;
    if ((canonical.cutoffAt <= 0 && canonical.boundaryVisitedAt <= 0) ||
      logicalId !== this.buildRetentionFrontierLogicalId(canonical) || canonical.updatedAt !== updatedAt ||
      JSON.stringify(canonical) !== encoded) {
      throw new Error('Huawei History retention frontier payload is invalid.');
    }
    return canonical;
  }

  private parseBucketReferences(value: HuaweiSpaceHistoryBucketReference[]): HuaweiSpaceHistoryBucketReference[] {
    if (!Array.isArray(value) || value.length !== HUAWEI_SPACE_HISTORY_BUCKET_COUNT) {
      throw new Error('Huawei History snapshot head bucket count is invalid.');
    }
    return value.map(
      (reference: HuaweiSpaceHistoryBucketReference, index: number): HuaweiSpaceHistoryBucketReference => {
        this.requireInteger(reference.bucketIndex, 0, HUAWEI_SPACE_HISTORY_BUCKET_COUNT - 1, 'bucketIndex');
        this.requireInteger(reference.bucketSlot, 0, HUAWEI_SPACE_HISTORY_SLOT_COUNT - 1, 'bucketSlot');
        this.requireInteger(reference.recordCount, 0, 100000, 'recordCount');
        this.requireHash(reference.hash, 'bucket hash');
        if (reference.bucketIndex !== index) {
          throw new Error('Huawei History snapshot buckets are not canonical.');
        }
        return {
          bucketIndex: reference.bucketIndex,
          bucketSlot: reference.bucketSlot,
          hash: reference.hash,
          recordCount: reference.recordCount
        };
      }
    );
  }

  private parseCounts(value: HuaweiSpaceHistorySnapshotCounts): HuaweiSpaceHistorySnapshotCounts {
    const canonical: HuaweiSpaceHistorySnapshotCounts = {
      visits: this.requireInteger(value.visits, 0, HUAWEI_SPACE_HISTORY_RECOVERY_MAX_VISITS, 'visits'),
      tombstones: this.requireInteger(value.tombstones, 0, 100000, 'tombstones'),
      deleteRanges: this.requireInteger(value.deleteRanges, 0, 100000, 'deleteRanges'),
      clearBefore: this.requireInteger(value.clearBefore, 0, 1, 'clearBefore'),
      retentionFrontier: this.requireInteger(value.retentionFrontier, 0, 1, 'retentionFrontier')
    };
    return canonical;
  }

  private requireRetainedPublication(state: HuaweiSpaceHistorySyncState): void {
    if (state.visits.length > HISTORY_SYNC_MAX_VISITS) {
      // The caller must use the ordinary merge/apply path so the retained state and its
      // deletion frontier are persisted locally too; silently slicing here would lose that.
      throw new Error('Huawei History publication exceeds the retention limit; full merge required.');
    }
  }

  private countState(state: HuaweiSpaceHistorySyncState): HuaweiSpaceHistorySnapshotCounts {
    return {
      visits: state.visits.length,
      tombstones: state.tombstones.length,
      deleteRanges: state.deleteRanges.length,
      clearBefore: state.clearBefore > 0 ? 1 : 0,
      retentionFrontier: state.retentionFrontier.cutoffAt > 0 || state.retentionFrontier.boundaryVisitedAt > 0 ? 1 : 0
    };
  }

  private sameCounts(
    left: HuaweiSpaceHistorySnapshotCounts,
    right: HuaweiSpaceHistorySnapshotCounts
  ): boolean {
    return left.visits === right.visits && left.tombstones === right.tombstones &&
      left.deleteRanges === right.deleteRanges && left.clearBefore === right.clearBefore &&
      left.retentionFrontier === right.retentionFrontier;
  }

  private sameRecords(
    left: HuaweiSpaceHistorySnapshotRecord[],
    right: HuaweiSpaceHistorySnapshotRecord[]
  ): boolean {
    if (left.length !== right.length) {
      return false;
    }
    for (let index = 0; index < left.length; index += 1) {
      if (!this.sameSnapshotRecord(left[index], right[index])) {
        return false;
      }
    }
    return true;
  }

  private sameSnapshotRecord(
    left: HuaweiSpaceHistorySnapshotRecord,
    right: HuaweiSpaceHistorySnapshotRecord
  ): boolean {
    if (left.kind !== right.kind || left.logicalId !== right.logicalId || left.updatedAt !== right.updatedAt) {
      return false;
    }
    if (left.kind === 'v') {
      const a = left.data as HistorySyncVisit;
      const b = right.data as HistorySyncVisit;
      return a.visitId === b.visitId && a.url === b.url && a.title === b.title &&
        a.visitedAt === b.visitedAt && a.clientId === b.clientId &&
        a.nativeVisitId === b.nativeVisitId && a.deviceName === b.deviceName &&
        a.source === b.source && a.transition === b.transition && a.referrer === b.referrer;
    }
    if (left.kind === 't') {
      const a = left.data as HistorySyncExactTombstone;
      const b = right.data as HistorySyncExactTombstone;
      return a.visitId === b.visitId && a.deletedAt === b.deletedAt;
    }
    return JSON.stringify(left.data) === JSON.stringify(right.data);
  }

  private async sameRecordsCooperatively(
    left: HuaweiSpaceHistorySnapshotRecord[],
    right: HuaweiSpaceHistorySnapshotRecord[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<boolean> {
    if (left.length !== right.length) {
      return false;
    }
    for (let index = 0; index < left.length; index += 1) {
      if (JSON.stringify(left[index]) !== JSON.stringify(right[index])) {
        return false;
      }
      await throttle.afterBatchItem(index + 1);
    }
    return true;
  }

  private isCanonicalBucket(
    bucketIndex: number,
    records: HuaweiSpaceHistorySnapshotRecord[],
    bucketIndexes: Map<string, number>
  ): boolean {
    let previous = '';
    for (let index = 0; index < records.length; index += 1) {
      const key = this.buildSnapshotRecordKey(records[index]);
      if (this.resolveBucketIndex(key, bucketIndexes) !== bucketIndex || (index > 0 && key.localeCompare(previous) <= 0)) {
        return false;
      }
      previous = key;
    }
    return true;
  }

  private async isCanonicalBucketCooperatively(
    bucketIndex: number,
    records: HuaweiSpaceHistorySnapshotRecord[],
    bucketIndexes: Map<string, number>,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<boolean> {
    let previous = '';
    for (let index = 0; index < records.length; index += 1) {
      const key = this.buildSnapshotRecordKey(records[index]);
      if (this.resolveBucketIndex(key, bucketIndexes) !== bucketIndex || (index > 0 && key.localeCompare(previous) <= 0)) {
        return false;
      }
      previous = key;
      await throttle.afterBatchItem(index + 1);
    }
    return true;
  }

  private resolveMaxKnownGeneration(rows: HuaweiSpaceHistoryRow[]): number {
    let maxGeneration = 0;
    rows.forEach((row: HuaweiSpaceHistoryRow): void => {
      if (row.recordKind !== 'snapshot_head') {
        return;
      }
      const value = this.parseHead(row);
      if (value.deviceId === this.deviceId) {
        maxGeneration = Math.max(maxGeneration, value.generation);
      }
    });
    return maxGeneration;
  }

  private async resolveMaxKnownGenerationCooperatively(
    rows: HuaweiSpaceHistoryRow[],
    throttle: AiraSyncCooperativeThrottle
  ): Promise<number> {
    let maxGeneration = 0;
    for (let index = 0; index < rows.length; index += 1) {
      const row = rows[index];
      if (row.recordKind === 'snapshot_head') {
        const value = this.parseHead(row);
        if (value.deviceId === this.deviceId) {
          maxGeneration = Math.max(maxGeneration, value.generation);
        }
      }
      await throttle.afterBatchItem(index + 1);
    }
    return maxGeneration;
  }

  private requireCompactHeader(
    formatVersion: number,
    deviceId: string,
    bucketIndex: number,
    bucketSlot: number
  ): void {
    if (formatVersion !== HUAWEI_SPACE_HISTORY_SNAPSHOT_FORMAT_VERSION ||
      typeof deviceId !== 'string' || deviceId.trim().length <= 0) {
      throw new Error('Huawei History compact row identity is invalid.');
    }
    this.requireInteger(bucketIndex, 0, HUAWEI_SPACE_HISTORY_BUCKET_COUNT - 1, 'bucketIndex');
    this.requireInteger(bucketSlot, 0, HUAWEI_SPACE_HISTORY_SLOT_COUNT - 1, 'bucketSlot');
  }

  private buildSnapshotRecordKey(record: HuaweiSpaceHistorySnapshotRecord): string {
    return `${record.kind}:${record.logicalId}`;
  }

  private resolveBucketIndex(key: string, known?: Map<string, number>): number {
    // Only the kind and ID choose a bucket. Payload hashes remain per physical row.
    const previous = known?.get(key);
    if (previous !== undefined) {
      return previous;
    }
    const index = Number.parseInt(this.sha256Hex(key).slice(0, 8), 16) % HUAWEI_SPACE_HISTORY_BUCKET_COUNT;
    // Do not retain pathologically large concatenated wire keys in this per-read map.
    if (known !== undefined && key.length <= 512 && known.size < HISTORY_SYNC_MAX_VISITS) {
      known.set(key, index);
    }
    return index;
  }

  private buildChunkRowIdsByPrefix(rows: HuaweiSpaceHistoryRow[]): Map<string, string[]> {
    const byPrefix = new Map<string, string[]>();
    for (let index = 0; index < rows.length; index += 1) {
      const row = rows[index];
      if (row.recordKind !== 'snapshot_chunk') {
        continue;
      }
      const prefix = this.chunkLogicalPrefixOf(row.logicalId);
      if (prefix.length <= 0) {
        continue;
      }
      const bucket = byPrefix.get(prefix) ?? [];
      bucket.push(row.rowId);
      byPrefix.set(prefix, bucket);
    }
    return byPrefix;
  }

  private chunkLogicalPrefixOf(logicalId: string): string {
    const lastSeparator = logicalId.lastIndexOf(':');
    if (lastSeparator <= 0) {
      return '';
    }
    return logicalId.slice(0, lastSeparator + 1);
  }

  private buildHeadLogicalId(deviceId: string, headSlot: number): string {
    return `${deviceId}:head:${headSlot}`;
  }

  private buildBucketLogicalId(deviceId: string, bucketIndex: number, bucketSlot: number): string {
    return `${deviceId}:bucket:${bucketIndex}:${bucketSlot}`;
  }

  private buildChunkLogicalPrefix(deviceId: string, bucketIndex: number, bucketSlot: number): string {
    return `${deviceId}:chunk:${bucketIndex}:${bucketSlot}:`;
  }

  private buildChunkLogicalId(
    deviceId: string,
    bucketIndex: number,
    bucketSlot: number,
    segmentIndex: number
  ): string {
    return `${this.buildChunkLogicalPrefix(deviceId, bucketIndex, bucketSlot)}${segmentIndex}`;
  }

  private buildRetentionFrontierLogicalId(value: HistorySyncRetentionFrontier): string {
    return `${value.cutoffAt}:${value.boundaryVisitedAt}:${value.boundaryVisitId}`;
  }

  private buildLegacyRowId(
    recordKind: HuaweiSpaceHistoryRecordKind,
    logicalId: string,
    data: string
  ): string {
    return `h1:${this.sha256Hex(`${this.uid}\n${recordKind}\n${logicalId}\n${data}`)}`;
  }

  private buildCompactRowId(recordKind: HuaweiSpaceHistoryRecordKind, logicalId: string): string {
    return `h2:${this.sha256Hex(`${this.uid}\n${recordKind}\n${logicalId}`)}`;
  }

  private isLegacyRecordKind(value: HuaweiSpaceHistoryRecordKind): boolean {
    return value === 'visit' || value === 'tombstone' || value === 'delete_range' ||
      value === 'clear_before' || value === 'retention_frontier';
  }

  private isHistoryTransition(value: string): boolean {
    return value === 'link' || value === 'typed' || value === 'auto_bookmark' || value === 'auto_subframe' ||
      value === 'manual_subframe' || value === 'generated' || value === 'auto_toplevel' ||
      value === 'form_submit' || value === 'reload' || value === 'keyword' || value === 'keyword_generated' ||
      value === 'unknown';
  }

  private requireHash(value: string, field: string): string {
    const normalized = typeof value === 'string' ? value.trim().toLowerCase() : '';
    if (!/^[0-9a-f]{64}$/.test(normalized)) {
      throw new Error(`Huawei History ${field} is invalid.`);
    }
    return normalized;
  }

  private requireInteger(value: number, min: number, max: number, field: string): number {
    if (!Number.isSafeInteger(value) || value < min || value > max) {
      throw new Error(`Huawei History ${field} is invalid.`);
    }
    return value;
  }

  private requireTimestamp(value: number, field: string, allowZero: boolean = false): number {
    const normalized = Number(value);
    if (!Number.isSafeInteger(normalized) || normalized < 0 || (!allowZero && normalized <= 0)) {
      throw new Error(`Huawei History ${field} is invalid.`);
    }
    return normalized;
  }

  private assertRowSize(value: string): void {
    if (this.byteLength(value) > HUAWEI_SPACE_HISTORY_ROW_MAX_BYTES) {
      throw new Error('Huawei History row exceeds the 12 KiB safety limit.');
    }
  }

  private byteLength(value: string): number {
    return this.encoder.encodeInto(value).byteLength;
  }

  private async sha256HistoryStateCooperatively(
    state: HuaweiSpaceHistorySyncState,
    throttle: AiraSyncCooperativeThrottle
  ): Promise<string> {
    const digest = cryptoFramework.createMd('SHA256');
    digest.updateSync({ data: this.encoder.encodeInto('{"visits":[') });
    for (let index = 0; index < state.visits.length; index += 1) {
      const prefix = index > 0 ? ',' : '';
      digest.updateSync({ data: this.encoder.encodeInto(`${prefix}${JSON.stringify(state.visits[index])}`) });
      await throttle.afterBatchItem(index + 1);
    }
    digest.updateSync({ data: this.encoder.encodeInto('],"tombstones":[') });
    for (let index = 0; index < state.tombstones.length; index += 1) {
      const prefix = index > 0 ? ',' : '';
      digest.updateSync({ data: this.encoder.encodeInto(`${prefix}${JSON.stringify(state.tombstones[index])}`) });
      await throttle.afterBatchItem(index + 1);
    }
    digest.updateSync({ data: this.encoder.encodeInto('],"deleteRanges":[') });
    for (let index = 0; index < state.deleteRanges.length; index += 1) {
      const prefix = index > 0 ? ',' : '';
      digest.updateSync({ data: this.encoder.encodeInto(`${prefix}${JSON.stringify(state.deleteRanges[index])}`) });
      await throttle.afterBatchItem(index + 1);
    }
    digest.updateSync({
      data: this.encoder.encodeInto(
        `],"clearBefore":${JSON.stringify(state.clearBefore)},` +
        `"retentionFrontier":${JSON.stringify(state.retentionFrontier)}}`
      )
    });
    const result = digest.digestSync().data;
    let output = '';
    for (let index = 0; index < result.length; index += 1) {
      output += result[index].toString(16).padStart(2, '0');
    }
    return output;
  }

  private sha256Hex(value: string): string {
    const digest = cryptoFramework.createMd('SHA256');
    digest.updateSync({ data: this.encoder.encodeInto(value) });
    const result = digest.digestSync().data;
    let output = '';
    for (let index = 0; index < result.length; index += 1) {
      output += result[index].toString(16).padStart(2, '0');
    }
    return output;
  }
}
