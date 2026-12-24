import { common } from '@kit.AbilityKit';
import { abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window, display } from '@kit.ArkUI';
import { camera } from '@kit.CameraKit';
import { fileIo } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { cameraPicker } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { preferences } from '@kit.ArkData';
import { CameraService } from '../service/CameraService';
import { LocationService, WatermarkPlace } from '../service/LocationService';
import {
  ArchivePair,
  WATERMARK_STYLE_NAMES,
  PhotoProcessor,
  ProcessedPhotoPaths,
  buildDeviceText
} from '../service/PhotoProcessor';

const DOMAIN: number = 0x0000;
const TAG: string = 'WcIndexPage';

/** 水印字号相对画面短边的比例范围（无量纲，0.025 ~ 0.10） */
const WM_FONT_MIN: number = 0.025;
const WM_FONT_MAX: number = 0.10;
/** 水印字号滑杆的中间值（0~100） */
const WM_FONT_SLIDER_MAX: number = 100;
/** 水印位置：在「留白安全区」内滑杆取的相对位置（0~1） */
const WM_POS_MIN: number = 0.0;
const WM_POS_MAX: number = 1.0;
/** 画布内水印安全区（预览层）内边距 */
const WM_CANVAS_PADDING: number = 12;
const WM_STYLE_LABELS: Array<string> = WATERMARK_STYLE_NAMES;
const WM_OPACITY_STEPS: number[] = [0.6, 0.75, 0.9, 1.0];
const WM_OPACITY_LABELS: string[] = ['淡', '中', '浓', '实'];
const AUTH_WINDOW_MS: number = 60000;
/** 连续点击「自定义时间戳」多少次后重新弹出密码设置 */
const PASSWORD_REVEAL_TAPS: number = 8;
/** 时间戳密码与锁定时长的持久化存储名 */
const PREF_STORE: string = 'wc_settings';
const PREF_KEY_PASSWORD: string = 'timestamp_password';
const PREF_KEY_LOCKED_TEXT: string = 'locked_timestamp';
/** 自定义时间戳合法格式：YYYY-MM-DD HH:mm:ss */
const TIMESTAMP_PATTERN: RegExp = new RegExp('^(\\d{4})-(\\d{2})-(\\d{2}) (\\d{2}):(\\d{2}):(\\d{2})$');
function pad2(num: number): string {
  return num < 10 ? `0${num}` : `${num}`;
}

function formatDateTime(date: Date): string {
  return `${date.getFullYear()}-${pad2(date.getMonth() + 1)}-${pad2(date.getDate())} ` +
    `${pad2(date.getHours())}:${pad2(date.getMinutes())}:${pad2(date.getSeconds())}`;
}

function isValidTimestamp(text: string): boolean {
  return TIMESTAMP_PATTERN.test(text.trim());
}

@Entry
@Component
struct Index {
  @State cameraReady: boolean = false;
  @State permissionGranted: boolean = false;
  @State permissionDenied: boolean = false;
  @State addTimestamp: boolean = true;
  @State addWatermark: boolean = true;
  @State watermarkInput: string = '水印相机';
  @State processing: boolean = false;
  @State pendingSave: boolean = false;
  @State pendingPreviewPath: string = '';
  @State pendingHasMarked: boolean = false;
  @State frontCamera: boolean = false;
  @State statusMsg: string = '';
  @State flashLabel: string = '关';
  @State zoomLabel: string = '1.0x';
  @State topSafePadding: number = 0;
  @State bottomSafePadding: number = 0;
  // ArkUI 只支持一个 bindSheet：用 sheetKind 决定内容（0=样式面板，1=还原面板）
  @State sheetVisible: boolean = false;
  @State sheetKind: number = 0;
  @State stylePanelVisible: boolean = false;
  @State restorePanelVisible: boolean = false;
  /** 水印归一化位置（0~1，在留白安全区内无极定位） */
  @State wmPosX: number = WM_POS_MAX;
  @State wmPosY: number = WM_POS_MAX;
  /** 水印字号相对画面短边的比例（0.025~0.10 连续可调） */
  @State wmFontScale: number = 0.05;
  @State wmStyleIdx: number = 0;
  @State wmOpacityIdx: number = 2;
  @State previewTimeText: string = '';
  @State previewWidthVp: number = 360;
  /** 水印预览层的实际尺寸与水印块尺寸（vp），用于把归一化坐标换算成像素位置 */
  @State wmLayerW: number = 0;
  @State wmLayerH: number = 0;
  @State wmBlockW: number = 0;
  @State wmBlockH: number = 0;
  @State autoSave: boolean = true;
  @State sysCamera: boolean = false;
  @State sysWatermark: boolean = false;
  @State customTimestampOn: boolean = false;
  @State customTimestampText: string = '';
  @State timestampPassword: string = '';
  @State passwordDialogVisible: boolean = false;
  @State dialogPassword: string = '';
  @State dialogPasswordConfirm: string = '';
  @State toggleTapCount: number = 0;
  @State archivePairs: Array<ArchivePair> = [];
  @State archiveBusy: boolean = false;
  @State locationOn: boolean = false;
  @State locationText: string = '';
  @State locating: boolean = false;

  private cameraService: CameraService = new CameraService();
  private xComponentController: XComponentController = new XComponentController();
  private surfaceId: string = '';
  private cameraStarting: boolean = false;
  private backgroundReleased: boolean = false;
  private originalPath: string = '';
  private markedPath: string = '';
  private lastAuthTime: number = 0;
  private currentZoom: number = 1;
  private pinchBaseZoom: number = 1;
  private photoBufferReceived: boolean = false;
  private albumGranted: boolean = false;
  private deviceTextCache: string = '';
  private clockTimer: number = -1;
  private locationGranted: boolean = false;

  aboutToAppear(): void {
    this.setupSafeAreaPadding();
    this.setupPreviewConstants();
    this.deviceTextCache = buildDeviceText();
    this.requestCameraPermission();
    this.loadSettings();
    this.clockTimer = setInterval(() => {
      if (!this.customTimestampOn) {
        this.previewTimeText = formatDateTime(new Date());
      }
    }, 1000);
  }

