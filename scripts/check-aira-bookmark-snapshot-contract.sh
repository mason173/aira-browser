#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PERL_BIN="${PERL_BIN:-/usr/bin/perl}"
failures=0

fail() {
  printf 'Bookmark snapshot contract violation: %s\n' "$1" >&2
  failures=$((failures + 1))
}

matches_file_pattern() {
  local file_path="$1"
  local pattern="$2"
  "${PERL_BIN}" -e '
    use strict;
    use warnings;
    my ($pattern, $path) = @ARGV;
    open my $file, "<", $path or exit 2;
    local $/;
    my $content = <$file>;
    close $file;
    exit($content =~ /$pattern/ ? 0 : 1);
  ' "${pattern}" "${file_path}"
}

matches_pattern() {
  local rel_path="$1"
  local pattern="$2"
  matches_file_pattern "${REPO_ROOT}/${rel_path}" "${pattern}"
}

require_pattern() {
  local rel_path="$1"
  local pattern="$2"
  local message="$3"
  if ! matches_pattern "${rel_path}" "${pattern}"; then
    fail "${message}"
  fi
}

forbid_pattern() {
  local rel_path="$1"
  local pattern="$2"
  local message="$3"
  if matches_pattern "${rel_path}" "${pattern}"; then
    fail "${message}"
  fi
}

require_file_pattern() {
  local file_path="$1"
  local pattern="$2"
  local message="$3"
  if ! matches_file_pattern "${file_path}" "${pattern}"; then
    fail "${message}"
  fi
}

forbid_file_pattern() {
  local file_path="$1"
  local pattern="$2"
  local message="$3"
  if matches_file_pattern "${file_path}" "${pattern}"; then
    fail "${message}"
  fi
}

MODELS_REL="AiraBrowser/entry/src/main/ets/common/models/AiraSyncModels.ets"
SNAPSHOT_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkSnapshotService.ets"
SNAPSHOT_COMPUTE_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkSnapshotCompute.ets"
COMPUTE_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkComputeExecutor.ets"
TRANSFER_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkTaskpoolTransferCodec.ets"
DECISION_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkSyncDecisionService.ets"
VALIDATION_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkSnapshotValidationService.ets"
MERGE_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkMergeService.ets"
LIFECYCLE_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkTombstoneLifecycleService.ets"
SYNC_REL="AiraBrowser/entry/src/main/ets/services/sync/SyncService.ets"
NOOP_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkIdentityNoOpService.ets"
BASELINE_REL="AiraBrowser/entry/src/main/ets/data/preferences/ArkAiraSyncConfigStorageAdapter.ets"
DATABASE_REL="AiraBrowser/entry/src/main/ets/data/database/BrowserDatabase.ets"
AIRA_STORE_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraCloudBookmarkRemoteStore.ets"
WEBDAV_STORE_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraWebdavRemoteStore.ets"
REMOTE_CODEC_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkRemoteSnapshotCodec.ets"
REMOTE_EXECUTOR_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraBookmarkRemoteSnapshotExecutor.ets"
HUAWEI_STORE_REL="AiraBrowser/entry/src/main/ets/data/sync/AiraHuaweiSpaceRemoteStore.ets"
HUAWEI_REPOSITORY_REL="AiraBrowser/entry/src/main/ets/data/sync/HuaweiSpaceBookmarkChunkRepository.ets"
HUAWEI_BLOCK_CODEC_REL="AiraBrowser/entry/src/main/ets/data/sync/HuaweiSpaceBookmarkBlockCodec.ets"
HUAWEI_BLOCK_COMPUTE_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraHuaweiSpaceBookmarkComputeExecutor.ets"
HUAWEI_BLOCK_TRANSFER_REL="AiraBrowser/entry/src/main/ets/services/sync/AiraHuaweiSpaceBookmarkTaskpoolTransferCodec.ets"
HUAWEI_RDB_OWNER_REL="AiraBrowser/entry/src/main/ets/data/sync/HuaweiSpaceRdbStoreOwner.ets"
RETIRED_HUAWEI_EPOCH_REL="AiraBrowser/entry/src/main/ets/data/sync/HuaweiSpaceBookmarkEpochStore.ets"
ADR_REL="docs/adr/0049-bookmark-sync-uses-one-snapshot-commit-path.md"
RETENTION_ADR_REL="docs/adr/0010-huawei-space-does-not-time-expire-sync-history.md"
PRIVATE_BACKEND_ROOT="${AIRA_PRIVATE_BACKEND_ROOT:-}"

