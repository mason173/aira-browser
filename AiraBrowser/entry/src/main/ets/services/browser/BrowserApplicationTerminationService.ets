import { common } from '@kit.AbilityKit';

/**
 * Platform executor for terminating the browser's current Stage UIAbility.
 * Browser policy and cleanup remain with the app/window and tab owners.
 */
export class BrowserApplicationTerminationService {
  private terminating: boolean = false;

  // Each browser window owns a service. The application's last registered
  // ability may belong to a different window from the one that received the tap.
  async terminateCurrentApplication(context: common.UIAbilityContext): Promise<void> {
    if (this.terminating) {
      return;
    }
    this.terminating = true;
    try {
      await context.terminateSelf();
    } finally {
      this.terminating = false;
    }
  }
}
