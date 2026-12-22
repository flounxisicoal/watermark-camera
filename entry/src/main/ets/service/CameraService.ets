import { camera } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'WcCameraService';

export type PhotoBufferCallback = (jpegBuffer: ArrayBuffer) => void;

const FLASH_MODE_SEQUENCE: camera.FlashMode[] = [
  camera.FlashMode.FLASH_MODE_CLOSE,
  camera.FlashMode.FLASH_MODE_AUTO,
  camera.FlashMode.FLASH_MODE_OPEN
];
const FLASH_MODE_LABELS: string[] = ['关', '自动', '开'];

function selectBestProfile(profiles: Array<camera.Profile>): camera.Profile {
  let bestWide: camera.Profile | null = null;
  let bestAny: camera.Profile = profiles[0];
  let bestWideArea: number = 0;
  let bestAnyArea: number = 0;
  for (let i = 0; i < profiles.length; i++) {
    const profile: camera.Profile = profiles[i];
    const area: number = profile.size.width * profile.size.height;
    if (area > bestAnyArea) {
      bestAnyArea = area;
      bestAny = profile;
    }
    const ratio: number = profile.size.width / profile.size.height;
    if (Math.abs(ratio - 16 / 9) < 0.06 && area > bestWideArea) {
      bestWideArea = area;
      bestWide = profile;
    }
  }
  return bestWide ? bestWide : bestAny;
}

export class CameraService {
  private cameraManager: camera.CameraManager | null = null;
  private cameraInput: camera.CameraInput | null = null;
  private previewOutput: camera.PreviewOutput | null = null;
  private photoOutput: camera.PhotoOutput | null = null;
  private photoSession: camera.PhotoSession | null = null;
  private context: common.UIAbilityContext | null = null;
  private surfaceId: string = '';
  private currentDevice: camera.CameraDevice | null = null;
  private photoCallback: PhotoBufferCallback | null = null;
  private flashModeIdx: number = 0;

  setPhotoCallback(callback: PhotoBufferCallback): void {
    this.photoCallback = callback;
  }

  getCurrentPosition(): camera.CameraPosition {
    if (this.currentDevice) {
      return this.currentDevice.cameraPosition;
    }
    return camera.CameraPosition.CAMERA_POSITION_BACK;
  }

  isFrontCamera(): boolean {
    return this.getCurrentPosition() === camera.CameraPosition.CAMERA_POSITION_FRONT;
  }

  async openCamera(context: common.UIAbilityContext, surfaceId: string): Promise<boolean> {
    this.context = context;
    this.surfaceId = surfaceId;
    const position: camera.CameraPosition = this.currentDevice
      ? this.currentDevice.cameraPosition : camera.CameraPosition.CAMERA_POSITION_BACK;
    return await this.setupSession(position);
  }

  async switchCamera(): Promise<boolean> {
    if (!this.context || this.surfaceId.length === 0) {
      return false;
    }
    const target: camera.CameraPosition = this.getCurrentPosition() === camera.CameraPosition.CAMERA_POSITION_BACK
      ? camera.CameraPosition.CAMERA_POSITION_FRONT : camera.CameraPosition.CAMERA_POSITION_BACK;
    await this.releaseSession();
    return await this.setupSession(target);
  }

