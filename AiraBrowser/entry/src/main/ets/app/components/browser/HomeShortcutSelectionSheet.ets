import { resolveAppResourceText } from '../../../core/resources/AppResourceText';
import { display } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { desktopDialogTierSpec } from '../../../core/browser/BrowserDialogPresentationTokens';
import {
  HomeSystemShortcutTarget
} from '../../../common/models/BrowserModels';
import { resolveSiteIconFallbackLabel } from '../../../common/utils/SiteIconFallbackUtils';
import {
  HomeShortcutBookmarkSelectionRow,
  HomeShortcutSelectionAction,
  HomeShortcutSelectionState,
  HomeShortcutSystemSelectionRow
} from '../../../core/shortcuts/HomeShortcutSelectionCoordinator';
import {
  SiteIconListPresenter,
  SiteIconListRenderState,
  SiteIconListResolveOptions,
  SiteIconListResolvedIcon,
  SiteIconListTarget
} from '../../../core/siteicons/SiteIconListPresenter';
import { DEFAULT_THEME_PALETTE } from '../../../features/theme/palettes/DefaultThemePalette';
import {
  BROWSER_APPEARANCE_STORAGE_SITE_ICON_CORNER_RATIO_KEY,
  BROWSER_THEME_STORAGE_ACCENT_KEY,
  BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY,
  BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY,
  BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY,
  BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY
} from '../../../core/theme/BrowserThemeStorageKeys';
import { BookmarkFolderIcon } from '../bookmarks/BookmarkFolderIcon';
import { SegmentedTabOption, SegmentedTabs } from '../common/SegmentedTabs';
import { WebsiteRecordRow } from '../common/WebsiteRecordRow';
import { AppEmptyState } from '../common/AppEmptyState';
import { AiraIcon } from '../common/AiraIcon';
import { resolveHomeSystemShortcutDefinition } from '../../../services/shortcuts/HomeSystemShortcutCatalog';
import { SettingsGroupCard, SettingsGroupDivider } from '../settings/SettingsLayout';
import { SettingsNavigationRow } from '../settings/SettingsRows';
import {
  BROWSER_FEATURE_SHEET_HEADER_BUTTON_SIZE,
  BROWSER_FEATURE_SHEET_HEADER_ICON_SIZE,
  BROWSER_SHEET_MODAL_HEADER_BUTTON_TOP,
  BrowserBottomSheetSurface,
  BrowserFeatureSheetHeader,
  BrowserSheetIconButton
} from './BrowserModalBottomSheet';
import { BrowserFloatingGlassMaterialSurface } from './BrowserFloatingGlassMaterialSurface';
import { resolveBrowserFloatingGlassMaterialTintForMode } from './BrowserFloatingGlassMaterialTokens';
import { FloatingGlassMaterialSurface } from '../common/FloatingGlassMaterialSurface';
import { resolveFloatingGlassMaterialTintForMode } from '../common/FloatingGlassMaterialTokens';

const HOME_SHORTCUT_SELECTION_TABS: SegmentedTabOption[] = [
  { id: 'system', title: $r('app.string.browser_ui_home_shortcut_selection_sheet_004') },
  { id: 'bookmarks', title: $r('app.string.app_shortcut_bookmarks') }
];
const HOME_SHORTCUT_SELECTION_ROW_HEIGHT: number = 62;
const HOME_SHORTCUT_SELECTION_ICON_SIZE: number = 42;
const HOME_SHORTCUT_SELECTION_ACTION_SIZE: number = 40;
const HOME_SHORTCUT_SELECTION_LIST_CACHE_COUNT: number = 12;
const HOME_SHORTCUT_BOOKMARK_DESTINATION_NAME: string = 'homeShortcutBookmarkDestination';
const HOME_SHORTCUT_SELECTION_FOLDER_ROW_HEIGHT: number = 72;
const HOME_SHORTCUT_SELECTION_FOLDER_HEADER_HEIGHT: number = 56;
const HOME_SHORTCUT_SELECTION_GROUP_CHROME_VP: number = 8;
const HOME_SHORTCUT_SELECTION_EMPTY_HEIGHT: number = 200;
const HOME_SHORTCUT_SELECTION_LOADING_HEIGHT: number = 140;
const HOME_SHORTCUT_SELECTION_LIST_MIN_HEIGHT: number = 240;

