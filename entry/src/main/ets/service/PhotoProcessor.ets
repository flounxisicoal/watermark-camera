import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { taskpool } from '@kit.ArkTS';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileUri } from '@kit.CoreFileKit';

const DOMAIN: number = 0x0002;
const TAG: string = 'WcPhotoProcessor';

/** 沙箱内最多保留的成对原片数量，超出后从最旧的开始清理 */
const MAX_ARCHIVE_PAIRS: number = 120;

export interface ProcessedPhotoPaths {
  originalPath: string;
  markedPath: string;
  stamp: string;
}

export interface ArchivePair {
  stamp: string;
  markedPath: string;
  originalPath: string;
}

/** 水印样式名称，顺序即 styleIdx */
export const WATERMARK_STYLE_NAMES: Array<string> = ['经典', '简约', '描边', '强调', '卡片', '胶片'];

/** 读取机型信息，生成「HUAWEI · HarmonyOS xx」样式的机型水印文本 */
export function buildDeviceText(): string {
  try {
    const brand: string = deviceInfo.brand.charAt(0).toUpperCase() + deviceInfo.brand.slice(1);
    const model: string = deviceInfo.marketName.length > 0 ? deviceInfo.marketName : deviceInfo.productModel;
    const osName: string = deviceInfo.osFullName;
    const head: string = model.length > 0 ? `${brand} ${model}` : brand;
    return osName.length > 0 ? `${head} · ${osName}` : head;
  } catch (error) {
    hilog.warn(DOMAIN, TAG, `buildDeviceText failed: ${(error as BusinessError).message}`);
    return '';
  }
}

