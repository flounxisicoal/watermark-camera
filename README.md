# 鸿蒙水印相机 (HarmonyOS Watermark Camera)

HarmonyOS NEXT 拍照应用（ArkTS / Stage 模型 / API 26）：拍一张照，同时留下**带水印的成片**和**可随时还原的无水印原片**。

- 📷 **系统相机拍摄**：调用鸿蒙原生相机，拍完自动带上 HDR / AI 优化（长边最高 13312px），再回应用加水印
- ⚡ **快拍不等待**：拍完立刻释放相机，解码/绘制/编码交给后台队列
- 🎯 **自动对焦**：默认连续自动对焦，点预览任意位置即对焦
- 🔍 **缩放**：滑杆 + 双指捏合
- 🎨 **6 种水印样式**：经典 / 简约 / 描边 / 强调 / 卡片 / 胶片
- ✏️ **可改内容**：自定义文字、时间戳、机型、地理位置、字号、透明度
- 🔒 **时间锁**：设密码后可把时间戳固定成任意时间，只能凭密码更改
- 🖼 **原片还原**：沙箱内成对保存，随时导出无水印原片到相册

---

## ✅ 真机验证结果

在 HarmonyOS 真机（API 26）上安装运行，以下项目均已实测通过：

| 项目 | 结果 |
|------|------|
| 安装 / 启动 | 签名 HAP 安装成功，应用正常启动 |
| 相机预览 | 正常，前后置可切换 |
| 点击对焦 | 点击位置出现对焦圈，`setFocusPoint` + `FOCUS_MODE_AUTO` 生效 |
| 连续自动对焦 | 默认 `FOCUS_MODE_CONTINUOUS_AUTO` |
| 滑杆 / 双指缩放 | 倍率实时生效，滑杆与手势同步 |
| 水印样式 | 6 种样式逐一渲染正确，预览与成片一致 |
| 颜色 / 透明度 | 4 档透明度、按样式自动配色的文字与底衬 |
| 水印位置 | 无极调节：X / Y 滑杆连续定位，成片落点与预览一致 |
| 地理位置 | 反查地址并写入水印，关闭开关后只留时间戳 |
| 时间锁 | 设密码后可固定时间戳，密码错误无法修改 |
| 应用内拍照 | 原片 **3072×4096**、水印片 **3072×4096** 均保存成功 |
| 无水印原片 | 右下角干净，无任何水印 |
| 保存到相册 | 授权 `WRITE_IMAGEVIDEO` 后自动 / 手动保存成功 |
| 连拍 | 连续快拍 3 张共 **3.5s**，产出 6 个文件 |
| **系统相机拍摄** | 拉起原生相机 → 拍完回应用 → 原片 **2.7MB**、水印片 **7.7MB** 均落盘 |
| 系统相机画质 | 原生成片带 HDR / AI 优化，长边可达 13312px（1.7MB / 2.7MB 两张样张） |
| 原片还原 | 从归档还原无水印原片并写入相册成功 |

---

## 📸 效果预览

| 应用界面 | 水印设置 |
|----------|----------|
| ![应用界面](docs/app-ui.jpg) | ![水印设置](docs/watermark-settings.jpg) |

| 强调样式 · 左上 · 大字号 | 描边样式 · 居中 |
|--------------------------|------------------|
| ![强调样式](docs/watermark-accent.jpg) | ![描边样式](docs/watermark-outline.jpg) |

| 颜色 / 透明度 | 拖动到任意位置 |
|----------------|----------------|
| ![颜色透明度](docs/watermark-color-opacity.jpg) | ![拖动水印](docs/watermark-drag.jpg) |

| 经典 · 黑色文字（自动反色底衬） | 地理位置水印 |
|--------------------------------|--------------|
| ![经典黑字](docs/watermark-classic-black.jpg) | ![位置水印](docs/watermark-location.jpg) |

