import { connection, http } from '@kit.NetworkKit';
import { BrowserAppProxySettings, BrowserExperimentSettings } from '../../common/models/BrowserModels';
import { PreferencesRepository } from '../../data/preferences/PreferencesRepository';

export interface NativeHttpProxyResolution {
  enabled: boolean;
  scheme: string;
  host: string;
  port: number;
  hasCredentials: boolean;
  signature: string;
  usingProxy?: connection.HttpProxy;
  usingSocks5Proxy?: connection.Socks5Proxy;
}

export interface DownloadNativeProxyConfig {
  scheme: string;
  host: string;
  port: number;
  username: string;
  password: string;
  noProxy: string;
}

const EMPTY_DOWNLOAD_PROXY: DownloadNativeProxyConfig = {
  scheme: '',
  host: '',
  port: 0,
  username: '',
  password: '',
  noProxy: ''
};

export class NativeHttpProxyResolutionService {
  private preferencesRepository: PreferencesRepository | undefined;

  constructor(preferencesRepository?: PreferencesRepository) {
    this.preferencesRepository = preferencesRepository;
  }

  resolveFromCurrentPreferences(): NativeHttpProxyResolution {
    const repository = this.preferencesRepository;
    if (repository === undefined) {
      return this.buildDisabledResolution();
    }
    return this.resolveFromExperimentSettings(repository.getPreferences().experiments);
  }

  resolveDownloadProxy(): DownloadNativeProxyConfig {
    const repository = this.preferencesRepository;
    if (repository === undefined) {
      return EMPTY_DOWNLOAD_PROXY;
    }
    const settings = repository.getPreferences().experiments;
    if (!settings.appProxyEnabled) {
      return EMPTY_DOWNLOAD_PROXY;
    }
    const proxy = settings.appProxy;
    const host = proxy.host.trim();
    const port = Math.floor(proxy.port);
    if (host.length === 0 || port <= 0 || port > 65535) {
      return EMPTY_DOWNLOAD_PROXY;
    }
    if (proxy.scheme !== 'http' && proxy.scheme !== 'https' && proxy.scheme !== 'socks5') {
      return EMPTY_DOWNLOAD_PROXY;
    }
    return {
      scheme: proxy.scheme,
      host: host,
      port: port,
      username: proxy.username.trim(),
      password: proxy.password,
      noProxy: this.formatNoProxy(proxy.bypassHosts)
    };
  }

  resolveFromExperimentSettings(settings: BrowserExperimentSettings | undefined): NativeHttpProxyResolution {
    if (settings === undefined || !settings.appProxyEnabled) {
      return this.buildDisabledResolution(settings?.appProxy);
    }
    const proxy = settings.appProxy;
    const host = proxy.host.trim();
    const port = Math.floor(proxy.port);
    if (host.length <= 0 || port <= 0 || port > 65535) {
      return this.buildDisabledResolution(proxy);
    }
    const username = proxy.username.trim();
    const resolution: NativeHttpProxyResolution = {
      enabled: true,
      scheme: proxy.scheme,
      host: host,
      port: port,
      hasCredentials: username.length > 0,
      signature: this.buildSignature(true, proxy.scheme, host, port, username.length > 0, proxy.bypassHosts)
        + '|' + String(proxy.updatedAt)
    };
    const exclusionList = this.parseExclusionList(proxy.bypassHosts);
    if (proxy.scheme === 'socks5') {
      const socks: connection.Socks5Proxy = {
        host: host,
        port: port,
        exclusionList: exclusionList,
        dnsStrategy: connection.Socks5DnsStrategy.PROXY_MODE
      };
      if (username.length > 0) {
        socks.username = username;
        socks.password = proxy.password;
      }
      resolution.usingSocks5Proxy = socks;
    } else {
      const proxyOptions: connection.HttpProxy = { host: host, port: port, exclusionList: exclusionList };
      if (username.length > 0) {
        proxyOptions.username = username;
        proxyOptions.password = proxy.password;
      }
      resolution.usingProxy = proxyOptions;
    }
    return resolution;
  }

  applyToRequest(options: http.HttpRequestOptions, resolution: NativeHttpProxyResolution): void {
    if (resolution.usingSocks5Proxy !== undefined) {
      options.usingSocks5Proxy = resolution.usingSocks5Proxy;
    } else if (resolution.usingProxy !== undefined) {
      options.usingProxy = resolution.usingProxy;
    }
  }

  private buildDisabledResolution(proxy?: BrowserAppProxySettings): NativeHttpProxyResolution {
    const scheme = proxy?.scheme ?? '';
    const host = proxy?.host.trim() ?? '';
    const port = proxy?.port ?? 0;
    const hasCredentials = (proxy?.username.trim().length ?? 0) > 0;
    return {
      enabled: false,
      scheme: scheme,
      host: host,
      port: port,
      hasCredentials: hasCredentials,
      signature: this.buildSignature(false, scheme, host, port, hasCredentials, proxy?.bypassHosts ?? '')
    };
  }

  private buildSignature(
    enabled: boolean,
    scheme: string,
    host: string,
    port: number,
    hasCredentials: boolean,
    bypassHosts: string
  ): string {
    return [
      enabled ? '1' : '0',
      scheme.trim(),
      host.trim().toLowerCase(),
      String(Math.floor(port)),
      hasCredentials ? '1' : '0',
      bypassHosts.trim().toLowerCase()
    ].join('|');
  }

  private formatNoProxy(value: string): string {
    return this.parseExclusionList(value).join(',');
  }

  private parseExclusionList(value: string): string[] {
    const result: string[] = [];
    const parts = value.split(',');
    for (let i = 0; i < parts.length; i++) {
      const part = parts[i].trim();
      if (part.length > 0) {
        result.push(part);
      }
    }
    return result;
  }
}