  private async setupSession(position: camera.CameraPosition): Promise<boolean> {
    try {
      if (!this.cameraManager) {
        this.cameraManager = camera.getCameraManager(this.context);
      }
      if (!this.cameraManager) {
        hilog.error(DOMAIN, TAG, 'getCameraManager failed');
        return false;
      }
      const devices: Array<camera.CameraDevice> = this.cameraManager.getSupportedCameras();
      if (!devices || devices.length === 0) {
        hilog.error(DOMAIN, TAG, 'no camera device');
        return false;
      }
      let target: camera.CameraDevice | null = null;
      for (let i = 0; i < devices.length; i++) {
        if (devices[i].cameraPosition === position) {
          target = devices[i];
          break;
        }
      }
      if (!target) {
        target = devices[0];
      }
      this.currentDevice = target;

      this.cameraInput = this.cameraManager.createCameraInput(target);
      if (!this.cameraInput) {
        hilog.error(DOMAIN, TAG, 'createCameraInput failed');
        return false;
      }
      this.cameraInput.on('error', target, (error: BusinessError) => {
        hilog.error(DOMAIN, TAG, `cameraInput error code: ${error.code}`);
      });
      await this.cameraInput.open();

      const outputCap: camera.CameraOutputCapability =
        this.cameraManager.getSupportedOutputCapability(target, camera.SceneMode.NORMAL_PHOTO);
      if (!outputCap || !outputCap.previewProfiles || outputCap.previewProfiles.length === 0 ||
        !outputCap.photoProfiles || outputCap.photoProfiles.length === 0) {
        hilog.error(DOMAIN, TAG, 'no supported output capability');
        return false;
      }

      this.previewOutput = this.cameraManager.createPreviewOutput(
        selectBestProfile(outputCap.previewProfiles), this.surfaceId);
      this.photoOutput = this.cameraManager.createPhotoOutput(
        selectBestProfile(outputCap.photoProfiles));
      if (!this.previewOutput || !this.photoOutput) {
        hilog.error(DOMAIN, TAG, 'create output failed');
        return false;
      }
      this.registerPhotoAvailable();

      this.photoSession = this.cameraManager.createSession(camera.SceneMode.NORMAL_PHOTO) as camera.PhotoSession;
      this.photoSession.on('error', (error: BusinessError) => {
        hilog.error(DOMAIN, TAG, `session error code: ${error.code}`);
      });

      this.photoSession.beginConfig();
      this.photoSession.addInput(this.cameraInput);
      this.photoSession.addOutput(this.previewOutput);
      this.photoSession.addOutput(this.photoOutput);
      await this.photoSession.commitConfig();
      await this.photoSession.start();

      if (this.photoSession.isFocusModeSupported(camera.FocusMode.FOCUS_MODE_CONTINUOUS_AUTO)) {
        this.photoSession.setFocusMode(camera.FocusMode.FOCUS_MODE_CONTINUOUS_AUTO);
      }
      this.flashModeIdx = 0;
      if (this.photoSession.hasFlash() &&
        this.photoSession.isFlashModeSupported(camera.FlashMode.FLASH_MODE_CLOSE)) {
        this.photoSession.setFlashMode(camera.FlashMode.FLASH_MODE_CLOSE);
      }
      hilog.info(DOMAIN, TAG, 'camera session started');
      return true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `setupSession failed, code: ${err.code}, message: ${err.message}`);
      return false;
    }
  }

  private registerPhotoAvailable(): void {
    if (!this.photoOutput) {
      return;
    }
    this.photoOutput.on('photoAvailable', (err: BusinessError, photo: camera.Photo) => {
      if (err && err.code !== 0) {
        hilog.error(DOMAIN, TAG, `photoAvailable error code: ${err.code}`);
        return;
      }
      if (!photo || !photo.main) {
        hilog.error(DOMAIN, TAG, 'photo or photo.main is null');
        return;
      }
      const imageObj: image.Image = photo.main;
      imageObj.getComponent(image.ComponentType.JPEG, (errCode: BusinessError, component: image.Component) => {
        if (errCode && errCode.code !== 0) {
          hilog.error(DOMAIN, TAG, `getComponent failed, code: ${errCode.code}`);
          imageObj.release();
          return;
        }
        if (component && component.byteBuffer) {
          const buffer: ArrayBuffer = component.byteBuffer.slice(0);
          if (this.photoCallback) {
            this.photoCallback(buffer);
          }
        } else {
          hilog.error(DOMAIN, TAG, 'byteBuffer is null');
        }
        imageObj.release();
      });
    });
  }

  async takePhoto(): Promise<boolean> {
    if (!this.photoOutput) {
      hilog.error(DOMAIN, TAG, 'takePhoto: camera not ready');
      return false;
    }
    try {
      const setting: camera.PhotoCaptureSetting = {
        quality: camera.QualityLevel.QUALITY_LEVEL_HIGH,
        rotation: this.photoOutput.getPhotoRotation()
      };
      await this.photoOutput.capture(setting);
      return true;
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `capture failed, code: ${err.code}, message: ${err.message}`);
      return false;
    }
  }

  setNextFlashMode(): string {
    if (!this.photoSession || !this.photoSession.hasFlash()) {
      return '关';
    }
    this.flashModeIdx = (this.flashModeIdx + 1) % FLASH_MODE_SEQUENCE.length;
    const mode: camera.FlashMode = FLASH_MODE_SEQUENCE[this.flashModeIdx];
    if (this.photoSession.isFlashModeSupported(mode)) {
      this.photoSession.setFlashMode(mode);
      return FLASH_MODE_LABELS[this.flashModeIdx];
    }
    this.flashModeIdx = 0;
    return '关';
  }

  getZoomRange(): Array<number> {
    if (!this.photoSession) {
      return [1, 1];
    }
    try {
      return this.photoSession.getZoomRatioRange();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `getZoomRange failed: ${(error as BusinessError).message}`);
      return [1, 1];
    }
  }

  setZoomRatio(ratio: number): void {
    if (!this.photoSession) {
      return;
    }
    try {
      this.photoSession.setZoomRatio(ratio);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `setZoomRatio failed: ${(error as BusinessError).message}`);
    }
  }

  private async releaseSession(): Promise<void> {
    try {
      if (this.photoSession) {
        await this.photoSession.stop();
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `stop session failed: ${(error as BusinessError).message}`);
    }
    try {
      if (this.previewOutput) {
        await this.previewOutput.release();
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `release preview failed: ${(error as BusinessError).message}`);
    }
    try {
      if (this.photoOutput) {
        await this.photoOutput.release();
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `release photoOutput failed: ${(error as BusinessError).message}`);
    }
    try {
      if (this.photoSession) {
        await this.photoSession.release();
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `release session failed: ${(error as BusinessError).message}`);
    }
    try {
      if (this.cameraInput) {
        await this.cameraInput.close();
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `close cameraInput failed: ${(error as BusinessError).message}`);
    }
    this.photoSession = null;
    this.previewOutput = null;
    this.photoOutput = null;
    this.cameraInput = null;
  }

  async release(): Promise<void> {
    await this.releaseSession();
    this.cameraManager = null;
    this.photoCallback = null;
  }
}