| 位置设置 | 对焦与缩放 |
|----------|------------|
| ![位置设置](docs/watermark-location-settings.jpg) | ![对焦缩放](docs/autofocus-zoom.jpg) |

| 成片示例 | 系统相机拍摄的成片（HDR / AI 优化） |
|----------|--------------------------------------|
| ![成片示例](docs/watermark-example.jpg) | ![系统相机成片](docs/watermark-syscam.jpg) |

> 所有示例照片均为 App 实际拍摄输出：原片保持无水印，水印照片的水印已烘进像素。

---

## 一、功能说明

| 功能 | 实现 |
|------|------|
| 相机预览 | `XComponent(SURFACE)` + CameraKit `PreviewOutput`（`service/CameraService.ets`） |
| 应用内拍照 | `PhotoOutput.capture()` → `photoAvailable` 回调取 JPEG 字节 |
| 系统相机拍摄 | `cameraPicker.pick()` + `saveUri` 指向媒体库资源（详见下文） |
| 自动对焦 | 启动即 `FOCUS_MODE_CONTINUOUS_AUTO`；点击预览 `setFocusPoint()` + `FOCUS_MODE_AUTO` |
| 缩放 | `getZoomRatioRange()` 取范围，`setZoomRatio()` 设置；滑杆与 `PinchGesture` 共用 |
| 闪光灯 | 顶栏循环切换 关 / 自动 / 开 |
| 水印样式 | 经典 / 简约 / 描边 / 强调 / 卡片 / 胶片（`WATERMARK_STYLE_NAMES`） |
| 水印位置 | 无极调节：X / Y 两条滑杆连续定位（0~100%） |
| 水印字号 | 无极调节：滑杆连续缩放（`WM_FONT_MIN = 0.025` ~ `WM_FONT_MAX = 0.10`，相对画面短边，步进 0.75‰） |
| 水印透明度 | 4 档：0.6 / 0.75 / 0.9 / 1.0 |
| 水印内容 | 自定义文字 + 时间戳 + 机型（`品牌 型号 · HarmonyOS xx`）+ 地理位置 |
| 时间锁 | 自定义时间戳需先设密码（≥4 位）；连续点击「自定义时间」8 次可重设密码 |
| 地理位置 | `geoLocationManager.getCurrentLocation()` + `getAddressesFromLocation()` 反查地址 |
| 成片渲染 | `OffscreenCanvas` 绘制原图 + 水印 → `ImagePacker.packToFile()` 直接写文件 |
| 原片还原 | 沙箱归档成对保存，可把原片副本还原到相册 |
| 归档清理 | 只保留最近 **120** 组成对照片，超出自动删除最旧的 |
| 返回手势 | 拦截系统返回（返回键 + 屏幕左/右边缘向中间滑动）：有弹层时只关闭最上层，不退出应用 |

### 保存位置

应用沙箱（无需存储权限，卸载应用后随应用删除）：

```
/data/storage/el2/base/haps/entry/files/photos/
├── original/    # 无水印原片（相机直出字节，未做任何绘制）
├── marked/      # 带水印成片
└── restored/    # 「还原原片」导出的副本
```

应用内分「原片 / 成片」两张缩略图展示，点 **保存** 才写入系统图库（开启「自动存相册」则跳过这一步）。

---

## 二、工程结构

