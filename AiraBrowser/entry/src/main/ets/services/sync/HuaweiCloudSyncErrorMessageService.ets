import { HuaweiAccountOperationError, HuaweiAccountOperationStage } from './HuaweiAccountOperationError';

// ArkData reports cloud availability, not the state of the user's switch.
export const HUAWEI_SPACE_UNAVAILABLE_MESSAGE: string =
  '华为云空间暂不可用（进度码 3）。请稍后重试。若仍失败，请检查华为账号和云空间中 Aira 的同步设置。';
export const HUAWEI_SPACE_PERMISSION_DENIED_MESSAGE: string =
  '华为云空间拒绝了本次同步请求。请检查华为账号和 Aira 的云空间访问权限。';

// Only fixed descriptions may cross into bookmark diagnostics and saved provider state.
export enum HuaweiBookmarkFailureMessage {
  Pending = '暂时无法确认华为云空间的书签状态。本机书签和待同步变更已保留，请稍后重试。',
  Changed = '华为云空间远端已更新，请先重新拉取后再同步。',
  Unknown = '华为云空间书签同步未完成（进度码 1）。请稍后重试。',
  Network = '华为云空间书签同步网络不可用（进度码 2）。请检查网络后重试。',
  Busy = '华为云空间正忙（进度码 4）。请稍后重试。',
  Limit = '书签记录数量或大小超出华为云空间限制（进度码 5）。',
  Quota = '华为云空间容量不足（进度码 6）。请检查剩余空间。',
  Policy = '系统网络策略限制了华为云空间同步（进度码 7）。请检查网络设置。',
  Timeout = '等待华为云空间确认书签同步超时，请稍后重试。',
  Unsupported = '当前系统或应用配置不支持华为云空间书签同步。',
  Native = '华为云空间未能完成书签同步。本机书签和待同步变更已保留。',
  Prepare = '本机准备书签数据时出错，已停止提交。本机书签和待同步变更已保留。'
}

export interface HuaweiCloudSyncErrorMessage {
  userMessage: string;
  technicalMessage: string;
}

export type HuaweiCloudSyncErrorMessageContext = 'aira_cloud' | 'huawei_space';

export class HuaweiCloudSyncErrorMessageService {
  build(
    error: Object | string,
    context: HuaweiCloudSyncErrorMessageContext = 'aira_cloud'
  ): HuaweiCloudSyncErrorMessage {
    const technicalMessage = this.stringify(error);
    if (this.isCloudDatabasePermissionDenied(technicalMessage)) {
      return {
        userMessage: this.buildPermissionDeniedMessage(context),
        technicalMessage: technicalMessage
      };
    }
    if (this.isCloudDatabaseObjectMissing(technicalMessage)) {
      return {
        userMessage: this.buildObjectMissingMessage(context),
        technicalMessage: technicalMessage
      };
    }
    if (this.isParameterCheckFailure(technicalMessage)) {
      return {
        userMessage: '本次操作参数检查失败。请保留错误详情并反馈。',
        technicalMessage: technicalMessage
      };
    }
    if (this.isSerializedJsonDetail(technicalMessage)) {
      return {
        userMessage: '未知错误，请稍后重试。',
        technicalMessage: technicalMessage
      };
    }
    return {
      userMessage: technicalMessage.length > 0 ? technicalMessage : '未知错误',
      technicalMessage: technicalMessage.length > 0 ? technicalMessage : '未知错误'
    };
  }

  formatForDialog(
    error: Object | string,
    context: HuaweiCloudSyncErrorMessageContext = 'aira_cloud'
  ): string {
    const message = this.build(error, context);
    if (message.userMessage === message.technicalMessage) {
      return message.userMessage;
    }
    return `${message.userMessage}\n\n技术信息：${message.technicalMessage}`;
  }

  formatForAccountOperation(error: Object, stage: HuaweiAccountOperationStage): string {
    const failure = HuaweiAccountOperationError.from(stage, error);
    if (failure.stage === 'huawei-login' && String(failure.code) === '1001502012') {
      return '已取消华为账号登录。';
    }
    if (failure.stage === 'huawei-space-capability' && failure.message === HUAWEI_SPACE_UNAVAILABLE_MESSAGE) {
      return HUAWEI_SPACE_UNAVAILABLE_MESSAGE;
    }
    let message = '登录未完成，请稍后重试。若仍失败，请反馈错误详情。';
    if (failure.stage === 'huawei-space-capability') {
      message = '华为云空间同步检查未通过，请稍后重试。';
    } else if (failure.stage === 'session-exchange') {
      message = failure.message || '暂时无法连接 Aira 账号服务，请稍后重试。';
    } else if (failure.stage === 'session-storage') {
      message = '处理本机登录凭证失败，请稍后重试。';
    } else if (failure.stage === 'settings-save') {
      message = '保存本机登录信息失败，请反馈错误详情。';
    } else if (failure.code === 1001502001 || failure.code === '1001502001') {
      message = '请先登录系统华为账号，然后重试。';
    }
    return `${message}\n\n技术信息：${failure.technicalMessage()}`;
  }

  private isCloudDatabasePermissionDenied(message: string): boolean {
    const normalized = message.toLowerCase();
    return normalized.indexOf('2001015') >= 0 ||
      normalized.indexOf('permission denied') >= 0 ||
      normalized.indexOf('no operation permission') >= 0;
  }

  private isCloudDatabaseObjectMissing(message: string): boolean {
    return message.toLowerCase().indexOf('object type is not found') >= 0;
  }

  /**
   * 401 is shared by native APIs, including Account Kit, storage and HUKS.
   * Without a failing boundary it cannot identify an account/login problem.
   */
  private isParameterCheckFailure(message: string): boolean {
    return /["']?code["']?\s*[:=]\s*401(?=\s*[,}\]]|\s*$)/i.test(message);
  }

  /**
   * A message that is only serialized JSON carries nothing a user can read;
   * show a generic message and keep the JSON as technical detail.
   */
  private isSerializedJsonDetail(message: string): boolean {
    const trimmed = message.trim();
    return trimmed.startsWith('{') || trimmed.startsWith('[');
  }

  private buildPermissionDeniedMessage(context: HuaweiCloudSyncErrorMessageContext): string {
    if (context === 'huawei_space') {
      return HUAWEI_SPACE_PERMISSION_DENIED_MESSAGE;
    }
    return 'Aira 云同步拒绝了这次请求。请确认华为账号仍有效，并稍后重试。';
  }

  private buildObjectMissingMessage(context: HuaweiCloudSyncErrorMessageContext): string {
    if (context === 'huawei_space') {
      return '华为云空间结构化同步的云侧记录类型未就绪。请确认 AppGallery Connect 已部署与本机 RDB 表一致的容器和 Record Types。';
    }
    return 'Aira 云同步返回了无法识别的数据结构，请稍后重试。';
  }

  private stringify(error: Object | string): string {
    if (typeof error === 'string') {
      return error.trim();
    }
    const detail = error as HuaweiCloudSyncErrorDetail;
    const codeText = detail.code !== undefined ? `${detail.code}` : '';
    const messageText = detail.message !== undefined ? `${detail.message}` : '';
    if (codeText.length > 0 && messageText.length > 0) {
      return `code=${codeText}, message=${messageText}`;
    }
    if (messageText.length > 0) {
      return messageText;
    }
    const err = error as Error;
    if (err.message !== undefined && err.message.length > 0) {
      return err.message;
    }
    return JSON.stringify(error);
  }
}

interface HuaweiCloudSyncErrorDetail {
  code?: number | string;
  message?: string;
}
