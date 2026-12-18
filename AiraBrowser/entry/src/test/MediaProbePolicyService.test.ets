import { describe, expect, it } from '@ohos/hypium';
import { MediaProbePolicyService } from '../main/ets/services/media/MediaProbePolicyService';

export default function mediaProbePolicyServiceTest(): void {
  describe('MediaProbePolicyService', () => {
    const service = new MediaProbePolicyService();
    const page = 'https://media.example.org/watch';
    it('requires a visible active tab and an open panel for discovery', 0, () => {
      expect(service.allows({
        fullAppServiceMode: true, webPageVisible: false, mediaResourcesPanelOpen: true
      }, page, true, 'deep_scan')).assertFalse();
      expect(service.allows({
        fullAppServiceMode: true, webPageVisible: true, mediaResourcesPanelOpen: false
      }, page, true, 'resource_panel')).assertFalse();
      expect(service.allows({
        fullAppServiceMode: true, webPageVisible: true, mediaResourcesPanelOpen: true
      }, page, false, 'deep_scan')).assertFalse();
    });
    it('permits user scans independently of the video player preference', 0, () => {
      expect(service.allows({
        fullAppServiceMode: true, webPageVisible: true, mediaResourcesPanelOpen: true
      }, page, true, 'deep_scan', true)).assertTrue();
      expect(service.allows({
        fullAppServiceMode: true, webPageVisible: true, mediaResourcesPanelOpen: true
      }, page, true, 'userscript', true)).assertFalse();
    });
    it('restricts the explicit player download exception to ordinary visible pages', 0, () => {
      expect(service.allows({
        fullAppServiceMode: true, webPageVisible: true, mediaResourcesPanelOpen: false
      }, page, true, 'playback_download')).assertTrue();
      expect(service.allows({
        fullAppServiceMode: true, webPageVisible: true, mediaResourcesPanelOpen: false
      }, 'https://passport.example.org/', true, 'playback_download')).assertFalse();
    });
  });
}