function writeJpegFileSync(filePath: string, buffer: ArrayBuffer): string {
  const file: fileIo.File = fileIo.openSync(filePath,
    fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  fileIo.writeSync(file.fd, buffer);
  fileIo.closeSync(file);
  return filePath;
}

/** 渲染带水印的成片（主线程兜底实现，与 taskpool 版本保持一致） */
async function renderWatermarkedFile(filesDir: string, jpegBuffer: ArrayBuffer,
  watermarkText: string, timestampText: string, deviceText: string, locationText: string,
  fileName: string,
  positionIdx: number, sizeScale: number, styleIdx: number, opacity: number): Promise<string> {
  const imageSource: image.ImageSource = image.createImageSource(jpegBuffer);
  const pixelMap: image.PixelMap = await imageSource.createPixelMap();
  const info: image.ImageInfo = await pixelMap.getImageInfo();
  const imgWidth: number = info.size.width;
  const imgHeight: number = info.size.height;

  const offScreenCanvas: OffscreenCanvas = new OffscreenCanvas(imgWidth, imgHeight);
  const offCtx: OffscreenCanvasRenderingContext2D =
    offScreenCanvas.getContext('2d', new RenderingContextSettings(true));
  offCtx.drawImage(pixelMap, 0, 0, imgWidth, imgHeight);

  const hasTimestamp: boolean = timestampText.length > 0;
  const hasWatermark: boolean = watermarkText.length > 0;
  const hasDevice: boolean = deviceText.length > 0;
  const hasLocation: boolean = locationText.length > 0;
  if (hasTimestamp || hasWatermark || hasDevice || hasLocation) {
    const base: number = Math.min(imgWidth, imgHeight);
    const fontSize: number = Math.max(12, Math.round(base * sizeScale));
    const deviceFontSize: number = Math.max(10, Math.round(fontSize * 0.68));
    const lineGap: number = Math.round(fontSize * 0.35);
    const padX: number = Math.round(fontSize * 0.7);
    const padY: number = Math.round(fontSize * 0.5);
    const margin: number = Math.round(fontSize * 0.9);
    const lineCount: number = (hasTimestamp ? 1 : 0) + (hasWatermark ? 1 : 0) + (hasDevice ? 1 : 0) +
      (hasLocation ? 1 : 0);

    offCtx.font = `${fontSize}px sans-serif`;
    offCtx.textAlign = 'left';
    offCtx.textBaseline = 'top';

    let maxTextWidth: number = 0;
    if (hasTimestamp) {
      maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(timestampText).width);
    }
    if (hasWatermark) {
      maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(watermarkText).width);
    }
    if (hasDevice) {
      offCtx.font = `${deviceFontSize}px sans-serif`;
      maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(deviceText).width);
      offCtx.font = `${fontSize}px sans-serif`;
    }
    if (hasLocation) {
      offCtx.font = `${deviceFontSize}px sans-serif`;
      maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(locationText).width);
      offCtx.font = `${fontSize}px sans-serif`;
    }

    const textWidth: number = maxTextWidth;
    const textHeight: number = (hasTimestamp ? fontSize : 0) + (hasWatermark ? fontSize : 0) +
      (hasDevice ? deviceFontSize : 0) + (hasLocation ? deviceFontSize : 0) + (lineCount - 1) * lineGap;

    const style: number = Math.min(Math.max(styleIdx, 0), 5);
    const boxed: boolean = style === 3 || style === 4 || style === 5;
    const accentBar: number = style === 3 ? Math.round(fontSize * 0.26) : 0;
    const boxPadX: number = boxed ? padX : 0;
    const boxPadY: number = boxed ? padY : 0;

    const boxWidth: number = textWidth + (boxPadX + accentBar) * 2;
    const boxHeight: number = textHeight + boxPadY * 2;

    const safePosition: number = Math.min(Math.max(positionIdx, 0), 8);
    const col: number = safePosition % 3;
    const rowIdx: number = Math.floor(safePosition / 3);
    let boxX: number = margin;
    if (col === 1) {
      boxX = Math.round((imgWidth - boxWidth) / 2);
    } else if (col === 2) {
      boxX = imgWidth - boxWidth - margin;
    }
    let boxY: number = margin;
    if (rowIdx === 1) {
      boxY = Math.round((imgHeight - boxHeight) / 2);
    } else if (rowIdx === 2) {
      boxY = imgHeight - boxHeight - margin;
    }
    if (boxX < margin) {
      boxX = margin;
    }
    if (boxY < margin) {
      boxY = margin;
    }

    const radius: number = Math.round(fontSize * (style === 5 ? 0.18 : 0.4));
    if (boxed) {
      const rr: number = Math.min(radius, Math.min(boxWidth, boxHeight) / 2);
      offCtx.beginPath();
      offCtx.moveTo(boxX + rr, boxY);
      offCtx.lineTo(boxX + boxWidth - rr, boxY);
      offCtx.arcTo(boxX + boxWidth, boxY, boxX + boxWidth, boxY + rr, rr);
      offCtx.lineTo(boxX + boxWidth, boxY + boxHeight - rr);
      offCtx.arcTo(boxX + boxWidth, boxY + boxHeight, boxX + boxWidth - rr, boxY + boxHeight, rr);
      offCtx.lineTo(boxX + rr, boxY + boxHeight);
      offCtx.arcTo(boxX, boxY + boxHeight, boxX, boxY + boxHeight - rr, rr);
      offCtx.lineTo(boxX, boxY + rr);
      offCtx.arcTo(boxX, boxY, boxX + rr, boxY, rr);
      offCtx.closePath();
      offCtx.globalAlpha = opacity;
      offCtx.fillStyle = style === 4 ? 'rgba(255, 255, 255, 0.92)' : (style === 5 ?
        'rgba(0, 0, 0, 0.72)' : 'rgba(0, 0, 0, 0.55)');
      offCtx.fill();
      if (style === 5) {
        offCtx.globalAlpha = opacity;
        offCtx.strokeStyle = 'rgba(255, 255, 255, 0.85)';
        offCtx.lineWidth = Math.max(1, Math.round(fontSize * 0.05));
        offCtx.stroke();
      }
      if (style === 3) {
        offCtx.globalAlpha = opacity;
        offCtx.fillStyle = '#0A84FF';
        offCtx.fillRect(boxX + padX * 0.6, boxY + padY, accentBar, boxHeight - padY * 2);
      }
      offCtx.globalAlpha = 1;
    }

    const textX: number = boxX + boxPadX + accentBar;
    const textY: number = boxY + boxPadY;
    const darkText: boolean = style === 4;

    offCtx.globalAlpha = opacity;
    offCtx.font = `${fontSize}px sans-serif`;
    offCtx.fillStyle = darkText ? '#111111' : '#FFFFFF';
    offCtx.strokeStyle = darkText ? 'rgba(0, 0, 0, 0.18)' : 'rgba(0, 0, 0, 0.5)';
    offCtx.lineWidth = Math.max(1, Math.round(fontSize * 0.08));
    offCtx.lineJoin = 'round';

    let cursorY: number = textY;
    if (hasTimestamp) {
      if (style === 2) {
        offCtx.strokeStyle = 'rgba(255, 255, 255, 0.95)';
        offCtx.lineWidth = Math.max(2, Math.round(fontSize * 0.1));
        offCtx.strokeText(timestampText, textX, cursorY);
      } else {
        if (style === 0) {
          offCtx.strokeText(timestampText, textX, cursorY);
        }
        offCtx.fillText(timestampText, textX, cursorY);
      }
      cursorY += fontSize + lineGap;
    }
    if (hasWatermark) {
      if (style === 2) {
        offCtx.strokeStyle = 'rgba(255, 255, 255, 0.95)';
        offCtx.lineWidth = Math.max(2, Math.round(fontSize * 0.1));
        offCtx.strokeText(watermarkText, textX, cursorY);
      } else {
        if (style === 0) {
          offCtx.strokeText(watermarkText, textX, cursorY);
        }
        offCtx.fillText(watermarkText, textX, cursorY);
      }
      cursorY += fontSize + lineGap;
    }
    if (hasDevice) {
      offCtx.font = `${deviceFontSize}px sans-serif`;
      offCtx.fillStyle = darkText ? 'rgba(0, 0, 0, 0.62)' : 'rgba(255, 255, 255, 0.86)';
      if (style === 2) {
        offCtx.strokeStyle = 'rgba(255, 255, 255, 0.8)';
        offCtx.lineWidth = Math.max(1, Math.round(deviceFontSize * 0.1));
        offCtx.strokeText(deviceText, textX, cursorY);
      } else {
        offCtx.fillText(deviceText, textX, cursorY);
      }
      cursorY += deviceFontSize + lineGap;
    }
    if (hasLocation) {
      offCtx.font = `${deviceFontSize}px sans-serif`;
      offCtx.fillStyle = darkText ? 'rgba(0, 0, 0, 0.62)' : 'rgba(255, 255, 255, 0.86)';
      if (style === 2) {
        offCtx.strokeStyle = 'rgba(255, 255, 255, 0.8)';
        offCtx.lineWidth = Math.max(1, Math.round(deviceFontSize * 0.1));
        offCtx.strokeText(locationText, textX, cursorY);
      } else {
        offCtx.fillText(locationText, textX, cursorY);
      }
    }
    offCtx.globalAlpha = 1;
  }

  const markedPixelMap: image.PixelMap = offCtx.getPixelMap(0, 0, imgWidth, imgHeight);
  const packer: image.ImagePacker = image.createImagePacker();
  const packOptions: image.PackingOption = { format: 'image/jpeg', quality: 90 };
  const markedBuffer: ArrayBuffer = await packer.packToData(markedPixelMap, packOptions);

  await packer.release();
  await markedPixelMap.release();
  await pixelMap.release();
  await imageSource.release();

  return writeJpegFileSync(`${filesDir}/${fileName}`, markedBuffer);
}