export type HomeShortcutSelectionLayoutMode = 'phone' | 'large_screen';

const EMPTY_HOME_SHORTCUT_SELECTION_STATE: HomeShortcutSelectionState = {
  sessionId: 0,
  scenarioId: 'aira_default_scenario',
  activeTab: 'system',
  currentFolderId: '',
  currentFolderTitle: $r('app.string.app_shortcut_bookmarks'),
  systemRows: [],
  bookmarkRows: [],
  busyKeys: [],
  bookmarksLoading: false
};

class HomeShortcutBookmarkRowDataSource implements IDataSource {
  private listeners: DataChangeListener[] = [];
  private rows: HomeShortcutBookmarkSelectionRow[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): HomeShortcutBookmarkSelectionRow {
    return this.rows[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  replaceRows(rows: HomeShortcutBookmarkSelectionRow[]): void {
    this.rows = rows.slice();
    this.listeners.forEach((listener: DataChangeListener) => {
      listener.onDataReloaded();
    });
  }
}

class HomeShortcutBookmarkDestinationParams {
  folderId: string = '';

  constructor(folderId: string = '') {
    this.folderId = folderId;
  }
}

@Component
export struct HomeShortcutSelectionSheet {
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY) private storedPageBackgroundColor: string =
    DEFAULT_THEME_PALETTE.light.pageBackground;
  @Prop state: HomeShortcutSelectionState = EMPTY_HOME_SHORTCUT_SELECTION_STATE;
  onAction: (action: HomeShortcutSelectionAction) => void = (_action: HomeShortcutSelectionAction) => {};
  onClose: () => void = () => {};

  build() {
    BrowserBottomSheetSurface({
      fullHeight: false,
      horizontalPadding: 0,
      topPadding: 0,
      bottomPadding: 0,
      surfaceColor: this.storedPageBackgroundColor
    }) {
      HomeShortcutSelectionContent({
        state: this.state,
        layoutMode: 'phone',
        onAction: this.onAction,
        onClose: this.onClose
      })
    }
  }
}

@Component
export struct HomeShortcutSelectionContent {
  @StorageProp(BROWSER_APPEARANCE_STORAGE_SITE_ICON_CORNER_RATIO_KEY)
  private storedSiteIconCornerRadiusRatio: number = 0.3;
  @StorageProp(BROWSER_THEME_STORAGE_ACCENT_KEY) private storedAccentColor: string =
    DEFAULT_THEME_PALETTE.light.accent;
  @StorageProp(BROWSER_THEME_STORAGE_CONTROL_BACKGROUND_KEY) private storedControlBackgroundColor: string =
    DEFAULT_THEME_PALETTE.light.controlBackground;
  @StorageProp(BROWSER_THEME_STORAGE_PAGE_BACKGROUND_KEY) private storedPageBackgroundColor: string =
    DEFAULT_THEME_PALETTE.light.pageBackground;
  @StorageProp(BROWSER_THEME_STORAGE_PRESSED_BACKGROUND_KEY) private storedPressedBackgroundColor: string =
    DEFAULT_THEME_PALETTE.light.pressedBackground;
  @StorageProp(BROWSER_THEME_STORAGE_RESOLVED_MODE_KEY) private storedResolvedThemeMode: string = 'light';
  @StorageProp(BROWSER_THEME_STORAGE_SURFACE_BACKGROUND_KEY) private storedSurfaceBackgroundColor: string =
    DEFAULT_THEME_PALETTE.light.surfaceBackground;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_PRIMARY_KEY) private storedPrimaryTextColor: string =
    DEFAULT_THEME_PALETTE.light.textPrimary;
  @StorageProp(BROWSER_THEME_STORAGE_TEXT_SECONDARY_KEY) private storedSecondaryTextColor: string =
    DEFAULT_THEME_PALETTE.light.textSecondary;
  @Prop
  @Watch('syncBookmarkRows')
  state: HomeShortcutSelectionState = EMPTY_HOME_SHORTCUT_SELECTION_STATE;
  @Prop layoutMode: HomeShortcutSelectionLayoutMode = 'phone';
  @State private bookmarkIconStates: SiteIconListRenderState[] = [];
  private bookmarkIconLookupSource: SiteIconListRenderState[] = [];
  private bookmarkIconLookup: Record<string, SiteIconListRenderState | undefined> = {};
  private bookmarkNavigationStack: NavPathStack = new NavPathStack();
  private bookmarkRowsSourceByFolderId: Map<string, HomeShortcutBookmarkRowDataSource> = new Map();
  private bookmarkRowsByFolderId: Map<string, HomeShortcutBookmarkSelectionRow[]> = new Map();
  private bookmarkTitleByFolderId: Map<string, ResourceStr> = new Map();
  private bookmarkNavigationSessionId: number = -1;
  private bookmarkNavigationActionGeneration: number = 0;
  private siteIconListPresenter: SiteIconListPresenter = new SiteIconListPresenter();
  private siteIconUpdatesBound: boolean = false;

