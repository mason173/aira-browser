import { AIRA_DISTRIBUTION_CAPABILITY_OWNER } from '../../common/config/AiraDistributionCapabilityOwner';
import { HuaweiAccountSyncAuthService } from '../sync/HuaweiAccountSyncAuthService';

export class AiraAccountUnionLinkFunctionService {
  private authService: HuaweiAccountSyncAuthService = new HuaweiAccountSyncAuthService();

  // The session issuer verifies and binds the Huawei account before returning
  // a token. This also upgrades an older, already-signed-in installation.
  async linkUnionId(uid: string): Promise<boolean> {
    if (!AIRA_DISTRIBUTION_CAPABILITY_OWNER.isAvailable('aira_cloud') || !uid.trim()) {
      return false;
    }
    try {
      return (await this.authService.getCurrentAccessTokenForUid(uid)).length > 0;
    } catch (_error) {
      return false;
    }
  }
}