@Concurrent
async function processPhotoTask(filesDir: string, jpegBuffer: ArrayBuffer, hasMarked: boolean,
  watermarkText: string, timestampText: string, deviceText: string, locationText: string, stamp: number,
  positionIdx: number, sizeScale: number, styleIdx: number, opacity: number): Promise<Array<string>> {
  const originalDir: string = `${filesDir}/photos/original`;
  const markedDir: string = `${filesDir}/photos/marked`;
  try {
    if (!fileIo.accessSync(originalDir)) {
      fileIo.mkdirSync(originalDir);
    }
  } catch (error) {
    // 目录已存在或并发创建，忽略
  }
  try {
    if (!fileIo.accessSync(markedDir)) {
      fileIo.mkdirSync(markedDir);
    }
  } catch (error) {
    // 目录已存在或并发创建，忽略
  }

  const originalPath: string = `${originalDir}/${stamp}_original.jpg`;
  const originalFile: fileIo.File = fileIo.openSync(originalPath,
    fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  fileIo.writeSync(originalFile.fd, jpegBuffer);
  fileIo.closeSync(originalFile);

  let markedPath: string = '';
  if (hasMarked) {
    const imageSource: image.ImageSource = image.createImageSource(jpegBuffer);
    const pixelMap: image.PixelMap = await imageSource.createPixelMap();
    const info: image.ImageInfo = await pixelMap.getImageInfo();
    const imgWidth: number = info.size.width;
    const imgHeight: number = info.size.height;

    const offScreenCanvas: OffscreenCanvas = new OffscreenCanvas(imgWidth, imgHeight);
    const offCtx: OffscreenCanvasRenderingContext2D =
      offScreenCanvas.getContext('2d', new RenderingContextSettings(true));
    offCtx.drawImage(pixelMap, 0, 0, imgWidth, imgHeight);

    const hasTimestamp: boolean = timestampText.length > 0;
    const hasWatermark: boolean = watermarkText.length > 0;
    const hasDevice: boolean = deviceText.length > 0;
    const hasLocation: boolean = locationText.length > 0;
    if (hasTimestamp || hasWatermark || hasDevice || hasLocation) {
      const base: number = Math.min(imgWidth, imgHeight);
      const fontSize: number = Math.max(12, Math.round(base * sizeScale));
      const deviceFontSize: number = Math.max(10, Math.round(fontSize * 0.68));
      const lineGap: number = Math.round(fontSize * 0.35);
      const padX: number = Math.round(fontSize * 0.7);
      const padY: number = Math.round(fontSize * 0.5);
      const margin: number = Math.round(fontSize * 0.9);
      const lineCount: number = (hasTimestamp ? 1 : 0) + (hasWatermark ? 1 : 0) + (hasDevice ? 1 : 0) +
        (hasLocation ? 1 : 0);

      offCtx.font = `${fontSize}px sans-serif`;
      offCtx.textAlign = 'left';
      offCtx.textBaseline = 'top';

      let maxTextWidth: number = 0;
      if (hasTimestamp) {
        maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(timestampText).width);
      }
      if (hasWatermark) {
        maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(watermarkText).width);
      }
      if (hasDevice) {
        offCtx.font = `${deviceFontSize}px sans-serif`;
        maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(deviceText).width);
        offCtx.font = `${fontSize}px sans-serif`;
      }
      if (hasLocation) {
        offCtx.font = `${deviceFontSize}px sans-serif`;
        maxTextWidth = Math.max(maxTextWidth, offCtx.measureText(locationText).width);
        offCtx.font = `${fontSize}px sans-serif`;
      }

      const textWidth: number = maxTextWidth;
      const textHeight: number = (hasTimestamp ? fontSize : 0) + (hasWatermark ? fontSize : 0) +
        (hasDevice ? deviceFontSize : 0) + (hasLocation ? deviceFontSize : 0) + (lineCount - 1) * lineGap;

      const style: number = Math.min(Math.max(styleIdx, 0), 5);
      const boxed: boolean = style === 3 || style === 4 || style === 5;
      const accentBar: number = style === 3 ? Math.round(fontSize * 0.26) : 0;
      const boxPadX: number = boxed ? padX : 0;
      const boxPadY: number = boxed ? padY : 0;

      const boxWidth: number = textWidth + (boxPadX + accentBar) * 2;
      const boxHeight: number = textHeight + boxPadY * 2;

      const safePosition: number = Math.min(Math.max(positionIdx, 0), 8);
      const col: number = safePosition % 3;
      const rowIdx: number = Math.floor(safePosition / 3);
      let boxX: number = margin;
      if (col === 1) {
        boxX = Math.round((imgWidth - boxWidth) / 2);
      } else if (col === 2) {
        boxX = imgWidth - boxWidth - margin;
      }
      let boxY: number = margin;
      if (rowIdx === 1) {
        boxY = Math.round((imgHeight - boxHeight) / 2);
      } else if (rowIdx === 2) {
        boxY = imgHeight - boxHeight - margin;
      }
      if (boxX < margin) {
        boxX = margin;
      }
      if (boxY < margin) {
        boxY = margin;
      }

      const radius: number = Math.round(fontSize * (style === 5 ? 0.18 : 0.4));
      if (boxed) {
        const rr: number = Math.min(radius, Math.min(boxWidth, boxHeight) / 2);
        offCtx.beginPath();
        offCtx.moveTo(boxX + rr, boxY);
        offCtx.lineTo(boxX + boxWidth - rr, boxY);
        offCtx.arcTo(boxX + boxWidth, boxY, boxX + boxWidth, boxY + rr, rr);
        offCtx.lineTo(boxX + boxWidth, boxY + boxHeight - rr);
        offCtx.arcTo(boxX + boxWidth, boxY + boxHeight, boxX + boxWidth - rr, boxY + boxHeight, rr);
        offCtx.lineTo(boxX + rr, boxY + boxHeight);
        offCtx.arcTo(boxX, boxY + boxHeight, boxX, boxY + boxHeight - rr, rr);
        offCtx.lineTo(boxX, boxY + rr);
        offCtx.arcTo(boxX, boxY, boxX + rr, boxY, rr);
        offCtx.closePath();
        offCtx.globalAlpha = opacity;
        offCtx.fillStyle = style === 4 ? 'rgba(255, 255, 255, 0.92)' : (style === 5 ?
          'rgba(0, 0, 0, 0.72)' : 'rgba(0, 0, 0, 0.55)');
        offCtx.fill();
        if (style === 5) {
          offCtx.globalAlpha = opacity;
          offCtx.strokeStyle = 'rgba(255, 255, 255, 0.85)';
          offCtx.lineWidth = Math.max(1, Math.round(fontSize * 0.05));
          offCtx.stroke();
        }
        if (style === 3) {
          offCtx.globalAlpha = opacity;
          offCtx.fillStyle = '#0A84FF';
          offCtx.fillRect(boxX + padX * 0.6, boxY + padY, accentBar, boxHeight - padY * 2);
        }
        offCtx.globalAlpha = 1;
      }

      const textX: number = boxX + boxPadX + accentBar;
      const textY: number = boxY + boxPadY;
      const darkText: boolean = style === 4;

      offCtx.globalAlpha = opacity;
      offCtx.font = `${fontSize}px sans-serif`;
      offCtx.fillStyle = darkText ? '#111111' : '#FFFFFF';
      offCtx.strokeStyle = darkText ? 'rgba(0, 0, 0, 0.18)' : 'rgba(0, 0, 0, 0.5)';
      offCtx.lineWidth = Math.max(1, Math.round(fontSize * 0.08));
      offCtx.lineJoin = 'round';

      let cursorY: number = textY;
      if (hasTimestamp) {
        if (style === 2) {
          offCtx.strokeStyle = 'rgba(255, 255, 255, 0.95)';
          offCtx.lineWidth = Math.max(2, Math.round(fontSize * 0.1));
          offCtx.strokeText(timestampText, textX, cursorY);
        } else {
          if (style === 0) {
            offCtx.strokeText(timestampText, textX, cursorY);
          }
          offCtx.fillText(timestampText, textX, cursorY);
        }
        cursorY += fontSize + lineGap;
      }
      if (hasWatermark) {
        if (style === 2) {
          offCtx.strokeStyle = 'rgba(255, 255, 255, 0.95)';
          offCtx.lineWidth = Math.max(2, Math.round(fontSize * 0.1));
          offCtx.strokeText(watermarkText, textX, cursorY);
        } else {
          if (style === 0) {
            offCtx.strokeText(watermarkText, textX, cursorY);
          }
          offCtx.fillText(watermarkText, textX, cursorY);
        }
        cursorY += fontSize + lineGap;
      }
      if (hasDevice) {
        offCtx.font = `${deviceFontSize}px sans-serif`;
        offCtx.fillStyle = darkText ? 'rgba(0, 0, 0, 0.62)' : 'rgba(255, 255, 255, 0.86)';
        if (style === 2) {
          offCtx.strokeStyle = 'rgba(255, 255, 255, 0.8)';
          offCtx.lineWidth = Math.max(1, Math.round(deviceFontSize * 0.1));
          offCtx.strokeText(deviceText, textX, cursorY);
        } else {
          offCtx.fillText(deviceText, textX, cursorY);
        }
        cursorY += deviceFontSize + lineGap;
      }
      if (hasLocation) {
        offCtx.font = `${deviceFontSize}px sans-serif`;
        offCtx.fillStyle = darkText ? 'rgba(0, 0, 0, 0.62)' : 'rgba(255, 255, 255, 0.86)';
        if (style === 2) {
          offCtx.strokeStyle = 'rgba(255, 255, 255, 0.8)';
          offCtx.lineWidth = Math.max(1, Math.round(deviceFontSize * 0.1));
          offCtx.strokeText(locationText, textX, cursorY);
        } else {
          offCtx.fillText(locationText, textX, cursorY);
        }
      }
      offCtx.globalAlpha = 1;
    }

    const markedPixelMap: image.PixelMap = offCtx.getPixelMap(0, 0, imgWidth, imgHeight);
    const packer: image.ImagePacker = image.createImagePacker();
    const packOptions: image.PackingOption = { format: 'image/jpeg', quality: 90 };
    const markedBuffer: ArrayBuffer = await packer.packToData(markedPixelMap, packOptions);

    await packer.release();
    await markedPixelMap.release();
    await pixelMap.release();
    await imageSource.release();

    markedPath = `${markedDir}/${stamp}_marked.jpg`;
    const markedFile: fileIo.File = fileIo.openSync(markedPath,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    fileIo.writeSync(markedFile.fd, markedBuffer);
    fileIo.closeSync(markedFile);
  }
  return [originalPath, markedPath, `${stamp}`];
}