  onAction: (action: HomeShortcutSelectionAction) => void = (_action: HomeShortcutSelectionAction) => {};
  onClose: () => void = () => {};

  aboutToAppear(): void {
    this.bindSiteIconUpdates();
    this.syncBookmarkRows();
  }

  aboutToReuse(_params: Record<string, Object>): void {
    this.bindSiteIconUpdates();
    this.syncBookmarkRows();
  }

  aboutToDisappear(): void {
    this.siteIconListPresenter.dispose();
    this.siteIconUpdatesBound = false;
    this.bookmarkNavigationActionGeneration += 1;
  }

  build() {
    if (this.layoutMode === 'large_screen') {
      this.buildLargeScreenLayout()
    } else {
      this.buildPhoneLayout()
    }
  }

  @Builder
  private buildPhoneLayout() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column({ space: 14 }) {
        this.buildPhoneHeader()
        this.buildActiveSelectionList()
      }
      .width('100%')
      .padding({ top: 8, bottom: 16 })
      .alignItems(HorizontalAlign.Start)

      BrowserSheetIconButton({
        icon: $r('sys.symbol.xmark'),
        iconSize: BROWSER_FEATURE_SHEET_HEADER_ICON_SIZE,
        buttonSize: BROWSER_FEATURE_SHEET_HEADER_BUTTON_SIZE,
        accessibilityLabel: resolveAppResourceText($r('app.string.browser_ui_home_shortcut_selection_sheet_001')),
        immersiveMaterialEnabled: true,
        onAction: (): void => {
          this.onClose();
        }
      })
        .margin({ top: BROWSER_SHEET_MODAL_HEADER_BUTTON_TOP, right: 16 })
    }
    .width('100%')
    .backgroundColor(this.storedPageBackgroundColor)
  }

  @Builder
  private buildPhoneHeader() {
    Column({ space: 14 }) {
      BrowserFeatureSheetHeader({
        title: resolveAppResourceText($r('app.string.browser_ui_home_shortcut_selection_sheet_003'))
      })

      this.buildSelectionTabs()
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  @Builder
  private buildSelectionTabs() {
    FloatingGlassMaterialSurface({
      surfaceWidth: '100%',
      surfaceHeight: 36,
      surfaceRadius: 18,
      tintColor: resolveFloatingGlassMaterialTintForMode(this.storedResolvedThemeMode),
      fallbackColor: this.storedControlBackgroundColor,
      controlsAboveGlass: true,
      materialEnabled: true
    }) {
      SegmentedTabs({
        options: HOME_SHORTCUT_SELECTION_TABS,
        selectedId: this.state.activeTab,
        barHeight: 36,
        itemHeight: 30,
        fontSize: 14,
        barPadding: 3,
        onSelect: (id: string) => {
          this.selectNavigationTab(id);
        }
      })
        .width('100%')
        .height(36)
    }
  }

  @Builder
  private buildLargeScreenLayout() {
    Column({ space: 16 }) {
      this.buildSelectionTabs()
      this.buildActiveSelectionList()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  private buildActiveSelectionList() {
    if (this.state.activeTab === 'system') {
      this.buildSystemList()
    } else {
      this.buildBookmarkNavigation()
    }
  }

  @Builder
  private buildSystemList() {
    Column() {
      SettingsGroupCard({ surfaceColor: this.storedSurfaceBackgroundColor }) {
        List({ space: 0 }) {
          ForEach(this.state.systemRows, (row: HomeShortcutSystemSelectionRow, index: number) => {
            ListItem() {
              this.buildSystemRow(row, index)
            }
            .width('100%')
          }, (row: HomeShortcutSystemSelectionRow) =>
            `${row.target}:${row.added ? 'added' : 'available'}:${this.isBusy(row.busyKey) ? 'busy' : 'idle'}`)
        }
        .width('100%')
        .height(this.resolveSystemListHeight())
        .cachedCount(HOME_SHORTCUT_SELECTION_LIST_CACHE_COUNT)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
        .clip(true)
      }
    }
    .width('100%')
    .clip(true)
  }

  @Builder
  private buildSystemRow(row: HomeShortcutSystemSelectionRow, index: number) {
    WebsiteRecordRow({
      title: row.title,
      subtitle: '',
      rowHeight: HOME_SHORTCUT_SELECTION_ROW_HEIGHT,
      showDivider: index < this.state.systemRows.length - 1,
      primaryTextColor: this.storedPrimaryTextColor,
      secondaryTextColor: this.storedSecondaryTextColor,
      pressedBackgroundColor: this.storedPressedBackgroundColor,
      leading: () => {
        this.buildSystemIcon(row.target)
      },
      trailing: () => {
        this.buildToggleButton(row.added, this.isBusy(row.busyKey), () => {
          this.onAction({ type: 'toggle_system', target: row.target });
        }, row.added
          ? resolveAppResourceText($r('app.string.home_shortcut_remove_named', row.title))
          : resolveAppResourceText($r('app.string.home_shortcut_add_named', row.title)))
      }
    })
  }

  @Builder
  private buildBookmarkNavigation() {
    Navigation(this.bookmarkNavigationStack) {
      this.buildBookmarkPage('')
    }
    .width('100%')
    .height(this.resolveBookmarkAreaHeight())
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .hideNavBar(false)
    .navDestination(this.buildBookmarkDestination)
    .backgroundColor(this.resolveSelectionWorkspaceBackground())
  }

  @Builder
  private buildBookmarkDestination(name: string, param: Object) {
    if (name === HOME_SHORTCUT_BOOKMARK_DESTINATION_NAME) {
      NavDestination() {
        this.buildBookmarkPage((param as HomeShortcutBookmarkDestinationParams).folderId)
      }
      .hideTitleBar(true)
      .backgroundColor(this.resolveSelectionWorkspaceBackground())
      .onBackPressed(() => {
        this.navigateBackBookmarkFolder();
        return true;
      })
    }
  }

  @Builder
  private buildBookmarkPage(folderId: string) {
    Column({ space: 10 }) {
      if (folderId.length <= 0 && this.state.bookmarksLoading) {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(this.storedAccentColor)
          Text(resolveAppResourceText($r('app.string.browser_ui_home_shortcut_selection_sheet_002')))
            .fontSize(13)
            .fontColor(this.storedSecondaryTextColor)
        }
        .width('100%')
        .height(HOME_SHORTCUT_SELECTION_LOADING_HEIGHT)
        .justifyContent(FlexAlign.Center)
      } else if (this.resolveBookmarkRows(folderId).length > 0) {
        this.buildBookmarkList(folderId)
      } else {
        AppEmptyState({
          airaIconId: 'browser.shortcut.bookmarks',
          title: resolveAppResourceText($r('app.string.bookmark_empty')),
          message: '',
          topPadding: 32,
          bottomPadding: 32,
          primaryTextColor: this.storedPrimaryTextColor,
          secondaryTextColor: this.storedSecondaryTextColor
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.resolveSelectionWorkspaceBackground())
  }

  @Builder
  private buildBookmarkList(folderId: string) {
    Column() {
      SettingsGroupCard({ surfaceColor: this.storedSurfaceBackgroundColor }) {
        List({ space: 0 }) {
          if (folderId.length > 0) {
            ListItem() {
              this.buildBookmarkFolderHeader(folderId)
            }
            .width('100%')
          }

          LazyForEach(this.resolveBookmarkRowsSource(folderId),
            (row: HomeShortcutBookmarkSelectionRow, index: number) => {
            ListItem() {
              this.buildBookmarkRow(row, index, folderId)
            }
            .width('100%')
            .reuseId(row.kind === 'folder' ? 'home_shortcut_folder_row' : 'home_shortcut_bookmark_row')
          }, (row: HomeShortcutBookmarkSelectionRow) =>
            `${row.id}:${row.kind}:${row.added ? 'added' : 'available'}:${this.isBusy(row.busyKey) ? 'busy' : 'idle'}`)
        }
        .width('100%')
        .height(this.resolveBookmarkListHeight())
        .cachedCount(HOME_SHORTCUT_SELECTION_LIST_CACHE_COUNT, true)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
        .clip(true)
      }
    }
    .width('100%')
    .clip(true)
  }

  @Builder
  private buildBookmarkFolderHeader(folderId: string) {
    Row({ space: 10 }) {
      BrowserSheetIconButton({
        icon: $r('sys.symbol.chevron_left'),
        accessibilityLabel: resolveAppResourceText($r('app.string.browser_ui_home_shortcut_selection_sheet_005')),
        onAction: () => {
          this.navigateBackBookmarkFolder();
        }
      })

      Text(this.resolveBookmarkFolderTitle(folderId))
        .layoutWeight(1)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.storedPrimaryTextColor)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildBookmarkRow(row: HomeShortcutBookmarkSelectionRow, index: number, folderId: string) {
    if (row.kind === 'folder') {
      Column() {
        SettingsNavigationRow({
          title: row.title,
          value: '',
          description: '',
          useCustomLeading: true,
          isEnabled: true,
          primaryTextColor: this.storedPrimaryTextColor,
          secondaryTextColor: this.storedSecondaryTextColor,
          pressedBackgroundColor: this.storedPressedBackgroundColor,
          onAction: () => {
            this.openBookmarkFolder(row.id);
          },
          customLeading: () => {
            this.buildFolderIcon(row.folderBookmarkCount)
          }
        })

        if (index < this.resolveBookmarkRows(folderId).length - 1) {
          SettingsGroupDivider()
        }
      }
      .width('100%')
    } else {
      WebsiteRecordRow({
        iconUri: this.resolveBookmarkIconUri(row.id),
        iconPixelMap: this.resolveBookmarkIconPixelMap(row.id),
        fallbackLabel: resolveSiteIconFallbackLabel(row.title, row.url),
        title: row.title,
        subtitle: row.url,
        rowHeight: HOME_SHORTCUT_SELECTION_ROW_HEIGHT,
        iconSize: HOME_SHORTCUT_SELECTION_ICON_SIZE,
        iconCornerRadiusRatio: this.storedSiteIconCornerRadiusRatio,
        preferPixelMap: this.resolveBookmarkIconPixelMap(row.id) !== undefined,
        sourceRevision: this.resolveBookmarkIconSourceRevision(row.id),
        showDivider: index < this.resolveBookmarkRows(folderId).length - 1,
        primaryTextColor: this.storedPrimaryTextColor,
        secondaryTextColor: this.storedSecondaryTextColor,
        pressedBackgroundColor: this.storedPressedBackgroundColor,
        onIconLoadError: (iconUri: string, sourceRevision: number) => {
          this.resolveBookmarkPixelMapAfterUriFailure(row, iconUri, sourceRevision);
        },
        trailing: () => {
          this.buildToggleButton(row.added, this.isBusy(row.busyKey), () => {
            this.onAction({ type: 'toggle_bookmark', bookmarkId: row.id });
          }, row.added
            ? resolveAppResourceText($r('app.string.home_shortcut_remove_named', row.title))
            : resolveAppResourceText($r('app.string.home_shortcut_add_named', row.title)))
        }
      })
    }
  }

  @Builder
  private buildSystemIcon(target: HomeSystemShortcutTarget) {
    Row() {
      AiraIcon({
        airaIconId: resolveHomeSystemShortcutDefinition(target)?.iconId ?? 'browser.toolbar.siteInfo',
        iconSize: 24,
        iconColor: this.storedSecondaryTextColor
      })
    }
    .width(HOME_SHORTCUT_SELECTION_ICON_SIZE)
    .height(HOME_SHORTCUT_SELECTION_ICON_SIZE)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.storedControlBackgroundColor)
    .borderRadius(13)
  }

  @Builder
  private buildFolderIcon(folderBookmarkCount: number) {
    Row() {
      BookmarkFolderIcon({
        widthVp: HOME_SHORTCUT_SELECTION_ICON_SIZE,
        hasContent: folderBookmarkCount > 0,
        animatePaper: false,
        count: folderBookmarkCount
      })
    }
    .width(HOME_SHORTCUT_SELECTION_ICON_SIZE)
    .height(HOME_SHORTCUT_SELECTION_ICON_SIZE)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildToggleButton(
    added: boolean,
    busy: boolean,
    action: () => void,
    accessibilityLabel: string
  ) {
    Stack({ alignContent: Alignment.Center }) {
      BrowserFloatingGlassMaterialSurface({
        surfaceWidth: HOME_SHORTCUT_SELECTION_ACTION_SIZE,
        surfaceHeight: HOME_SHORTCUT_SELECTION_ACTION_SIZE,
        surfaceRadius: HOME_SHORTCUT_SELECTION_ACTION_SIZE / 2,
        tintColor: resolveBrowserFloatingGlassMaterialTintForMode(this.storedResolvedThemeMode),
        // One backdrop blur per row made opening this sheet janky. The home
        // shortcut tiles opt out for the same reason; the glass fallback color
        // keeps the same look.
        backgroundBlurEnabled: false
      }) {
        if (busy) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(this.storedAccentColor)
            .hitTestBehavior(HitTestMode.None)
        } else {
          SymbolGlyph(added ? $r('sys.symbol.minus') : $r('sys.symbol.plus'))
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor([added ? this.storedSecondaryTextColor : this.storedAccentColor])
            .hitTestBehavior(HitTestMode.None)
        }
      }

      Button({ type: ButtonType.Circle })
        .width('100%')
        .height('100%')
        .backgroundColor($r('sys.color.ohos_id_color_background_transparent'))
        .stateEffect(!busy)
        .enabled(!busy)
        .accessibilityText(accessibilityLabel)
        .onClick(() => {
          action();
        })
    }
    .width(HOME_SHORTCUT_SELECTION_ACTION_SIZE)
    .height(HOME_SHORTCUT_SELECTION_ACTION_SIZE)
    .borderRadius(HOME_SHORTCUT_SELECTION_ACTION_SIZE / 2)
    .opacity(busy ? 0.72 : 1)
  }

  private resolveBookmarkRowsSource(folderId: string): HomeShortcutBookmarkRowDataSource {
    const existing = this.bookmarkRowsSourceByFolderId.get(folderId);
    if (existing !== undefined) {
      return existing;
    }
    const source = new HomeShortcutBookmarkRowDataSource();
    source.replaceRows(this.resolveBookmarkRows(folderId));
    this.bookmarkRowsSourceByFolderId.set(folderId, source);
    return source;
  }

  private resolveBookmarkRows(folderId: string): HomeShortcutBookmarkSelectionRow[] {
    return this.bookmarkRowsByFolderId.get(folderId) ?? [];
  }

  private resolveBookmarkFolderTitle(folderId: string): ResourceStr {
    return this.bookmarkTitleByFolderId.get(folderId) ?? resolveAppResourceText($r('app.string.app_shortcut_bookmarks'));
  }

  private openBookmarkFolder(folderId: string): void {
    this.bookmarkNavigationActionGeneration += 1;
    const generation = this.bookmarkNavigationActionGeneration;
    const sessionId = this.state.sessionId;
    this.onAction({ type: 'enter_folder', folderId: folderId });
    setTimeout(() => {
      if (generation !== this.bookmarkNavigationActionGeneration || sessionId !== this.state.sessionId) {
        return;
      }
      this.bookmarkNavigationStack.pushPathByName(
        HOME_SHORTCUT_BOOKMARK_DESTINATION_NAME,
        new HomeShortcutBookmarkDestinationParams(folderId),
        this.layoutMode === 'phone'
      );
    }, 0);
  }

  private navigateBackBookmarkFolder(): void {
    this.bookmarkNavigationActionGeneration += 1;
    this.onAction({ type: 'back_folder' });
    this.bookmarkNavigationStack.pop(this.layoutMode === 'phone');
  }

  private ensureBookmarkNavigationSession(): void {
    if (this.bookmarkNavigationSessionId === this.state.sessionId) {
      return;
    }
    this.bookmarkNavigationActionGeneration += 1;
    while (this.bookmarkNavigationStack.pop(false) !== undefined) {
    }
    this.bookmarkRowsSourceByFolderId.clear();
    this.bookmarkRowsByFolderId.clear();
    this.bookmarkTitleByFolderId.clear();
    this.bookmarkNavigationSessionId = this.state.sessionId;
  }

  private syncBookmarkRows(): void {
    this.ensureBookmarkNavigationSession();
    const folderId = this.state.currentFolderId;
    const rows = this.state.bookmarkRows.slice();
    this.bookmarkRowsByFolderId.set(folderId, rows);
    this.bookmarkTitleByFolderId.set(folderId, this.state.currentFolderTitle);
    const source = this.resolveBookmarkRowsSource(folderId);
    source.replaceRows(rows);
    this.pruneBookmarkIconStates();
    this.resolveBookmarkIcons();
  }

  private bindSiteIconUpdates(): void {
    if (this.siteIconUpdatesBound) {
      return;
    }
    this.siteIconUpdatesBound = true;
    this.siteIconListPresenter.bindDomainUpdates(
      (): SiteIconListTarget[] => this.buildBookmarkIconTargets(),
      (result: SiteIconListResolvedIcon): void => {
        this.applyBookmarkIcon(result);
      }
    );
  }

  private resolveBookmarkIcons(): void {
    const options: SiteIconListResolveOptions = {
      resolutionPolicy: 'memoryOnly'
    };
    this.siteIconListPresenter.resolveTargets(
      this.buildBookmarkIconTargets(),
      (result: SiteIconListResolvedIcon): void => {
        this.applyBookmarkIcon(result);
      },
      options
    );
  }

  private buildBookmarkIconTargets(): SiteIconListTarget[] {
    const targets: SiteIconListTarget[] = [];
    this.state.bookmarkRows.forEach((row: HomeShortcutBookmarkSelectionRow) => {
      if (row.kind === 'bookmark' && row.url.length > 0) {
        targets.push(this.buildBookmarkIconTarget(row));
      }
    });
    return targets;
  }

  private applyBookmarkIcon(result: SiteIconListResolvedIcon): void {
    const next = this.siteIconListPresenter.applyResolvedIcon(this.bookmarkIconStates, result);
    if (next !== this.bookmarkIconStates) {
      this.bookmarkIconStates = next;
    }
  }

  private resolveBookmarkIconUri(bookmarkId: string): string {
    return this.getBookmarkIconState(bookmarkId)?.path ?? '';
  }

  private resolveBookmarkIconPixelMap(bookmarkId: string): image.PixelMap | undefined {
    return this.getBookmarkIconState(bookmarkId)?.pixelMap;
  }

  private resolveBookmarkIconSourceRevision(bookmarkId: string): number {
    return this.getBookmarkIconState(bookmarkId)?.sourceRevision ?? 0;
  }

  private getBookmarkIconState(bookmarkId: string): SiteIconListRenderState | undefined {
    if (this.bookmarkIconLookupSource !== this.bookmarkIconStates) {
      this.bookmarkIconLookupSource = this.bookmarkIconStates;
      this.bookmarkIconLookup = this.buildBookmarkIconLookup(this.bookmarkIconStates);
    }
    return this.bookmarkIconLookup[bookmarkId];
  }

  private resolveBookmarkPixelMapAfterUriFailure(
    row: HomeShortcutBookmarkSelectionRow,
    currentUri: string,
    sourceRevision: number
  ): void {
    this.siteIconListPresenter.resolvePixelMapAfterUriFailure(
      this.buildBookmarkIconTarget(row),
      currentUri,
      sourceRevision,
      (result: SiteIconListResolvedIcon): void => this.applyBookmarkIcon(result)
    );
  }

  private buildBookmarkIconTarget(row: HomeShortcutBookmarkSelectionRow): SiteIconListTarget {
    return {
      id: row.id,
      url: row.url
    };
  }

  private pruneBookmarkIconStates(): void {
    const activeBookmarkRows: Record<string, HomeShortcutBookmarkSelectionRow | undefined> = {};
    this.state.bookmarkRows.forEach((row: HomeShortcutBookmarkSelectionRow) => {
      if (row.kind === 'bookmark') {
        activeBookmarkRows[row.id] = row;
      }
    });
    const retainedStates = this.bookmarkIconStates.filter((state: SiteIconListRenderState) => {
      const row = activeBookmarkRows[state.id];
      return row !== undefined && this.siteIconListPresenter.hasResolvedIcon(
        [state],
        this.buildBookmarkIconTarget(row)
      );
    });
    if (retainedStates.length !== this.bookmarkIconStates.length) {
      this.bookmarkIconStates = retainedStates;
    }
  }

  private buildBookmarkIconLookup(
    states: SiteIconListRenderState[]
  ): Record<string, SiteIconListRenderState | undefined> {
    const lookup: Record<string, SiteIconListRenderState | undefined> = {};
    states.forEach((state: SiteIconListRenderState) => {
      lookup[state.id] = state;
    });
    return lookup;
  }

  private selectNavigationTab(id: string): void {
    this.onAction({
      type: 'select_tab',
      tab: id === 'bookmarks' ? 'bookmarks' : 'system'
    });
  }

  private resolveSelectionWorkspaceBackground(): ResourceColor {
    return this.layoutMode === 'large_screen'
      ? this.storedSurfaceBackgroundColor
      : this.storedPageBackgroundColor;
  }

  private isBusy(key: string): boolean {
    return this.state.busyKeys.indexOf(key) >= 0;
  }

  private resolveSystemListHeight(): number {
    const contentHeight = this.state.systemRows.length * HOME_SHORTCUT_SELECTION_ROW_HEIGHT;
    if (contentHeight <= 0) {
      return Math.min(HOME_SHORTCUT_SELECTION_EMPTY_HEIGHT, this.resolveListMaxHeight());
    }
    return Math.min(contentHeight, this.resolveListMaxHeight());
  }

  private resolveBookmarkAreaHeight(): number {
    if (this.state.currentFolderId.length <= 0 && this.state.bookmarksLoading) {
      return Math.min(HOME_SHORTCUT_SELECTION_LOADING_HEIGHT, this.resolveListMaxHeight());
    }
    if (this.state.bookmarkRows.length <= 0) {
      return Math.min(HOME_SHORTCUT_SELECTION_EMPTY_HEIGHT, this.resolveListMaxHeight());
    }
    return Math.min(
      this.resolveBookmarkContentHeight() + HOME_SHORTCUT_SELECTION_GROUP_CHROME_VP,
      this.resolveListMaxHeight()
    );
  }

  private resolveBookmarkListHeight(): number {
    return Math.max(
      HOME_SHORTCUT_SELECTION_ROW_HEIGHT,
      this.resolveBookmarkAreaHeight() - HOME_SHORTCUT_SELECTION_GROUP_CHROME_VP
    );
  }

  private resolveBookmarkContentHeight(): number {
    let height = this.state.currentFolderId.length > 0 ? HOME_SHORTCUT_SELECTION_FOLDER_HEADER_HEIGHT : 0;
    this.state.bookmarkRows.forEach((row: HomeShortcutBookmarkSelectionRow) => {
      height += row.kind === 'folder' ?
        HOME_SHORTCUT_SELECTION_FOLDER_ROW_HEIGHT + 1 : HOME_SHORTCUT_SELECTION_ROW_HEIGHT;
    });
    return height;
  }

  private resolveListMaxHeight(): number {
    const windowHeight = this.readWindowHeightVp();
    if (this.layoutMode === 'large_screen') {
      const dialogCap = desktopDialogTierSpec('m').maxHeightVp;
      const usable = windowHeight > 0 ? Math.min(dialogCap, windowHeight - 48) : dialogCap;
      return Math.max(HOME_SHORTCUT_SELECTION_LIST_MIN_HEIGHT, usable - 160);
    }
    const usable = windowHeight > 0 ? windowHeight - 120 : 640;
    return Math.max(HOME_SHORTCUT_SELECTION_LIST_MIN_HEIGHT, usable - 120);
  }

  private readWindowHeightVp(): number {
    try {
      const metrics = display.getDefaultDisplaySync();
      if (!Number.isFinite(metrics.height) || metrics.height <= 0 ||
        !Number.isFinite(metrics.densityPixels) || metrics.densityPixels <= 0) {
        return 0;
      }
      return metrics.height / metrics.densityPixels;
    } catch (_error) {
      return 0;
    }
  }

}
