import { BrowserDownloadManagementScreen } from '../components/browser/BrowserDownloadManagementScreen';

@Entry({ useSharedStorage: true })
@Component
struct DownloadManagementPage {
  private screenBackHandler?: () => boolean;

  onBackPress(): boolean {
    return this.screenBackHandler?.() ?? false;
  }

  build() {
    Column() {
      BrowserDownloadManagementScreen({
        presentationMode: 'page',
        onBackHandlerChange: (handler?: () => boolean): void => {
          this.screenBackHandler = handler;
        }
      })
    }
    .width('100%')
    .height('100%')
  }
}