export class PhotoProcessor {
  static async processPhoto(context: common.UIAbilityContext, jpegBuffer: ArrayBuffer,
    watermarkText: string, timestampText: string, deviceText: string, locationText: string, stamp: number,
    positionIdx: number, sizeScale: number, styleIdx: number, opacity: number): Promise<ProcessedPhotoPaths> {
    const filesDir: string = context.filesDir;
    const hasMarked: boolean = watermarkText.length > 0 || timestampText.length > 0 ||
      deviceText.length > 0 || locationText.length > 0;
    try {
      // taskpool 传输会转移 ArrayBuffer 所有权，主线程回退分支将拿到已 detach 的 buffer，
      // 因此传入副本，保留原始 buffer 供回退使用。
      const poolBuffer: ArrayBuffer = jpegBuffer.slice(0);
      const task: taskpool.Task = new taskpool.Task(processPhotoTask, filesDir, poolBuffer,
        hasMarked, watermarkText, timestampText, deviceText, locationText, stamp, positionIdx, sizeScale,
        styleIdx, opacity);
      const paths: Array<string> = await taskpool.execute(task) as Array<string>;
      const result: ProcessedPhotoPaths = {
        originalPath: paths[0],
        markedPath: paths[1],
        stamp: paths[2]
      };
      return result;
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(DOMAIN, TAG,
        `taskpool process failed, fallback to main thread, code: ${err.code} msg: ${err.message}`);
      const originalDir: string = `${filesDir}/photos/original`;
      const markedDir: string = `${filesDir}/photos/marked`;
      PhotoProcessor.ensureDir(originalDir);
      PhotoProcessor.ensureDir(markedDir);
      const originalPath: string = writeJpegFileSync(`${originalDir}/${stamp}_original.jpg`, jpegBuffer);
      let markedPath: string = '';
      if (hasMarked) {
        try {
          markedPath = await renderWatermarkedFile(markedDir, jpegBuffer, watermarkText, timestampText,
            deviceText, locationText, `${stamp}_marked.jpg`, positionIdx, sizeScale, styleIdx, opacity);
        } catch (innerError) {
          hilog.error(DOMAIN, TAG, `render watermark failed: ${(innerError as BusinessError).message}`);
        }
      }
      const fallback: ProcessedPhotoPaths = {
        originalPath: originalPath,
        markedPath: markedPath,
        stamp: `${stamp}`
      };
      return fallback;
    }
  }

