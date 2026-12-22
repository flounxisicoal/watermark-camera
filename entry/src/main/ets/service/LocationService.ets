import { geoLocationManager } from '@kit.LocationKit';
import { abilityAccessCtrl, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0003;
const TAG: string = 'WcLocationService';
/** 单次定位最长等待时间，超时则回落到底址或上次位置 */
const LOCATE_TIMEOUT_MS: number = 8000;

export interface WatermarkPlace {
  /** 完整可读地名，例如「广东省深圳市南山区科技园」 */
  text: string;
  latitude: number;
  longitude: number;
}

/**
 * 地理位置服务：请求定位权限 -> 取当前位置 -> 反查中文地址。
 * 任何一步失败都返回空 text，调用方据此决定是否渲染位置行。
 */
export class LocationService {
  private static readonly PERMISSIONS: Permissions[] = [
    'ohos.permission.APPROXIMATELY_LOCATION',
    'ohos.permission.LOCATION'
  ];

  /** 申请定位权限（精确 + 模糊），两者都授予才算成功 */
  static async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const result: PermissionRequestResult =
        await atManager.requestPermissionsFromUser(context, LocationService.PERMISSIONS);
      const granted: number[] = result.authResults;
      for (let i = 0; i < granted.length; i++) {
        if (granted[i] !== 0) {
          return false;
        }
      }
      return granted.length > 0;
    } catch (error) {
      hilog.error(DOMAIN, TAG, `requestPermission failed: ${(error as BusinessError).message}`);
      return false;
    }
  }

  /** 取当前坐标，超时或失败返回 undefined */
  private static async currentLocation(): Promise<geoLocationManager.Location | undefined> {
    const request: geoLocationManager.SingleLocationRequest = {
      locatingPriority: geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED,
      locatingTimeoutMs: LOCATE_TIMEOUT_MS
    };
    try {
      const promise: Promise<geoLocationManager.Location> =
        geoLocationManager.getCurrentLocation(request);
      return await LocationService.withTimeout(promise, LOCATE_TIMEOUT_MS + 2000);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `currentLocation failed: ${(error as Error).message}`);
      return undefined;
    }
  }

  private static withTimeout<T>(target: Promise<T>, timeoutMs: number): Promise<T> {
    return new Promise<T>((resolve: (value: T) => void, reject: (reason: Error) => void) => {
      let settled: boolean = false;
      const timer: number = setTimeout(() => {
        if (!settled) {
          settled = true;
          reject(new Error('location timeout'));
        }
      }, timeoutMs);
      target.then((value: T) => {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          resolve(value);
        }
      }).catch((error: Error) => {
        if (!settled) {
          settled = true;
          clearTimeout(timer);
          reject(error);
        }
      });
    });
  }

  /** 坐标反查中文地址，失败时退化为「纬度,经度」 */
  private static async reverseGeocode(latitude: number, longitude: number): Promise<string> {
    try {
      const query: geoLocationManager.ReverseGeoCodeRequest = {
        latitude: latitude,
        longitude: longitude,
        maxItems: 1,
        locale: 'zh-CN'
      };
      const addresses: Array<geoLocationManager.GeoAddress> =
        await geoLocationManager.getAddressesFromLocation(query);
      if (addresses.length === 0) {
        return '';
      }
      const address: geoLocationManager.GeoAddress = addresses[0];
      const parts: string[] = [];
      // placeName 有时已包含完整地址，逐段拼接时需跳过已被覆盖的前缀，避免「浙江省台州市…」重复
      const push = (value: string | undefined): void => {
        if (value === undefined || value.length === 0) {
          return;
        }
        const joined: string = parts.join('');
        if (joined.length > 0 && joined.indexOf(value) >= 0) {
          return;
        }
        if (value.indexOf(joined) >= 0 && joined.length > 0) {
          parts.length = 0;
        }
        parts.push(value);
      };
      push(address.administrativeArea);
      push(address.locality);
      push(address.subLocality);
      push(address.roadName);
      push(address.placeName);
      return parts.join('');
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `reverseGeocode failed: ${(error as BusinessError).message}`);
      return '';
    }
  }

  /** 一步到位：拿地名。返回 null 表示定位不可用 */
  static async resolvePlace(): Promise<WatermarkPlace | null> {
    const location: geoLocationManager.Location | undefined = await LocationService.currentLocation();
    if (location === undefined) {
      return null;
    }
    const display: string = await LocationService.reverseGeocode(location.latitude, location.longitude);
    const place: WatermarkPlace = {
      text: display.length > 0 ? display :
        `${location.latitude.toFixed(4)}, ${location.longitude.toFixed(4)}`,
      latitude: location.latitude,
      longitude: location.longitude
    };
    return place;
  }

  /** 地名过长时截断，保证水印框不会越过画面 */
  static shorten(text: string, maxLength: number = 24): string {
    return text.length > maxLength ? `${text.substring(0, maxLength)}…` : text;
  }
}