```
watermark-camera/
├── AppScope/
│   ├── app.json5                          # bundleName: com.example.watermarkcamera
│   └── resources/base/
│       ├── element/string.json            # 应用名称
│       └── media/                         # 应用图标（layered_image.json + 前景/背景图）
├── entry/
│   ├── build-profile.json5
│   ├── hvigorfile.ts
│   ├── oh-package.json5
│   ├── obfuscation-rules.txt
│   └── src/main/
│       ├── module.json5                   # 权限、Ability、页面路由
│       ├── ets/
│       │   ├── entryability/EntryAbility.ets        # 应用入口
│       │   ├── entrybackupability/EntryBackupAbility.ets
│       │   ├── pages/Index.ets                      # 主页面：预览 / 拍照 / 设置 / 归档
│       │   └── service/
│       │       ├── CameraService.ets                # CameraKit 封装：预览、拍照、对焦、缩放、闪光灯
│       │       ├── PhotoProcessor.ets               # 水印渲染、成对落盘、归档、写相册
│       │       └── LocationService.ets              # 定位权限与地址反查
│       └── resources/base/
│           ├── element/{string,color,float}.json    # 文案、颜色、尺寸
│           ├── media/                               # 图标与启动图
│           └── profile/{main_pages,backup_config}.json
├── docs/                                  # 效果截图
├── build-profile.json5                    # API 26（target/compatible 均为 26.0.0）
├── hvigor/hvigor-config.json5
├── hvigorfile.ts
├── oh-package.json5
├── LICENSE                                # Apache-2.0
└── README.md
```

---

## 三、开发环境

| 组件 | 版本 |
|------|------|
| DevEco Studio | 26.0 |
| JDK | DevEco Studio 自带 `jbr` |
| HarmonyOS SDK | 26.0.0 / API 26 |
| hvigor | DevEco Studio 自带 |