  /** 读取持久化的时间戳密码与锁定时间 */
  private async loadSettings(): Promise<void> {
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const store: preferences.Preferences = await preferences.getPreferences(context, PREF_STORE);
      this.timestampPassword = await store.get(PREF_KEY_PASSWORD, '') as string;
      const locked: string = await store.get(PREF_KEY_LOCKED_TEXT, '') as string;
      if (locked.length > 0 && isValidTimestamp(locked)) {
        this.customTimestampText = locked;
        this.customTimestampOn = true;
        this.previewTimeText = locked;
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `loadSettings failed: ${(error as BusinessError).message}`);
    }
  }

  /** 持久化时间戳密码与锁定状态 */
  private async saveSettings(): Promise<void> {
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const store: preferences.Preferences = await preferences.getPreferences(context, PREF_STORE);
      await store.put(PREF_KEY_PASSWORD, this.timestampPassword);
      await store.put(PREF_KEY_LOCKED_TEXT, this.customTimestampOn ? this.customTimestampText.trim() : '');
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `saveSettings failed: ${(error as BusinessError).message}`);
    }
  }

  /**
   * 拦截系统返回：包括导航条返回键，以及从屏幕左/右边缘向中间滑动的返回手势。
   * 有弹层时只关闭最上层，不退出应用；没有弹层时交还系统默认行为（回到桌面/上一个应用）。
   */
  onBackPress(): boolean {
    if (this.passwordDialogVisible) {
      this.passwordDialogVisible = false;
      this.dialogPassword = '';
      this.dialogPasswordConfirm = '';
      return true;
    }
    if (this.sheetVisible) {
      this.closeSheet();
      return true;
    }
    return false;
  }

  /** 关闭底部面板（样式 / 还原）并复位蒙层 */
  private closeSheet(): void {
    this.sheetVisible = false;
    this.stylePanelVisible = false;
    this.restorePanelVisible = false;
  }

  aboutToDisappear(): void {
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.cameraService.release();
  }

  onPageShow(): void {
    // 从桌面/相册选择器/系统相机切回时，自动续接预览，避免需要手动刷新
    if (this.permissionGranted) {
      this.previewTimeText = formatDateTime(new Date());
    }
    if (!this.permissionGranted || this.surfaceId.length === 0 || this.cameraReady) {
      this.backgroundReleased = false;
      return;
    }
    this.backgroundReleased = false;
    this.reconnectAfterBackground();
  }

  onPageHide(): void {
    this.backgroundReleased = true;
    this.cameraReady = false;
    this.cameraStarting = false;
    this.cameraService.release();
  }

  private async reconnectAfterBackground(): Promise<void> {
    if (!this.permissionGranted || this.surfaceId.length === 0 || this.cameraReady) {
      return;
    }
    await this.cameraService.release();
    this.cameraStarting = false;
    const ok: boolean = await this.openCameraWithRetry();
    this.cameraReady = ok;
    this.frontCamera = ok && this.cameraService.isFrontCamera();
    if (!ok) {
      this.statusMsg = '相机启动失败';
    } else {
      this.statusMsg = '';
      this.flashLabel = '关';
      this.resetZoomState();
    }
  }

  private async setupSafeAreaPadding(): Promise<void> {
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const mainWindow: window.Window = await window.getLastWindow(context);
      const systemAvoid: window.AvoidArea =
        await mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const navAvoid: window.AvoidArea =
        await mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      this.topSafePadding = this.getUIContext().px2vp(systemAvoid.topRect.height);
      this.bottomSafePadding = this.getUIContext().px2vp(navAvoid.bottomRect.height);
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `setupSafeAreaPadding failed, code: ${err.code}, message: ${err.message}`);
      this.topSafePadding = 38;
      this.bottomSafePadding = 24;
    }
  }

  private setupPreviewConstants(): void {
    this.previewTimeText = formatDateTime(new Date());
    try {
      const displayInfo: display.Display = display.getDefaultDisplaySync();
      const ui: UIContext = this.getUIContext();
      const widthVp: number = ui.px2vp(displayInfo.width);
      const heightVp: number = ui.px2vp(displayInfo.height);
      this.previewWidthVp = Math.min(widthVp, heightVp);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `getDisplay failed: ${(error as BusinessError).message}`);
      this.previewWidthVp = 360;
    }
  }

  /** 水印字号（vp）：与成片一致的「画面短边 × 字号比例」 */
  private wmFontVp(): number {
    return this.previewWidthVp * this.wmFontScale;
  }

  /** 水印安全留白（vp），对应成片里的 fontSize * 0.9 */
  private wmMarginVp(): number {
    return this.wmFontVp() * 0.9;
  }

  /** 水印预览层中可自由移动的栅格宽度（vp） */
  private wmFreeW(): number {
    return Math.max(0, this.wmLayerW - this.wmBlockW - this.wmMarginVp() * 2);
  }

  /** 水印预览层中可自由移动的栅格高度（vp） */
  private wmFreeH(): number {
    const safeTop: number = this.topSafePadding + 96;
    const safeBottom: number = this.bottomSafePadding + 200;
    const usable: number = Math.max(0, this.wmLayerH - safeTop - safeBottom);
    return Math.max(0, usable - this.wmBlockH - this.wmMarginVp() * 2);
  }

  /** 水印块左上角 X（vp），与成片使用同一套归一化坐标 */
  private wmLeftVp(): number {
    return this.wmMarginVp() + this.wmPosX * this.wmFreeW();
  }

  /** 水印块左上角 Y（vp） */
  private wmTopVp(): number {
    return this.topSafePadding + 96 + this.wmMarginVp() + this.wmPosY * this.wmFreeH();
  }

  private fontScaleToSlider(scale: number): number {
    return (scale - WM_FONT_MIN) / (WM_FONT_MAX - WM_FONT_MIN) * WM_FONT_SLIDER_MAX;
  }

  private sliderToFontScale(value: number): number {
    const ratio: number = Math.min(Math.max(value, 0), WM_FONT_SLIDER_MAX) / WM_FONT_SLIDER_MAX;
    return WM_FONT_MIN + ratio * (WM_FONT_MAX - WM_FONT_MIN);
  }

  /** 水印预览层：与成片一致的字号、留白与归一化定位 */
  @Builder
  watermarkPreviewLayer() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: 4 }) {
        if (this.addTimestamp) {
          Text(this.previewTimeText)
            .fontSize(this.wmFontVp())
            .fontColor(this.wmStyleIdx === 4 ? '#111111' : 'rgba(255, 255, 255, 0.92)')
            .backgroundColor(this.wmStyleIdx >= 3 ? 'rgba(0, 0, 0, 0.35)' : Color.Transparent)
            .padding(this.wmStyleIdx >= 3 ? { left: 6, right: 6, top: 3, bottom: 3 } : 0)
            .borderRadius(this.wmStyleIdx === 4 ? 4 : 8)
            .textShadow({
              radius: 2,
              color: 'rgba(0, 0, 0, 0.6)',
              offsetX: 1,
              offsetY: 1
            })
        }
        if (this.addWatermark && this.watermarkInput.trim().length > 0) {
          Text(this.watermarkInput.trim())
            .fontSize(this.wmFontVp())
            .fontColor(this.wmStyleIdx === 4 ? '#111111' : 'rgba(255, 255, 255, 0.92)')
            .backgroundColor(this.wmStyleIdx >= 3 ? 'rgba(0, 0, 0, 0.35)' : Color.Transparent)
            .padding(this.wmStyleIdx >= 3 ? { left: 6, right: 6, top: 3, bottom: 3 } : 0)
            .borderRadius(this.wmStyleIdx === 4 ? 4 : 8)
            .textShadow({
              radius: 2,
              color: 'rgba(0, 0, 0, 0.6)',
              offsetX: 1,
              offsetY: 1
            })
        }
        if (this.sysWatermark && !this.sysCamera) {
          Text(this.deviceTextCache)
            .fontSize(this.wmFontVp() * 0.68)
            .fontColor(this.wmStyleIdx === 4 ? 'rgba(0, 0, 0, 0.62)' : 'rgba(255, 255, 255, 0.86)')
            .textShadow({
              radius: 2,
              color: 'rgba(0, 0, 0, 0.6)',
              offsetX: 1,
              offsetY: 1
            })
        }
        if (this.locationOn && this.locationText.length > 0) {
          Text(this.locationText)
            .fontSize(this.wmFontVp() * 0.68)
            .fontColor(this.wmStyleIdx === 4 ? 'rgba(0, 0, 0, 0.62)' : 'rgba(255, 255, 255, 0.86)')
            .textShadow({
              radius: 2,
              color: 'rgba(0, 0, 0, 0.6)',
              offsetX: 1,
              offsetY: 1
            })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .onAreaChange((_oldArea: Area, newArea: Area) => {
        this.wmBlockW = Number(newArea.width);
        this.wmBlockH = Number(newArea.height);
      })
      .position({ x: this.wmLeftVp(), y: this.wmTopVp() })
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      this.wmLayerW = Number(newArea.width);
      this.wmLayerH = Number(newArea.height);
    })
    .hitTestBehavior(HitTestMode.None)
  }

  private async requestCameraPermission(): Promise<void> {
    try {
      const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const permissions: Array<Permissions> = ['ohos.permission.CAMERA', 'ohos.permission.WRITE_IMAGEVIDEO'];
      const result = await atManager.requestPermissionsFromUser(context, permissions);
      this.permissionGranted = result.authResults.length > 0 && result.authResults[0] === 0;
      this.albumGranted = result.authResults.length > 1 && result.authResults[1] === 0;
      if (!this.permissionGranted) {
        this.permissionDenied = true;
        this.statusMsg = '未获得相机权限，无法拍照';
        return;
      }
      await this.initCameraWhenReady();
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `request permission failed, code: ${err.code}, message: ${err.message}`);
      this.permissionDenied = true;
      this.statusMsg = '相机权限申请失败';
    }
  }

  private async initCameraWhenReady(): Promise<void> {
    if (this.cameraStarting || this.cameraReady || !this.permissionGranted || this.surfaceId.length === 0) {
      return;
    }
    this.cameraStarting = true;
    const ok: boolean = await this.openCameraWithRetry();
    this.cameraReady = ok;
    this.frontCamera = ok && this.cameraService.isFrontCamera();
    this.cameraStarting = false;
    if (!ok) {
      this.statusMsg = '相机启动失败';
    }
  }

  private async openCameraWithRetry(): Promise<boolean> {
    this.cameraService.setPhotoCallback((jpegBuffer: ArrayBuffer) => {
      this.handlePhotoBuffer(jpegBuffer);
    });
    const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let ok: boolean = await this.cameraService.openCamera(context, this.surfaceId);
    if (!ok) {
      await new Promise<void>((resolve: (value: void) => void) => {
        setTimeout(resolve, 1000);
      });
      ok = await this.cameraService.openCamera(context, this.surfaceId);
    }
    return ok;
  }

  private effectiveTimestamp(): string {
    if (this.customTimestampOn && this.timestampPassword.length > 0 &&
      isValidTimestamp(this.customTimestampText)) {
      return this.customTimestampText.trim();
    }
    return formatDateTime(new Date());
  }

  private async takePhoto(): Promise<void> {
    if (this.processing) {
      return;
    }
    if (!this.sysCamera && !this.cameraReady) {
      return;
    }
    if (this.pendingSave) {
      this.discardPending();
    }
    if (this.sysCamera) {
      await this.takePhotoWithSysCamera();
      return;
    }
    this.processing = true;
    this.photoBufferReceived = false;
    this.statusMsg = '正在拍照...';
    const ok: boolean = await this.cameraService.takePhoto();
    if (!ok) {
      this.processing = false;
      this.statusMsg = '拍照失败，请重试';
      return;
    }
    setTimeout(() => {
      if (this.processing && !this.photoBufferReceived) {
        this.processing = false;
        this.statusMsg = '拍照处理超时，请重试';
      }
    }, 8000);
  }

  private async handlePhotoBuffer(jpegBuffer: ArrayBuffer): Promise<void> {
    this.photoBufferReceived = true;
    await this.processAndSave(jpegBuffer);
  }

  /** 解码成片 -> 生成无水印原片与带水印照片 -> 自动写入相册 */
  private async processAndSave(jpegBuffer: ArrayBuffer): Promise<void> {
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const timestampText: string = this.addTimestamp ? this.effectiveTimestamp() : '';
      const stamp: number = Date.now();
      const watermarkText: string = this.addWatermark ? this.watermarkInput.trim() : '';
      // 系统相机已由系统在画面内烧录机型水印，应用内再画会重复，故仅在应用内相机时补渲染
      const deviceText: string = this.sysWatermark && !this.sysCamera ? this.deviceTextCache : '';
      const placeText: string = this.locationOn ? this.locationText : '';
      const outcome: ProcessedPhotoPaths = await PhotoProcessor.processPhoto(context, jpegBuffer,
        watermarkText, timestampText, deviceText, placeText, stamp, this.wmPosX, this.wmPosY,
        this.wmFontScale, this.wmStyleIdx, WM_OPACITY_STEPS[this.wmOpacityIdx]);
      this.originalPath = outcome.originalPath;
      this.markedPath = outcome.markedPath;

      this.pendingHasMarked = this.markedPath.length > 0;
      if (this.autoSave && (this.albumGranted || await this.requestAlbumPermission())) {
        const autoMsg: string = this.pendingHasMarked ? '已自动保存：原图 + 水印版' : '已自动保存：原图';
        this.statusMsg = '正在保存...';
        const saved: boolean = await this.savePhotos();
        if (saved) {
          this.resetPendingState();
          this.statusMsg = '';
          this.getUIContext().getPromptAction().showToast({ message: autoMsg });
          PhotoProcessor.pruneArchive(context);
          this.processing = false;
          return;
        }
      }
      this.pendingPreviewPath = this.markedPath.length > 0 ? this.markedPath : this.originalPath;
      this.pendingSave = true;
      this.statusMsg = '';
      PhotoProcessor.pruneArchive(context);
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `processAndSave failed, code: ${err.code}, message: ${err.message}`);
      this.discardPending();
      this.statusMsg = '照片处理失败，请重试';
    }
    this.processing = false;
  }

  /**
   * 系统相机成片导入：打开系统相册选择器，选中系统相机拍的成片（含 HDR / AI 优化）
   * 后走与普通拍照完全相同的处理流程，保存原片 + 水印片。
   *
   * 说明：不用 cameraPicker.pick()。系统相机只把成片写进媒体库，写入应用沙箱的
   * saveUri 会被静默忽略（resultCode 仍返回 0，文件 0 字节），且回传的 resultUri
   * 应用无读取授权。相册选择器会为选中的 URI 授予临时读取权限，是平台推荐的路径。
   */
  private async takePhotoWithSysCamera(): Promise<void> {
    this.processing = true;
    this.statusMsg = '正在打开系统相机…';
    const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const result: cameraPicker.PickerResult | null = await this.captureWithSystemCamera(context);
      if (result === null) {
        this.statusMsg = '';
        this.processing = false;
        return;
      }
      const buffer: ArrayBuffer | null = await this.readMediaJpegFromUri(context, result.resultUri);
      hilog.info(DOMAIN, TAG, `sys camera buffer=${buffer === null ? -1 : buffer.byteLength}`);
      if (buffer === null) {
        // 兜底：若系统相机写入的资源读不出来，退回相册选择器让用户手动挑选
        this.statusMsg = '请选择系统相机拍摄的照片…';
        const picked: ArrayBuffer | null = await this.pickJpegFromAlbum(context);
        if (picked === null) {
          this.statusMsg = '';
          this.processing = false;
          return;
        }
        await this.processAndSave(picked);
        return;
      }
      if (this.sysWatermark) {
        const hasSysMark: boolean = await PhotoProcessor.hasSystemWatermark(buffer);
        if (!hasSysMark) {
          this.getUIContext().getPromptAction().showToast({ message: '所选照片未带系统水印' });
        }
      }
      await this.processAndSave(buffer);
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `sys camera import failed, code: ${err.code}, message: ${err.message}`);
      this.statusMsg = '导入照片失败';
      this.processing = false;
    }
  }

  /**
   * 拉起系统相机拍摄。关键点：saveUri 必须是媒体库里的资源 URI，
   * 不能是应用沙箱路径（沙箱路径会被系统相机静默忽略，产出 0 字节文件）。
   * 先用 createAsset 在媒体库占一个位置，系统相机拍完就写进这个资源。
   */
  private async captureWithSystemCamera(context: common.UIAbilityContext): Promise<cameraPicker.PickerResult | null> {
    if (!(this.albumGranted || await this.requestAlbumPermission())) {
      this.getUIContext().getPromptAction().showToast({ message: '需要相册写入权限才能调用系统相机' });
      return null;
    }
    let saveUri: string = '';
    try {
      const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(context);
      saveUri = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, 'jpg');
      hilog.info(DOMAIN, TAG, `sys camera saveUri=${saveUri}`);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `createAsset failed: ${(error as BusinessError).message}`);
      return null;
    }
    const profile: cameraPicker.PickerProfile = {
      cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
      saveUri: saveUri
    };
    const result: cameraPicker.PickerResult =
      await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile);
    hilog.info(DOMAIN, TAG, `sys camera resultCode=${result.resultCode} uri=${result.resultUri}`);
    if (result.resultCode !== 0) {
      // 用户取消：删掉占位资源
      await this.deleteMediaUri(context, saveUri);
      return null;
    }
    if (result.resultUri.length === 0) {
      result.resultUri = saveUri;
    }
    return result;
  }

  /** 按媒体库 URI 读取原始 JPEG 字节；fd 的 stat 大小不可靠时退回解码路径 */
  private async readMediaJpegFromUri(context: common.UIAbilityContext, uri: string): Promise<ArrayBuffer | null> {
    if (uri.length === 0) {
      return null;
    }
    let src: fileIo.File | null = null;
    try {
      // createAsset 创建的资源应用只有写权限，READ_ONLY 会报 EPERM，用 READ_WRITE 打开才能读回
      src = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE);
      const statSize: number = fileIo.statSync(src.fd).size;
      if (statSize > 0) {
        const buffer: ArrayBuffer = new ArrayBuffer(statSize);
        const read: number = fileIo.readSync(src.fd, buffer);
        const head: Uint8Array = new Uint8Array(buffer, 0, 4);
        if (read > 0 && head[0] === 0xFF && head[1] === 0xD8) {
          hilog.info(DOMAIN, TAG, `sys camera read bytes=${read}`);
          return buffer;
        }
      }
      hilog.info(DOMAIN, TAG, `sys camera statSize=${statSize}, fallback to decode`);
      return await this.decodeViaFd(src.fd);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `readMediaJpegFromUri failed: ${(error as BusinessError).message}`);
      return null;
    } finally {
      if (src !== null) {
        try {
          fileIo.closeSync(src);
        } catch (error) {
          hilog.warn(DOMAIN, TAG, 'close media fd failed');
        }
      }
    }
  }

  /** 删除媒体库中由本应用创建的资源（用户取消拍摄时清理占位） */
  private async deleteMediaUri(context: common.UIAbilityContext, uri: string): Promise<void> {
    if (uri.length === 0) {
      return;
    }
    try {
      await photoAccessHelper.MediaAssetChangeRequest.deleteAssets(context, [uri]);
      hilog.info(DOMAIN, TAG, 'placeholder asset removed');
      hilog.info(DOMAIN, TAG, 'placeholder asset removed');
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `deleteMediaUri failed: ${(error as BusinessError).message}`);
    }
  }

  /** 读取沙箱内 JPEG 字节；文件为空或不存在时返回 null */
  private async readSandboxJpeg(path: string): Promise<ArrayBuffer | null> {
    try {
      if (!fileIo.accessSync(path)) {
        return null;
      }
      const size: number = fileIo.statSync(path).size;
      if (size <= 0) {
        return null;
      }
      const file: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const buffer: ArrayBuffer = new ArrayBuffer(size);
      fileIo.readSync(file.fd, buffer);
      fileIo.closeSync(file);
      return buffer;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `readSandboxJpeg failed: ${(error as BusinessError).message}`);
      return null;
    }
  }

  /** 通过相册选择器导入照片（选择器授予临时读取权限） */
  private async pickJpegFromAlbum(context: common.UIAbilityContext): Promise<ArrayBuffer | null> {
    try {
      const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const result: photoAccessHelper.PhotoSelectResult = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      });
      if (result.photoUris.length === 0) {
        return null;
      }
      const uri: string = result.photoUris[0];
      hilog.info(DOMAIN, TAG, `album uri=${uri}`);
      const src: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      try {
        const stat: fileIo.Stat = fileIo.statSync(src.fd);
        hilog.info(DOMAIN, TAG, `album fd=${src.fd} statSize=${stat.size}`);
        if (stat.size > 0) {
          const buffer: ArrayBuffer = new ArrayBuffer(stat.size);
          const read: number = fileIo.readSync(src.fd, buffer);
          const head: Uint8Array = new Uint8Array(buffer, 0, Math.min(4, stat.size));
          hilog.info(DOMAIN, TAG,
            `album readSync=${read} head=${head[0]},${head[1]},${head[2]},${head[3]}`);
          if (read > 0 && head[0] === 0xFF && head[1] === 0xD8) {
            return buffer;
          }
        }
        // 统计大小不可靠时，按 fd 交给 ImageSource 解码后重编码
        return await this.decodeViaFd(src.fd);
      } finally {
        fileIo.closeSync(src);
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `pickJpegFromAlbum failed: ${(error as BusinessError).message}`);
      return null;
    }
  }

  /** 从已打开的 fd 解码图像并重新编码为 JPEG 字节 */
  private async decodeViaFd(fd: number): Promise<ArrayBuffer | null> {
    let imageSource: image.ImageSource | null = null;
    let pixelMap: image.PixelMap | null = null;
    let packer: image.ImagePacker | null = null;
    try {
      const imgSource: image.ImageSource | undefined = image.createImageSource(fd);
      if (imgSource === undefined || imgSource === null) {
        hilog.error(DOMAIN, TAG, 'createImageSource(fd) returned null');
        return null;
      }
      imageSource = imgSource;
      pixelMap = await imageSource.createPixelMap({ desiredPixelFormat: image.PixelMapFormat.RGBA_8888 });
      packer = image.createImagePacker();
      const packed: ArrayBuffer = await packer.packToData(pixelMap,
        { format: 'image/jpeg', quality: 98 });
      hilog.info(DOMAIN, TAG, `album import via ImageSource bytes=${packed.byteLength}`);
      return packed;
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `decodeViaImageSource failed: ${err.code} ${err.message}`);
      return null;
    } finally {
      try {
        if (packer !== null) {
          await packer.release();
        }
        if (pixelMap !== null) {
          await pixelMap.release();
        }
        if (imageSource !== null) {
          await imageSource.release();
        }
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'release image resources failed');
      }
    }
  }

  private async reopenCamera(): Promise<void> {
    if (this.surfaceId.length === 0 || !this.permissionGranted) {
      return;
    }
    this.cameraReady = await this.openCameraWithRetry();
    this.frontCamera = this.cameraReady && this.cameraService.isFrontCamera();
  }

  private async requestAlbumPermission(): Promise<boolean> {
    try {
      const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const permissions: Array<Permissions> = ['ohos.permission.WRITE_IMAGEVIDEO'];
      const result = await abilityAccessCtrl.createAtManager()
        .requestPermissionsFromUser(context, permissions);
      this.albumGranted = result.authResults.length > 0 && result.authResults[0] === 0;
      return this.albumGranted;
    } catch (error) {
      hilog.error(DOMAIN, TAG, `requestAlbumPermission failed: ${(error as BusinessError).message}`);
      return false;
    }
  }

  /** 开启位置水印：申请权限并取一次地名 */
  private async toggleLocation(): Promise<void> {
    if (this.locating) {
      return;
    }
    if (this.locationOn) {
      this.locationOn = false;
      this.getUIContext().getPromptAction().showToast({ message: '已关闭位置水印' });
      return;
    }
    this.locating = true;
    const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      if (!this.locationGranted) {
        this.locationGranted = await LocationService.requestPermission(context);
      }
      if (!this.locationGranted) {
        this.getUIContext().getPromptAction().showToast({ message: '未获得定位权限，无法添加位置' });
        return;
      }
      this.statusMsg = '正在获取位置…';
      const place: WatermarkPlace | null = await LocationService.resolvePlace();
      if (place === null) {
        this.getUIContext().getPromptAction().showToast({ message: '定位失败，请检查定位开关' });
        return;
      }
      this.locationText = LocationService.shorten(place.text);
      this.locationOn = true;
      this.getUIContext().getPromptAction().showToast({ message: `位置：${this.locationText}` });
    } finally {
      this.locating = false;
      this.statusMsg = '';
    }
  }

  private async switchCamera(): Promise<void> {
    if (!this.cameraReady || this.cameraStarting) {
      return;
    }
    if (this.processing && !this.photoBufferReceived) {
      this.processing = false;
      this.statusMsg = '';
    }
    this.cameraReady = false;
    this.cameraStarting = true;
    const ok: boolean = await this.cameraService.switchCamera();
    this.cameraReady = ok;
    this.cameraStarting = false;
    this.frontCamera = ok && this.cameraService.isFrontCamera();
    if (!ok) {
      this.statusMsg = '切换摄像头失败';
    } else {
      this.flashLabel = '关';
      this.resetZoomState();
    }
  }

  private resetZoomState(): void {
    this.currentZoom = 1;
    this.pinchBaseZoom = 1;
    this.zoomLabel = '1.0x';
  }

  private handlePinch(scale: number): void {
    const range: Array<number> = this.cameraService.getZoomRange();
    let target: number = this.pinchBaseZoom * scale;
    if (target < range[0]) {
      target = range[0];
    }
    if (target > range[1]) {
      target = range[1];
    }
    this.currentZoom = target;
    this.cameraService.setZoomRatio(target);
    this.zoomLabel = `${target.toFixed(1)}x`;
  }

  private discardPending(): void {
    PhotoProcessor.deleteSandboxFile(this.originalPath);
    PhotoProcessor.deleteSandboxFile(this.markedPath);
    this.resetPendingState();
  }

  private resetPendingState(): void {
    this.pendingSave = false;
    this.pendingPreviewPath = '';
    this.pendingHasMarked = false;
    this.originalPath = '';
    this.markedPath = '';
  }

  private async savePhotos(): Promise<boolean> {
    const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const paths: Array<string> = [this.originalPath];
    if (this.markedPath.length > 0) {
      paths.push(this.markedPath);
    }
    const savedCount: number = await PhotoProcessor.saveToGallery(context, paths);
    if (savedCount === paths.length) {
      return true;
    }
    return false;
  }

  private async savePending(): Promise<void> {
    const firstAuth: boolean = this.lastAuthTime === 0;
    const savedMsg: string = this.pendingHasMarked ? '已保存：原图 + 水印版' : '已保存：原图';
    const saved: boolean = await this.savePhotos();
    if (saved) {
      this.resetPendingState();
      const message: string = firstAuth ? `${savedMsg}，授权有效期内拍照将自动保存` : savedMsg;
      this.getUIContext().getPromptAction().showToast({ message });
    } else {
      this.getUIContext().getPromptAction().showToast({ message: '保存失败，请重试' });
    }
  }

  // ---------------- 自定义时间戳 + 密码 ----------------

  private onCustomTimestampTap(): void {
    this.toggleTapCount = this.toggleTapCount + 1;
    if (this.toggleTapCount >= PASSWORD_REVEAL_TAPS) {
      this.toggleTapCount = 0;
      this.dialogPassword = '';
      this.dialogPasswordConfirm = '';
      this.passwordDialogVisible = true;
      return;
    }
    if (!this.customTimestampOn) {
      if (this.timestampPassword.length === 0) {
        this.dialogPassword = '';
        this.dialogPasswordConfirm = '';
        this.passwordDialogVisible = true;
        this.getUIContext().getPromptAction().showToast({ message: '请先设置密码后再启用自定义时间戳' });
        return;
      }
      if (!isValidTimestamp(this.customTimestampText)) {
        this.customTimestampText = this.effectiveTimestamp();
      }
      this.customTimestampOn = true;
      this.previewTimeText = this.customTimestampText.trim();
      this.saveSettings();
      return;
    }
    this.customTimestampOn = false;
    this.previewTimeText = formatDateTime(new Date());
    this.saveSettings();
  }

  private confirmPassword(): void {
    const pwd: string = this.dialogPassword.trim();
    if (pwd.length < 4) {
      this.getUIContext().getPromptAction().showToast({ message: '密码至少 4 位' });
      return;
    }
    if (pwd !== this.dialogPasswordConfirm.trim()) {
      this.getUIContext().getPromptAction().showToast({ message: '两次输入的密码不一致' });
      return;
    }
    this.timestampPassword = pwd;
    this.passwordDialogVisible = false;
    this.dialogPassword = '';
    this.dialogPasswordConfirm = '';
    this.toggleTapCount = 0;
    this.saveSettings();
    this.getUIContext().getPromptAction().showToast({ message: '密码已设置，可启用自定义时间戳' });
  }

  private onCustomTimestampTextChange(value: string): void {
    this.customTimestampText = value;
    if (this.customTimestampOn && isValidTimestamp(value)) {
      this.previewTimeText = value.trim();
    }
  }

  // ---------------- 还原无水印原片 ----------------

  private openRestorePanel(): void {
    const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.archivePairs = PhotoProcessor.listArchivePairs(context);
    this.sheetKind = 1;
    this.restorePanelVisible = true;
    this.sheetVisible = true;
  }

  private async restorePair(pair: ArchivePair): Promise<void> {
    if (this.archiveBusy) {
      return;
    }
    this.archiveBusy = true;
    const context: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const restored: string = await PhotoProcessor.restoreOriginal(context, pair.originalPath);
      if (restored.length === 0) {
        this.getUIContext().getPromptAction().showToast({ message: '原片读取失败' });
        return;
      }
      if (this.autoSave && (this.albumGranted || await this.requestAlbumPermission())) {
        const saved: number = await PhotoProcessor.saveToGallery(context, [restored]);
        if (saved > 0) {
          PhotoProcessor.deleteSandboxFile(restored);
          this.getUIContext().getPromptAction().showToast({ message: '已还原无水印原片并存入相册' });
          this.restorePanelVisible = false;
          this.sheetVisible = false;
          return;
        }
      }
      this.pendingPreviewPath = restored;
      this.pendingSave = true;
      this.pendingHasMarked = false;
      this.originalPath = restored;
      this.markedPath = '';
      this.restorePanelVisible = false;
      this.sheetVisible = false;
      this.getUIContext().getPromptAction().showToast({ message: '已还原，请点保存写入相册' });
    } finally {
      this.archiveBusy = false;
    }
  }

  build() {
    Stack() {
      XComponent({ type: XComponentType.SURFACE, controller: this.xComponentController })
        .onLoad(() => {
          this.surfaceId = this.xComponentController.getXComponentSurfaceId();
          this.initCameraWhenReady();
        })
        .renderFit(RenderFit.RESIZE_CONTAIN)
        .width('100%')
        .height('100%')

      if (this.addTimestamp || (this.addWatermark && this.watermarkInput.trim().length > 0) ||
        (this.sysWatermark && !this.sysCamera) || (this.locationOn && this.locationText.length > 0)) {
        // 水印预览层：与成片使用同一套归一化坐标（留白安全区内无极定位）
        this.watermarkPreviewLayer()
      }

      Column() {
        Column() {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center, alignItems: ItemAlign.Center }) {
            Text('时间戳')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.addTimestamp ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.addTimestamp ? Color.White : 'rgba(255, 255, 255, 0.16)')
              .onClick(() => {
                this.addTimestamp = !this.addTimestamp;
              })

            Text('水印')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.addWatermark ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.addWatermark ? Color.White : 'rgba(255, 255, 255, 0.16)')
              .onClick(() => {
                this.addWatermark = !this.addWatermark;
              })

            Text('样式')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.sheetVisible && this.sheetKind === 0 ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.sheetVisible && this.sheetKind === 0 ?
                Color.White : 'rgba(255, 255, 255, 0.16)')
              .onClick(() => {
                if (this.addTimestamp || this.addWatermark) {
                  this.sheetKind = 0;
                  this.stylePanelVisible = true;
                  this.sheetVisible = true;
                } else {
                  this.getUIContext().getPromptAction().showToast({ message: '请先开启时间戳或水印' });
                }
              })

            Text(this.flashLabel === '关' ? '闪光' : `闪光 ${this.flashLabel}`)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.flashLabel === '关' ? Color.White : Color.Black)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.flashLabel === '关' ?
                'rgba(255, 255, 255, 0.16)' : Color.White)
              .onClick(() => {
                this.flashLabel = this.cameraService.setNextFlashMode();
              })

            Text(this.autoSave ? '自动存相册' : '手动保存')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.autoSave ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.autoSave ? Color.White : 'rgba(255, 255, 255, 0.16)')
              .onClick(() => {
                this.autoSave = !this.autoSave;
                this.getUIContext().getPromptAction().showToast({
                  message: this.autoSave ? '拍完自动存相册' : '拍完需手动点保存'
                });
              })

            Text('系统相机')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.sysCamera ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.sysCamera ? Color.White : 'rgba(255, 255, 255, 0.16)')
              .onClick(() => {
                this.sysCamera = !this.sysCamera;
                if (!this.sysCamera) {
                  this.sysWatermark = false;
                }
                this.getUIContext().getPromptAction().showToast({
                  message: this.sysCamera ? '拍照改为导入系统相机成片（HDR/AI 优化）' : '使用应用内相机'
                });
              })

            Text('系统水印')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.sysWatermark ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.sysWatermark ? Color.White : 'rgba(255, 255, 255, 0.16)')
              .onClick(() => {
                this.sysWatermark = !this.sysWatermark;
                let tip: string = '不加机型水印';
                if (this.sysWatermark) {
                  tip = this.sysCamera ?
                    '系统相机将烧录机型水印，请在其界面开启水印' : '由本应用在照片上绘制机型水印';
                }
                this.getUIContext().getPromptAction().showToast({ message: tip });
              })

            Text(this.customTimestampOn ? '时间锁定' : '自定义时间')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.customTimestampOn ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.customTimestampOn ?
                Color.White : 'rgba(255, 255, 255, 0.16)')
              .onClick(() => {
                this.onCustomTimestampTap();
              })

            Text(this.locating ? '定位中' : (this.locationOn ? '位置 ✓' : '位置'))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.locationOn ? Color.Black : Color.White)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .margin({ left: 4, right: 4, top: 4 })
              .borderRadius(15)
              .backgroundColor(this.locationOn ? Color.White : 'rgba(255, 255, 255, 0.16)')
              .opacity(this.locating ? 0.6 : 1)
              .onClick(() => {
                this.toggleLocation();
              })
          }
          .width('100%')
          .padding({ left: 10, right: 10 })
          .margin({ top: 2 })

          if (this.addWatermark) {
            TextInput({ text: this.watermarkInput, placeholder: '输入水印文字' })
              .onChange((value: string) => {
                this.watermarkInput = value;
              })
              .width('62%')
              .height(36)
              .fontSize(13)
              .fontColor(Color.White)
              .placeholderColor('rgba(255, 255, 255, 0.55)')
              .placeholderFont({ size: 13 })
              .caretColor(Color.White)
              .backgroundColor('rgba(0, 0, 0, 0.35)')
              .borderRadius(18)
              .padding({ left: 14, right: 14 })
              .margin({ top: 10 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ left: 12, right: 12 })

        Blank()

        Column() {
          Text(this.zoomLabel)
            .fontSize(12)
            .fontColor('rgba(255, 255, 255, 0.9)')
            .padding({ left: 12, right: 12, top: 4, bottom: 4 })
            .borderRadius(12)
            .backgroundColor('rgba(0, 0, 0, 0.45)')
            .margin({ bottom: 10 })

          if (this.statusMsg.length > 0) {
            Text(this.statusMsg)
              .fontColor(Color.White)
              .fontSize(13)
              .padding({ left: 14, right: 14, top: 6, bottom: 6 })
              .borderRadius(14)
              .backgroundColor('rgba(0, 0, 0, 0.55)')
              .margin({ bottom: 12 })
          }

          if (this.pendingSave) {
            Row({ space: 10 }) {
              Image(`file://${this.pendingPreviewPath}`)
                .width(36)
                .height(36)
                .borderRadius(8)
                .objectFit(ImageFit.Cover)

              Text(this.pendingHasMarked ? '待保存：原图 + 水印版' : '待保存：无水印原片')
                .fontSize(12)
                .fontColor(Color.White)
                .maxLines(1)
                .layoutWeight(1)

              Text('×')
                .fontSize(18)
                .fontColor(Color.White)
                .width(28)
                .height(28)
                .textAlign(TextAlign.Center)
                .borderRadius(14)
                .backgroundColor('rgba(255, 255, 255, 0.16)')
                .onClick(() => {
                  this.discardPending();
                })

              SaveButton({
                icon: SaveIconStyle.FULL_FILLED,
                buttonType: ButtonType.Capsule
              })
                .height(36)
                .onClick(async (event: ClickEvent, result: SaveButtonOnClickResult) => {
                  if (result === SaveButtonOnClickResult.SUCCESS) {
                    this.lastAuthTime = Date.now();
                    await this.savePending();
                  } else {
                    this.getUIContext().getPromptAction().showToast({ message: '未获得保存授权' });
                  }
                })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(24)
            .backgroundColor('rgba(0, 0, 0, 0.55)')
            .margin({ bottom: 12 })
          }

          Row() {
            Column() {
              Text('⇄')
                .fontSize(24)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White)
                .width(46)
                .height(46)
                .textAlign(TextAlign.Center)
                .borderRadius(23)
                .backgroundColor('rgba(255, 255, 255, 0.16)')
            }
            .layoutWeight(1)
            .onClick(() => {
              this.switchCamera();
            })

            Column() {
              Stack() {
                Circle()
                  .width(76)
                  .height(76)
                  .fill(Color.Transparent)
                  .stroke(Color.White)
                  .strokeWidth(4)
                Circle()
                  .width(this.processing ? 54 : 60)
                  .height(this.processing ? 54 : 60)
                  .fill(this.processing ? 'rgba(255, 255, 255, 0.55)' : Color.White)
              }
              .width(86)
              .height(86)
              .onClick(() => {
                this.takePhoto();
              })
            }
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)

            Column({ space: 4 }) {
              Text('还原')
                .fontSize(13)
                .fontColor(Color.White)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .borderRadius(14)
                .backgroundColor('rgba(255, 255, 255, 0.16)')
                .onClick(() => {
                  this.openRestorePanel();
                })

              Text(this.frontCamera ? '前置' : '后置')
                .fontSize(12)
                .fontColor('rgba(255, 255, 255, 0.85)')
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(14)
                .backgroundColor('rgba(255, 255, 255, 0.12)')
                .onClick(() => {
                  this.switchCamera();
                })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Center)
          }
          .width('100%')
          .height(96)

          Text('拍照')
            .fontSize(13)
            .fontColor(Color.White)
            .margin({ top: 4 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ left: 24, right: 24 })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .padding({
        top: this.topSafePadding + 12,
        bottom: this.bottomSafePadding + 20
      })
      .gesture(PinchGesture({ fingers: 2 })
        .onActionStart(() => {
          this.pinchBaseZoom = this.currentZoom;
        })
        .onActionUpdate((event: GestureEvent) => {
          this.handlePinch(event.scale);
        }))

      if (this.passwordDialogVisible) {
        Stack() {
          Column({ space: 14 }) {
            Text(this.timestampPassword.length > 0 ? '修改时间戳密码' : '设置时间戳密码')
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(Color.White)

            Text('自定义时间戳需要密码保护，密码至少 4 位；连续点击「自定义时间」8 次可重新打开此弹窗。')
              .fontSize(12)
              .fontColor('rgba(255, 255, 255, 0.65)')
              .width('100%')
              .maxLines(3)

            TextInput({ placeholder: '输入密码', text: this.dialogPassword })
              .type(InputType.Password)
              .onChange((value: string) => {
                this.dialogPassword = value;
              })
              .width('100%')
              .height(42)
              .fontSize(14)
              .fontColor(Color.White)
              .placeholderColor('rgba(255, 255, 255, 0.45)')
              .backgroundColor('rgba(255, 255, 255, 0.12)')
              .borderRadius(10)

            TextInput({ placeholder: '再次输入密码', text: this.dialogPasswordConfirm })
              .type(InputType.Password)
              .onChange((value: string) => {
                this.dialogPasswordConfirm = value;
              })
              .width('100%')
              .height(42)
              .fontSize(14)
              .fontColor(Color.White)
              .placeholderColor('rgba(255, 255, 255, 0.45)')
              .backgroundColor('rgba(255, 255, 255, 0.12)')
              .borderRadius(10)

            Row({ space: 12 }) {
              Text('取消')
                .fontSize(15)
                .fontColor(Color.White)
                .layoutWeight(1)
                .height(42)
                .textAlign(TextAlign.Center)
                .borderRadius(10)
                .backgroundColor('rgba(255, 255, 255, 0.14)')
                .onClick(() => {
                  this.passwordDialogVisible = false;
                  this.dialogPassword = '';
                  this.dialogPasswordConfirm = '';
                })

              Text('确定')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.Black)
                .layoutWeight(1)
                .height(42)
                .textAlign(TextAlign.Center)
                .borderRadius(10)
                .backgroundColor(Color.White)
                .onClick(() => {
                  this.confirmPassword();
                })
            }
            .width('100%')
            .margin({ top: 4 })
          }
          .width('82%')
          .padding({ left: 20, right: 20, top: 22, bottom: 20 })
          .borderRadius(18)
          .backgroundColor('#1C1C1E')
        }
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(0, 0, 0, 0.55)')
        .alignContent(Alignment.Center)
        .onClick(() => {
          // 阻止穿透
        })
      }

      if (this.sheetVisible) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('rgba(0, 0, 0, 0.45)')
          .onClick(() => {
            this.closeSheet();
          })
      }

      if (this.sheetVisible) {
        Column() {
          Column() {
            if (this.sheetKind === 0) {
              this.stylePanelBuilder()
            } else {
              this.restorePanelBuilder()
            }
          }
          .width('100%')
          .height('100%')
          .borderRadius({ topLeft: 20, topRight: 20 })
          .backgroundColor('#1C1C1E')
        }
        .width('100%')
        .height(this.sheetKind === 0 ? 560 : 520)
        .justifyContent(FlexAlign.End)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }

  @Builder
  Pill(label: string, active: boolean, action: () => void) {
    Text(label)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor(active ? Color.Black : Color.White)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .margin({ left: 4, right: 4, top: 4 })
      .borderRadius(15)
      .backgroundColor(active ? Color.White : 'rgba(255, 255, 255, 0.16)')
      .onClick(() => {
        action();
      })
  }

  @Builder
  sheetContent() {
    if (this.sheetKind === 0) {
      this.stylePanelBuilder()
    } else {
      this.restorePanelBuilder()
    }
  }

  @Builder
  unusedPill(label: string, active: boolean, action: () => void) {
    Text(label)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor(active ? Color.Black : Color.White)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .margin({ left: 4, right: 4, top: 4 })
      .borderRadius(15)
      .backgroundColor(active ? Color.White : 'rgba(255, 255, 255, 0.16)')
      .onClick(() => {
        action();
      })
  }

  @Builder
  stylePanelBuilder() {
    Scroll() {
      Column({ space: 14 }) {
        Text('水印设置')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .margin({ top: 8 })

        Text('样式')
          .fontSize(13)
          .fontColor('rgba(255, 255, 255, 0.6)')
          .alignSelf(ItemAlign.Start)
          .margin({ left: 4 })

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(WM_STYLE_LABELS, (label: string, idx: number) => {
            Text(label)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.wmStyleIdx === idx ? Color.Black : Color.White)
              .padding({ left: 18, right: 18, top: 8, bottom: 8 })
              .margin({ right: 10, bottom: 10 })
              .borderRadius(16)
              .backgroundColor(this.wmStyleIdx === idx ? Color.White : 'rgba(255, 255, 255, 0.10)')
              .border({
                width: 1,
                color: this.wmStyleIdx === idx ? Color.White : 'rgba(255, 255, 255, 0.25)'
              })
              .onClick(() => {
                this.wmStyleIdx = idx;
              })
          }, (label: string) => label)
        }

        Text('透明度')
          .fontSize(13)
          .fontColor('rgba(255, 255, 255, 0.6)')
          .alignSelf(ItemAlign.Start)
          .margin({ left: 4 })

        Row({ space: 12 }) {
          ForEach(WM_OPACITY_LABELS, (label: string, idx: number) => {
            Text(label)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.wmOpacityIdx === idx ? Color.Black : Color.White)
              .padding({ left: 20, right: 20, top: 8, bottom: 8 })
              .borderRadius(16)
              .backgroundColor(this.wmOpacityIdx === idx ? Color.White : 'rgba(255, 255, 255, 0.10)')
              .border({
                width: 1,
                color: this.wmOpacityIdx === idx ? Color.White : 'rgba(255, 255, 255, 0.25)'
              })
              .onClick(() => {
                this.wmOpacityIdx = idx;
              })
          }, (label: string) => label)
        }

        Row() {
          Text('位置 · 无极调节')
            .fontSize(13)
            .fontColor('rgba(255, 255, 255, 0.6)')
          Blank()
          Text(`X ${Math.round(this.wmPosX * 100)}%  Y ${Math.round(this.wmPosY * 100)}%`)
            .fontSize(12)
            .fontColor('rgba(255, 255, 255, 0.55)')
        }
        .width('100%')
        .padding({ left: 4, right: 4 })

        Column({ space: 2 }) {
          Row({ space: 10 }) {
            Text('左右')
              .fontSize(13)
              .fontColor('rgba(255, 255, 255, 0.75)')
              .width(32)
            Slider({ value: this.wmPosX * 100, min: 0, max: 100, step: 0.5, style: SliderStyle.InSet })
              .onChange((value: number) => {
                this.wmPosX = value / 100;
              })
              .selectedColor(Color.White)
              .trackColor('rgba(255, 255, 255, 0.22)')
              .blockColor(Color.White)
              .trackThickness(4)
              .layoutWeight(1)
          }
          .width('100%')

          Row({ space: 10 }) {
            Text('上下')
              .fontSize(13)
              .fontColor('rgba(255, 255, 255, 0.75)')
              .width(32)
            Slider({ value: this.wmPosY * 100, min: 0, max: 100, step: 0.5, style: SliderStyle.InSet })
              .onChange((value: number) => {
                this.wmPosY = value / 100;
              })
              .selectedColor(Color.White)
              .trackColor('rgba(255, 255, 255, 0.22)')
              .blockColor(Color.White)
              .trackThickness(4)
              .layoutWeight(1)
          }
          .width('100%')
        }
        .width('100%')

        Row() {
          Text('字号 · 无极调节')
            .fontSize(13)
            .fontColor('rgba(255, 255, 255, 0.6)')
          Blank()
          Text(`${Math.round(this.wmFontScale * 1000) / 10}% 画面短边`)
            .fontSize(12)
            .fontColor('rgba(255, 255, 255, 0.55)')
        }
        .width('100%')
        .padding({ left: 4, right: 4 })

        Slider({
          value: this.fontScaleToSlider(this.wmFontScale),
          min: 0,
          max: WM_FONT_SLIDER_MAX,
          step: 0.5,
          style: SliderStyle.InSet
        })
          .onChange((value: number) => {
            this.wmFontScale = this.sliderToFontScale(value);
          })
          .selectedColor(Color.White)
          .trackColor('rgba(255, 255, 255, 0.22)')
          .blockColor(Color.White)
          .trackThickness(4)
          .width('100%')

        Column({ space: 8 }) {
          Text('自定义时间戳')
            .fontSize(13)
            .fontColor('rgba(255, 255, 255, 0.6)')
            .alignSelf(ItemAlign.Start)
            .margin({ left: 4 })

          Row({ space: 10 }) {
            TextInput({ text: this.customTimestampText, placeholder: 'YYYY-MM-DD HH:mm:ss' })
              .onChange((value: string) => {
                this.onCustomTimestampTextChange(value);
              })
              .enabled(this.customTimestampOn)
              .layoutWeight(1)
              .height(38)
              .fontSize(13)
              .fontColor(this.customTimestampOn ? Color.White : 'rgba(255, 255, 255, 0.5)')
              .placeholderColor('rgba(255, 255, 255, 0.45)')
              .backgroundColor('rgba(255, 255, 255, 0.10)')
              .borderRadius(10)
              .padding({ left: 12, right: 12 })

            Text(this.customTimestampOn ? '关闭' : '启用')
              .fontSize(13)
              .fontColor(this.customTimestampOn ? Color.Black : Color.White)
              .padding({ left: 14, right: 14, top: 8, bottom: 8 })
              .borderRadius(14)
              .backgroundColor(this.customTimestampOn ? Color.White : 'rgba(255, 255, 255, 0.14)')
              .onClick(() => {
                this.onCustomTimestampTap();
              })
          }
          .width('100%')

          Row({ space: 10 }) {
            Text(this.timestampPassword.length > 0 ? '修改密码' : '设置密码')
              .fontSize(12)
              .fontColor('rgba(255, 255, 255, 0.75)')
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .borderRadius(12)
              .backgroundColor('rgba(255, 255, 255, 0.10)')
              .onClick(() => {
                this.dialogPassword = '';
                this.dialogPasswordConfirm = '';
                this.passwordDialogVisible = true;
              })

            Text(this.timestampPassword.length > 0 ? '已设密码' : '未设密码')
              .fontSize(12)
              .fontColor(this.timestampPassword.length > 0 ?
                'rgba(64, 200, 120, 0.95)' : 'rgba(255, 160, 80, 0.95)')
          }
          .alignSelf(ItemAlign.Start)
        }
        .width('100%')
        .margin({ top: 4, bottom: 30 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ left: 24, right: 24 })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
  }

  @Builder
  restorePanelBuilder() {
    Scroll() {
      Column({ space: 12 }) {
        Text('还原无水印原片')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .margin({ top: 8 })

        Text('本应用每次拍照都会在沙箱内成对保存「无水印原片」与「带水印成片」，选择一条记录即可把原片还原到相册。')
          .fontSize(12)
          .fontColor('rgba(255, 255, 255, 0.6)')
          .width('100%')
          .maxLines(3)

        if (this.archivePairs.length === 0) {
          Text('暂无可还原的记录，请先拍一张照片')
            .fontSize(13)
            .fontColor('rgba(255, 255, 255, 0.5)')
            .margin({ top: 30 })
        }

        ForEach(this.archivePairs, (pair: ArchivePair) => {
          Row({ space: 12 }) {
            Image(`file://${pair.markedPath}`)
              .width(54)
              .height(54)
              .borderRadius(8)
              .objectFit(ImageFit.Cover)

            Column({ space: 3 }) {
              Text(pair.stamp)
                .fontSize(12)
                .fontColor('rgba(255, 255, 255, 0.55)')
              Text('原片完好')
                .fontSize(13)
                .fontColor(Color.White)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text(this.archiveBusy ? '处理中' : '还原')
              .fontSize(13)
              .fontColor(Color.Black)
              .padding({ left: 16, right: 16, top: 7, bottom: 7 })
              .borderRadius(15)
              .backgroundColor(Color.White)
              .onClick(() => {
                this.restorePair(pair);
              })
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .borderRadius(12)
          .backgroundColor('rgba(255, 255, 255, 0.06)')
        }, (pair: ArchivePair) => pair.stamp)

        Blank().height(24)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ left: 20, right: 20 })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
  }
}