for rel_path in "${MODELS_REL}" "${SNAPSHOT_REL}" "${SNAPSHOT_COMPUTE_REL}" \
  "${COMPUTE_REL}" "${TRANSFER_REL}" "${DECISION_REL}" "${VALIDATION_REL}" "${MERGE_REL}" \
  "${LIFECYCLE_REL}" "${SYNC_REL}" "${BASELINE_REL}" "${DATABASE_REL}" \
  "${AIRA_STORE_REL}" "${WEBDAV_STORE_REL}" "${HUAWEI_STORE_REL}" "${HUAWEI_REPOSITORY_REL}" \
  "${REMOTE_CODEC_REL}" "${REMOTE_EXECUTOR_REL}" \
  "${HUAWEI_BLOCK_CODEC_REL}" "${HUAWEI_BLOCK_COMPUTE_REL}" "${HUAWEI_BLOCK_TRANSFER_REL}" \
  "${HUAWEI_RDB_OWNER_REL}" "${ADR_REL}" "${RETENTION_ADR_REL}"; do
  if [ ! -f "${REPO_ROOT}/${rel_path}" ]; then
    fail "missing ${rel_path}"
  fi
done

if [ ! -x "${PERL_BIN}" ]; then
  fail "Perl is required at ${PERL_BIN}"
fi