其它电脑上：从[华为开发者联盟](https://developer.huawei.com/consumer/cn/)下载 DevEco Studio，再用 SDK Manager 安装 HarmonyOS NEXT SDK。

---

## 四、构建与运行

### 方式 A：DevEco Studio（推荐）

1. `File → Open` 打开本目录。
2. `File → Project Structure → Signing Configs` 勾选 **Automatically generate signature**（需登录华为账号）。
3. 手机开启开发者模式与 USB 调试（或启动模拟器），点击 ▶ **Run 'entry'**。

> 相机功能必须真机验证，模拟器通常没有可用摄像头。

### 方式 B：命令行构建（已验证）

```powershell
$base = "D:\huaweijdk\DEV\DevEco Studio"      # 按实际安装路径修改
$env:JAVA_HOME = "$base\jbr"
$env:DEVECO_SDK_HOME = "$base\sdk"
$env:PATH = "$base\tools\node;$base\tools\ohpm\bin;$base\jbr\bin;$env:PATH"

node "$base\tools\hvigor\bin\hvigorw.js" --mode module -p product=default assembleHap --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-signed.hap`。

> 仓库里的 `build-profile.json5` **不含签名配置**（`signingConfigs: []`），
> 因为签名证书与密码是每台机器私有的。直接 `assembleHap` 会得到未签名 HAP，
> 安装前请在 DevEco Studio 的 Signing Configs 里勾选自动签名，构建产物会变成 `entry-default-signed.hap`。

---

## 五、使用步骤

1. 首次启动允许 **相机权限**；用到位置水印时再允许 **定位权限**。
2. **对焦**：默认连续对焦；点预览任意位置，该点出现对焦圈并触发一次对焦。
3. **缩放**：拖底部滑杆或双指捏合，倍率实时显示。
4. **水印设置**（点底部 **水印** 按钮）：

   | 设置项 | 说明 |
   |--------|------|
   | 时间戳 | 开 / 关。带密码时可锁定为指定时间 |
   | 水印 | 开 / 关，下方输入框填自定义文字 |
   | 样式 | 经典 / 简约 / 描边 / 强调 / 卡片 / 胶片 |
   | 自动存相册 | 开：拍完自动写图库；关：需手动点 **保存** |
   | 系统相机 | 开：点拍照改为调用原生相机（HDR / AI 优化） |
   | 系统水印 | 开：由本应用绘制机型水印；系统相机模式下需在系统相机界面自行开启 |
   | 自定义时间 | 点开需先设密码，之后只能凭密码修改 |
   | 位置 | 定位并反查地址写入水印 |

   修改后点 **完成**，**下一次拍照**生效。
5. **无极调节**：在「样式」面板里拖动「位置 · 无极调节」的左右 / 上下两条滑杆，水印会连续移动（连续拖动）；拖动「字号 · 无极调节」滑杆可连续缩放字号（2.5%~10% 画面短边）。预览上的水印位置与字号实时跟随，拍照后成片落点与预览一致。
6. 点 **拍照**：应用内相机直接拍；开了 **系统相机** 则拉起原生相机，拍完点确认自动回应用继续处理。
7. 成片与原片成对落盘，底部显示缩略图；点 **相册** 手动保存，或点 **还原** 打开归档列表导出无水印原片。
8. 点 **切换** 前后置；切换后缩放回到 1.0x 并重新连续对焦。

---

## 六、关键实现

### 系统相机通路

让拍照走原生相机，拿到系统 HDR / AI 优化后的成片，再回应用加水印。核心约束只有一条：

> **`PickerProfile.saveUri` 必须是「媒体库资源 URI」，不能是应用沙箱路径。**

写沙箱路径时系统相机**静默忽略**：`resultCode` 依然返回 `0`，但目标文件永远 0 字节。
正确做法是先向媒体库申请一个空资源，再把它的 URI 交给系统相机：

```ts
// 1. 在媒体库占位（需要 WRITE_IMAGEVIDEO 权限）
const uri = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, 'jpg');

// 2. 把媒体库 URI 交给系统相机
const profile: cameraPicker.PickerProfile = {
  cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
  saveUri: uri
};
const result = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile);

// 3. 用户在系统相机里取消 → 删掉占位资源，避免留下空照片
if (result.resultCode !== 0) { /* MediaAssetChangeRequest.deleteAssets(context, [uri]) */ }
```

读回字节时还有两点必须注意：

```ts
// 必须 READ_WRITE：对 createAsset 造出来的资源，READ_ONLY 直接抛 "Operation not permitted"
const file = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE);
const size = fileIo.statSync(file.fd).size;   // 按 fd 取大小
const buf = new ArrayBuffer(size);
fileIo.readSync(file.fd, buf);
```

再校验 JPEG 魔数（`0xFF 0xD8`），通过后送进 `PhotoProcessor.processPhoto()`。实测原片 2 688 254 字节、水印片 7 735 901 字节，均正常落盘。

若系统相机写入的资源读不出来，会自动退回 **相册选择器**（`PhotoViewPicker.select()`）让用户手动挑一张——两个入口最终都汇到同一条处理流水线。

**为什么比应用内相机更划算**：系统相机走多帧合成，成片长边可达 **13312px**（应用内相机同设备为 4096px），
体积 1.7~2.7MB 却包含更宽的动态范围；代价是会跳转到系统相机界面、多一次点击确认。

### 快拍的三个关键点

1. **拍完立刻释放**：回调里把 JPEG 字节 `slice()` 复制出来就 `release()` 相机，不等解码。
2. **后台流水线**：`PhotoProcessor.processPhoto()` 走 taskpool，主线程只负责把结果写回 UI。
3. **直接写文件**：`ImagePacker.packToFile(pixelMap, fd, { format: 'image/jpeg', quality: 90 })`
   直接落盘，省掉一次「编码到内存 ArrayBuffer → 再写文件」的拷贝。

> ⚠️ taskpool 会**转移** `ArrayBuffer` 所有权。传给子线程的 buffer 必须在主线程留一份副本
> （`jpegBuffer.slice(0)`），否则 fallback 到主线程渲染时拿到的已是 detach 状态，
> `image.createImageSource()` 会返回 `undefined`。

顺带一个必须注意的点：`fileIo.statSync(fd).size` 对**空文件**返回 0，
所以入口处一律先校验 size 与 JPEG 魔数，避免把 0 字节文件当照片处理。

### 水印为什么不可去除？

`PhotoProcessor` 用离屏画布把水印**绘制进像素数据**，再重新编码为 JPEG，
保存后的文件本身包含水印像素，不是可关闭的 UI 叠加层。

### 原片为什么没有水印？

原片直接写相机输出的 JPEG 字节，**不经过任何画布绘制**，与相机直出一致。
系统相机模式下，机型水印由系统在拍摄时烧录到画面，应用不再重复绘制。

### 水印样式

| 样式 | 效果 |
|------|------|
| 经典 | 半透明底衬（按文字色自动反色）+ 自定义颜色文字 |
| 简约 | 无底衬，自定义颜色文字 + 对比色投影 |
| 描边 | 自定义颜色填充 + 对比色描边，适合复杂背景 |
| 强调 | 所选颜色底衬 + 自动黑 / 白粗体文字 |
| 卡片 | 半透明卡片底 + 圆角内边距，信息成块 |
| 胶片 | 深色底 + 等宽风格排版 |

位置为归一化坐标 `posX / posY`（0~1），表示水印块在「画面减去水印自身尺寸与安全留白」后的自由栅格内的相对位置，因此 0% / 100% 分别对齐左上 / 右下；
字号为归一化比例 `sizeScale`（0.025~0.10 相对画面短边），双端渲染（taskpool 与主线程回退）使用同一套定位与字号算法。地址过长时自动缩小字号，保证一行不超出画面。

### 时间锁

自定义时间戳必须配密码：密码 ≥ 4 位、两次输入一致才生效，之后只能凭密码修改。
密码与锁定状态存在 `Preferences` 里，重启不丢；连续点击「自定义时间」8 次可重新打开密码弹窗。

### 权限

| 权限 | 用途 | 授予方式 |
|------|------|----------|
| `ohos.permission.CAMERA` | 预览与拍照 | 运行时弹窗 |
| `ohos.permission.APPROXIMATELY_LOCATION` | 模糊定位 | 运行时弹窗 |
| `ohos.permission.LOCATION` | 精确定位（地址解析） | 运行时弹窗 |
| `ohos.permission.WRITE_IMAGEVIDEO` | 写相册 / 系统相机的 `createAsset` | 运行时弹窗 |

沙箱内保存原片与成片**不需要**任何存储权限。

---

## 七、常见问题

| 问题 | 处理 |
|------|------|
| 预览黑屏 | 确认相机权限；确认 `surfaceId` 在 `XComponent.onLoad` 后获取 |
| 拍照无反应 | 查看 `capture` 回调错误码；确认会话已 `commitConfig()` / `start()` |
| 系统相机拍完文件是 0 字节 | `saveUri` 传了沙箱路径。必须传媒体库资源 URI |
| 读媒体库资源报 `Operation not permitted` | `openSync` 用 `READ_WRITE`，不要用 `READ_ONLY` |
| 系统相机回应用后处理失败 | 检查是否把同一个 `ArrayBuffer` 同时给了 taskpool 和主线程（所有权会被转移） |
| 保存到相册失败 | 检查 `WRITE_IMAGEVIDEO` 是否授予 |
| 水印设置不生效 | 设置修改后需 **下次拍照** 才生效，已拍照片不受影响 |
| 点击对焦无效 | 部分设备 / 摄像头不支持 AF，`setFocusPoint` 会被忽略，属正常现象 |
| 缩放不生效 | 用 `getZoomRatioRange()` 确认设备支持范围；定焦摄像头可能只有 1.0x |
| 编译报 SDK 不匹配 | 确认 SDK ≥ API 26，且 `target/compatibleSdkVersion` 一致 |
| 水印大小不合适 | 调整 `Index.ets` 的 `WM_SIZE_SCALES` |
| 不要声明 `READ_IMAGEVIDEO` | 该权限为受限权限，第三方应用声明会导致安装失败（`grant request permissions failed`） |

---

## 八、可扩展方向

- Logo / 图片水印
- 水印模板保存与一键切换
- 拍照后大图预览、删除、分享
- 批量导出到相册
- 用 `SaveButton` 安全控件保存，免权限弹窗

---

## 九、许可证

本项目基于 **Apache License 2.0** 开源，详见 [LICENSE](LICENSE)。

```
Copyright 2026 flounxisicoal

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0
```