  static ensureDir(dir: string): void {
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `ensureDir failed: ${(error as BusinessError).message}`);
    }
  }

  static deleteSandboxFile(filePath: string): void {
    if (filePath.length === 0) {
      return;
    }
    try {
      if (fileIo.accessSync(filePath)) {
        fileIo.unlinkSync(filePath);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `delete file failed: ${(error as BusinessError).message}`);
    }
  }

  /** 检查照片是否自带系统（机型）水印：读取 EXIF 中的华为相机 XMAGE 水印标记 */
  static async hasSystemWatermark(jpegBuffer: ArrayBuffer): Promise<boolean> {
    try {
      const source: image.ImageSource = image.createImageSource(jpegBuffer);
      const metadata: image.ImageMetadata = await source.readImageMetadataByType(
        [image.MetadataType.EXIF_METADATA]);
      await source.release();
      const huawei: image.MakerNoteHuaweiMetadata | undefined = metadata.makerNoteHuaweiMetadata;
      if (huawei === undefined) {
        return false;
      }
      const mode: number | undefined = huawei.xmageWatermarkMode;
      return mode !== undefined && mode > 0;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `hasSystemWatermark failed: ${(error as BusinessError).message}`);
      return false;
    }
  }

  /** 沙箱归档目录，原片与带水印成对保存，供「还原无水印原片」使用 */
  static originalDir(context: common.UIAbilityContext): string {
    return `${context.filesDir}/photos/original`;
  }

  static markedDir(context: common.UIAbilityContext): string {
    return `${context.filesDir}/photos/marked`;
  }

  /** 列出仍成对存在的归档照片，按时间倒序 */
  static listArchivePairs(context: common.UIAbilityContext): Array<ArchivePair> {
    const pairs: Array<ArchivePair> = [];
    try {
      const markedDir: string = PhotoProcessor.markedDir(context);
      const originalDir: string = PhotoProcessor.originalDir(context);
      if (!fileIo.accessSync(markedDir)) {
        return pairs;
      }
      const names: Array<string> = fileIo.listFileSync(markedDir);
      for (let i = 0; i < names.length; i++) {
        const name: string = names[i];
        if (!name.endsWith('_marked.jpg')) {
          continue;
        }
        const stamp: string = name.substring(0, name.length - '_marked.jpg'.length);
        const originalPath: string = `${originalDir}/${stamp}_original.jpg`;
        if (!fileIo.accessSync(originalPath)) {
          continue;
        }
        const item: ArchivePair = {
          stamp: stamp,
          markedPath: `${markedDir}/${name}`,
          originalPath: originalPath
        };
        pairs.push(item);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `listArchivePairs failed: ${(error as BusinessError).message}`);
    }
    pairs.sort((a: ArchivePair, b: ArchivePair) => Number(b.stamp) - Number(a.stamp));
    return pairs;
  }

  /** 只保留最近 MAX_ARCHIVE_PAIRS 组成对照片，其余删除 */
  static pruneArchive(context: common.UIAbilityContext): void {
    try {
      const pairs: Array<ArchivePair> = PhotoProcessor.listArchivePairs(context);
      for (let i = MAX_ARCHIVE_PAIRS; i < pairs.length; i++) {
        PhotoProcessor.deleteSandboxFile(pairs[i].markedPath);
        PhotoProcessor.deleteSandboxFile(pairs[i].originalPath);
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, `pruneArchive failed: ${(error as BusinessError).message}`);
    }
  }

  /** 把无水印原片还原到相册：直接从归档复制一份新的副本 */
  static async restoreOriginal(context: common.UIAbilityContext, originalPath: string): Promise<string> {
    if (!fileIo.accessSync(originalPath)) {
      return '';
    }
    const restoreDir: string = `${context.filesDir}/photos/restored`;
    PhotoProcessor.ensureDir(restoreDir);
    const target: string = `${restoreDir}/WC_restored_${Date.now()}.jpg`;
    try {
      fileIo.copyFileSync(originalPath, target);
      return target;
    } catch (error) {
      hilog.error(DOMAIN, TAG, `restoreOriginal failed: ${(error as BusinessError).message}`);
      return '';
    }
  }

  static async saveToGallery(context: common.UIAbilityContext, filePaths: Array<string>): Promise<number> {
    const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(context);
    let savedCount: number = 0;
    for (let i = 0; i < filePaths.length; i++) {
      const path: string = filePaths[i];
      if (path.length === 0) {
        continue;
      }
      try {
        const fileUriStr: string = fileUri.getUriFromPath(path);
        const request: photoAccessHelper.MediaAssetChangeRequest =
          photoAccessHelper.MediaAssetChangeRequest.createImageAssetRequest(context, fileUriStr);
        await helper.applyChanges(request);
        savedCount++;
      } catch (error) {
        const err = error as BusinessError;
        hilog.error(DOMAIN, TAG, `saveToGallery failed, path: ${path}, code: ${err.code}, message: ${err.message}`);
      }
    }
    return savedCount;
  }
}