if [ "${failures}" -eq 0 ]; then
  require_pattern "${SNAPSHOT_REL}" \
    'resolveBookmarkEntityIdCollisionsAsync[\s\S]*suppressedTombstoneNodeIds[\s\S]*createBookmarkEntityCollisionId' \
    "local snapshot capture must resolve live identity collisions and suppress opposing local tombstones"
  require_pattern "${SNAPSHOT_REL}" \
    '!result\.has\(originId\.trim\(\)\)[\s\S]*isBookmarkRootNodeId\(left\.id\)[\s\S]*isCanonicalBookmarkRootEntityId\(existingOriginId\.trim\(\)\)' \
    "canonical roots and the selected local collision owner must keep one-to-one identity ownership"
  require_pattern "${SNAPSHOT_REL}" \
    'buildFreshBookmarkSnapshot[\s\S]*snapshotValidationService\.validate\(snapshot, '\''本机'\''\)' \
    "fresh local Bookmark snapshots must pass canonical validation"
  require_pattern "${SNAPSHOT_REL}" \
    'buildBookmarkSnapshotWithTaskpool[\s\S]*computeExecutor\.buildFreshSnapshot[\s\S]*upsertSyncNodesWithCooperativeBatches\(packed\.originRepairs\)[\s\S]*buildBookmarkSnapshotProgressively' \
    "fresh local Bookmark snapshots must pack compute onto TaskPool and keep origin repairs plus oversized fallback on the existing owners"
  require_pattern "${DECISION_REL}" \
    'computeExecutor\.mergeCooperatively\([\s\S]*input\.baseline[\s\S]*input\.local[\s\S]*input\.remote' \
    "ordinary Bookmark merge decisions must execute packed merge compute on TaskPool"
  require_pattern "${SYNC_REL}" \
    'bookmarkComputeExecutor\.mergeCooperatively\([\s\S]*null[\s\S]*local[\s\S]*incoming' \
    "local backup Bookmark imports must reuse the same packed merge compute path"
  require_pattern "${COMPUTE_REL}" \
    '@Concurrent[\s\S]*function mergeBookmarksPacked\([\s\S]*new AiraBookmarkMergeService\(\)[\s\S]*mergeService\.merge\(' \
    "Bookmark merge TaskPool work must reuse the synchronous merge algorithm"
  require_pattern "${COMPUTE_REL}" \
    '@Concurrent[\s\S]*function buildBookmarkSnapshotPacked\([\s\S]*AiraBookmarkSnapshotCompute\(\)\.buildFreshSnapshot\(' \
    "Bookmark snapshot TaskPool work must reuse the extracted pure snapshot compute"
  require_pattern "${COMPUTE_REL}" \
    'taskpool\.execute\(task, taskpool\.Priority\.LOW\)' \
    "Bookmark TaskPool work must remain low priority"
  require_pattern "${COMPUTE_REL}" \
    'AIRA_BOOKMARK_TASKPOOL_TRANSFER_BUDGET_BYTES: number = 16 \* 1024 \* 1024' \
    "Bookmark TaskPool work must preflight the bounded structured-clone payload"
  require_pattern "${COMPUTE_REL}" \
    'task\.setTransferList\(\[baselineBuffer, localBuffer, remoteBuffer\]\)' \
    "Bookmark merge must transfer packed snapshots without cloning the live objects"
  require_pattern "${COMPUTE_REL}" \
    'task\.setTransferList\(\[regularBuffer, privateBuffer, previousBuffer\]\)' \
    "Bookmark snapshot capture must transfer packed nodes without cloning the live objects"
  require_pattern "${COMPUTE_REL}" \
    'fitsTaskpoolTransferBudget\(transferBytes\)[\s\S]*mergeService\.mergeCooperatively' \
    "oversized Bookmark merges must keep the cooperative correctness path"
  require_pattern "${TRANSFER_REL}" \
    'static encodeSnapshot\(snapshot: AiraSyncSnapshot\): ArrayBuffer[\s\S]*static decodeSnapshot\(snapshotBuffer: ArrayBuffer\): AiraSyncSnapshot' \
    "Bookmark TaskPool snapshots must round-trip through one imported codec"
  require_pattern "${SNAPSHOT_REL}" \
    'applyBookmarkSnapshotToLocalDb[\s\S]*snapshotValidationService\.validate\(snapshot, '\''合并结果'\''\)' \
    "local apply must fail closed on a non-canonical merged snapshot"
  require_pattern "${VALIDATION_REL}" \
    'hasPartitionIdentityOverlap[\s\S]*tombstones\.some[\s\S]*folderIds\.has\(value\.id\) \|\| itemIds\.has\(value\.id\)' \
    "canonical validation must reject partition and live/tombstone identity overlap"
  require_pattern "${VALIDATION_REL}" \
    'hasValidBookmarkTree[\s\S]*parentIdByEntityId[\s\S]*orderedEntityIds[\s\S]*reachableEntityIds' \
    "canonical validation must reject invalid parents, order membership, and unreachable live entities"
  require_pattern "${SNAPSHOT_REL}" \
    'buildSyncNodesFromDataSetAsync[\s\S]*assertCompleteDataSetProjection[\s\S]*expectedLiveNodeCount' \
    "local apply must reject a projection that drops validated live entities"
  require_pattern "${SNAPSHOT_REL}" \
    'excludeProjectedLiveNodeIdsFromDeletion[\s\S]*liveNodeIds\.add\(node\.id\)[\s\S]*!liveNodeIds\.has\(localId\)' \
    "local apply must never delete a physical node occupied by the canonical live projection"
  require_pattern "${SNAPSHOT_REL}" \
    'const effectiveDeletedLocalIds = this\.excludeProjectedLiveNodeIdsFromDeletion\(deletedLocalIds, nodes\)[\s\S]*deleteNodes\(effectiveDeletedLocalIds\)' \
    "local apply must execute only the live-safe physical deletion set"
  require_pattern "${MERGE_REL}" \
    'ignoreTombstonesForLiveEntityId[\s\S]*bookmarkTombstoneKey[\s\S]*return `\$\{value\.type\}\|\$\{value\.id\}`[\s\S]*selectFreshestTombstone' \
    "provider-switch preservation must suppress any opposing tombstone while tombstone merge stays deterministic"
  require_pattern "${MERGE_REL}" \
    'sameMaterializedBookmarkOrders[\s\S]*order\.ids\.length > 0[\s\S]*sameBookmarkOrders\(leftNonEmpty, rightNonEmpty, false\)' \
    "local materialization must treat only explicit and implicit empty orders as equivalent"
  require_pattern "${AIRA_STORE_REL}" \
    'writeState[\s\S]*snapshots\.prepareWrite\(params, '\''Aira 云'\''\)[\s\S]*withSnapshot\(body, prepared\)' \
    "Aira Cloud writes must validate the outgoing canonical snapshot"
  require_pattern "${WEBDAV_STORE_REL}" \
    'writeState[\s\S]*snapshots\.prepareWrite\(params, '\''WebDAV '\''\)[\s\S]*ensureRemoteLayout\(\)[\s\S]*withSnapshot\(nextFile, prepared\)' \
    "WebDAV writes must validate the outgoing canonical snapshot"
  require_pattern "${REMOTE_CODEC_REL}" \
    'validation\.validate\(snapshot, source\)[\s\S]*validateHistory\(history,[\s\S]*assertSnapshotWithinHistory\(snapshot, normalized, source\)[\s\S]*prepareWrite[\s\S]*this\.validate\(snapshot, history, source\)[\s\S]*JSON\.stringify\(snapshot\)' \
    "remote snapshot encoding must fully validate the tree and history before serialization"
  require_pattern "${REMOTE_EXECUTOR_REL}" \
    '@Concurrent[\s\S]*function prepareBookmarkFile[\s\S]*AiraBookmarkRemoteSnapshotCodec\(\)\.prepareWrite[\s\S]*validateStructure\(params\.snapshot, source\)[\s\S]*this\.codec\.prepareWrite\(params\.snapshot, params\.history, source\)' \
    "the worker and fallback must share canonical remote snapshot validation"
  require_pattern "${HUAWEI_STORE_REL}" \
    'writeState[\s\S]*snapshotValidationService\.validateStructure\(params\.snapshot, '\''华为云空间'\''\)[\s\S]*assertSnapshotWithinHistory[\s\S]*writeSnapshotBlocks' \
    "Huawei Space must check the envelope and history before projecting a write"
  require_pattern "${HUAWEI_BLOCK_COMPUTE_REL}" \
    'function buildHuaweiBookmarkProjectionPacked[\s\S]*decodeProjectionRequest[\s\S]*\.validate\(request\.snapshot, '\''华为云空间'\''\)[\s\S]*\.buildWriteProjection\(request\)' \
    "Huawei Space must validate the whole outgoing tree in the worker before projection"
  require_pattern "${HUAWEI_REPOSITORY_REL}" \
    'if \(this\.projectionOffload === undefined\)[\s\S]*\.validate\(request\.snapshot,[\s\S]*this\.blockCodec\.buildWriteProjection\(request\)[\s\S]*catch \(error\)[\s\S]*\.validate\(request\.snapshot,[\s\S]*this\.blockCodec\.buildWriteProjection\(request\)' \
    "Huawei Space inline and fallback paths must both validate the entire outgoing tree"
  if [ -n "${PRIVATE_BACKEND_ROOT}" ]; then
    server_route_path="${PRIVATE_BACKEND_ROOT%/}/src/routes/bookmark-sync-routes.js"
    server_app_path="${PRIVATE_BACKEND_ROOT%/}/src/app.js"
    server_rate_limit_path="${PRIVATE_BACKEND_ROOT%/}/src/security/rate-limit.js"
    for file_path in "${server_route_path}" "${server_app_path}" "${server_rate_limit_path}"; do
      if [ ! -f "${file_path}" ]; then
        fail "missing private backend file ${file_path}"
      fi
    done
    if [ -f "${server_route_path}" ]; then
      require_file_pattern "${server_route_path}" \
        'sharedIds[\s\S]*privateIds[\s\S]*tombstoneKeys[\s\S]*tombstoneIds[\s\S]*同时包含存活书签和对应删除记录' \
        "the Aira server must enforce partition and live/tombstone disjointness"
      require_file_pattern "${server_route_path}" \
        'assertBookmarkHistoryDoesNotRegress[\s\S]*history_regression[\s\S]*assertBookmarkSnapshotWithinHistory' \
        "the Aira server must reject frontier regression and expired tombstones"
    fi
    if [ -f "${server_app_path}" ]; then
      require_file_pattern "${server_app_path}" \
        '/sync/v4/bookmarks/read[\s\S]*/sync/v4/bookmarks/head[\s\S]*/sync/v4/bookmarks/write' \
        "the server must expose the isolated Bookmark v4 protocol"
    fi
    if [ -f "${server_rate_limit_path}" ]; then
      require_file_pattern "${server_rate_limit_path}" \
        '/sync/v4/bookmarks/write' \
        "the v4 Bookmark write endpoint must retain the explicit sync write rate limit"
    fi
  fi
  require_pattern "${ADR_REL}" \
    'canonical identity resolution[\s\S]*live/tombstone disjointness' \
    "ADR-0049 must record the canonical Bookmark identity invariant"
  require_pattern "${ADR_REL}" \
    'canonical Bookmark[[:space:]]+data set is valid only when[\s\S]*reachable from the root order[\s\S]*fresh canonical snapshot from the local database[\s\S]*before recording the Provider baseline' \
    "ADR-0049 must record reachability validation and the local materialization postcondition"
  require_pattern "${ADR_REL}" \
    'physical local node ID[\s\S]*canonical live projection[\s\S]*ordinary same-Provider tombstone' \
    "ADR-0049 must record physical live/delete apply disjointness"
  require_pattern "${ADR_REL}" \
    'Superseding amendment 2026-08-25[\s\S]*AiraG8BookmarkHeads[\s\S]*AiraG8BookmarkBlocks[\s\S]*Blocks `TIME_FIRST`[\s\S]*Heads `TIME_FIRST`[\s\S]*seven-day `storageEpoch`[\s\S]*seven-day quarantine' \
    "ADR-0049 must record the G8 Head/Blocks publication and physical-GC contract"
  require_pattern "${ADR_REL}" \
    'explicit parent order with[[:space:]]+an empty `ids` array[\s\S]*absent parent order[\s\S]*Every non-empty order' \
    "ADR-0049 must record empty-order local materialization equivalence"
  require_pattern "${MODELS_REL}" \
    'AIRA_SYNC_DEFAULT_ROOT: string = '\''aira/g3/bookmarks'\''[\s\S]*AIRA_BOOKMARK_SYNC_PROTOCOL_ID: string = '\''bookmark-snapshot-v3'\''[\s\S]*AIRA_BOOKMARK_TOMBSTONE_RETENTION_MS: number = 7 \* 24 \* 60 \* 60 \* 1000' \
    "Bookmark generation identity and the seven-day retention window must stay isolated and explicit"
  require_pattern "${LIFECYCLE_REL}" \
    'automaticRetainedFromMs[\s\S]*hasTombstoneBefore\([\s\S]*createAdvancedHistory' \
    "the frontier may advance automatically only when an older tombstone actually exists"
  require_pattern "${LIFECYCLE_REL}" \
    'baselineMatches = baseline !== undefined &&[\s\S]*sameHistory\(baseline\.history, targetHistory\)[\s\S]*sameHistory\(remoteState\.history, targetHistory\)[\s\S]*sameHistory\(confirmedHistory, targetHistory\)[\s\S]*baselineSnapshot: baselineMatches' \
    "three-way merge must exclude a baseline unless baseline, remote, and confirmed history agree"
  require_pattern "${SYNC_REL}" \
    'remoteWriteRequired = mergeResult\.remoteWriteRequired \|\| historyPlan\.requiresRemoteHistoryWrite[\s\S]*store\.writeState\([\s\S]*history: historyPlan\.history[\s\S]*confirmRemoteBookmarkCommit\([\s\S]*applyBookmarkSnapshotToLocalDb[\s\S]*recordSuccessfulSync' \
    "every Bookmark write must receive a complete read-back before local apply and success recording"
  require_pattern "${SYNC_REL}" \
    'applyBookmarkSnapshotToLocalDb[\s\S]*assertBookmarkSnapshotMaterializedLocally[\s\S]*recordSuccessfulSync' \
    "baseline success must follow a fresh local materialization postcondition"
  require_pattern "${SYNC_REL}" \
    '!historyPlan\.requiresRemoteHistoryWrite &&[\s\S]*canRecoverMissingBaselineFromMatchingRemote' \
    "matching-content conflict recovery must never confirm an uncommitted history change"
  require_pattern "${SYNC_REL}" \
    'writeBaseline\([\s\S]*bookmarkHistoryService\.confirm\(history\)[\s\S]*purgeBookmarkTombstonesBefore\(history\.retainedFrom\)' \
    "success must persist the provider baseline before frontier confirmation and cutoff purge"
  require_pattern "${DATABASE_REL}" \
    'purgeDeletedBookmarkNodes[\s\S]*isNotNull\('\''deleted_at'\''\)[\s\S]*lessThan\('\''deleted_at'\'', deletedBefore\)' \
    "physical local cleanup must use a strict retainedFrom cutoff"
  forbid_pattern "${SNAPSHOT_REL}" \
    'generationSeed|buildFreshBookmarkSnapshot[\s\S]{0,500}purgeDeletedSyncNodes' \
    "fresh snapshot capture must not own an unconditional generation-seed tombstone purge"
  forbid_pattern "${MODELS_REL}" \
    'projectLocalSnapshotForProvider' \
    "Provider adapters must not expose a second local tombstone projection seam"
  forbid_pattern "${HUAWEI_STORE_REL}" \
    'HuaweiSpaceBookmarkEpochStore|projectLocalSnapshotForProvider' \
    "Huawei Space must not restore its retired Provider-specific tombstone filter"
  forbid_pattern "${HUAWEI_RDB_OWNER_REL}" \
    'AiraHuaweiSpaceBookmarkEpochState|HUAWEI_SPACE_BOOKMARK_EPOCH' \
    "the shared Huawei RDB owner must not recreate the retired epoch table"
  if [ -e "${REPO_ROOT}/${RETIRED_HUAWEI_EPOCH_REL}" ]; then
    fail "retired Huawei tombstone epoch store must remain deleted"
  fi
  require_pattern "${HUAWEI_BLOCK_CODEC_REL}" \
    'HUAWEI_SPACE_BOOKMARK_FORMAT_VERSION: number = 1[\s\S]*HUAWEI_SPACE_BOOKMARK_BUCKET_COUNT: number = 64[\s\S]*HUAWEI_SPACE_BOOKMARK_MAX_PAGE_JSON_BYTES: number = 10 \* 1024[\s\S]*HUAWEI_SPACE_BOOKMARK_LANES' \
    "Huawei G8 must materialize 64-shard lane-separated pages from one pure block codec"
  forbid_pattern "${HUAWEI_BLOCK_CODEC_REL}" \
    "import[^;]*relationalStore[^;]*from '@kit.ArkData'|@Concurrent" \
    "the Huawei G8 block codec must stay free of relationalStore and @Concurrent so a worker can load it"
  require_pattern "${HUAWEI_REPOSITORY_REL}" \
    'selectCurrentHistoryManifests[\s\S]*newestRetainedFrom[\s\S]*Date\.parse\(manifest\.history\.retainedFrom\) === newestRetainedFrom' \
    "Huawei G8 must materialize pages only at the newest frontier"
  require_pattern "${HUAWEI_REPOSITORY_REL}" \
    'writeSnapshotBlocks[\s\S]*resolveWriteStorageEpoch[\s\S]*buildWriteProjection[\s\S]*readStoredDataByLogicalIds' \
    "Huawei G8 writes must keep epoch resolution, projection and the existence probe in that order"
  require_pattern "${HUAWEI_REPOSITORY_REL}" \
    'this\.projectionOffload === undefined[\s\S]*this\.blockCodec\.buildWriteProjection\(request\)[\s\S]*await this\.projectionOffload\.buildWriteProjection\(request\)[\s\S]*catch \(error\)[\s\S]*this\.blockCodec\.buildWriteProjection\(request\)' \
    "Huawei G8 writes must fall back to the on-thread block codec when the TaskPool executor is absent or fails"
  require_pattern "${HUAWEI_BLOCK_COMPUTE_REL}" \
    '@Concurrent[\s\S]*function buildHuaweiBookmarkProjectionPacked\([\s\S]*new HuaweiSpaceBookmarkBlockCodec\(\)\.buildWriteProjection\(request\)' \
    "Huawei G8 TaskPool work must reuse the pure block codec"
  require_pattern "${HUAWEI_BLOCK_COMPUTE_REL}" \
    'taskpool\.execute\(task, taskpool\.Priority\.LOW\)' \
    "Huawei G8 TaskPool work must remain low priority"
  require_pattern "${HUAWEI_BLOCK_COMPUTE_REL}" \
    'AIRA_HUAWEI_BOOKMARK_TASKPOOL_BUDGET_BYTES: number = 16 \* 1024 \* 1024[\s\S]*task\.setTransferList\(\[requestBuffer\]\)' \
    "Huawei G8 TaskPool work must preflight and transfer the bounded request payload"
  # setTransferList moves the buffer's ownership to the worker and detaches the caller's copy, so any
  # later read (even .byteLength) throws IsDetachedBuffer. That surfaced as an offload "failure" that
  # silently rebuilt the projection on the caller's thread, so the size must be captured beforehand.
  forbid_pattern "${HUAWEI_BLOCK_COMPUTE_REL}" \
    "setTransferList\\(\\[requestBuffer\\]\\)[\\s\\S]*requestBuffer\\.byteLength" \
    "Huawei G8 must capture the request size before transferring the buffer, never read it after"
  forbid_pattern "${HUAWEI_BLOCK_COMPUTE_REL}" \
    "HuaweiSpaceBookmarkChunkRepository" \
    "the Huawei G8 block worker must not import the RDB repository"
  require_pattern "${HUAWEI_STORE_REL}" \
    'new HuaweiSpaceBookmarkChunkRepository\([\s\S]*setProjectionOffload\(new AiraHuaweiSpaceBookmarkComputeExecutor\(\)\)' \
    "Huawei Space must wire the G8 write projection onto TaskPool"
  require_pattern "${HUAWEI_BLOCK_TRANSFER_REL}" \
    'buildWriteProjection\(request: HuaweiBookmarkProjectionRequest\): Promise<HuaweiBookmarkProjectionWire>' \
    "Huawei G8 projection transfers must round-trip through one narrow wire codec"
  require_pattern "${HUAWEI_REPOSITORY_REL}" \
    'HUAWEI_SPACE_BOOKMARK_STORAGE_EPOCH_MS: number = 7 \* 24 \* 60 \* 60 \* 1000[\s\S]*HUAWEI_SPACE_BOOKMARK_STORAGE_EPOCH_QUARANTINE_MS: number = 7 \* 24 \* 60 \* 60 \* 1000[\s\S]*storageEpoch: manifest\.storageEpoch[\s\S]*rowStorageEpoch !== manifest\.storageEpoch' \
    "Huawei G8 Heads and Blocks must carry a canonical seven-day storage epoch with a seven-day quarantine"
  require_pattern "${HUAWEI_REPOSITORY_REL}" \
    'catch \(error\)[\s\S]*declaresCurrentManifestFormat\(encoded\)[\s\S]*throw error as Error[\s\S]*declaresCurrentManifestFormat' \
    "Huawei G8 must fail closed when a current-format Head is malformed"
  require_pattern "${HUAWEI_RDB_OWNER_REL}" \
    'HUAWEI_SPACE_BOOKMARK_HEAD_TABLE: string = '\''AiraG8BookmarkHeads'\''[\s\S]*HUAWEI_SPACE_BOOKMARK_BLOCK_TABLE: string = '\''AiraG8BookmarkBlocks'\''' \
    "Huawei G8 must keep Heads and Blocks in independently synchronized tables"
  require_pattern "${HUAWEI_RDB_OWNER_REL}" \
    'HUAWEI_SPACE_BOOKMARK_HEAD_SCHEMA[\s\S]*storageEpoch INTEGER[\s\S]*HUAWEI_SPACE_BOOKMARK_BLOCK_SCHEMA[\s\S]*storageEpoch INTEGER[\s\S]*setDistributedTables\([\s\S]*HUAWEI_SPACE_BOOKMARK_HEAD_TABLE[\s\S]*HUAWEI_SPACE_BOOKMARK_BLOCK_TABLE' \
    "Huawei G8 cloud tables must both register the explicit storageEpoch field"
  forbid_pattern "${HUAWEI_RDB_OWNER_REL}" \
    'AiraG7BookmarkRecords' \
    "the active G8 RDB owner must not recreate or re-register the retired G7 table"
  require_pattern "${HUAWEI_STORE_REL}" \
    'writeSnapshotBlocks[\s\S]*SYNC_MODE_TIME_FIRST[\s\S]*getBlockCloudTableNames\(\)[\s\S]*confirmPublicationBlocks[\s\S]*publishHead[\s\S]*SYNC_MODE_TIME_FIRST[\s\S]*getHeadCloudTableNames\(\)[\s\S]*hasPublishedHead' \
    "Huawei G8 must upload Blocks then Head with TIME_FIRST after local confirmation, without a full CLOUD_FIRST reread"
  # A platform UNKNOWN_ERROR (progress code 1) was observed on a Block push whose records all
  # transferred and which then succeeded on the next run with a byte-identical payload, so the G8
  # pushes must absorb it with a bounded retry instead of surfacing a user-facing failure.
  require_pattern "${HUAWEI_STORE_REL}" \
    'HUAWEI_SPACE_TRANSIENT_SYNC_ATTEMPTS: number = 2[\s\S]*runManualCloudSyncWithTransientRetry[\s\S]*isTransientCloudSyncError' \
    "Huawei G8 pushes must retry the platform's transient UNKNOWN_ERROR before failing the domain"
  require_pattern "${HUAWEI_STORE_REL}" \
    'readHead\(\)[\s\S]*getHeadCloudTableNames\(\)[\s\S]*readHeadSummaries[\s\S]*readAggregateAfterCloudFirst[\s\S]*getHeadCloudTableNames\(\)[\s\S]*if \(readResult\.needsBlockSync\)[\s\S]*getBlockCloudTableNames\(\)' \
    "Huawei G8 no-op discovery must synchronize Heads first and fetch Blocks only when materialization needs them"
  require_pattern "${HUAWEI_STORE_REL}" \
    'async writeState\([\s\S]*readWriteParentsAfterHeadsCloudFirst[\s\S]*heads-only=1' \
    "Huawei G8 writes must take parent commits from Heads only and must not CLOUD_FIRST Blocks"
  require_pattern "${SYNC_REL}" \
    'resolveBookmarkRemoteStateForMerge[\s\S]*bookmark_baseline_remote[\s\S]*hit=1[\s\S]*baseline.snapshot' \
    "pending Huawei Bookmark local work must reuse the confirmed baseline when Head matches"
  require_pattern "${SYNC_REL}" \
    'isEligible\(identityProbe\)[\s\S]*tryBookmarkIdentityNoOp[\s\S]*readState' \
    "ordinary no-op must probe confirmed Head identity before reconstructing a complete snapshot"
  require_pattern "${SYNC_REL}" \
    'matchesConfirmedHead\(probe, head\)[\s\S]*recordSuccessfulSync[\s\S]*本机和云端已经一致' \
    "ordinary no-op must accept a matching Head commit without reconstructing snapshots"
  require_pattern "${NOOP_REL}" \
    'probe.remoteKind === .huawei_space. \|\| probe.remoteKind === .aira_cloud.' \
    "the confirmed-Head no-op must cover Aira Cloud as well as Huawei Space"
  require_pattern "${NOOP_REL}" \
    '!probe.baselineHasExpiredTombstone' \
    "the confirmed-Head no-op must yield when the baseline still carries an expired tombstone to retire"
  require_pattern "${SYNC_REL}" \
    'snapshotHasExpiredTombstone[\s\S]*AIRA_BOOKMARK_TOMBSTONE_RETENTION_MS' \
    "the no-op probe must detect an expired baseline tombstone against the shared retention window"
  require_pattern "${SYNC_REL}" \
    'remoteKind === .huawei_space.[\s\S]*write-already-confirmed' \
    "Huawei G8 write confirmation must not CLOUD_FIRST the whole snapshot after writeState already confirmed"
  require_pattern "${ADR_REL}" \
    'ordinary same-Provider[\s\S]*confirmed Head identity[\s\S]*pendingBookmarkSyncAt[\s\S]*not a second merge algorithm' \
    "ADR-0049 must record the confirmed-identity no-op gate"
  require_pattern "${HUAWEI_REPOSITORY_REL}" \
    'buildPhysicalGcPlan[\s\S]*hasStorageEpochClearedQuarantine\(storageEpoch\)[\s\S]*findHeadManifestIds[\s\S]*storageEpoch !== storageEpoch[\s\S]*supersededHeadRowIds' \
    "Huawei G8 physical GC must wait for quarantine and complete current-epoch Head coverage"
  require_pattern "${HUAWEI_STORE_REL}" \
    'runPhysicalGcSafely[\s\S]*deleteSupersededHeads[\s\S]*getHeadCloudTableNames\(\)[\s\S]*confirmSupersededHeadsRemoved[\s\S]*buildPhysicalGcPlan[\s\S]*deleteBlocksBeforeStorageEpoch[\s\S]*getBlockCloudTableNames\(\)[\s\S]*confirmNoBlocksBeforeStorageEpoch' \
    "Huawei G8 GC must confirm old Head deletion before deleting and confirming old Blocks"
  require_pattern "${HUAWEI_STORE_REL}" \
    'void this\.runPhysicalGcSafely\(store\);[\s\S]*return \{[\s\S]*commitId,[\s\S]*runPhysicalGcSafely[\s\S]*catch \(error\)[\s\S]*Huawei Space G8 maintenance deferred' \
    "Huawei G8 maintenance must run after commit success and swallow/log cleanup failures"
  require_pattern "${BASELINE_REL}" \
    'history: manifest\.history[\s\S]*manifest\.history\.version !== AIRA_BOOKMARK_HISTORY_VERSION' \
    "provider baselines must persist and validate the history descriptor"
  require_pattern "${AIRA_STORE_REL}" \
    'sync/v4/bookmarks[\s\S]*AIRA_CLOUD_BOOKMARK_SYNC_PROTOCOL_ID[\s\S]*snapshots\.readCloud\(value\)' \
    "Aira Cloud must use the isolated v4 path and validate the history boundary"
  require_pattern "${WEBDAV_STORE_REL}" \
    'version: BOOKMARK_WEBDAV_FILE_VERSION[\s\S]*history: history[\s\S]*snapshots\.readWebdav\(response\.body\)' \
    "WebDAV must commit history in its isolated file-v2 envelope"
  require_pattern "${REMOTE_CODEC_REL}" \
    'BOOKMARK_WEBDAV_FILE_VERSION: number = 2[\s\S]*file\.version !== BOOKMARK_WEBDAV_FILE_VERSION[\s\S]*this\.validate\(file\.snapshot, file\.history, '\''WebDAV '\''\)[\s\S]*this\.validate\(snapshot, history, '\''Aira 云'\''\)' \
    "WebDAV v2 and Cloud v4 reads must validate the canonical tree and tombstone boundary"
  require_pattern "${RETENTION_ADR_REL}" \
    'single[[:space:]]+`AiraBookmarkTombstoneLifecycleService` owner[\s\S]*seven-day candidate cutoff[\s\S]*G8' \
    "ADR-0010 must record the bounded cross-Provider lifecycle"
fi

if [ "${failures}" -gt 0 ]; then
  exit 1
fi

echo "Bookmark snapshot contract passed."
